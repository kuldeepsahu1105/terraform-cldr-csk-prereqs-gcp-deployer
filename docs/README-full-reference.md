# Full reference

## Naming and deployment identity

`prefix` is required to be 3-24 lowercase characters using letters, digits, and hyphens, beginning with a letter and ending with a letter or digit. It is the single naming and label boundary for the deployment. The project ID is never rewritten. Explicit service-account ID, bucket name, credential filename, and existing-resource references remain authoritative.

Default patterns match the README naming table. Subnet and DNS logical keys must also satisfy lowercase GCP component syntax. When a composed name exceeds its provider limit, Terraform preserves a readable prefix and appends an eight-character SHA-256 fragment; this makes normalization stable across plans rather than relying on random suffixes. Every label-capable created resource receives `deployment=<prefix>` and `component=prerequisites`; these identity labels cannot be overridden by per-zone labels.

## Project and API lifecycle

Set `create_project=false` to reuse `project_id` (default). Set it true only with `billing_account` and exactly one of `organization_id` or `folder_id`. Project creation disables the insecure default network. Selected Google APIs are enabled unless `enable_required_apis=false`; disabling API management means an administrator must enable Compute Engine, IAM, Service Usage, and any selected DNS or Storage APIs.

All optional IDs and credential inputs use literal `null` as the omission value. Empty strings are invalid and fail variable validation; in `.tfvars`, write `organization_id = null`, never `organization_id = ""`.

The Terraform caller typically needs project creation/billing linkage permissions or, for reuse, service usage, Compute, IAM, Storage, and DNS permissions corresponding to selected features. Prefer a dedicated CI identity and remote state with encryption, versioning, restricted IAM, and state locking.

## Networking

`create_vpc=true` creates a custom-mode VPC. Existing-network mode requires `existing_network`; each `subnets` item independently creates a subnet or supplies a full `existing_self_link`. Set `network_project_id` for Shared VPC; the Terraform caller needs host-project permissions for subnets, routers, NAT, and firewall rules. Reused subnet data is read to preserve its actual region and primary/secondary CIDRs. Created subnets support secondary ranges, Private Google Access, and sampled VPC flow logs.

Cloud NAT defaults on and covers configured subnets. Direct admin ingress defaults off, requires explicit restricted CIDRs, and rejects `0.0.0.0/0`. IAP SSH defaults on for instances tagged `<prefix>-admin`. Internal ingress covers created subnet CIDRs; verify additional source ranges when reusing subnets.

The bastion defaults off. When enabled, it has no external IP, uses Shielded VM and a dedicated service account, and enables OS Login. Members in `bastion_ssh_users` receive OS Login and, when selected, IAP tunnel access. Use `bastion_assign_public_ip=true` only with a documented exception and restricted admin ingress.

## Identity and CCF credential preparation

The root module creates one downstream service account by default or can reuse one. `service_account_project_roles` defaults empty because no authoritative public CCF GCP role matrix is available. Generated credentials therefore have no project resource permissions until roles are explicitly configured against Cloudera's authenticated role matrix. Workload identity members receive `roles/iam.workloadIdentityUser` on this identity.

Credential data needed by a verified CCF onboarding flow:

| Field | Purpose | Handling |
|---|---|---|
| Credential name | Stable CCF-side reference | Non-secret; choose per environment |
| Project ID | GCP resource boundary | Non-secret |
| Service-account email | GCP principal | Non-secret |
| Workload identity configuration | Keyless federation parameters | Treat credential source details as sensitive |
| Service-account JSON key | Legacy private-key credential | Avoid when possible; secret manager only; rotate and revoke |
| Roles/scopes | Authorized GCP operations | Project-scoped least privilege; validate from product documentation |

Do not send credential material through email, chat, ticket attachments, Terraform outputs, generated artifacts, command-line arguments, or source control. Collect it through an approved secret channel. Rotate keys according to policy and after any suspected disclosure; update CCF first, verify, then revoke the old key.

`create_service_account=true`, `create_service_account_key=true`, and `write_local_credential_bundle=true` are the operational defaults. The private key remains in Terraform state even though no raw-key output exists. Secure the state backend accordingly.

### Local credential bundle

`write_local_credential_bundle=true` by default and requires Terraform to create both the service account and key. Hard lifecycle preconditions reject inconsistent combinations. When enabled, `local_sensitive_file` writes `${artifacts_directory}/<prefix>-gcp-credentials.json` with mode `0600`. An optional `credential_bundle_filename` may change only the basename, preventing directory traversal.

The bundle uses a provider-neutral schema:

- `cloud`: provider, project ID, organization ID, and folder ID.
- `identity`: service-account email and unique ID.
- `authorization`: assigned IAM role names with project scope URIs.
- `credential`: credential type, key resource ID, and private-key JSON.
- `hosted_ccf`: non-secret base URL/domain/organization, credential name, mode, and enabled status.
- `handling`: sensitivity, rotation requirement, and WIF recommendation.

Robot credentials and tokens are never included. The bundle path is a sensitive Terraform output; bundle content is not output. The file and key still exist in state and on disk. Copy through an approved secret channel, verify destination import, rotate/revoke the key, then securely delete local and CI copies. Prefer ephemeral runners if this legacy path is unavoidable.

For the **recommended production security posture**, set both `create_service_account_key=false` and `write_local_credential_bundle=false`, configure `workload_identity_principals`, and use WIF/service-account impersonation without persistent keys.

## Hosted/managed CCF registration

The standard self-managed CCF path is independent of this integration.

Hosted mode inputs consistently include:

- `ccf_base_url`
- `ccf_domain`
- `ccf_organization`
- `ccf_robot_access_key`
- `ccf_robot_secret_key`
- `ccf_cloud_credential_name`
- `project_id` and downstream service-account email
- exactly one of `ccf_gcp_service_account_key_json` or `ccf_gcp_workload_identity`

The feature defaults off. `manual` mode is the supported safe handoff until Cloudera supplies the authenticated endpoint, robot authentication rules, payload schema, response behavior, idempotency semantics, and deletion/rotation procedure. `script` mode invokes `ccf_transport_script`, passing the verified `ccf_api_path` and `ccf_payload_template_path` plus credential data via environment variables. The transport must fail nonzero on any HTTP or semantic failure and must not echo its environment.

## Storage, DNS, and generated artifacts

Optional storage is regional, private, uniform-access, versioned, and public-access-prevented. An optional retention policy can prevent early deletion. The downstream service account receives object administration only on the bucket.

Cloud DNS supports public and private zones. Public zones can enable DNSSEC and expose authoritative name servers for registrar or parent-zone delegation. Private zones attach to the configured VPC unless explicit network self-links are supplied.

`generated/<prefix>-csk-prerequisites.json` contains only non-secret project, network, identity, storage, DNS, and feature metadata. `generated/<prefix>-cost-assumptions.md` identifies cost drivers rather than claiming static prices.

Root outputs provide semantic deployment surfaces for the network/subnets/firewalls, regional NAT status, storage, DNS, identity IDs and role scopes, bastion/admin access, prerequisite/cost file paths, sensitive credential-bundle path, non-secret bundle status, and hosted CCF registration status.

## Feature dependencies

- Project creation requires billing and one hierarchy parent.
- Existing VPC mode requires a network reference.
- Reused subnet entries require self-links; created entries require valid CIDRs.
- Bastion requires a configured subnet key.
- Direct admin ingress requires restricted CIDRs.
- Service-account key creation requires service-account creation.
- Hosted CCF requires all CCF identity fields and exactly one GCP credential form.
- Hosted CCF script mode additionally requires verified transport, endpoint path, and payload template.
