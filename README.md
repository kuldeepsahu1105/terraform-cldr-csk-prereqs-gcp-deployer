# Cloudera CSK/CCF/AWC prerequisites on Google Cloud

Production-oriented Terraform for preparing Google Cloud resources used by the normal **CSK → self-managed CCF → AWC** path and, when an authenticated contract is available, hosted CCF direct AWC onboarding.

The operational default reuses an existing GCP project, creates a custom-mode VPC with private regional subnets, enables Private Google Access and flow logs, provides Cloud NAT egress, creates the downstream service account and JSON key, writes a mode-`0600` local credential bundle, and exposes no direct administrative ingress. Every optional surface is feature-switched.

## Prefix-driven naming

`prefix` is the validated deployment identity. Explicit project IDs, existing-resource references, `service_account_id`, `storage_bucket_name`, and `credential_bundle_filename` overrides are preserved; otherwise every created resource and artifact derives from the prefix.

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
- Mode-0600 local credential bundle for operational handoff; default on and gitignored, with an explicit recommended WIF/no-key opt-out.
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

Choose a unique `ccf_cloud_credential_name`, the GCP `project_id`, and the service-account email output by this deployment. Operational defaults generate a JSON key and local bundle. Transfer it immediately through an approved secret channel, then rotate/revoke and securely delete it. Terraform-managed key material remains in state. Secret values are marked sensitive and are never emitted in normal outputs, non-secret generated JSON, or reports.

Default project roles are empty because no authoritative public CCF GCP role matrix is available. Generated credentials have no project resource permissions until `service_account_project_roles` is explicitly configured from authenticated Cloudera product/partner documentation. Optional storage grants only bucket-scoped object access.

### Local credential bundle (operational default)

Operational parity enables both controls by default:

```hcl
create_service_account_key      = true
write_local_credential_bundle   = true
```

Terraform writes `generated/<prefix>-gcp-credentials.json` with mode `0600`. The sensitive provider-neutral bundle contains project and hierarchy context, service-account IDs, explicitly assigned roles/scopes, private-key JSON, and non-secret hosted CCF handoff metadata. It never contains robot access keys, robot secret keys, or tokens. The path output is itself marked sensitive; key content is not exposed as a Terraform output.

The bundle is gitignored, but it remains present in Terraform state and on the execution host. Transfer it only through an approved secret channel, import it immediately into the destination secret store, rotate/revoke the key after handoff or on suspected disclosure, and securely delete the local file and any CI workspace copies. Do not enable this option on persistent or multi-tenant runners.

**Recommended production security posture:** set `create_service_account_key=false` and `write_local_credential_bundle=false`, then configure `workload_identity_principals` for keyless WIF and service-account impersonation.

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
