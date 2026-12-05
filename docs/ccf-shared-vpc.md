# Cloudera Cloud Factory: Shared VPC and Google credential

This is the deployment-specific path for the Cloudera Cloud Factory (CCF) Google cloud credential. The [deployment runbook](deployment-runbook.md) covers the generic single-project path. Select one infrastructure owner; do not create the same resources manually and with Terraform.

**Prerequisites:** an existing service project, a Shared VPC host project with a regional subnet, approved billing, a service-project service account and its JSON key, and host-admin cooperation. Enable Filestore only where workloads require a shared filesystem. This module does not attach service projects to Shared VPC, create private services access (PSA), create host custom roles, or grant billing/folder/host IAM.

## 1. Host-owned network and access

Ask the host administrator to enable Shared VPC and attach the service project once. They must establish PSA for the host VPC before a Basic Filestore instance can be created from the service project. The host team should review existing peerings and IP allocations first: a private-services connection can be shared with other services and must not be deleted or modified casually.

For administrator-owned setup, replace each value below with approved, existing identifiers; do not execute creation commands against an existing setup:

```bash
HOST_PROJECT_ID="replace-host-project"
SERVICE_PROJECT_ID="replace-service-project"
VPC_NAME="replace-shared-vpc"
REGION="us-east1"
SUBNET_NAME="replace-subnet"

gcloud compute shared-vpc get-host-project "$SERVICE_PROJECT_ID"
gcloud compute networks describe "$VPC_NAME" --project="$HOST_PROJECT_ID"
gcloud compute networks subnets describe "$SUBNET_NAME" \
  --project="$HOST_PROJECT_ID" --region="$REGION"
gcloud services vpc-peerings list --project="$HOST_PROJECT_ID" --network="$VPC_NAME"
```

If not attached, a Shared VPC administrator can enable the host and attach the service project with the commands in [Google's Shared VPC setup](https://cloud.google.com/vpc/docs/provisioning-shared-vpc). If PSA is absent, use Google's [Shared VPC Filestore PSA instructions](https://cloud.google.com/filestore/docs/shared-vpc), including a non-overlapping allocated range and the Service Networking API in the appropriate projects. The connection must be ready before applying Filestore; enabling the API alone does not establish PSA.

After confirming no existing attachment, the host administrator can perform the one-time setup:

```bash
gcloud compute shared-vpc enable "$HOST_PROJECT_ID"
gcloud compute shared-vpc associated-projects add "$SERVICE_PROJECT_ID" \
  --host-project="$HOST_PROJECT_ID"
```

In the Console, the host administrator can use **VPC network → Shared VPC** to enable the host project and attach the service project, then **VPC network → VPC networks → selected network → Private service connection** to review or establish PSA. Allocate a non-overlapping range only after coordinating with the network owner. See the linked Google guide for exact workflow and permissions.

**Documentation conflict:** the supplied Cloudera preview asks for both a `file.googleapis.com` service connection policy and Basic HDD. [Google's Filestore connectivity matrix](https://cloud.google.com/filestore/docs/network-ip-requirements) says Basic tiers do not support Private Service Connect (PSC), while Basic in a service project supports PSA. This deployer implements Basic + PSA, not a PSC policy. Confirm this divergence with Cloudera for your release before production; do not assume creating a policy makes Basic use PSC.

Request these one-time host-project bindings for the CCF service account: existing `projects/HOST_PROJECT_ID/roles/GKEFWRole`, `roles/compute.networkUser`, and `roles/compute.networkViewer`. The custom role should include the five firewall permissions for create, delete, get, list, and update. The host administrator owns the custom role and its bindings; Terraform here does not manage them. Review Cloudera's [host permission request](https://docs-beta-stage.cloudera.com/cloudera-cloud-factory/2.0/gcp-requirements/topics/ccf-gcp-host-project-permission-request.html). Its preview warns of a possible additional host `compute.machineTypes.get` need in folder-based deployments; confirm with Cloudera rather than silently granting broader roles.

The host administrator can inspect the role and grant the three bindings after replacing the service account email:

```bash
CCF_SA="replace-account@replace-service-project.iam.gserviceaccount.com"
gcloud iam roles describe GKEFWRole --project="$HOST_PROJECT_ID"
for ROLE in "projects/${HOST_PROJECT_ID}/roles/GKEFWRole" \
  roles/compute.networkUser roles/compute.networkViewer; do
  gcloud projects add-iam-policy-binding "$HOST_PROJECT_ID" \
    --member="serviceAccount:${CCF_SA}" --role="$ROLE" --condition=None
done
```

## 2. Service-project deployment

In the service project's `terraform.tfvars`, substitute real values, including the exact existing subnet self-link and its actual region. Review the [full input reference](README-full-reference.md) before planning:

```hcl
project_id         = "replace-service-project"
region             = "us-east1"
prefix             = "cldr-csk"
create_vpc         = false
network_project_id = "replace-host-project"
existing_network   = "projects/replace-host-project/global/networks/replace-shared-vpc"

subnets = {
  csk = {
    create             = false
    existing_self_link = "projects/replace-host-project/regions/us-east1/subnetworks/replace-subnet"
  }
}

# Leave host networking and firewall administration to the host team.
enable_cloud_nat        = false
enable_internal_ingress = false
enable_iap_ssh          = false
enable_admin_ingress    = false
enable_bastion          = false
enable_storage          = false
dns_zones               = {}

# Example: prefix "cldr-csk" creates cldr-csk.example.com public/private zones
# and delegates the child in the existing Route 53 zone example.com.
# Replace both with domains you control; supply AWS credentials securely.
ccf_dns_base_domain        = "example.com"
route53_parent_zone_domain = "example.com"

create_service_account        = true
create_service_account_key    = true
write_local_credential_bundle = true

# Select only roles approved for the exact CCF deployment; see the matrix below.
service_account_project_roles = [
  "roles/compute.instanceAdmin.v1",
  "roles/iam.serviceAccountUser",
  "roles/serviceusage.serviceUsageViewer",
  # "roles/file.viewer",                 # if the share is in this project
  # "roles/compute.loadBalancerAdmin",  # if LoadBalancer Services are used
]

# Enable only when a shared filesystem is required.
enable_filestore       = true
filestore_location     = "us-east1-b"
filestore_tier         = "BASIC_HDD"
filestore_capacity_gb  = 1024
filestore_connect_mode = "PRIVATE_SERVICE_ACCESS"
```

The file is operator-owned and ignored by Git, but is not encrypted. Review state protection and any key creation plan before apply. With `enable_required_apis = true`, the module enables `file.googleapis.com` and `servicenetworking.googleapis.com` in the service project when Filestore is enabled. If false, an administrator must enable both. The sample disables host network changes; ensure existing DNS resolution, routing, firewall rules, and egress work for the CCF API, private Cloudera registries, and public repositories. Test from the actual deployment subnet with your organization's approved endpoints; Cloud NAT by itself does not prove DNS, registry authentication, or reachability.

Use the protected initialization, review, approval, and apply process in the [automation runbook](deployment-runbook.md#1-terraform-automation). Review plans particularly carefully on an existing deployment: changing Filestore connection mode or share name may require replacing a stateful instance and losing data. The previous generated share name included hyphens, which Google does not allow; new names replace hyphens with underscores and truncate the prefix. Back up and migrate any existing data before approving replacement.

## 3. IAM scopes and review

The supplied [Cloudera preview role matrix](https://docs-beta-stage.cloudera.com/cloudera-cloud-factory/2.0/working-with/topics/ccf-gcp-service-account-roles-for-a-google-cloud-credential) contains open engineering questions; confirm it for the deployed CCF version before granting. This module leaves the project role set empty by default and manages only explicit `service_account_project_roles` in `project_id`. The following scopes must be granted by their owners:

| Scope | Role | When |
|---|---|---|
| Service project | `roles/compute.instanceAdmin.v1`, `roles/iam.serviceAccountUser`, `roles/serviceusage.serviceUsageViewer` | Listed as always needed |
| Service project | `roles/compute.loadBalancerAdmin` | Kubernetes `LoadBalancer` Services |
| Service project | `roles/compute.securityAdmin` | Non-Shared-VPC deployments |
| Service project | `roles/compute.networkAdmin` | CCF creates the VPC rather than importing it |
| Filestore project | `roles/file.viewer` | Shared Filestore discovery |
| GKE project | `roles/container.viewer` | Existing GKE import |
| Billing account | `roles/billing.user` | Listed as always needed; **not** a project IAM role |
| Folder | `roles/resourcemanager.projectCreator`, `roles/resourcemanager.folderViewer`, `roles/serviceusage.serviceUsageAdmin` | CCF creates projects in that folder; validate applicability and hierarchy with the folder administrator |
| Shared VPC host | `GKEFWRole`, `roles/compute.networkUser`, `roles/compute.networkViewer` | Shared VPC; exact host bindings described above |

Some preview roles and provisioning permissions are explicitly marked inferred or unverified. In particular, do not automatically add `roles/resourcemanager.projectIamAdmin` or `roles/iam.serviceAccountAdmin` based on speculation; the former can enable privilege escalation. Cloudera documents a separate DNS credential. Avoid Owner/Editor as a shortcut. Confirm optional roles, billing scope, and any extra custom-role permissions with the product and security teams.

After approval, the billing-account administrator can grant the required billing role to the same service-account email:

```bash
BILLING_ACCOUNT_ID="replace-billing-account"
gcloud billing accounts add-iam-policy-binding "$BILLING_ACCOUNT_ID" \
  --member="serviceAccount:${CCF_SA}" --role=roles/billing.user
```

### Manual Console or CLI Filestore

Only when Terraform does not own this instance, select the service project in the Console, enable the Filestore and Service Networking APIs, and create a Basic HDD instance in the workload zone. Choose the Shared VPC and its existing **private services access** connection, 1 TiB minimum, a valid share name such as `cldr_csk_share`, and restrict read/write access to the actual subnet CIDRs with root squash. Verify the available Console options and Google documentation: do not select a PSC endpoint as a substitute for PSA. Wait for Ready and record the service project, zone, share name, and IP. For IAM, apply the matrix above through the respective service, host, billing, and folder owners.

Alternatively, after the host administrator confirms PSA and subnet CIDRs, use `gcloud` in the service project. The subnet range here is an example, not a safe default for an existing VPC. Replace it with every approved client CIDR, including secondary ranges as applicable.

```bash
ZONE="us-east1-b"
PREFIX="cldr-csk"
CLIENT_CIDR="10.40.0.0/20"
FLAGS_FILE="filestore-export-flags.json"

# Create this new non-secret file only after checking that it does not exist.
( set -o noclobber
  cat > "$FLAGS_FILE" <<EOF
{"--file-share":{"name":"cldr_csk_share","capacity":"1024","nfs-export-options":[{"ip-ranges":["${CLIENT_CIDR}"],"access-mode":"READ_WRITE","squash-mode":"ROOT_SQUASH"}]}}
EOF
) || { echo "Flags file was not created; stop and inspect it." >&2; exit 1; }
gcloud services enable file.googleapis.com servicenetworking.googleapis.com \
  --project="$SERVICE_PROJECT_ID"
gcloud filestore instances create "${PREFIX}-filestore" \
  --project="$SERVICE_PROJECT_ID" --zone="$ZONE" --tier=BASIC_HDD \
  --network="name=projects/${HOST_PROJECT_ID}/global/networks/${VPC_NAME},connect-mode=PRIVATE_SERVICE_ACCESS" \
  --flags-file="$FLAGS_FILE"
gcloud filestore instances describe "${PREFIX}-filestore" \
  --project="$SERVICE_PROJECT_ID" --zone="$ZONE"
```

These manual steps do not create Terraform state, its credential wrapper, or the generated reports. For manual service-account/key creation, use the [CLI/Console instructions](deployment-runbook.md#2-google-cloud-console), but select the service project and the role scopes above. Do not mix the manual and Terraform paths for the same resources.

## 4. Key handoff and CCF UI

The current Cloudera Google credential form asks for a **raw Google service-account JSON key**. The Terraform-generated file `generated/<prefix>-gcp-credentials.json` is a wrapper, not the uploadable key: its `credential.private_key_json` field is a JSON string containing the raw key. Both the wrapper and Terraform state contain the private key. WIF is preferable where the actual downstream product supports it, but this preview form documents JSON-key upload; do not assume WIF is supported for this flow.

On a trusted workstation in the repository root, with `jq` installed, extract the raw file to a new protected path. Replace the prefix/path if overridden; do not overwrite an existing key. This prints no key contents:

```bash
BUNDLE="generated/cldr-csk-gcp-credentials.json"
KEY_FILE="generated/ccf-google-key.json"
( umask 077; set -o noclobber
  jq -er '.credential.private_key_json | fromjson | select(.type == "service_account")' \
    "$BUNDLE" > "$KEY_FILE"
)
```

If extraction fails, treat any partially created file as sensitive and remove it through the approved secure-deletion procedure before retrying. Transfer the key only through an approved secret channel. In CCF, create a Google cloud credential, choose the organization and existing project/import mode, upload the raw JSON key first, then select region, billing account, zone count and IP mode. For VPC Import use the **host project ID**, host VPC and regional subnet. For a Filestore selection use the **Filestore's project ID**, which may be the service project. Select a custom image only if required. Follow the [CCF credential instructions](https://docs-beta-stage.cloudera.com/cloudera-cloud-factory/2.0/working-with/topics/ccf-adding-a-google-cloud-credential).

Verify identity and access using an approved isolated `gcloud` configuration or impersonation; avoid changing the operator's default credentials. Confirm host VPC/subnet/firewall reads and the exact billing and service-project grants, then verify CCF can list region, billing account, subnet and Filestore. A 403 can be missing permissions or IAM propagation; investigate rather than expanding access blindly.

Rotate with an overlap: create a new key, update CCF, verify cluster operations, then revoke the old key and securely dispose of copies. Coordinate with Terraform state ownership: deleting a Terraform-managed key outside Terraform causes drift and a subsequent apply can replace it. Do not delete the active key until the new credential is verified.

## 5. Decommissioning

Prefer a reviewed `terraform plan -destroy` and approved `terraform destroy` against the correct protected state after dependent CCF workloads have been removed and data backed up. Inspect state ownership first: host network/PSA, Shared VPC attachment, external IAM grants, and imported resources may be shared or externally owned. Remove them only with their owners' explicit approval. Do not delete billing links, shared PSA, or data-bearing Filestore merely by prefix. Terraform state, saved plans, old key versions, and backups may retain secrets after destruction.
