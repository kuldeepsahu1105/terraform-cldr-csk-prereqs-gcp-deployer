#!/bin/bash
set -Eeuo pipefail
export DEBIAN_FRONTEND=noninteractive
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

install -d -m 0755 /var/log
exec > >(tee -a /var/log/csk-bastion-bootstrap.log) 2>&1
trap 'rc=$?; echo "CSK bastion bootstrap FAILED at line $LINENO (exit $rc)" >&2; exit "$rc"' ERR
echo "CSK bastion bootstrap starting: $(date -u)"

install -d -m 0700 /var/lib/csk-bastion
curl -fsS --retry 3 --connect-timeout 5 --max-time 30 \
  -H 'Metadata-Flavor: Google' \
  http://metadata.google.internal/computeMetadata/v1/instance/attributes/csk-ccf-dns-sync \
  -o /var/lib/csk-bastion/dns-sync
script_hash=$(sha256sum "$0" /var/lib/csk-bastion/dns-sync | sha256sum | cut -d' ' -f1)
if [[ -f /var/lib/csk-bastion/completed ]] && [[ $(cat /var/lib/csk-bastion/completed) == "$script_hash" ]]; then
  echo "CSK bastion bootstrap already completed for this script"
  exit 0
fi

arch=$(dpkg --print-architecture)
case "$arch" in
  amd64)
    tofu_sha=18277462e0ded513e47fb3e041911dfd14f4ad3721d53ee2f0c709fa810b8cf0
    oras_sha=5b3f1cbb86d869eee68120b9b45b9be983f3738442f87ee5f06b00edd0bab336
    flux_sha=7b70b75af20e28fc30ee66cf5372ec8d51dd466fd2ee21aa42690984de70b09b
    helm_sha=fc307327959aa38ed8f9f7e66d45492bb022a66c3e5da6063958254b9767d179
    yq_sha=a2c097180dd884a8d50c956ee16a9cec070f30a7947cf4ebf87d5f36213e9ed7
    clusterctl_sha=0c80a58f6158cd76075fcc9a5d860978720fa88860c2608bb00944f6af1e5752
    kind_sha=d445b44c28297bc23fd67e51cc24bb294ae7b977712be2d4d312883d0835829b
    kubectl_sha=7ccac981ece0098284d8961973295f5124d78eab7b89ba5023f35591baa16271
    k9s_sha=03934727bfbf39b1e61a74d8e045796cda2de14f8ce4c01df27f43d4494021de
    ;;
  arm64)
    tofu_sha=410f52729866ddd41e1ab1acab1e03110e947ef5362093895f96fc15f920268a
    oras_sha=27df680a39fc2fcedc549cb737891623bc696c9a92a03fd341e9356a35836bae
    flux_sha=4b8c95a1e8ad262dd33a67d28e22979cf3e022a9283d4676763b6728247d92a0
    helm_sha=d3f8f15b3d9ec8c8678fbf3280c3e5902efabe5912e2f9fcf29107efbc8ead69
    yq_sha=0e7e1524f68d91b3ff9b089872d185940ab0fa020a5a9052046ef10547023156
    clusterctl_sha=ab27a92ad5433d0eb78d4549c64bd44bb7e6b763998e8983063ac2e4b8b736ec
    kind_sha=53fffdc37bd7149ccea440b1bdde2464f517d2c462dc8913ad37e7939e7f422d
    kubectl_sha=a32e46ae15fe41292dc6a7cd76beba7104282a5a3fa9e3686319000a537f4f5d
    k9s_sha=b890a7a212a3fc69e6ea4b2a29d59f80ed501a27ad654c819a155cc7c3c6aa8d
    ;;
  *) echo "Unsupported bastion architecture: $arch" >&2; exit 1 ;;
esac

apt_options=(-o Acquire::Retries=2 -o Acquire::http::Timeout=30 -o Acquire::https::Timeout=30 -o DPkg::Lock::Timeout=300)
apt-get "${apt_options[@]}" update -o APT::Update::Error-Mode=any
apt-get "${apt_options[@]}" install -y --no-install-recommends \
  ca-certificates curl gnupg python3-venv unzip git jq make \
  docker.io podman netavark aardvark-dns uidmap slirp4netns fuse-overlayfs passt

# Use the image's configured Google Cloud SDK repository when available.
if ! apt-cache show google-cloud-cli >/dev/null 2>&1; then
  install -d -m 0755 /etc/apt/keyrings
  curl -fsSL --retry 3 --connect-timeout 15 --max-time 300 https://packages.cloud.google.com/apt/doc/apt-key.gpg |
    gpg --batch --yes --dearmor -o /etc/apt/keyrings/google-cloud-sdk.gpg
  chmod 0644 /etc/apt/keyrings/google-cloud-sdk.gpg
  echo "deb [signed-by=/etc/apt/keyrings/google-cloud-sdk.gpg] https://packages.cloud.google.com/apt cloud-sdk main" > /etc/apt/sources.list.d/google-cloud-sdk.list
  apt-get "${apt_options[@]}" update -o APT::Update::Error-Mode=any
fi
apt-get "${apt_options[@]}" install -y --no-install-recommends google-cloud-cli google-cloud-cli-gke-gcloud-auth-plugin

systemctl enable --now docker
python3 -m venv /opt/csk-venv
/opt/csk-venv/bin/pip install --isolated --force-reinstall --require-hashes --only-binary=:all: -r /dev/stdin <<'EOF'
ansible-core==2.17.8 \
  --hash=sha256:1c7883566acea9e70fd07af76f1fcc6e3eb674a7b77064a18466fdab7c9ae553
cffi==2.1.1 \
  --hash=sha256:34e261f78cb6ceaaa36f42f2613f4380d94d9c759a9c73c769ee6e0247364632 \
  --hash=sha256:3311ed60d36f83378794e1009ac6258bafbf81f7888b4caa7b35a521e3f95813
cryptography==51.0.1 \
  --hash=sha256:aed7bd2c5880af4e8dca50e56433c2f796a024fd6320f6eec904e228fccecae9 \
  --hash=sha256:51cc4746ce08b4c6eb6d923e2951e020f4caf4f42a9859a9e24a6fa9ca448536
jinja2==3.1.6 \
  --hash=sha256:85ece4451f492d0c13c5dd7c13a64681a86afae63a5f347908daf103ce6d2f67
markupsafe==3.0.4 \
  --hash=sha256:6da83a088f8ef93b2d483a8232a4dbf4d69d3d8496b568a03c56becac43e1808 \
  --hash=sha256:849dd2bb0e5e4ab2b71c7191726a4a8d5aa8a610daa584728cbee0b710ddc4ef
netaddr==1.3.0 \
  --hash=sha256:c2c6a8ebe5554ce33b7d5b3a306b71bbb373e000bbbf2350dd5213cc56e3dbbe
packaging==26.4 \
  --hash=sha256:81383611a09c1bc0b08b76e0fd5829d7c6824c65b27a6aee339da133f4233ea2
pycparser==3.12 \
  --hash=sha256:a076f3f489b39b43ed13563a1dafe42447445bec2e294154ec5c57fcdda4c85e
pyyaml==6.0.5 \
  --hash=sha256:de71486f7196b2a0300b1df9688baefd98f4795ef18d9b67d0b284a62bec6fae \
  --hash=sha256:0d383bcd79d1279fb7930ba3067be8c8456636d2e0c58da5f80e9207f35046a5
resolvelib==1.0.1 \
  --hash=sha256:d2da45d1a8dfee81bdd591647783e340ef3bcb104b54c383f70d422ef5cc7dbf
EOF
install -d -m 0755 /usr/share/ansible/collections
/opt/csk-venv/bin/ansible-galaxy collection install -p /usr/share/ansible/collections \
  ansible.posix:2.2.2 ansible.utils:6.1.1 ansible.netcommon:8.8.0 \
  community.general:12.6.8 kubernetes.core:6.6.0 community.kubernetes:2.0.1
chmod -R a+rX /opt/csk-venv /usr/share/ansible/collections

work=/var/lib/csk-bastion/downloads
install -d -m 0700 "$work"
download() {
  local url=$1 output=$2 expected=$3
  curl -fsSL --retry 3 --connect-timeout 15 --max-time 300 "$url" -o "$output"
  echo "$expected  $output" | sha256sum --check --status
}
download "https://github.com/opentofu/opentofu/releases/download/v1.6.2/tofu_1.6.2_linux_${arch}.zip" "$work/tofu.zip" "$tofu_sha"
unzip -o -q "$work/tofu.zip" tofu -d "$work"
install -m 0755 "$work/tofu" /usr/local/bin/tofu
download "https://github.com/oras-project/oras/releases/download/v1.2.0/oras_1.2.0_linux_${arch}.tar.gz" "$work/oras.tar.gz" "$oras_sha"
tar -xzf "$work/oras.tar.gz" -C "$work" oras
install -m 0755 "$work/oras" /usr/local/bin/oras
download "https://github.com/fluxcd/flux2/releases/download/v2.4.0/flux_2.4.0_linux_${arch}.tar.gz" "$work/flux.tar.gz" "$flux_sha"
tar -xzf "$work/flux.tar.gz" -C "$work" flux
install -m 0755 "$work/flux" /usr/local/bin/flux
download "https://get.helm.sh/helm-v3.16.4-linux-${arch}.tar.gz" "$work/helm.tar.gz" "$helm_sha"
tar -xzf "$work/helm.tar.gz" -C "$work" "linux-${arch}/helm"
install -m 0755 "$work/linux-${arch}/helm" /usr/local/bin/helm
download "https://github.com/mikefarah/yq/releases/download/v4.44.3/yq_linux_${arch}" "$work/yq" "$yq_sha"
install -m 0755 "$work/yq" /usr/local/bin/yq
download "https://github.com/kubernetes-sigs/cluster-api/releases/download/v1.9.4/clusterctl-linux-${arch}" "$work/clusterctl" "$clusterctl_sha"
install -m 0755 "$work/clusterctl" /usr/local/bin/clusterctl
download "https://kind.sigs.k8s.io/dl/v0.26.0/kind-linux-${arch}" "$work/kind" "$kind_sha"
install -m 0755 "$work/kind" /usr/local/bin/kind
download "https://dl.k8s.io/release/v1.30.14/bin/linux/${arch}/kubectl" "$work/kubectl" "$kubectl_sha"
install -m 0755 "$work/kubectl" /usr/local/bin/kubectl
download "https://github.com/derailed/k9s/releases/download/v0.32.7/k9s_Linux_${arch}.tar.gz" "$work/k9s.tar.gz" "$k9s_sha"
tar -xzf "$work/k9s.tar.gz" -C "$work" k9s
install -m 0755 "$work/k9s" /usr/local/bin/k9s
rm -rf "$work"

install -d -m 0755 /etc/caddy/Caddyfile.d
if [[ ! -e /etc/caddy/Caddyfile ]]; then
  cat > /etc/caddy/Caddyfile <<'EOF'
import /etc/caddy/Caddyfile.d/*.caddyfile
EOF
fi
if [[ ! -e /etc/caddy/Caddyfile.d/placeholder.caddyfile ]]; then
  cat > /etc/caddy/Caddyfile.d/placeholder.caddyfile <<'EOF'
http://localhost {
    bind 127.0.0.1 ::1
    respond "Caddy is running" 200
}
EOF
fi
apt-get "${apt_options[@]}" install -y --no-install-recommends -o Dpkg::Options::=--force-confold caddy
systemctl enable --now caddy
systemctl restart caddy

cat > /etc/profile.d/csk-venv.sh <<'EOF'
case "$-" in *i*) ;; *) return ;; esac
if [ -z "${VIRTUAL_ENV:-}" ] && [ -r /opt/csk-venv/bin/activate ]; then
  . /opt/csk-venv/bin/activate
fi
EOF
if ! grep -qF '. /etc/profile.d/csk-venv.sh' /etc/bash.bashrc; then
  printf '\n[ ! -r /etc/profile.d/csk-venv.sh ] || . /etc/profile.d/csk-venv.sh\n' >> /etc/bash.bashrc
fi

install -m 0755 /var/lib/csk-bastion/dns-sync /usr/local/bin/csk-ccf-dns-sync

printf '%s\n' "$script_hash" > /var/lib/csk-bastion/completed
echo "CSK bastion bootstrap completed: $(date -u)"
