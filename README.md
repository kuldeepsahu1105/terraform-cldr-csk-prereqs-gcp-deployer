# Cloudera CSK/CCF/AWC prerequisites on Google Cloud

Production-oriented Terraform for preparing Google Cloud resources used by the normal **CSK → self-managed CCF → AWC** path and, when an authenticated contract is available, hosted CCF direct AWC onboarding.

The safe default reuses an existing GCP project, creates a custom-mode VPC with private regional subnets, enables Private Google Access and flow logs, provides Cloud NAT egress, creates a least-privilege downstream service account, and exposes no direct administrative ingress. Every optional surface is feature-switched.

## Prefix-driven naming

`name_prefix` is the validated deployment identity. Explicit project IDs, existing-resource references, `service_account_id`, `storage_bucket_name`, and `credential_bundle_filename` overrides are preserved; otherwise every created resource and artifact derives from the prefix.

| Surface | Default pattern |
|---|---|
| VPC | `<prefix>-vpc` |
| Subnet | `<prefix>-<subnet-key>` |
| Firewall | `<prefix>-allow-{internal,admin,iap-ssh}` |
| Router / NAT | `<prefix>-<region>-{router,nat}` |
| Bastion / tag / service account | `<prefix>-bastion`, `<prefix>-admin`, `<prefix>-deployer` |
| Storage bucket | `<project-id>-<prefix>-artifacts` |
| DNS managed zone | `<prefix>-<zone-key>` |
| Credential bundle | `<prefix>-gcp-credentials.json` |
| Prerequisites / cost report | `<prefix>-csk-prerequisites.json`, `<prefix>-cost-assumptions.md` |

All supported labels include `deployment=<prefix>`. Names exceeding a GCP limit use stable truncation plus the first eight characters of the SHA-256 hash; valid shorter names are unchanged.

## Quick start

```bash
cp terraform.tfvars.sample terraform.tfvars
# Edit project_id and review CIDRs, roles, and enabled features.
terraform init
terraform plan
terraform apply
```

Authentication uses Application Default Credentials or `impersonate_service_account`:

```bash
gcloud auth application-default login
gcloud auth application-default set-quota-project MY_PROJECT
```

For production CI, use Workload Identity Federation and service-account impersonation instead of downloaded user or service-account keys.

## Architecture

- Create or reuse a GCP project.
- Create or reuse a VPC and any mix of created/reused regional subnets.
- Optional Cloud Router/Cloud NAT for private egress.
- Restricted firewall policy, IAP SSH, OS Login, and optional private bastion.
- Optional regional GCS storage and Cloud DNS public/private zones.
- Created or reused service account with explicitly configured project roles and optional workload-identity principals.
- Non-secret `generated/<prefix>-csk-prerequisites.json` and `generated/<prefix>-cost-assumptions.md`.
- Optional mode-0600 local credential bundle for legacy key-based handoff; default off and gitignored.
- Hosted CCF credential registration is **off by default** and never assumes an undocumented API.

See [the full reference](docs/README-full-reference.md) for security, credential, migration, and feature details.

## Existing network example

```hcl
create_vpc       = false
existing_network = "projects/my-net-host/global/networks/shared-vpc"
network_project_id = "my-net-host"

subnets = {
  csk = {
    create             = false
    existing_self_link = "projects/my-net-host/regions/us-central1/subnetworks/csk"
  }
}
```

The executing identity needs permission to read the reused network and subnets, and appropriate Shared VPC permissions when the network belongs to a host project.

## CCF cloud credential prerequisites

Choose a unique `ccf_cloud_credential_name`, the GCP `project_id`, and the service-account email output by this deployment. Prefer workload identity. If Cloudera's verified integration requires a JSON key, opt in to key creation or supply externally controlled key material, store it only in an approved secret manager, rotate it promptly, and remember that Terraform-managed secret inputs are present in state. Secret values are marked sensitive and are never emitted in normal outputs, generated JSON, or reports.

The default roles are intentionally narrow read/storage roles and may not cover a future verified CCF provisioning contract. Add only documented permissions and scope custom roles to the target project.

### Local credential bundle (legacy, opt-in)

Workload Identity Federation is the preferred credential strategy. If a verified downstream workflow still requires a service-account key, both controls must be explicitly enabled:

```hcl
create_service_account_key      = true
write_local_credential_bundle   = true
```

Terraform writes `generated/<name_prefix>-gcp-credentials.json` with mode `0600`. The sensitive provider-neutral bundle contains project and hierarchy context, service-account IDs, assigned roles/scopes, private-key JSON, and non-secret hosted CCF handoff metadata. It never contains robot access keys, robot secret keys, or tokens. The path output is itself marked sensitive; key content is not exposed as a Terraform output.

The bundle is gitignored, but it remains present in Terraform state and on the execution host. Transfer it only through an approved secret channel, import it immediately into the destination secret store, rotate/revoke the key after handoff or on suspected disclosure, and securely delete the local file and any CI workspace copies. Do not enable this option on persistent or multi-tenant runners.

## Hosted CCF contract boundary

`enable_hosted_ccf_registration=false` by default. Manual mode validates the required metadata and credential form but makes no network request. Script mode requires an operator-supplied executable, verified API path, and payload template. Secrets are passed only through the child process environment with Terraform command output suppressed. The repository does not guess CCF endpoint, authentication, or payload semantics.

## Development

```bash
terraform fmt -recursive
terraform init -backend=false
terraform validate
terraform test
./scripts/check-sensitive-artifacts.sh
pre-commit run --all-files
```

<!-- BEGIN_TF_DOCS -->
Run `terraform-docs .` to refresh the generated input/output reference.
<!-- END_TF_DOCS -->
