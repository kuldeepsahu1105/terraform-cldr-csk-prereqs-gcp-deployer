# GCP prerequisites deployment runbook

This runbook covers Terraform automation, Google Cloud Console, and `gcloud`. The common base reuses an existing project and creates a custom VPC, two private-access/flow-logged regional subnets, Cloud NAT, internal and IAP SSH firewall rules, and the downstream service account. The sample also enables a public-addressed bastion, restricted direct SSH, bucket, Filestore, and public/private DNS; for manual provisioning follow the corresponding component sections below. It does not install CSK, CCF, AWC, DS, or Kubernetes.

The default bastion, bucket, Filestore, and DNS incur charges; BASIC_HDD Filestore provisions at least 1024 GiB. Set their respective feature flags false to omit them; disabling the public CCF zone also requires disabling parent delegation. `dns_zones = {}` omits only additional zones. Replace the trusted SSH CIDR and DNS inputs with approved values and arrange DNS delegation. GCP subnets are not classified as public or private like AWS subnets: VM external IPs, routes, and firewall rules govern internet connectivity, while Cloud NAT provides outbound access for VMs without external IPs. The sample does not grant undocumented project roles.

Existing deployments can retain the earlier bastion, ingress, and storage profile by explicitly setting `enable_bastion = false`, `enable_admin_ingress = false`, `enable_storage = false`, and `enable_filestore = false` before planning. If retaining an already-enabled bastion's earlier behavior, set `enable_os_login = true`, `bastion_assign_public_ip = false`, `enable_bastion_bootstrap = false`, and `bastion_machine_type = "e2-small"`, and review IAM and access. Review the separate [DNS migration and delegation guidance](gcp-detailed-reference.md#ccf-dns-zones-and-delegation) and any newly proposed resources and public exposure.

The sample also creates a service-account key and a local credential bundle by default. That is an operational handoff choice, not a production recommendation. The [credential profile section](#credential-profile) explains how to select the same posture across deployment methods.

For the CCF Shared VPC architecture, follow the separate [Shared VPC guide](ccf-shared-vpc.md); this default single-project profile is not equivalent to it.

## Deployment inputs

Choose and review these values once. The sample values below are examples; replace the project ID and verify that both CIDRs are unused and non-overlapping in the target network environment.

| Input | Example | Resource use |
|---|---|---|
| Project ID | `my-cloudera-platform` | Existing target project |
| Region | `us-central1` | Subnets and Cloud NAT |
| Prefix | `cldr-csk` | Resource names and labels |
| CSK subnet CIDR | `10.40.0.0/20` | Private regional subnet |
| Services subnet CIDR | `10.40.16.0/22` | Private regional subnet |
| Downstream service account | `cldr-csk-deployer` | Created in the target project |
| Optional credential file | `generated/cldr-csk-gcp-credentials.json` | Sensitive local artifact; not a cloud resource |

Use the same project, region, prefix, CIDRs, and feature choices for any one deployment. The exact Terraform input template is [`terraform.tfvars.sample`](../terraform.tfvars.sample).

## Credential profile

Choose one before provisioning:

| Profile | Terraform inputs | Console / CLI behavior |
|---|---|---|
| Sample parity (legacy key) | `create_service_account_key = true`, `write_local_credential_bundle = true` | Create one JSON key for the downstream service account and store it as a mode-`0600` local file. Console/CLI creates the raw Google key JSON, not Terraform's provider-neutral bundle or Terraform state. |
| Keyless, where the downstream consumer supports it | Set both inputs to `false`; configure approved `workload_identity_principals` if using WIF | Do not create or download a key. Configure the external workload identity pool/provider and service-account impersonation under the organization's identity runbook. This repository does not create that pool/provider. The current documented CCF Google credential form requires a JSON key. |

Do not create both a long-lived key and WIF merely for convenience. Service-account keys are secrets, and Terraform-managed keys are retained in state. Never add keys, state, saved plans, or credential bundles to Git or CI logs.

## 1. Terraform automation

Terraform is the source of truth when it owns the deployment. The checked-in `.github/workflows/terraform.yml` is **validation-only**: it runs format, validate, tests, and the sensitive-artifact check. It has no GCP credentials, remote state configuration, plan, or apply step.

Before enabling an apply pipeline, an operator must provide:

- A protected, encrypted, access-controlled remote state backend with locking/version recovery, provisioned separately from this stack. The repository does not declare a backend; an unconfigured `terraform init` uses local state.
- A dedicated CI identity authenticated using Workload Identity Federation and least-privilege permissions for the selected features. Avoid downloaded user credentials and persistent service-account keys for CI.
- A protected environment requiring human approval before apply. Never use `-auto-approve` for a production deployment.
- A protected Terraform input source for non-secret `terraform.tfvars` values and a secret manager for any conditional CCF credentials. Do not rely on bare `GCP_PROJECT_ID` or `.env` files as Terraform inputs.

For a new environment, prepare the inputs without overwriting an existing file:

```bash
cp -i terraform.tfvars.sample terraform.tfvars
chmod 600 terraform.tfvars
vi terraform.tfvars
```

Set `project_id` to the real target project and review `region`, `prefix`, subnet ranges, credential profile, and all optional feature switches. Keep the normal self-managed flow at `enable_hosted_ccf_registration = false`. Do not add product roles to `service_account_project_roles` without authenticated Cloudera requirements.

The following is the local operator sequence. Run `make test` only in a clean checkout without operator variable overrides; the checked-in mocks do not make an enabled hosted `script` transport safe.

```bash
terraform fmt -check -recursive
terraform init -backend=false
terraform validate
bash tests/cloud_dns_sync.sh
./scripts/check-sensitive-artifacts.sh
make test
```

`-backend=false` is for validation only. After arranging the organization's approved remote backend and authentication, initialize it, plan, review, and apply through the protected process:

```bash
terraform init
terraform plan -out=deployment.tfplan
terraform show deployment.tfplan
# Apply only after an authorized reviewer approves this exact plan.
terraform apply deployment.tfplan
```

Treat `deployment.tfplan` as sensitive; do not upload it to artifacts or paste its contents into tickets or chat. Remove it securely after the approved apply. The plan must be regenerated after any input or state change. Terraform writes non-secret prerequisite/cost reports and, in the sample credential profile, the sensitive local bundle; Console and `gcloud` paths do not produce those Terraform artifacts.

## 2. Google Cloud Console

Use this route only when a human will own each resource manually. Do not create the same resources in Console and then run Terraform against them without first importing/adopting them into Terraform state.

1. **Select the project.** In the project selector, choose the existing `project_id`. The sample has `create_project = false`. If a new project is required, create it under the approved organization or folder, link the approved billing account, and then select it. Project creation is not part of the default profile.
2. **Enable APIs.** In **APIs & Services → Library**, enable `Compute Engine API`, `Identity and Access Management (IAM) API`, and `Service Usage API`. Enable Cloud DNS for the default zones, `Identity-Aware Proxy API` when a bastion uses IAP SSH, and Cloud Storage and Cloud Filestore when selected.
3. **Create the VPC.** In **VPC network → VPC networks → Create VPC network**, use:
   - Name: `<prefix>-vpc` (example `cldr-csk-vpc`)
   - Subnet creation mode: **Custom**
   - Dynamic routing mode: **Regional**
   - Do not create a default network or add public/admin ingress.
4. **Create both subnets** in **VPC network → VPC networks → the VPC → Add subnet**:
   - `<prefix>-csk`, region `us-central1`, range `10.40.0.0/20`
   - `<prefix>-services`, region `us-central1`, range `10.40.16.0/22`
   - Enable **Private Google Access** and **VPC Flow Logs** on each. Set sampling to `0.5`, aggregation to `5 seconds`, and metadata to **Include all metadata**, matching the sample.
5. **Create Cloud NAT.** In **Network services → Cloud NAT**, create a Cloud Router named `<prefix>-<region>-router` in the same VPC and region, then a NAT named `<prefix>-<region>-nat`. Use automatic NAT IP allocation; cover the configured subnets and primary/secondary ranges; set minimum ports per VM to `64`; enable logging with **Errors only**. If reusing a VPC, do not broaden NAT to unrelated subnets.
6. **Create the firewall rules** in **VPC network → Firewall**:
   - `<prefix>-allow-internal`: ingress, source ranges equal to the configured subnet CIDRs, allow TCP, UDP, and ICMP.
   - `<prefix>-allow-iap-ssh`: ingress, source `35.235.240.0/20`, target tag `<prefix>-admin`, allow TCP port `22`.
   - Leave direct administrative ingress disabled. Do not use `0.0.0.0/0` for SSH.
7. **Create the downstream service account** in **IAM & Admin → Service Accounts** with ID `<prefix>-deployer` (example `cldr-csk-deployer`). The Terraform default grants it no project roles. Add only documented, approved permissions. If matching sample parity, create one JSON key from the service-account page and immediately protect/transfer/rotate it according to the credential policy above. For the keyless profile, do not create a key.
8. **Verify the deployment** in the Console: confirm the custom VPC, both subnet settings, regional NAT, only the intended firewall sources/targets, and the service-account IAM policy. Record resource IDs and addresses in the approved handoff system.

### Optional components in Console

The sample enables all four components below; replace its required placeholders first. Select only the rows enabled in the deployment's Terraform inputs and review pricing, IAM, and network impacts first.

| Optional surface | Terraform input | Console outcome to match |
|---|---|---|
| Bastion | `enable_bastion = true` | Debian 12 VM on the selected subnet, external IP, Shielded VM, instance-metadata SSH key, `<prefix>-admin` tag, dedicated service account, IAP API, and restricted SSH ingress for approved source CIDRs. See the [bastion access and bootstrap notes](gcp-detailed-reference.md#bastion-access-and-bootstrap) for key handling and tools. |
| Object storage | `enable_storage = true` | Regional Standard bucket, uniform bucket-level access, public access prevention, versioning, lifecycle cleanup of older versions, optional retention, and bucket-scoped `roles/storage.objectAdmin` for the downstream identity. |
| Managed NFS | `enable_filestore = true` | Filestore BASIC_HDD (minimum 1024 GiB) or BASIC_SSD (minimum 2560 GiB), attached to this VPC, NFS restricted to configured CIDRs, read/write, root squash enabled. Review zone support and cost. |
| DNS | Set `ccf_dns_base_domain` and parent delegation inputs, or disable both CCF DNS flags and `create_parent_dns_delegation` | Default public and VPC-attached private zones use `<prefix>.<base-domain>.`; parent delegation defaults to Route 53, with Google Cloud DNS available optionally. See [ownership, migration, and delegation](gcp-detailed-reference.md#ccf-dns-zones-and-delegation). Additional zones use `dns_zones`. |
| Hosted CCF handoff | `enable_hosted_ccf_registration = true` | Not a normal infrastructure prerequisite. Enable only with authenticated API/credential contract details. Manual mode validates metadata but sends no request; script mode executes an external operator-supplied transport. |

The Cloudera CCF CNAME helper is a separate operator action, not a zone-creation mechanism. See [CCF Cloud DNS record sync](gcp-detailed-reference.md#ccf-cloud-dns-record-sync).

## 3. `gcloud` CLI copy/paste path

This sequence creates the common base resources shown above; use the component additions below for the sample's bastion, bucket, Filestore, and DNS. It is intentionally not an automatic retry/apply script: stop at the first error, verify the existing resource state, and do not rerun creation commands blindly. If the VPC or any resource already exists, use the reuse/inspection path instead of trying to recreate it.

The copy-paste network commands are for a new custom VPC. For an existing or Shared VPC, do not run the network/subnet creation commands; follow the existing-network inputs in the [full reference](README-full-reference.md#common-and-workflow-specific-checklist) and use only approved host-project permissions.

Install the Google Cloud CLI and authenticate an authorized operator. `gcloud auth login` is for the CLI; Terraform local runs additionally use ADC:

```bash
gcloud auth login
gcloud auth application-default login
```

Copy this input block, replace only `PROJECT_ID` after confirming the real project and CIDRs, then run it in Bash or Zsh:

```bash
PROJECT_ID="my-cloudera-platform"  # Replace with the existing target project ID.
REGION="us-central1"
PREFIX="cldr-csk"
CIDR_CSK="10.40.0.0/20"           # Verify unused and approved.
CIDR_SERVICES="10.40.16.0/22"     # Verify unused and non-overlapping.

VPC_NAME="${PREFIX}-vpc"
CSK_SUBNET="${PREFIX}-csk"
SERVICES_SUBNET="${PREFIX}-services"
ROUTER_NAME="${PREFIX}-${REGION}-router"
NAT_NAME="${PREFIX}-${REGION}-nat"
DEPLOYER_SA="${PREFIX}-deployer"
DEPLOYER_EMAIL="${DEPLOYER_SA}@${PROJECT_ID}.iam.gserviceaccount.com"
```

The default reuses the project. If the approved deployment instead creates a project, set exactly one hierarchy parent and the active billing account, then run this block before enabling APIs:

```bash
PROJECT_NAME="Cloudera CSK prerequisites"
ORG_ID=""             # Set to the approved numeric organization ID, or leave empty.
FOLDER_ID=""          # Set to the approved numeric folder ID, or leave empty.
BILLING_ACCOUNT=""    # Set to the approved active billing account ID.

if [[ -z "$BILLING_ACCOUNT" ]]; then
  echo "Set BILLING_ACCOUNT to the approved active billing account; stopping." >&2
  exit 1
fi
if [[ -n "$ORG_ID" && -z "$FOLDER_ID" ]]; then
  gcloud projects create "$PROJECT_ID" --name="$PROJECT_NAME" --organization="$ORG_ID"
elif [[ -z "$ORG_ID" && -n "$FOLDER_ID" ]]; then
  gcloud projects create "$PROJECT_ID" --name="$PROJECT_NAME" --folder="$FOLDER_ID"
else
  echo "Set exactly one of ORG_ID or FOLDER_ID; stopping." >&2
  exit 1
fi
gcloud billing projects link "$PROJECT_ID" --billing-account="$BILLING_ACCOUNT"
```

Continue with the existing/recently-created project:

```bash
gcloud config set project "$PROJECT_ID"
gcloud auth application-default set-quota-project "$PROJECT_ID"
gcloud services enable \
  compute.googleapis.com \
  iam.googleapis.com \
  serviceusage.googleapis.com \
  --project="$PROJECT_ID"
```

When adding the optional IAP-protected bastion, also enable `iap.googleapis.com` (the Terraform module enables it automatically when `enable_bastion` and `enable_iap_ssh` are both true):

```bash
gcloud services enable iap.googleapis.com --project="$PROJECT_ID"
```

Create the custom network and private-access, flow-logged subnets:

```bash
gcloud compute networks create "$VPC_NAME" \
  --project="$PROJECT_ID" \
  --subnet-mode=custom \
  --bgp-routing-mode=regional

gcloud compute networks subnets create "$CSK_SUBNET" \
  --project="$PROJECT_ID" \
  --network="$VPC_NAME" \
  --region="$REGION" \
  --range="$CIDR_CSK" \
  --enable-private-ip-google-access \
  --enable-flow-logs \
  --logging-aggregation-interval=interval-5-sec \
  --logging-flow-sampling=0.5 \
  --logging-metadata=include-all

gcloud compute networks subnets create "$SERVICES_SUBNET" \
  --project="$PROJECT_ID" \
  --network="$VPC_NAME" \
  --region="$REGION" \
  --range="$CIDR_SERVICES" \
  --enable-private-ip-google-access \
  --enable-flow-logs \
  --logging-aggregation-interval=interval-5-sec \
  --logging-flow-sampling=0.5 \
  --logging-metadata=include-all
```

Create the regional router/NAT. The custom subnet list deliberately limits NAT to the two subnets rather than every subnet in a shared VPC:

```bash
gcloud compute routers create "$ROUTER_NAME" \
  --project="$PROJECT_ID" \
  --network="$VPC_NAME" \
  --region="$REGION"

gcloud compute routers nats create "$NAT_NAME" \
  --project="$PROJECT_ID" \
  --router="$ROUTER_NAME" \
  --region="$REGION" \
  --nat-custom-subnet-ip-ranges="${CSK_SUBNET}:ALL,${SERVICES_SUBNET}:ALL" \
  --auto-allocate-nat-external-ips \
  --min-ports-per-vm=64 \
  --enable-logging \
  --log-filter=ERRORS_ONLY
```

Create only the default internal and IAP SSH ingress rules:

```bash
gcloud compute firewall-rules create "${PREFIX}-allow-internal" \
  --project="$PROJECT_ID" \
  --network="$VPC_NAME" \
  --direction=INGRESS \
  --source-ranges="${CIDR_CSK},${CIDR_SERVICES}" \
  --allow=tcp,udp,icmp

gcloud compute firewall-rules create "${PREFIX}-allow-iap-ssh" \
  --project="$PROJECT_ID" \
  --network="$VPC_NAME" \
  --direction=INGRESS \
  --source-ranges=35.235.240.0/20 \
  --target-tags="${PREFIX}-admin" \
  --allow=tcp:22
```

Create the downstream service account. The default assigns no project-level resource roles:

```bash
gcloud iam service-accounts create "$DEPLOYER_SA" \
  --project="$PROJECT_ID" \
  --display-name="${PREFIX} CSK/CCF deployer" \
  --description="${PREFIX} least-privilege identity prepared for downstream Cloudera onboarding."

gcloud iam service-accounts describe "$DEPLOYER_EMAIL" \
  --project="$PROJECT_ID" \
  --format="value(email)"
```

Only if the chosen credential profile explicitly requires a legacy key, create it as a protected local file. This is the raw Google key JSON; manual CLI provisioning does not create Terraform state or the Terraform provider-neutral bundle:

```bash
mkdir -p generated
chmod 700 generated
umask 077
gcloud iam service-accounts keys create "generated/${PREFIX}-gcp-credentials.json" \
  --project="$PROJECT_ID" \
  --iam-account="$DEPLOYER_EMAIL"
chmod 600 "generated/${PREFIX}-gcp-credentials.json"
```

Verify the resources and firewall exposure:

```bash
gcloud compute networks describe "$VPC_NAME" --project="$PROJECT_ID"
gcloud compute networks subnets list --project="$PROJECT_ID" --filter="network:$VPC_NAME"
gcloud compute routers nats list --project="$PROJECT_ID" --router="$ROUTER_NAME" --region="$REGION"
gcloud compute firewall-rules list --project="$PROJECT_ID" --filter="network:$VPC_NAME"
gcloud projects get-iam-policy "$PROJECT_ID" \
  --flatten="bindings[].members" \
  --filter="bindings.members:serviceAccount:${DEPLOYER_EMAIL}" \
  --format="table(bindings.role)"
```

### Optional CLI additions

These are not run by the default command sequence. Enable only the matching feature and use the exact configured region, bucket name, zone name, CIDRs, and identity.

**Cloud Storage:** this command creates the default module settings: regional Standard bucket, public access prevention, uniform access, versioning, deletion of noncurrent versions after three newer versions, and bucket-scoped downstream `roles/storage.objectAdmin`. Check global name availability first. If `storage_retention_days` is set, add the approved retention policy; do not lock it unless that is explicitly intended.

```bash
BUCKET_NAME="${PROJECT_ID}-${PREFIX}-artifacts"
cat > /tmp/storage-lifecycle.json <<'EOF'
{
  "rule": [{
    "action": {"type": "Delete"},
    "condition": {"numNewerVersions": 3}
  }]
}
EOF

gcloud services enable storage.googleapis.com --project="$PROJECT_ID"
gcloud storage buckets create "gs://${BUCKET_NAME}" \
  --project="$PROJECT_ID" \
  --location="$REGION" \
  --uniform-bucket-level-access \
  --public-access-prevention \
  --labels="component=prerequisites,deployment=${PREFIX},managed_by=manual,workload=cloudera-csk" \
  --lifecycle-file=/tmp/storage-lifecycle.json
gcloud storage buckets update "gs://${BUCKET_NAME}" --versioning
gcloud storage buckets add-iam-policy-binding "gs://${BUCKET_NAME}" \
  --member="serviceAccount:${DEPLOYER_EMAIL}" \
  --role=roles/storage.objectAdmin
```

**Filestore:** NFS export options require a `--flags-file`. This example matches the sample's two subnet CIDRs, BASIC_HDD minimum capacity, read/write access, and root squash. Change the zone only after confirming Filestore availability and capacity limits. This example uses the sample prefix; set `SHARE_NAME` to the Terraform-computed share name for other prefixes.

```bash
SHARE_NAME="cldr_csk_share"
cat > /tmp/filestore-flags.json <<EOF
{
  "--file-share": {
    "name": "${SHARE_NAME}",
    "capacity": "1024",
    "nfs-export-options": [{
      "ip-ranges": ["${CIDR_CSK}", "${CIDR_SERVICES}"],
      "access-mode": "READ_WRITE",
      "squash-mode": "ROOT_SQUASH"
    }]
  }
}
EOF

gcloud services enable file.googleapis.com --project="$PROJECT_ID"
gcloud filestore instances create "${PREFIX}-filestore" \
  --project="$PROJECT_ID" \
  --zone="${REGION}-b" \
  --tier=BASIC_HDD \
  --network="name=${VPC_NAME}" \
  --description="Cloudera CSK/CCF shared NFS storage" \
  --flags-file=/tmp/filestore-flags.json
```

**Cloud DNS:** Terraform creates both CCF zones by default when `ccf_dns_base_domain` is supplied, with Route 53 parent delegation enabled by default. See the [ownership and input guidance](gcp-detailed-reference.md#ccf-dns-zones-and-delegation). The following manual example instead illustrates an additional public zone and Google-hosted parent delegation; do not create duplicates of Terraform-owned zones. For a private zone, specify `--visibility=private --networks="$VPC_NAME"`. Do not let Terraform and manual commands own the same recordsets.

```bash
DNS_NAME="csk.example.com."       # Replace with the delegated child domain.
DNS_ZONE="${PREFIX}-public"
PARENT_PROJECT="$PROJECT_ID"     # Use the actual parent project if different.
PARENT_ZONE="example-com"        # Parent managed-zone resource name, not DNS name.

gcloud services enable dns.googleapis.com --project="$PROJECT_ID"
gcloud dns managed-zones create "$DNS_ZONE" \
  --project="$PROJECT_ID" \
  --dns-name="$DNS_NAME" \
  --description="Cloudera CSK/CCF public zone" \
  --visibility=public \
  --dnssec-state=on \
  --labels="component=prerequisites,deployment=${PREFIX},managed_by=manual,workload=cloudera-csk"

# Inspect the parent zone first. Do not replace an existing delegation without
# approval from the DNS owner.
gcloud dns record-sets list \
  --project="$PARENT_PROJECT" \
  --zone="$PARENT_ZONE" \
  --name="$DNS_NAME"

# Copy the returned nameServers into NS_SERVERS before creating the parent record.
gcloud dns managed-zones describe "$DNS_ZONE" \
  --project="$PROJECT_ID" \
  --format="value(nameServers)"
read -r -p "Paste the exact comma-separated name servers returned above: " NS_SERVERS
test -n "$NS_SERVERS" || { echo "Name servers are required; stopping." >&2; exit 1; }
gcloud dns record-sets create "$DNS_NAME" \
  --project="$PARENT_PROJECT" \
  --zone="$PARENT_ZONE" \
  --type=NS \
  --ttl=300 \
  --rrdatas="$NS_SERVERS"
```

For a private zone instead, use a unique zone name, `--visibility=private --networks="$VPC_NAME"`, and omit DNSSEC and parent delegation. The [DNS sync helper](../scripts/ccf-dns/sync-records.sh) manages selected A or CNAME records and defaults to dry-run.

**Bastion:** the default enables it with an external IP and restricted direct SSH. When selected, use the Terraform configuration or follow the matching Console values: Debian 12, selected subnet, Shielded VM, instance-metadata public SSH key, dedicated service account, `<prefix>-admin` tag, and SSH firewall access limited to trusted CIDRs. The manual path must independently generate and protect its private key, install the [startup script](../modules/network/bastion-startup.sh), and verify its completion. For private IAP-only access omit the external IP and direct SSH firewall rule, and grant the necessary IAP IAM permissions.

## Ownership, parity, and handoff

- Select **one owner** for each deployment: Terraform, Console, or `gcloud`. Do not use the CLI/Console steps to modify Terraform-managed resources.
- If changing ownership, inventory and import/adopt every existing resource into Terraform state before applying. A plan that proposes recreation or replacement is a stop condition.
- The UI/CLI base flow plus the selected component steps can provision corresponding cloud resources, but cannot create Terraform's local cost/prerequisite reports, Terraform state, or provider-neutral credential bundle. Set ownership labels to the actual tool (`managed_by=terraform` for Terraform, `managed_by=manual` for Console/CLI) rather than mislabeling manually created resources.
- Match feature selections in `terraform.tfvars` with the corresponding feature matrix/CLI section; disabled features should remain absent.
- Review current prices, quotas, org policies, CIDR ownership, API enablement, IAM grants, and deletion/retention settings before execution. Stop on any mismatch; never broaden access to work around a permission error.

## Official CLI references

- [Compute Engine VPC network creation](https://cloud.google.com/sdk/gcloud/reference/compute/networks/create)
- [Subnet creation and flow-log options](https://cloud.google.com/sdk/gcloud/reference/compute/networks/subnets/create)
- [Project creation](https://cloud.google.com/sdk/gcloud/reference/projects/create) and [billing linkage](https://cloud.google.com/sdk/gcloud/reference/billing/projects/link)
- [Cloud NAT creation](https://cloud.google.com/sdk/gcloud/reference/compute/routers/nats/create)
- [Firewall rule creation](https://cloud.google.com/sdk/gcloud/reference/compute/firewall-rules/create)
- [Service-account key creation](https://cloud.google.com/sdk/gcloud/reference/iam/service-accounts/keys/create)
- [Cloud Storage bucket creation](https://cloud.google.com/sdk/gcloud/reference/storage/buckets/create)
- [Filestore instance creation](https://cloud.google.com/sdk/gcloud/reference/filestore/instances/create)
- [Cloud DNS managed-zone creation](https://cloud.google.com/sdk/gcloud/reference/dns/managed-zones/create)
