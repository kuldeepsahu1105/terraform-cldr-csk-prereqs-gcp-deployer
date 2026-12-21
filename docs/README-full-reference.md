# Full reference

## Before running: edit and verify inputs

Run from the repository root. The supported workflows are GCP prerequisites for **CSK -> self-managed CCF -> AWC**, plus optional hosted CCF manual handoff or verified external script transport. This module does not install CSK, CCF, or AWC and does not configure a Kubernetes cluster.

For the equivalent Terraform automation, Google Cloud Console, and copy-paste `gcloud` procedures, use the [deployment runbook](deployment-runbook.md).
The [CCF Shared VPC guide](ccf-shared-vpc.md) covers the separate host and service projects, PSA, scoped roles and raw JSON credential handoff.

For a new environment only, copy the tracked sample without overwriting existing inputs:

```bash
cp -i terraform.tfvars.sample terraform.tfvars
chmod 600 terraform.tfvars
vi terraform.tfvars
```

For subsequent changes, edit the same operator-owned file:

```bash
vi terraform.tfvars
```

Press `i` to insert text; press `Esc`, type `:wq`, and press Enter to save and quit. To abandon unsaved changes, use `Esc`, `:q!`, Enter. Do not enter secrets into a recorded terminal/editor session; editor swap/backup files can also contain secrets.

`project_id` is the only root variable without a Terraform default, but the default profile also requires a trusted SSH CIDR, `ccf_dns_base_domain`, and parent delegation inputs at plan time. Every applicable row below must be reviewed. Defaults are not environment approval. `terraform.tfvars.sample` is a starting point, not a complete catalogue: add optional settings to `terraform.tfvars` using the exact names declared in [`variables.tf`](../variables.tf). The [generated reference](terraform-reference.md) is refreshed with `terraform-docs .` when that tool is installed.

The AWS-like defaults enable a public-addressed bastion, restricted direct SSH, GCS bucket, Filestore, and public/private CCF DNS zones. **Existing deployments that relied on the earlier defaults will now need inputs and may plan billable resources and internet exposure.** To retain the earlier bastion, ingress, and storage profile, explicitly set `enable_bastion = false`, `enable_admin_ingress = false`, `enable_storage = false`, and `enable_filestore = false`. If retaining an already-enabled bastion's earlier behavior, also explicitly set `enable_os_login = true`, `bastion_assign_public_ip = false`, `enable_bastion_bootstrap = false`, and `bastion_machine_type = "e2-small"`; review its IAM and access before applying. Review the separate [DNS migration and delegation guidance](gcp-detailed-reference.md#ccf-dns-zones-and-delegation). Otherwise supply approved SSH and DNS inputs and carefully review the plan. Filestore bills for provisioned capacity, with a 1024 GiB BASIC_HDD minimum. The defaults do not grant product-specific project roles.

Replace uppercase placeholders such as `PROJECT`, `NETWORK`, `REGION`, `SUBNET`, and `MY_PROJECT` with verified environment values; never paste placeholder references into a live plan.

### Common and workflow-specific checklist

- [ ] **Every run:** replace sample `project_id = "my-cloudera-platform"`; verify `region = "us-central1"`, `prefix = "cldr-csk"`, and `labels`. These are examples/defaults, not discovered account details. `prefix` must be 3-24 lowercase letters/digits/hyphens, start with a letter, and end with a letter/digit. Review `enable_required_apis` (default true); false means required APIs must already be enabled. Use literal `null` for omitted optional identifiers and credentials, never an empty string.
- [ ] **Reuse/create project:** default `create_project = false` requires an existing accessible `project_id`. With `create_project = true`, supply `billing_account` and exactly one of `organization_id` or `folder_id`, leaving the other `null`; `project_name` is optional and defaults to `project_id`. Verify billing linkage and caller permissions before planning.
- [ ] **Create/reuse networking:** default `create_vpc = true` requires `existing_network = null`. To reuse a VPC set `create_vpc = false` and set `existing_network` to its name or `projects/PROJECT/global/networks/NETWORK` reference. Verify `network_project_id` for Shared VPC (otherwise inferred from that reference or defaults to `project_id`), caller host-project permissions, and optional `routing_mode` (`REGIONAL` or `GLOBAL`). Reusing a VPC does not automatically reuse its subnets or NAT.
- [ ] **Each `subnets` entry:** choose its logical key, `create`, and `region` (defaults to root `region` for created subnets). Created entries require a non-overlapping `cidr`; review sample `csk` / `services` ranges `10.40.0.0/20` / `10.40.16.0/22`. Review optional `secondary_ip_ranges`, `private_google_access`, `enable_flow_logs`, `flow_logs_sampling` (0-1), `flow_logs_metadata`, `purpose`, and `role` when creating. Reused entries require `create = false` and `existing_self_link = "projects/PROJECT/regions/REGION/subnetworks/SUBNET"`; their actual region and CIDRs are read from GCP, and creation-only settings do not reconfigure them.
- [ ] **Optional all-protocol ingress:** default off. Review the [target-tag, CIDR, and access limitations](gcp-detailed-reference.md#optional-targeted-ingress) before setting `enable_targeted_ingress`, `targeted_ingress_source_cidrs`, and `targeted_ingress_target_tags`.
- [ ] **DNS:** public and private CCF zones and Route 53 parent delegation are enabled by default; set `ccf_dns_base_domain` and the parent and credential inputs, or disable `create_parent_dns_delegation` for manual ownership. Disable delegation when the public zone is disabled. Review [zone ownership, migration, and delegation](gcp-detailed-reference.md#ccf-dns-zones-and-delegation). `dns_zones = {}` creates no *additional* zones. For each additional zone set a trailing-dot `dns_name` and review visibility, VPC attachment, DNSSEC, labels and `force_destroy`. Additional-zone Google-parent delegation requires `parent_zone_name`, optionally `parent_project_id`, and parent project record-set permissions. If API management is disabled, enable Cloud DNS in each required project yourself.
- [ ] **Optional Google load-balancer certificate:** both certificate flags default off. Follow the [two-stage DNS authorization workflow](gcp-detailed-reference.md#optional-google-managed-certificate); the operator owns and publishes the CNAME, and certificate issuance and load-balancer attachment are not automatic apply readiness.
- [ ] **Egress/firewalls:** review `enable_cloud_nat` (true creates regional routers/NAT even on a reused network) and optional `nat_min_ports_per_vm` (power of two, 32-65536). Review `enable_internal_ingress` and `enable_iap_ssh` (both true). The sample enables direct SSH; replace its placeholder with restricted `admin_source_cidrs` and review `admin_ports` (default `[22]`); `0.0.0.0/0` is prohibited. Set `enable_admin_ingress = false` when direct access is not needed.
- [ ] **Bastion:** default `enable_bastion = true` with a public IP and instance-metadata SSH key. Verify `bastion_subnet_key` exists in `subnets` (default `"services"`), `bastion_zone` is in that subnet's region (default root `region` plus `-b`), and `bastion_machine_type`. Protect the generated `<prefix>-bastion-ssh-key.pem` and state, or set `bastion_ssh_private_key_file` to an existing unencrypted key. For IAM-managed access set `enable_os_login = true` and add approved `bastion_ssh_users` or arrange equivalent permissions separately. For private IAP access set `bastion_assign_public_ip = false` and `enable_admin_ingress = false`; IAP access always needs appropriate IAM permissions. A public IP needs approval and restricted admin ingress.
- [ ] **Create/reuse downstream identity:** default `create_service_account = true` requires `existing_service_account_email = null`; `service_account_id` is an optional name override. To reuse, set `create_service_account = false`, provide `existing_service_account_email`, and explicitly set both `create_service_account_key = false` and `write_local_credential_bundle = false`. In either mode, review `service_account_project_roles`: it defaults to `[]`, and no project role matrix is invented for CCF. Populate only from authenticated product requirements.
- [ ] **Choose credential strategy deliberately:** operational defaults `create_service_account_key = true` and `write_local_credential_bundle = true` create a private key in state and a local sensitive bundle, and require a newly created service account. Recommended production keyless mode sets both false and supplies approved `workload_identity_principals` (`principal://` or `principalSet://` members) where applicable. These grants do not create a WIF pool/provider or configure the caller's credentials. `credential_bundle_filename` optionally overrides the basename and must end in `.json`; preserve protection of the resulting path.
- [ ] **Storage:** `enable_storage = true` by default. Verify optional `storage_bucket_name` (globally unique; default derived from project/prefix), `storage_retention_days`, and `storage_force_destroy` (keep false unless deletion of non-empty buckets is explicitly intended). The downstream identity gets `roles/storage.objectAdmin` on that bucket. This predefined role includes `storage.multipartUploads.list`, the GCS equivalent of AWS `s3:ListBucketMultipartUploads`.
- [ ] **Shared NFS:** `enable_filestore = true` by default. Verify `filestore_location` (defaults to `<region>-b`), `filestore_tier` (`BASIC_HDD` or `BASIC_SSD`), and `filestore_capacity_gb` (minimum 1024 GiB for HDD or 2560 GiB for SSD). Shared VPC service-project instances require `filestore_connect_mode = "PRIVATE_SERVICE_ACCESS"` and host-managed PSA. NFS access is limited to configured subnet CIDRs plus optional `filestore_allowed_cidrs`; never use `0.0.0.0/0`. Filestore is separately billed and requires a supported zone.
- [ ] **Output files:** review `write_artifacts` (true) and `artifacts_directory` (`"generated"`). `write_artifacts = false` disables only non-secret prerequisite/cost files, not the credential bundle; control that separately with `write_local_credential_bundle`. If overriding the directory or credential filename, arrange ignore rules and secure storage explicitly; custom paths are not necessarily covered by `.gitignore`.
- [ ] **Self-managed versus hosted CCF:** for the normal self-managed path keep `enable_hosted_ccf_registration = false`; robot credentials and hosted transport settings are not required. For hosted paths complete the next checklist before enabling the feature.

### Hosted CCF conditional checklist

With `enable_hosted_ccf_registration = true`, both supported modes require:

- [ ] `ccf_base_url` (HTTPS), `ccf_domain`, `ccf_organization`, and a unique `ccf_cloud_credential_name` from the authenticated environment/contract, not guessed endpoints or example values.
- [ ] Securely supplied `ccf_robot_access_key` and `ccf_robot_secret_key`, plus `project_id` and the created/reused downstream service-account email. Robot values are required even for manual mode; manual mode makes no registration API request.
- [ ] Exactly one of `ccf_gcp_service_account_key_json` or `ccf_gcp_workload_identity`, leaving the other `null`/unset. A workload-identity object requires `audience`, `service_account_impersonation_url`, `subject_token_type`, `token_url`, and `credential_source_json`. Validate against the verified provider contract. Root `workload_identity_principals` is an IAM grant list, not this credential object. Generated service-account key material is **not automatically wired** into `ccf_gcp_service_account_key_json`.
- [ ] `ccf_registration_mode = "manual"` for preparation/validation without an API call. Use `"script"` only after obtaining the verified contract and an operator-maintained executable; additionally set `ccf_transport_script`, `ccf_api_path` (starts with `/`), and `ccf_payload_template_path`. No transport executable or payload template is shipped here. Review/edit the actual externally supplied files at the configured paths before use; the transport must fail nonzero on HTTP/semantic errors and never echo secrets.

There is no supported guessed CCF endpoint, payload schema, or automatic downstream installation. Missing authenticated role/API documentation is a blocker to those integrations, not a reason to use broad permissions or fabricated values.

## Authentication, environment, and secrets

Infrastructure inputs belong in **`terraform.tfvars`** (HCL), automatically loaded when Terraform runs from this root. There is no repository `.env` template, dotenv loader, or environment-generation script; do not create/source `.env` expecting Terraform to load it. `project_id` and other root variables are not filled by setting bare `GCP_PROJECT_ID`, `PROJECT_ID`, or `GOOGLE_CLOUD_PROJECT`.

Caller authentication is separate from the downstream identity being provisioned:

| Setting | When to use / verify |
|---|---|
| Local ADC | `gcloud auth application-default login`, then `gcloud auth application-default set-quota-project MY_PROJECT` after replacing `MY_PROJECT` with the authorized quota project. A normal `gcloud auth login` alone is not this ADC setup. |
| `impersonate_service_account` | Optional `terraform.tfvars` setting naming an existing caller service account; source ADC/WIF credentials need permission to impersonate it. This is not `existing_service_account_email`, which selects the downstream identity. |
| `GOOGLE_APPLICATION_CREDENTIALS` | Optional standard Google authentication environment variable pointing to an approved credential configuration file, preferably a WIF external-account configuration for CI. Use a protected path; do not put credential JSON itself in this variable or download a persistent key just to run this guide. Not required for local user ADC. |
| `TF_VAR_<name>` | Terraform's supported environment mechanism for root inputs, e.g. secret-manager injection of `TF_VAR_ccf_robot_access_key`, `TF_VAR_ccf_robot_secret_key`, and exactly one of `TF_VAR_ccf_gcp_service_account_key_json` / `TF_VAR_ccf_gcp_workload_identity`. Complex values require Terraform-compatible serialized values. No bare `CCF_*` variable replaces a root input. |

**Input precedence matters:** `TF_VAR_*` values are overridden by `terraform.tfvars`, then `terraform.tfvars.json`, then lexically ordered `*.auto.tfvars` / `*.auto.tfvars.json`, then explicit `-var` / `-var-file` arguments in order. In particular, the sample's `ccf_robot_access_key = null` and other `ccf_* = null` assignments override matching environment values. When supplying secrets through `TF_VAR_*`, use `vi terraform.tfvars` to **remove the matching assignments**, not leave them set to `null`, and check all other auto-loaded/explicit files for overrides. Do not print the environment to diagnose secrets. Keep secrets out of shell history, `-var` command arguments, logs, and tracked files.

In hosted script mode Terraform itself sets the child transport environment: `CCF_BASE_URL`, `CCF_DOMAIN`, `CCF_ORGANIZATION`, `CCF_ROBOT_ACCESS_KEY`, `CCF_ROBOT_SECRET_KEY`, `CCF_API_PATH`, `CCF_PAYLOAD_TEMPLATE_PATH`, `CCF_CLOUD_CREDENTIAL_NAME`, `GCP_PROJECT_ID`, `GCP_SERVICE_ACCOUNT_EMAIL`, `GCP_SERVICE_ACCOUNT_KEY_JSON`, and `GCP_WORKLOAD_IDENTITY_CONFIG_JSON`. These are transport outputs from root inputs, not an operator `.env` contract.

`terraform.tfvars` is gitignored, but that is not encryption or a secret scan. Prefer secret-manager injection over storing secrets in it. Treat state, saved plans, key bundles, editor backups, and CI workspace copies as sensitive; Terraform `sensitive` markings redact normal display, not state storage. Do not use `terraform output -json`, `terraform show -json`, or debug logging as a way to inspect credentials. Protect/rotate/revoke any required legacy keys and use approved secret channels for handoff.

## Source versus generated files

| File(s) | Operator action |
|---|---|
| `terraform.tfvars.sample` | Tracked, non-secret source template. Copy for a new environment; never fill it with live credentials. |
| `terraform.tfvars` | Operator-owned input; use `vi terraform.tfvars`. Not generated by this repository. Recheck the workflow checklist on every change. |
| `docs/deployment-runbook.md` | Operator procedures for Terraform automation and manual Console / `gcloud` provisioning. |
| `variables.tf`, `main.tf`, `provider.tf`, `locals.tf`, `artifacts.tf`, `outputs.tf`, `modules/` | Terraform source of truth, not per-deployment configuration files to customize for routine runs. |
| `generated/<prefix>-csk-prerequisites.json`, `generated/<prefix>-cost-assumptions.md` | Generated non-secret handoff/report files (default directory). **Never hand-edit**: change inputs and regenerate through an approved Terraform apply. |
| `generated/<prefix>-gcp-credentials.json` | Generated sensitive bundle when enabled, including private-key JSON. **Never hand-edit or commit**; transfer only through an approved secret channel, then follow rotation/deletion policy. Overrides use `artifacts_directory` / `credential_bundle_filename`. |
| `docs/terraform-reference.md` | Generated input/output section between `BEGIN_TF_DOCS` / `END_TF_DOCS`; **never hand-edit generated content**. Change Terraform definitions and run `terraform-docs .` / `make docs`, configured by `.terraform-docs.yml`. |
| `.terraform/`, `.terraform.lock.hcl`, Terraform state and plan files | Tool-managed; never hand-edit. Keep the provider lockfile tracked and review intentional tool-generated updates; never commit state or plans. |

## Validation and run order

After editing inputs and arranging authentication, run from the repository root:

```bash
terraform fmt -check -recursive
terraform init -backend=false
terraform validate
bash tests/cloud_dns_sync.sh
./scripts/check-sensitive-artifacts.sh
```

These commands do not provision infrastructure. Initialization downloads providers/modules and may update the lockfile; `-backend=false` skips backend initialization and **does not configure protected remote state**. `validate` checks configuration structure but does not establish IAM access, quota, existing-resource availability, or all value-dependent checks. The safety script checks tracked credential-bundle filenames and a private-key marker, not every secret or ignored local file.

For repository regression testing, use `make test` only in a clean checkout with no operator variable files or `TF_VAR_*` overrides and hosted registration disabled. This runs the root-default and sample-profile Terraform tests; the checked-in tests mock Google/local providers, but a user-enabled hosted `script` transport could still execute real `local-exec`. Optional `pre-commit run --all-files` requires installed hook tools and can rewrite formatting/generated docs; `make docs` requires `terraform-docs`. No dedicated Markdown test configuration exists.

Before a live plan, establish the intended encrypted/restricted/locking state backend through your approved process. This repository does not declare a remote backend, so an unconfigured run uses local state; do not mistake backend-free validation for production state setup. Then:

```bash
terraform init
terraform plan
```

Review the target project, resource names, CIDRs, IAM roles, enabled features, credential creation, costs, and all diagnostics. Planning contacts GCP to read resources but does not provision; check-block failures can appear as warnings rather than a nonzero exit, so stop on those too. Only after explicit approval should an operator run `terraform apply`, review its fresh plan, and confirm. Hosted `script` mode may call the external API during apply. No apply is needed to read or maintain these guides.

Do not save/share plans or post state/bundle contents for review: they may contain unredacted secrets. Re-run the edit/check/review sequence after input changes. Fix a generated artifact by changing its source inputs, not by editing the output.

## Naming and deployment identity

`prefix` is required to be 3-24 lowercase characters using letters, digits, and hyphens, beginning with a letter and ending with a letter or digit. It is the single naming and label boundary for the deployment. The project ID is never rewritten. Explicit service-account ID, bucket name, credential filename, and existing-resource references remain authoritative.

Default patterns match the README naming table. Subnet and DNS logical keys must also satisfy lowercase GCP component syntax. When a composed name exceeds its provider limit, Terraform preserves a readable prefix and appends an eight-character SHA-256 fragment; this makes normalization stable across plans rather than relying on random suffixes. Every label-capable created resource receives `deployment=<prefix>` and `component=prerequisites`; these identity labels cannot be overridden by per-zone labels.

## Project and API lifecycle

Set `create_project=false` to reuse `project_id` (default). Set it true only with `billing_account` and exactly one of `organization_id` or `folder_id`. Project creation disables the insecure default network. Selected Google APIs are enabled unless `enable_required_apis=false`; disabling API management means an administrator must enable Compute Engine, IAM, Service Usage, Identity-Aware Proxy (when a bastion uses IAP SSH), and any selected DNS, Storage, or Filestore APIs. Cross-project DNS delegation also needs Cloud DNS API enabled in the parent project.

All optional IDs and credential inputs use literal `null` as the omission value. Empty strings are invalid and fail variable validation; in `.tfvars`, write `organization_id = null`, never `organization_id = ""`.

The Terraform caller typically needs project creation/billing linkage permissions or, for reuse, service usage, Compute, IAM, Storage, and DNS permissions corresponding to selected features. Prefer a dedicated CI identity and remote state with encryption, versioning, restricted IAM, and state locking.

## Networking

`create_vpc=true` creates a custom-mode VPC. Existing-network mode requires `existing_network`; each `subnets` item independently creates a subnet or supplies a full `existing_self_link`. Set `network_project_id` for Shared VPC; the Terraform caller needs host-project permissions for subnets, routers, NAT, and firewall rules. Reused subnet data is read to preserve its actual region and primary/secondary CIDRs. Created subnets support secondary ranges, Private Google Access, and sampled VPC flow logs.

Cloud NAT defaults on and covers configured subnets. Direct admin ingress defaults on and requires explicit restricted CIDRs; unrestricted `/0` ranges are rejected. IAP SSH defaults on for instances tagged `<prefix>-admin`. Internal ingress covers created subnet CIDRs; verify additional source ranges when reusing subnets.

The bastion defaults on with an external IP, Shielded VM, a dedicated service account, and instance-metadata SSH. Terraform writes a mode-0600 prefix-named private key in the execution directory and stores it in state; `bastion_ssh_private_key_file` reuses an existing unencrypted key instead. The credential bundle records the SSH path and command without embedding the key. For IAM-managed access enable OS Login and grant approved members; for private access disable the external IP and direct admin ingress.

By default the startup script installs Docker, Podman, Google Cloud CLI/GKE authentication plugin, Ansible, OpenTofu, ORAS, Flux, kubectl, Helm, yq, clusterctl, kind, k9s, Caddy, the `csk-ccf-dns-sync` helper, and supporting packages. It needs outbound DNS and access to Debian, Google, GitHub, Kubernetes, Helm, PyPI, and Ansible Galaxy. Python dependencies are pinned and hash-verified for Debian 12 Python 3.11 on amd64 and arm64; update the pinned wheels and hashes together when changing versions or the base image. Third-party binaries are checksum-verified; package repositories and collections have their own supply-chain risks. Docker access is privileged. Bootstrap failures are logged in `/var/log/csk-bastion-bootstrap.log` and serial output; Terraform does not wait for completion. Set `enable_bastion_bootstrap = false` to manage setup externally.

### Security audit notes

The 2026-12-19 source review found that the root-run bastion bootstrap installed unpinned and unhashed Python dependencies. The bootstrap now pins its Python dependency set and requires matching wheel hashes, including on reinstall. The hashes lock the selected artifacts; they do not establish that those artifacts are free of vulnerabilities or compromise. Review and update the pins as security fixes become available. Ansible Galaxy collections and system package repositories are not covered by these wheel hashes.

The ingress guardrails reject `/0` source CIDRs for admin and targeted firewall rules, subnet-derived internal firewall rules, and Filestore client exports, including non-canonical `/0` forms. They do not assess whether narrower CIDRs are trusted or collectively cover the internet. Existing cloud firewall rules, IAM grants, externally managed resources, and repository visibility were not audited. This was a source review, not a penetration test or a live cloud assessment; no production deployment or end-to-end bastion bootstrap was verified.

## Identity and CCF credential preparation

The root module creates one downstream service account by default or can reuse one. `service_account_project_roles` defaults empty. The [CCF preview role matrix](ccf-shared-vpc.md#3-iam-scopes-and-review) includes unresolved questions and distinct project, host, billing, and folder scopes; review it with Cloudera before granting roles. Workload identity members receive `roles/iam.workloadIdentityUser` on this identity.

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

For consumers that support WIF, the recommended security posture is to set both `create_service_account_key=false` and `write_local_credential_bundle=false` and configure workload identity. The documented CCF Google credential form instead asks for a JSON key; see the [key handoff](ccf-shared-vpc.md#4-key-handoff-and-ccf-ui) and verify downstream support before choosing keyless credentials.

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

Optional object storage is regional, private, uniform-access, versioned, and public-access-prevented. An optional retention policy can prevent early deletion. The downstream service account receives `roles/storage.objectAdmin` only on the bucket. At bucket scope this grants object administration and `storage.multipartUploads.create`, `storage.multipartUploads.abort`, `storage.multipartUploads.list`, and `storage.multipartUploads.listParts` for that bucket. `storage.multipartUploads.list` is the GCS equivalent of AWS `s3:ListBucketMultipartUploads`. The binding does not grant project-wide bucket administration, and no separate predefined list-only multipart-upload role is required.

Filestore is the managed NFS equivalent to the AWS deployer's EFS option and is enabled by default. It uses the deployment VPC, restricts NFS access to configured subnet CIDRs and explicit additional CIDRs, and enables root squashing. BASIC_HDD and BASIC_SSD have different minimum capacities and regional availability; review the planned capacity and current pricing. Shared VPC service-project instances require host-managed PSA and `filestore_connect_mode = "PRIVATE_SERVICE_ACCESS"`; see the [Shared VPC guide](ccf-shared-vpc.md) for connectivity constraints and migration warnings.

Cloud DNS supports public and private zones. The default CCF zones and their parent delegation are described in the [DNS ownership and migration guidance](gcp-detailed-reference.md#ccf-dns-zones-and-delegation). Additional public zones can enable DNSSEC and expose authoritative name servers for registrar or parent-zone delegation. Set `parent_zone_name` on an additional public zone to have Terraform create/update its NS record in that parent zone; `parent_project_id` targets a parent zone in another project. Private zones attach to the configured VPC unless explicit network self-links are supplied.

[`scripts/ccf-dns/sync-records.sh`](../scripts/ccf-dns/sync-records.sh) optionally syncs CCF or explicit AWC names in public and/or private zones, using observed IPv4 A or DNS CNAME targets. It is operator-run and dry-run by default. It neither creates zones nor provides Route 53 A-aliases. Review the script's [usage and ownership boundary](gcp-detailed-reference.md#ccf-cloud-dns-record-sync) before using it.

`generated/<prefix>-csk-prerequisites.json` contains only non-secret project, network, identity, object storage, Filestore, DNS, and feature metadata. `generated/<prefix>-cost-assumptions.md` identifies cost drivers and optionally estimates bastion compute, boot disk, public IPv4 and Filestore capacity using operator-supplied rates. `terraform output -json modeled_costs` exposes those modeled components from the last applied state. Neither retrieves prices, determines actual usage, nor estimates total deployment cost.

The separate [offline cost report](cost-report.md) reads Terraform plan/state JSON, recorded public catalog pages and optional billing export rows; it does not change infrastructure or the Terraform artifacts.

Root outputs provide semantic deployment surfaces for the network/subnets/firewalls, regional NAT status, object and NFS storage, DNS zones/delegation, identity IDs and role scopes, bastion/admin access, prerequisite/cost file paths, sensitive credential-bundle path, non-secret bundle status, and hosted CCF registration status.

## Feature dependencies

- Project creation requires billing and one hierarchy parent.
- Existing VPC mode requires a network reference.
- Reused subnet entries require self-links; created entries require valid CIDRs.
- Bastion requires a configured subnet key.
- Filestore requires at least one configured subnet CIDR and `BASIC_SSD` capacity of at least 2560 GiB.
- Direct admin ingress requires restricted CIDRs.
- Service-account key creation requires service-account creation.
- Hosted CCF requires all CCF identity fields and exactly one GCP credential form.
- Hosted CCF script mode additionally requires verified transport, endpoint path, and payload template.
