#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SYNC_SCRIPT="$ROOT/scripts/ccf-dns/sync-records.sh"
TEMP_DIR=$(mktemp -d)
GCLOUD_LOG="$TEMP_DIR/gcloud.log"

cleanup() {
  rm -f "$TEMP_DIR/gcloud" "$TEMP_DIR/gcloud.log" "$TEMP_DIR/output"
  rmdir "$TEMP_DIR"
}
trap cleanup EXIT

cat >"$TEMP_DIR/gcloud" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
args="$*"
case "$args" in
  "dns managed-zones list "*)
    printf '[{"name":"public-zone","dnsName":"%s.","visibility":"public"},{"name":"private-zone","dnsName":"%s.","visibility":"private"}]\n' "${MOCK_DOMAIN:-example.com}" "${MOCK_DOMAIN:-example.com}"
    ;;
  "dns managed-zones describe "*)
    if [[ "$args" == *"describe public-zone"* ]]; then visibility=public; else visibility=private; fi
    printf '{"dnsName":"%s.","visibility":"%s"}\n' "${MOCK_DOMAIN:-example.com}" "$visibility"
    ;;
  "dns record-sets list "*)
    case "${GCLOUD_STATE:-empty}" in
      conflict)
        printf '[{"name":"app.ccf.example.com.","type":"A","ttl":300,"rrdatas":["192.0.2.1"]}]\n'
        ;;
      same)
        printf '[{"name":"app.ccf.example.com.","type":"CNAME","ttl":300,"rrdatas":["lb.example.net."]}]\n'
        ;;
      old)
        printf '[{"name":"app.ccf.example.com.","type":"CNAME","ttl":120,"rrdatas":["old.example.net."]}]\n'
        ;;
      ttl)
        printf '[{"name":"app.ccf.example.com.","type":"CNAME","ttl":120,"rrdatas":["lb.example.net."]}]\n'
        ;;
      txt)
        printf '[{"name":"console.team.example.com.","type":"TXT","ttl":300,"rrdatas":["\\"owned elsewhere\\""]}]\n'
        ;;
      a-old)
        printf '[{"name":"console.team.example.com.","type":"A","ttl":120,"rrdatas":["192.0.2.9"]},{"name":"console.team.example.com.","type":"TXT","ttl":300,"rrdatas":["\\"owned elsewhere\\""]}]\n'
        ;;
      a-multiple)
        printf '[{"name":"console.team.example.com.","type":"A","ttl":120,"rrdatas":["192.0.2.8","192.0.2.9"]}]\n'
        ;;
      public-conflict)
        if [[ "$args" == *"--zone=public-zone"* ]]; then
          printf '[{"name":"app.ccf.example.com.","type":"A","ttl":300,"rrdatas":["192.0.2.1"]}]\n'
        else
          printf '[]\n'
        fi
        ;;
      *)
        printf '[]\n'
        ;;
    esac
    ;;
  *)
    printf '%s\n' "$args" >>"$GCLOUD_LOG"
    ;;
esac
MOCK
chmod +x "$TEMP_DIR/gcloud"
export GCLOUD_LOG

output=$(PATH="$TEMP_DIR:$PATH" "$SYNC_SCRIPT" \
  --project example-project --base-domain EXAMPLE.COM \
  --target LB.EXAMPLE.NET --record app)
grep -q 'Dry run complete: 2 record change(s) planned' <<<"$output"
[[ ! -s "$GCLOUD_LOG" ]]

if GCLOUD_STATE=public-conflict PATH="$TEMP_DIR:$PATH" "$SYNC_SCRIPT" \
  --project example-project --base-domain example.com --target lb.example.net \
  --record app --apply >"$TEMP_DIR/output" 2>&1; then
  printf 'Expected the public conflict to block both zone transactions.\n' >&2
  exit 1
fi
[[ ! -s "$GCLOUD_LOG" ]]

if GCLOUD_STATE=conflict PATH="$TEMP_DIR:$PATH" "$SYNC_SCRIPT" \
  --project example-project --base-domain example.com \
  --target lb.example.net --record app >"$TEMP_DIR/output" 2>&1; then
  printf 'Expected a conflicting A record to block DNS changes.\n' >&2
  exit 1
fi
grep -q 'Refusing to replace app.ccf.example.com A record' "$TEMP_DIR/output"
[[ ! -s "$GCLOUD_LOG" ]]

output=$(GCLOUD_STATE=same PATH="$TEMP_DIR:$PATH" "$SYNC_SCRIPT" \
  --project example-project --base-domain example.com \
  --target lb.example.net --record app)
grep -q 'Dry run complete: 0 record change(s) planned' <<<"$output"
[[ ! -s "$GCLOUD_LOG" ]]

output=$(GCLOUD_STATE=old PATH="$TEMP_DIR:$PATH" "$SYNC_SCRIPT" \
  --project example-project --base-domain example.com \
  --target lb.example.net --record app)
grep -q 'Dry run complete: 2 record change(s) planned' <<<"$output"
grep -q 'CNAME=old.example.net (TTL 120) -> lb.example.net' <<<"$output"

if GCLOUD_STATE=old PATH="$TEMP_DIR:$PATH" "$SYNC_SCRIPT" \
  --project example-project --base-domain example.com \
  --target lb.example.net --record app --apply >"$TEMP_DIR/output" 2>&1; then
  printf 'Expected existing records to require explicit update permission.\n' >&2
  exit 1
fi
grep -q 'require --allow-update' "$TEMP_DIR/output"
[[ ! -s "$GCLOUD_LOG" ]]

output=$(GCLOUD_STATE=ttl PATH="$TEMP_DIR:$PATH" "$SYNC_SCRIPT" \
  --project example-project --base-domain example.com --target lb.example.net --record app)
grep -q 'Dry run complete: 2 record change(s)' <<<"$output"

GCLOUD_STATE=old PATH="$TEMP_DIR:$PATH" "$SYNC_SCRIPT" \
  --project example-project --base-domain example.com \
  --target lb.example.net --record app --allow-update --apply >/dev/null
[[ $(grep -c 'transaction remove' "$GCLOUD_LOG") -eq 2 ]]
[[ $(grep -c 'transaction execute' "$GCLOUD_LOG") -eq 2 ]]

: >"$GCLOUD_LOG"
PATH="$TEMP_DIR:$PATH" "$SYNC_SCRIPT" \
  --project example-project --base-domain example.com \
  --target lb.example.net --record app --apply >/dev/null
[[ $(grep -c 'transaction execute' "$GCLOUD_LOG") -eq 2 ]]
[[ $(grep -c 'transaction add' "$GCLOUD_LOG") -eq 2 ]]

: >"$GCLOUD_LOG"
MOCK_DOMAIN=team.example.com GCLOUD_STATE=txt PATH="$TEMP_DIR:$PATH" "$SYNC_SCRIPT" \
  --project example-project --base-domain team.example.com --visibility public \
  --public-zone public-zone --type A --target 192.0.2.10 \
  --fqdn console.team.example.com --apply >/dev/null
[[ $(grep -c 'transaction execute' "$GCLOUD_LOG") -eq 1 ]]
grep -q 'transaction add 192.0.2.10 --name=console.team.example.com. --type=A' "$GCLOUD_LOG"
! grep -q 'transaction remove' "$GCLOUD_LOG"
! grep -q 'private-zone' "$GCLOUD_LOG"

: >"$GCLOUD_LOG"
MOCK_DOMAIN=team.example.com PATH="$TEMP_DIR:$PATH" "$SYNC_SCRIPT" \
  --project example-project --base-domain team.example.com --visibility private \
  --private-zone private-zone --target internal.example.net \
  --fqdn knox.team.example.com --apply >/dev/null
[[ $(grep -c 'transaction execute' "$GCLOUD_LOG") -eq 1 ]]
grep -q 'transaction add internal.example.net. --name=knox.team.example.com. --type=CNAME' "$GCLOUD_LOG"
! grep -q 'public-zone' "$GCLOUD_LOG"

: >"$GCLOUD_LOG"
MOCK_DOMAIN=team.example.com GCLOUD_STATE=a-old PATH="$TEMP_DIR:$PATH" "$SYNC_SCRIPT" \
  --project example-project --base-domain team.example.com --visibility public \
  --type A --target 192.0.2.10 --fqdn console.team.example.com \
  --allow-update --apply >/dev/null
grep -q 'transaction remove 192.0.2.9 --name=console.team.example.com. --type=A --ttl=120' "$GCLOUD_LOG"
grep -q 'transaction add 192.0.2.10 --name=console.team.example.com. --type=A' "$GCLOUD_LOG"
! grep -q -- '--type=TXT' "$GCLOUD_LOG"

: >"$GCLOUD_LOG"
if MOCK_DOMAIN=team.example.com GCLOUD_STATE=a-multiple PATH="$TEMP_DIR:$PATH" "$SYNC_SCRIPT" \
  --project example-project --base-domain team.example.com --visibility public \
  --type A --target 192.0.2.10 --fqdn console.team.example.com \
  --allow-update --apply >"$TEMP_DIR/output" 2>&1; then
  printf 'Expected multi-target A records to be preserved.\n' >&2
  exit 1
fi
grep -q 'Expected exactly one A target' "$TEMP_DIR/output"
[[ ! -s "$GCLOUD_LOG" ]]

if MOCK_DOMAIN=team.example.com PATH="$TEMP_DIR:$PATH" "$SYNC_SCRIPT" \
  --project example-project --base-domain team.example.com --visibility public \
  --type A --target 192.0.2.10 --fqdn outside.example.com --apply >"$TEMP_DIR/output" 2>&1; then
  printf 'Expected an out-of-zone record to be rejected.\n' >&2
  exit 1
fi
grep -q 'record must be strictly within' "$TEMP_DIR/output"
[[ ! -s "$GCLOUD_LOG" ]]

if PATH="$TEMP_DIR:$PATH" "$SYNC_SCRIPT" --project example-project \
  --base-domain example.com --visibility public --type A --target 999.0.2.1 \
  --record app --apply >"$TEMP_DIR/output" 2>&1; then
  printf 'Expected an invalid IPv4 address to be rejected.\n' >&2
  exit 1
fi
[[ ! -s "$GCLOUD_LOG" ]]

if PATH="$TEMP_DIR:$PATH" "$SYNC_SCRIPT" --project example-project \
  --base-domain example.com --visibility public --public-zone private-zone \
  --target lb.example.net --record app --apply >"$TEMP_DIR/output" 2>&1; then
  printf 'Expected the wrong zone visibility to be rejected.\n' >&2
  exit 1
fi
grep -q 'not public' "$TEMP_DIR/output"
[[ ! -s "$GCLOUD_LOG" ]]

if PATH="$TEMP_DIR:$PATH" "$SYNC_SCRIPT" --project example-project \
  --base-domain example.com --target lb.example.net \
  --record app --fqdn app.ccf.example.com --apply >"$TEMP_DIR/output" 2>&1; then
  printf 'Expected duplicate names to be rejected.\n' >&2
  exit 1
fi
grep -q 'duplicate record name' "$TEMP_DIR/output"
[[ ! -s "$GCLOUD_LOG" ]]

output=$(MOCK_DOMAIN=team.example.com PATH="$TEMP_DIR:$PATH" "$SYNC_SCRIPT" \
  --project example-project --base-domain team.example.com --visibility public \
  --prefix awc --inventory awc-core --type A --target 192.0.2.10)
grep -q 'console.awc.team.example.com A' <<<"$output"
grep -q 'registry.awc.team.example.com A' <<<"$output"
grep -q 'Dry run complete: 3 record change(s)' <<<"$output"
caddy_output=$(python3 "$ROOT/scripts/ccf-dns/caddy-routes.py" --base-domain team.example.com \
  --prefix awc --inventory awc-core --upstream internal.example.net)
for label in console knox registry; do
  grep -Fq "${label}.awc.team.example.com {" <<<"$caddy_output"
done
[[ ! -s "$GCLOUD_LOG" ]]

output=$(MOCK_DOMAIN=team.example.com PATH="$TEMP_DIR:$PATH" "$SYNC_SCRIPT" \
  --project example-project --base-domain team.example.com --visibility public \
  --prefix awc --inventory awc-data-services --type A --target 192.0.2.10)
grep -q 'cdf.console-awc-cdf.apps.awc-cdf-cluster.team.example.com A' <<<"$output"
grep -q 'awc-csm-kafka-2-broker.awc-csm-cluster.team.example.com A' <<<"$output"
grep -q 'Dry run complete: 29 record change(s)' <<<"$output"
caddy_output=$(python3 "$ROOT/scripts/ccf-dns/caddy-routes.py" --base-domain team.example.com \
  --prefix awc --inventory awc-data-services --upstream internal.example.net)
[[ $(grep -c '^[^ ]* {$' <<<"$caddy_output") -eq 29 ]]
while IFS= read -r expected; do
  grep -Fq "$expected A -> 192.0.2.10" <<<"$output"
  grep -Fq "$expected {" <<<"$caddy_output"
done <<'EOF'
console-awc-cai.apps.awc-cai-cluster.team.example.com
knox.awc-cai-cluster.team.example.com
vault-awc-cai.apps.awc-cai-cluster.team.example.com
console-awc-cde.apps.awc-cde-cluster.team.example.com
knox.awc-cde-cluster.team.example.com
vault-awc-cde.apps.awc-cde-cluster.team.example.com
cdf.console-awc-cdf.apps.awc-cdf-cluster.team.example.com
console-awc-cdf.apps.awc-cdf-cluster.team.example.com
knox.awc-cdf-cluster.team.example.com
vault-awc-cdf.apps.awc-cdf-cluster.team.example.com
awc-cdv.awc-cdv-cluster.team.example.com
knox.awc-cdv-cluster.team.example.com
awc-cdx.awc-cdx-cluster.team.example.com
knox.awc-cdx-cluster.team.example.com
awc-cle-admin.awc-cle-cluster.team.example.com
awc-cle.awc-cle-cluster.team.example.com
knox.awc-cle-cluster.team.example.com
awc-cos-s3.awc-cos.team.example.com
knox.awc-cos.team.example.com
awc-csa-ssb-sse.awc-csa-cluster.team.example.com
knox.awc-csa-cluster.team.example.com
awc-csm-kafka-0-broker.awc-csm-cluster.team.example.com
awc-csm-kafka-1-broker.awc-csm-cluster.team.example.com
awc-csm-kafka-2-broker.awc-csm-cluster.team.example.com
awc-csm-kafka.awc-csm-cluster.team.example.com
awc-csm-surveyor.awc-csm-cluster.team.example.com
knox.awc-csm-cluster.team.example.com
awc-cwo-airflow-api-server.awc-cwo-cluster.team.example.com
knox.awc-cwo-cluster.team.example.com
EOF
[[ ! -s "$GCLOUD_LOG" ]]

if PATH="$TEMP_DIR:$PATH" "$SYNC_SCRIPT" --project example-project \
  --base-domain example.com --target lb.example.net --inventory awc-core \
  --record app --apply >"$TEMP_DIR/output" 2>&1; then
  printf 'Expected inventory and custom record conflict to be rejected.\n' >&2
  exit 1
fi
[[ ! -s "$GCLOUD_LOG" ]]

printf 'Cloud DNS sync tests passed.\n'
