# Cloudera CSK/CCF/AWC prerequisites on Google Cloud

Production-oriented Terraform for preparing Google Cloud resources used by the normal **CSK → self-managed CCF → AWC** path and, when an authenticated contract is available, hosted CCF direct AWC onboarding.

See the [changelog](../CHANGELOG.md) for notable project updates.

The AWS-like defaults reuse an existing GCP project and create a custom-mode VPC with regional subnets, Private Google Access and flow logs, Cloud NAT, a public-addressed bastion, GCS bucket, Filestore share, public/private CCF DNS zones, and a downstream service account with a JSON key and mode-`0600` local credential bundle. Supply the required trusted SSH CIDR, `ccf_dns_base_domain`, and parent delegation inputs, or explicitly disable the corresponding features. These incur costs, notably Filestore's provisioned 1024 GiB minimum.

GCP has no AWS-style public subnet or Internet Gateway: public access depends on VM external IPs, routes, and firewall rules. The sample uses Cloud NAT for outbound access for VMs without public IPs, while the bastion has an external IP and restricted SSH ingress. Use private IAP-only access instead if preferred. DNS delegation must be configured or handled externally. The downstream identity has no project roles until approved roles are supplied. Cross-check the current official [CCF GCP project and network requirements](https://docs.cloudera.com/cloudera-cloud-factory/2.0/prerequisites/topics/ccf-gcp-gcp-requirements.html) and [common installation prerequisites](https://docs.cloudera.com/cloudera-cloud-factory/2.0/prerequisites/topics/ccf-prereq-prerequisites-for-installing-cloudera-cloud-factory.html); this deployer does not establish or verify all product requirements.

For the full stack, also check the official [Anywhere Cloud infrastructure overview](https://docs.cloudera.com/cloudera-anywhere-cloud/2.0/installation/topics/awc-setting-up-infrastructure-overview.html), [GCP infrastructure requirements](https://docs.cloudera.com/cloudera-anywhere-cloud/2.0/installation/topics/ccf-gcp-gcp-requirements.html), and [preparing CCF for Anywhere Cloud](https://docs.cloudera.com/cloudera-anywhere-cloud/2.0/installation/topics/awc-preparing-ccf-for-awc.html). The [CSK cluster prerequisites](https://docs.cloudera.com/cloudera-cloud-factory/2.0/prerequisites/topics/ccf-prereq-ag-cloudera-service-for-kubernetes-cluster-for-cloudera-cloud-factory.html) reference covers air-gapped installations. Verify current requirements and support status for your deployment with Cloudera.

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
| Filestore / share | `<prefix>-filestore`, `<prefix-with-underscores>_share` (share prefix truncated to 10 characters) |
| DNS managed zone | `<prefix>-<zone-key>` |
| Credential bundle | `<prefix>-gcp-credentials.json` |
| Prerequisites / cost report | `<prefix>-csk-prerequisites.json`, `<prefix>-cost-assumptions.md` |

All supported labels include `deployment=<prefix>`. Names exceeding a GCP limit use stable truncation plus the first eight characters of the SHA-256 hash; valid shorter names are unchanged.

## Quick start

Use Terraform `>= 1.9.0, < 2.0.0` (CI uses 1.9.8), Google Cloud CLI for local ADC, and an authorized GCP identity. Run commands from the repository root. Use `terraform.tfvars` or the [alternative YAML saved-plan workflow](#alternative-yaml-saved-plan-workflow), not a sourced `.env` file.

```bash
# First-time setup only; do not overwrite an existing environment's inputs.
cp -i terraform.tfvars.sample terraform.tfvars
chmod 600 terraform.tfvars
vi terraform.tfvars
```

In `vi`, press `i` to edit, then `Esc` and `:wq` followed by Enter to save and quit; use `Esc`, `:q!`, Enter to discard edits.

Before running Terraform:

- [ ] Replace sample `project_id = "my-cloudera-platform"` with the target project; verify `region`, `prefix`, and `subnets` CIDRs rather than accepting example values blindly.
- [ ] Set `ccf_dns_base_domain` to your owned DNS base domain, or explicitly disable both `enable_ccf_public_dns` and `enable_ccf_private_dns`. Existing deployments must review the DNS migration guidance below before applying.
- [ ] Configure the default Route 53 parent delegation and credentials, or explicitly disable `create_parent_dns_delegation` for manual or separately managed delegation. Disabling the public CCF zone also requires disabling delegation.
- [ ] Replace the sample's `<TRUSTED_SSH_CIDR>` placeholder with a restricted trusted CIDR, or disable direct administrative ingress.
- [ ] Confirm `create_project`; creating a project additionally requires `billing_account` and exactly one of `organization_id` or `folder_id`. Omit optional IDs with literal `null`, not `""`.
- [ ] Review `create_vpc`, `enable_cloud_nat`, `enable_iap_ssh`, `enable_admin_ingress`, and `enable_bastion`. Reusing resources requires additional inputs in the [workflow checklists](../docs/README-full-reference.md#before-running-edit-and-verify-inputs).
- [ ] Review `create_service_account`, `service_account_project_roles`, `create_service_account_key`, and `write_local_credential_bundle`. The last two default to **true** and create persistent secrets; explicitly set both false for the recommended keyless posture and configure approved `workload_identity_principals`.
- [ ] Confirm `enable_storage`, `enable_filestore`, the CCF DNS flags and additional `dns_zones`, and `enable_hosted_ccf_registration` are intentional. Storage, separately billed Filestore, and CCF DNS zones are enabled by default. Hosted registration stays off unless a verified contract and all conditional inputs are available.
- [ ] Arrange caller authentication and protected state/credential handling. The downstream service account this module creates is not automatically the identity running Terraform.

For local caller authentication with Application Default Credentials (ADC), replace `MY_PROJECT` below with the approved quota project (normally the target project):

```bash
gcloud auth application-default login
gcloud auth application-default set-quota-project MY_PROJECT
```

For production CI, use Workload Identity Federation and service-account impersonation instead of downloaded user or service-account keys.

Optionally set `impersonate_service_account` in `terraform.tfvars` for an existing caller service account with appropriate impersonation permissions. See [authentication, environment, and secret precedence](../docs/README-full-reference.md#authentication-environment-and-secrets).

Run the [validation and review sequence](../docs/README-full-reference.md#validation-and-run-order) before approving any infrastructure changes:

```bash
terraform fmt -check -recursive
terraform init -backend=false
terraform validate
./scripts/check-sensitive-artifacts.sh
# After arranging the intended protected state backend:
terraform init
terraform plan
```

Do not proceed on errors or failed-check warnings. `plan` contacts GCP but does not provision resources; a later, explicitly approved `terraform apply` does. Never hand-edit `generated/` artifacts or state: update `terraform.tfvars` and let Terraform regenerate managed outputs during an approved apply.

## Alternative YAML saved-plan workflow

The standalone prerequisites deployer also accepts [`terraform-inputs.yaml.sample`](../terraform-inputs.yaml.sample). Copy it to `terraform-inputs.<prefix>.yaml`, set mode `0600`, and edit the placeholders and choices using the same checklist above. Omitted keys use Terraform defaults; review all defaults before planning. The GCP E2E automation does **not** automatically consume this file.

Initialize the intended backend and **explicitly select the existing workspace**, including `default` if that is where the deployment already lives. Never create or switch workspaces merely to match the prefix; a different workspace has different state. Migrate settings from any `terraform.tfvars`, `terraform.tfvars.json`, or `*.auto.tfvars[.json]` to YAML and remove those auto-loaded files from this root before using this workflow. The command rejects them to prevent hidden overrides. `TF_VAR_*`, provider credentials, Terraform CLI configuration, and the selected backend still apply; protect secrets, state, and plans. `TF_CLI_ARGS`, `TF_CLI_ARGS_show` and `TF_CLI_ARGS_plan`/`TF_CLI_ARGS_apply` must be unset for this workflow.

```bash
cp -i terraform-inputs.yaml.sample terraform-inputs.cldr-csk.yaml
chmod 600 terraform-inputs.cldr-csk.yaml
# Edit the YAML, initialize the intended backend, and explicitly select its existing workspace.
make plan PREFIX=cldr-csk WORKSPACE=default YAML_CONFIG=terraform-inputs.cldr-csk.yaml PLAN_FILE=reviewed.tfplan
terraform show reviewed.tfplan
# Only after reviewing and approving that exact plan:
make apply PREFIX=cldr-csk WORKSPACE=default PLAN_FILE=reviewed.tfplan
```

`PREFIX` must match the YAML during planning and the saved plan's recorded prefix during application; `WORKSPACE` must match the workspace already selected. Prefix and workspace are independent identifiers and need not be equal. Planning requires a new `PLAN_FILE` and uses a private temporary JSON var-file; it also writes a mode-`0600` `<PLAN_FILE>.binding.json` containing the workspace, prefix, and plan digest. Apply requires that matching binding and accepts only the saved plan, not YAML. Plans made before binding support must be regenerated. Preserve and protect the plan and binding together; the binding detects accidental changes, not malicious tampering. Do not edit them or switch workspaces concurrently with this workflow. The wrapper rejects plans that update, replace or delete the managed bastion; it permits creation and no-op. Use a new plan filename for every rerun. A saved plan contains sensitive data and can become stale; Terraform must reject stale state and operators must review all intended changes. The wrapper never selects a workspace, initializes a backend, or applies during planning. The existing direct Terraform/tfvars workflow is unchanged.

## Architecture

- Create or reuse a GCP project.
- Create or reuse a VPC and any mix of created/reused regional subnets.
- Optional Cloud Router/Cloud NAT for private egress.
- Restricted firewall policy, IAP SSH, optional OS Login, and a configurable bastion.
- Default public and VPC-linked private CCF Cloud DNS zones with parent delegation; optional additional zones, regional GCS storage, and managed NFS Filestore.
- Created or reused service account with explicitly configured project roles and optional workload-identity principals.
- Non-secret `generated/<prefix>-csk-prerequisites.json` and `generated/<prefix>-cost-assumptions.md`.
- Mode-0600 local credential bundle for operational handoff; default on and gitignored, with an explicit recommended WIF/no-key opt-out.
- Hosted CCF credential registration is **off by default** and never assumes an undocumented API.

See [the full reference](../docs/README-full-reference.md) for per-workflow input checklists, source/generated file boundaries, security, credentials, and feature details. The [Terraform input/output reference](../docs/terraform-reference.md) is generated from the module definitions.

For Terraform, Google Cloud Console, and `gcloud` procedures, see the [deployment runbook](../docs/deployment-runbook.md).

For Cloudera Cloud Factory's Shared VPC, JSON-key onboarding, scoped IAM, and Basic Filestore with private services access, use the [Shared VPC guide](../docs/ccf-shared-vpc.md). The single-project defaults alone do not satisfy that CCF architecture.

## Grafana dashboards

The portable [Cloudera platform overview dashboard](../dashboards/grafana/README.md) covers Kubernetes health, alerts, and CPU and memory usage.

## Existing network example

```hcl
create_vpc       = false
existing_network = "projects/my-net-host/global/networks/shared-vpc"
network_project_id = "my-net-host"

# Leave administration, storage, and DNS to the existing environment.
enable_bastion       = false
enable_admin_ingress = false
enable_storage       = false
enable_filestore     = false
enable_ccf_public_dns        = false
enable_ccf_private_dns       = false
create_parent_dns_delegation = false
dns_zones                    = {}

subnets = {
  csk = {
    create             = false
    existing_self_link = "projects/my-net-host/regions/us-central1/subnetworks/csk"
  }
}
```

The executing identity needs permission to read the reused network and subnets, and appropriate Shared VPC permissions when the network belongs to a host project.

## Bastion access and bootstrap

The default instance-metadata SSH mode generates `<prefix>-bastion-ssh-key.pem` in the execution directory with mode `0600`; the private key is also stored in Terraform state. Check that the generated path is not already in use before applying. Set `bastion_ssh_private_key_file` to reuse an existing unencrypted OpenSSH or PEM key instead; that key is also read into Terraform state. The generated GCP credential bundle remains under `generated/` and includes the SSH key path and public SSH command, not the SSH private key. `terraform output -raw bastion_ssh_command` also prints the connection command after apply. Protect both files and state; never commit them.

When moving an existing checkout, the default generated-key filename changes with the execution directory. Preserve the existing managed key instead: back up state and the key, obtain the exact absolute `local_sensitive_file.bastion_key[0].filename` already recorded in state, and set `bastion_generated_key_path` to that normalized absolute path before planning in the new checkout. Use the state filename verbatim, including symlink-resolved components, and keep the original file at that exact path throughout checkout moves and later reruns; setting the variable does not move or restore it. Keep this input on later reruns. This retains Terraform ownership and differs from `bastion_ssh_private_key_file`, which selects an externally supplied key and removes the managed key resources. Review the saved plan and stop if it changes or removes the key resources or bastion, or if the original key file is missing or differs from state. Never apply an unexpected key replacement: the local provider can delete the old file.

No Google account email is needed for direct SSH key mode. For IAM-based access, set `enable_os_login = true` and supply approved `bastion_ssh_users` or manage their OS Login/IAP permissions separately. For private IAP-only access also set `bastion_assign_public_ip = false` and `enable_admin_ingress = false`; IAP requires appropriate IAM permissions even in SSH key mode. Organization policies may prohibit instance-metadata SSH keys.

The bastion startup script installs CSK administration tools and the Cloud DNS sync helper as `csk-ccf-dns-sync`. It requires external package and release repositories and logs to `/var/log/csk-bastion-bootstrap.log`; inspect that log and the VM serial output for failures. Terraform apply does not wait for successful bootstrap. Set `enable_bastion_bootstrap = false` when setup is managed externally.

For an explicit readiness gate without modifying an existing VM's Terraform metadata, copy `scripts/check-bastion-readiness.py` to the bastion through your approved SSH/IAP path and run `python3 check-bastion-readiness.py --wait-seconds 900` there. It waits for the last logged bootstrap attempt and its completion marker, checks installed command versions, the DNS helper, and Caddy's active state, and fails on timeout or a recorded failure. An idempotently completed startup is accepted. This is a point-in-time operator check, not an automatic Terraform apply gate: it cannot establish that metadata changed after the last boot, or that connectivity, DNS, ACME or product installation works. Check the VM log and actual deployment separately.

An external automatic gate needs an approved SSH/IAP identity, route and host-key verification. Older VMs may have no completion marker; a missing marker is not evidence of success and this check does not rerun bootstrap. Decide how to verify those VMs separately rather than modifying them during an upgrade.

The managed VM has `prevent_destroy`: plans that destroy or replace it, including disabling `enable_bastion`, fail while the resource configuration remains present. Removing the whole module or resource configuration also removes that protection; protect state and review every plan. This does not prevent in-place changes, VM stops, out-of-band deletion, or address changes. Image and bootstrap changes are not ignored; review any resulting updates or blocked replacement rather than bypassing the guard.

### Public IP reservation and migration

`bastion_use_static_ip` defaults to true. For a public bastion, Terraform reserves its **already assigned** IPv4 address after the VM exists; it does not change the VM's access configuration. For a new VM this first assigns an ephemeral address and then promotes it. If promotion fails, the VM can remain running with an ephemeral IP; resolve the error and review a new plan. The address and network tier are read from that VM, and the reservation is in its project and zone's region. Google documents [promotion without dropped packets](https://cloud.google.com/vpc/docs/reserve-static-external-ip-address#promote_ephemeral_ip), but this module's migration has not been applied to a live deployment. Reservation permissions, quotas, pricing, and conflicts still apply.

Before upgrading an existing deployment, preserve its actual inputs and selected state/workspace. Verify the VM's current IP, region, network tier, and whether that IP is already reserved. If it is ephemeral, review a saved plan: the VM must be `no-op`, and the only intended IP change must be creation of `module.network.google_compute_address.bastion[0]` using that exact IP and tier. Do not apply a plan with unknown or different address, a VM update, stop, replacement, or other unexpected changes. Set `bastion_use_static_ip = false` to defer promotion.

If the address is already reserved, do **not** create another reservation. Set `bastion_static_ip_name` to its actual resource name and, after checking ownership and state, import it into `module.network.google_compute_address.bastion[0]` using `terraform import 'module.network.google_compute_address.bastion[0]' 'projects/PROJECT_ID/regions/REGION/addresses/ADDRESS_NAME'`. Import changes Terraform state; back it up and confirm the exact project, region and address first. Require a subsequent no-op VM and reservation plan. Never import an address owned by another Terraform state.

Setting `bastion_use_static_ip = false` removes the reservation on an approved apply; Google states an [in-use IP released through the API](https://cloud.google.com/vpc/docs/reserve-static-external-ip-address#release_ip) remains attached until the VM is deleted, but it is no longer reserved. The pinned Google provider deletes the regional address through that API. Mock plans show a reservation deletion and VM no-op; this behavior has not been validated against a live provider. Review this intentional loss of reservation carefully. Do not disable the public IP on an existing VM merely to change reservation ownership.

### Explicit teardown

Ordinary destroy is blocked by the VM guard. Only for an explicitly authorized teardown, back up state, verify the workspace and account, and ensure the network module directory has no other override files. Temporarily create the ignored file `modules/network/destroy_override.tf` containing:

```hcl
resource "google_compute_instance" "bastion" {
  lifecycle { prevent_destroy = false }
}
```

Run `terraform plan -destroy -out=destroy.tfplan`, inspect `terraform show destroy.tfplan` including all data, DNS and address deletions, and apply that exact plan only after approval. Do not use the YAML deploy wrapper for destroy. If interrupted or the plan is stale, retain the override, inspect actual state and remaining resources, and produce and approve a new destroy plan; never assume cleanup finished. When teardown is complete, remove only that temporary override and the sensitive plan. Confirm the override is absent before any later deployment. Mock tests verify that this override allows VM/address deletion and a repeated cleanup plan, but no real destroy has been performed.

`bastion_http01_enabled` and `bastion_enable_http` default to false. HTTP-01 creates a VPC rule allowing public **IPv4 TCP 80 only** and requires an enabled bastion with a public IPv4 address. Trusted HTTP creates a separate TCP 80 rule from nonempty, restricted `admin_source_cidrs` and requires an enabled bastion. These rules target the existing dedicated bastion service account; the module assigns that identity only to its bastion. Other VMs, including Shared VPC service-project VMs, can also match if a privileged operator attaches that account elsewhere. Restrict its use and audit membership before enabling either rule, and after changes. Disabling either flag removes its rule on an approved apply; review the plan for unrelated changes. The flags do not configure application ACME or a listener: HTTP-01 also needs public DNS, routes, applicable firewall policies and a working responder. The existing opt-in all-protocol targeted ingress is not an HTTP-01 substitute.

Network tags can be changed on a running VM, but anyone with appropriate VM permissions can attach the same tag elsewhere. IAM-governed secure tags and network firewall policies allow finer access control, but one tag value can still bind to multiple VMs and inherited bindings must be considered. A destination IP filter narrows packets, not VM identity, and can become stale or be reused. Inventory alone is a point-in-time check, not enforcement. See Google's [network tag](https://cloud.google.com/vpc/docs/add-remove-network-tags) and [secure tag](https://cloud.google.com/firewall/docs/tags-firewalls-overview) documentation.

Direct admin CIDRs reject IPv4 and IPv6 `/0` ranges, including non-canonical forms. A single GCP firewall rule supports only one address family, so `admin_source_cidrs` cannot mix IPv4 and IPv6. Acceptance of an IPv6 CIDR does not enable IPv6 on a subnet or VM: this module creates IPv4-only subnet interfaces by default.

To remove a legacy unrestricted rule, disable the feature that uses it and review the deletion plan even if its old CIDR remains in the inputs. Admin CIDRs are validated whenever direct admin ingress **or** trusted bastion HTTP is enabled; targeted CIDRs are validated whenever targeted ingress is enabled, including for Filestore. Disabled features do not use their stale CIDRs. Correct or remove those values before re-enabling either feature.

## Platform parity and limitations

The GCP defaults retain a public-addressed administration VM, NAT, object storage, Filestore and public/private DNS; the Azure prerequisites likewise default to an admin VM with a public IP and NAT. The AWS root defaults omit the public subnet and bastion; its full deployment profile can enable them. These are similar purposes, not identical defaults or services. GCP uses IAP, Cloud NAT, GCS, Filestore and Cloud DNS rather than AWS SSM, NAT Gateway, S3, EFS and Route 53; verify provider-specific IAM, capacity, DNS ownership, routing, data retention and pricing before deployment. No credentials, storage lifecycles or existing resource addresses are changed by the HTTP inputs.

For a **new** deployment that intentionally omits the AWS root's optional bastion and storage services, explicitly set `enable_bastion = false`, `enable_admin_ingress = false`, `enable_storage = false` and `enable_filestore = false`. Choose `enable_cloud_nat` independently according to the required private egress path. This is a partial feature selection, not an identical AWS configuration: DNS, networking, credentials and other GCP defaults remain unchanged. Do not apply these switches to an existing stack without reviewing deletion and connectivity impacts; in particular, removing a bastion or data service is not a safe default migration.

AWS, Azure and GCP expose separate default-off trusted HTTP and HTTP-01 switches, but use different target identities and access models. In GCP, the service account may also select other VMs if reused. AWS defaults to an optional Elastic IP, Azure's default admin public IP is static, and GCP defaults to promoting its assigned address to a reservation. Follow the migration procedure above; do not assume an existing reservation can be recreated safely.

The GCP defaults create a key and local credential bundle unless explicitly disabled; roles must be chosen separately. Do not copy AWS or Azure credentials or assume their lifecycle maps to GCP. Shared VPC host/service-project configuration, scoped permissions, private services access and any required service connection policy need independent review; see the [Shared VPC guide](../docs/ccf-shared-vpc.md). GCS, Filestore and DNS have provider-specific deletion, retention, delegation and recovery behavior. Review plans and protect state and data before any teardown; `prevent_destroy` protects the bastion only while its resource configuration remains present.

The YAML saved-plan workflow uses GCP variable names and preserves the currently selected workspace; AWS's wrapper selects its prefix workspace, so the two interfaces are not interchangeable. Migrate inputs explicitly without moving state, and review fresh and rerun plans.

The GCP cost report optionally models bastion compute, its 20 GiB pd-balanced boot disk, its public IPv4, and provisioned Filestore capacity using the corresponding `cost_*_usd` inputs. Supply independently verified rates for the actual region, machine, disk and Filestore tier; missing rates are unavailable, not zero. The public IPv4 is counted once even when reserved. Compute and IP estimates assume 730 running/in-use hours/month. `terraform output -json modeled_costs` exposes the configured quantities, rates and modeled components as JSON from the **last applied state**, not live or billed inventory.

For offline inventory, recorded public prices and project-scoped billing exports, see the [GCP cost report](../docs/cost-report.md). It emits JSON, CSV and text and can match explicitly mapped billing resources while retaining unmatched charges. Inventory-based quantities and bounded first-tier pricing require explicit assumptions; documented Public NAT SKUs and recorded E2 shared-core machine price-table entries have limited matching, and other SKU applicability must be independently verified. It does not retrieve prices or usage or provide a complete total or invoice. The baseline comparisons use AWS prerequisites revision `0c46cbf3dc156a94674f7ea9859dfaa28297e360` and Azure revision `032e55f05be5f5ce46f6b68473b619e4160cef83`, with Azure HTTP parity evaluated from its in-progress implementation.

Upgrades from revision `20b9a6e` need particular care: later defaults changed `enable_bastion`, `bastion_assign_public_ip`, `enable_admin_ingress`, `enable_storage` and `enable_filestore` from false to true, `enable_os_login` from true to false, and `bastion_machine_type` from `e2-small` to `e2-medium`. `admin_source_cidrs` remains `[]`, which now requires explicitly disabling direct admin ingress or supplying trusted sources. Bootstrap and static IP reservation are newly default-on. Preserve the deployment's **effective** old values, including explicit overrides, rather than blindly copying either version's defaults; review all VM, storage, DNS and credential changes before applying.

## Shared NFS storage

Filestore provides managed NFS storage corresponding to the AWS deployer's EFS option. It is enabled by default and separately billed; set `enable_filestore = false` to omit it. When enabled, it uses the configured VPC, allows NFS clients only from configured subnet CIDRs plus any explicit `filestore_allowed_cidrs`, and enables root squashing. Inbound firewall and NFS client CIDRs must be restricted: `/0` ranges, including non-canonical equivalents, are rejected. This restriction does not apply to egress. Choose `BASIC_HDD` (at least 1024 GiB) or `BASIC_SSD` (at least 2560 GiB); verify zone availability and pricing before planning. For a service-project instance on Shared VPC, set `filestore_connect_mode = "PRIVATE_SERVICE_ACCESS"` and arrange host-owned private services access first. See the [Shared VPC guide](../docs/ccf-shared-vpc.md) for a Cloudera/Google documentation conflict and replacement warnings.

## CCF DNS zones and delegation

Set `ccf_dns_base_domain` to an owned lowercase DNS base domain, with or without a trailing dot. By default Terraform creates public and selected-VPC-linked private zones for `<prefix>.<ccf_dns_base_domain>.`; `enable_ccf_public_dns` and `enable_ccf_private_dns` independently disable them. Cloud DNS API must be enabled, and Shared VPC attachment requires suitable host-project permissions. `ccf_dns_zones` and `prerequisites_json.ccf_dns` expose zone names, project, DNS name, visibility and authoritative name servers. The existing `dns_zones` input and output remain for additional zones; keys `ccf-public` and `ccf-private` are reserved when their corresponding defaults are enabled.

For example:

```hcl
prefix                     = "cldr-csk"
ccf_dns_base_domain        = "example.com"
route53_parent_zone_domain = "example.com"
```

This creates public and private Cloud DNS zones for `cldr-csk.example.com.` and places an NS delegation for that child in the existing public Route 53 hosted zone `example.com.`. The base domain constructs the child name; the parent zone domain selects where the delegation is written. They may match, but the selected parent may instead be a higher strict ancestor of the child. These example domains must be replaced with domains you control.

Existing configurations can continue to use `dns_base_domain` and `parent_dns_zone_name` as legacy aliases. If both names for the same input are supplied, their values must match (a trailing dot is optional); switching names alone does not change the zone.

**Upgrade and ownership:** Earlier versions used `ccfgcp.<prefix>.<base-domain>.` for the default zones. This change replaces those zones rather than renaming them in place: review the plan, migrate records and downstream references, and coordinate updates to public NS/DS delegation and private-zone consumers before applying. Zone replacement can cause DNS disruption; non-default records prevent destruction because `force_destroy=false`. Existing zones are not adopted. Inspect existing public/private zones for matching names and domains; disable the relevant default flag if another system already owns that zone. Import or migrate only with an explicit ownership plan. Disabling a flag also destroys its managed zone (and fails if it contains non-default records); changing the prefix or domain can replace zones and invalidate delegation.

Parent delegation defaults on, using Route 53. Set `route53_parent_zone_domain` to the existing public parent DNS name; it must uniquely identify a public zone in the account selected by the credentials. Put both required credentials in your protected, untracked `terraform.tfvars`:

```hcl
route53_parent_zone_domain = "example.com"
route53_access_key_id     = "<access-key-id>"
route53_secret_access_key = "<secret-access-key>"
# route53_session_token   = "<session-token>" # temporary credentials
```

Alternatively use `TF_VAR_route53_access_key_id`, `TF_VAR_route53_secret_access_key` and optionally `TF_VAR_route53_session_token`. The explicit access key and secret are required; do not rely on ambient AWS credentials. Set `route53_region` if needed (default `us-east-1`). Never commit credentials; protect tfvars, plans and state.

Before creating a delegation, verify the AWS identity and inspect the parent for both child NS and DS records. Route 53 rejects an existing NS rather than adopting it, but does not check for a stale DS. The default child zone has DNSSEC disabled, so a DS can break resolution. Verify resolution after propagation.

For a Cloud DNS parent, set `parent_dns_provider = "google"` and `parent_dns_managed_zone` to the existing public managed-zone resource name; `parent_dns_project_id` defaults to `project_id` when empty. After confirming no child NS or DS exists, set `confirm_no_existing_parent_ns_or_ds = true`. The Google provider overwrites existing same-type records when creating a record set, so this is an operator attestation, not automatic detection; coordinate exclusive ownership and prevent concurrent changes between inspection and apply. The selected parent must be public and a strict ancestor of the child. Ensure the caller has Cloud DNS permissions in the parent project.

**Upgrade:** Existing deployments must set `create_parent_dns_delegation = false` before upgrading to preserve manual delegation or delegation managed by the [independent Route 53 root](../route53-delegation/README.md). Never let both roots manage the same record. Do not enable delegation over an existing record without an approved ownership migration; back up state and inspect the plan. Disabling delegation after the root manages it destroys its NS record. Coordinate parent updates before changing or destroying the child zone.

Using the same prefix and parent domain on multiple clouds yields the same child name. Independent public zones cannot each own that same parent NS delegation; use distinct prefixes or an explicitly coordinated shared DNS ownership strategy.

### Optional Google-managed certificate

The default-off `enable_ccf_managed_certificate` provides an apex and wildcard certificate request for supported **global Google load balancers**, analogous to the optional AWS ACM output. It does not create a load balancer, certificate map, DNS record, or certificate for the VM-hosted Caddy. It requires the public CCF zone, Certificate Manager permissions, and `certificatemanager.googleapis.com` (enabled automatically only when `enable_required_apis = true`). Review [Certificate Manager pricing](https://cloud.google.com/certificate-manager/pricing). Confirm you control the publicly delegated domain and that CAA permits Google Trust Services (`pki.goog`). The wildcard covers one subdomain level only; its full name must not exceed 220 characters.

1. Set `enable_ccf_managed_certificate = true` and leave `ccf_certificate_dns_ready = false`. Review and apply the plan. Terraform creates a per-project DNS authorization and outputs `ccf_managed_certificate.dns_record` with the CNAME name, type, and data. Its `certificate_id` is null at this stage.
2. Inspect the authoritative DNS for collisions, then have its owner publish the exact CNAME and verify public resolution and delegation. Terraform never writes or deletes this record. Keep it in place for renewal. The per-project record avoids the shared fixed `_acme-challenge` name, but still requires an ownership and conflict check. For a public Cloud DNS zone, the optional create-only helper below can publish it.
3. Only after verification, set `ccf_certificate_dns_ready = true`, review and apply the plan. This explicit attestation requests the certificate; Terraform does not itself verify DNS. `ccf_managed_certificate` and the optional prerequisites JSON expose the certificate and authorization IDs and the DNS record. Resource creation does **not** wait for issuance. Wait for `ACTIVE` before separately attaching it to a supported load balancer. See [Google's DNS authorization guide](https://cloud.google.com/certificate-manager/docs/deploy-google-managed-dns-auth) and [troubleshooting](https://cloud.google.com/certificate-manager/docs/troubleshooting).

Save `terraform output -json ccf_managed_certificate` to a protected file after each apply. If the authoritative public zone is in Cloud DNS, the following optional helper checks the live authorization, public zone and existing records. It previews by default; `--apply` creates the CNAME only if absent:

```sh
python3 scripts/publish-ccf-certificate-dns.py --certificate-output ccf-certificate.json --zone ZONE_NAME --zone-project DNS_PROJECT_ID
# Only after reviewing the zone and preview:
python3 scripts/publish-ccf-certificate-dns.py --certificate-output ccf-certificate.json --zone ZONE_NAME --zone-project DNS_PROJECT_ID --apply
```

The helper uses the Cloud DNS create API, not Terraform's authoritative DNS record resource. An existing matching CNAME is left untouched and not adopted; a conflicting record or concurrent create fails rather than overwriting it. If the create result is uncertain, inspect the zone before retrying. The CNAME is not in Terraform state and is never automatically updated or deleted: retain it for renewal and manage any later removal separately. The selected zone must actually be delegated for the name; checking that it is public and contains the name does not prove delegation. This helper needs authenticated `gcloud` access with Certificate Manager read and Cloud DNS read/create permissions.

For read-only checks, with authenticated `gcloud` access to Certificate Manager, `dig`, and an operator-selected public recursive resolver IP, run:

```sh
python3 scripts/check-ccf-certificate.py --certificate-output ccf-certificate.json --resolver RESOLVER_IP --dns-only
# After requesting the certificate and refreshing the output file:
python3 scripts/check-ccf-certificate.py --certificate-output ccf-certificate.json --resolver RESOLVER_IP --wait-seconds 900
```

The first command checks the live authorization and CNAME; the second additionally checks that the matching managed certificate is `ACTIVE`. The commands perform no writes. The selected resolver receives the queried name; choose a trusted public resolver. A matching answer from one resolver is only a point-in-time observation, not proof of global propagation, DNS ownership or delegation. The check is not an automatic Terraform apply gate and does not attach or test the certificate on a load balancer.

Review lifecycle plans carefully: changing the prefix or domain can replace the authorization and certificate, and setting `ccf_certificate_dns_ready = false` deletes the certificate. Disabling the feature also deletes its authorization but leaves the operator-managed CNAME; removing that record can affect issuance and renewal. To retain Terraform management of the shared Certificate Manager API when disabling the feature, set `retain_certificate_manager_api = true` in the same plan (it defaults to false and respects `enable_required_apis`). Without it, the API's Terraform resource is removed from state, though `disable_on_destroy = false` prevents disabling the API. These changes can disrupt a load balancer already using the certificate. A certificate in `FAILED` state does not retry automatically; follow Google's recovery guidance and review any proposed replacement. No readiness or load-balancer attachment is implied by a successful Terraform apply.

## Optional targeted ingress

`enable_targeted_ingress` defaults to false. When enabled, supply nonempty `targeted_ingress_source_cidrs` (restricted IPv4 CIDRs; `/0` is rejected) and enable at least one target: this module's bastion or Filestore, or VMs selected with `targeted_ingress_target_tags`. For the bastion it creates a VPC rule allowing **all IP protocols and ports** from those CIDRs to its dedicated service account. Any other VM using that service account is also selected; do not reuse it. Tagged VM rules select every VM with a supplied tag across the VPC, not a subnet. Review all affected VMs and Shared VPC host permissions before applying.

For enabled Filestore the same CIDRs are added to its **read-write NFS export** alongside configured subnet and `filestore_allowed_cidrs`, with root squashing. This changes data access, not an all-protocol firewall for Filestore: clients still need private network routes, appropriate client/firewall configuration, and NFS connectivity. Public internet CIDRs alone do not make a private Filestore endpoint reachable. This repository creates no load balancers or CCF nodes; it cannot attach rules to them or configure their health checks. Verify their actual type, backend identities, health-check ranges and owner-managed firewall rules separately. Disabling the flag removes the additional rules and export CIDRs on an approved apply.

## CCF Cloud DNS record sync

[`scripts/ccf-dns/sync-records.sh`](../scripts/ccf-dns/sync-records.sh) is an operator-run record helper, not a zone-creation or Terraform action. Use the exact child-zone DNS name from `terraform output -json ccf_dns_zones` as `--base-domain`; `--prefix` is the CCF cluster label *inside* that zone, not the Terraform deployment prefix. Default CCF hostnames are `app`, `api`, `hub`, `grafana`, `prometheus`, `eks-proxy`, `tekton`, `agent`, and `storybook`.

The script defaults to a dry run, verifies exact zone name/visibility and preflights every selected zone. `--visibility` selects public, private, or both; run separately for different public/private targets. It supports A records to an observed IPv4 address and CNAMEs to an observed DNS name; Cloud DNS does not support Route 53 A-aliases. `--inventory awc-core` selects the AWS core inventory, and `--inventory awc-data-services` selects its 29 Data Services names; verify that those product names and the selected owning zone match your deployment. `--record` selects labels under the cluster; repeat `--fqdn` for exact names strictly within the selected zone. Inventories cannot be combined with explicit names. Out-of-zone names, conflicting CNAMEs, and multi-target records are rejected. Only use records owned by this script: existing same-type records or TTL changes require `--allow-update` on an approved apply. Never share record ownership with Terraform or another controller. Each zone uses its own transaction; a failure in the second zone can leave the first updated.

```bash
bash scripts/ccf-dns/sync-records.sh \
  --project PROJECT_ID \
  --base-domain DEPLOYMENT_PREFIX.EXAMPLE.COM \
  --visibility private --prefix ccf \
  --target OBSERVED_INTERNAL_DNS_NAME
# Preview an independently observed public IP and exact AWC names:
bash scripts/ccf-dns/sync-records.sh \
  --project PROJECT_ID \
  --base-domain DEPLOYMENT_PREFIX.EXAMPLE.COM \
  --visibility public --type A --target OBSERVED_BASTION_IPV4 \
  --fqdn console.DEPLOYMENT_PREFIX.EXAMPLE.COM \
  --fqdn knox.DEPLOYMENT_PREFIX.EXAMPLE.COM
```

After reviewing the output and record ownership, repeat with `--apply` (and `--allow-update` only for intentional replacements). Use `--public-zone` or `--private-zone` to disambiguate exact matching zones. The active `gcloud` identity needs Cloud DNS zone/record reads and change permissions in each selected zone. The script does not discover endpoints, configure bastion/Caddy, create AWS aliases or Route 53 records, or assume where AWC Data Services zones are hosted; use their actual observed names and owning zones.

### Optional Caddy routes

[`scripts/ccf-dns/caddy-routes.py`](../scripts/ccf-dns/caddy-routes.py) generates HTTPS reverse-proxy routes separately from DNS. Copy it to the bastion through your approved SSH/IAP path; it is deliberately not inserted into existing VM metadata. Supply the actual internal HTTPS upstream and matching service names. The same `ccf`, `awc-core` and `awc-data-services` inventories and `--base-domain` / `--prefix` meaning are used by both tools; alternatively repeat `--fqdn` for explicit names. Upstream TLS verification is always enabled, with the public service name as SNI.

```bash
# On the bastion, preview routes without writing:
python3 caddy-routes.py --inventory ccf --base-domain DEPLOYMENT_PREFIX.EXAMPLE.COM \
  --prefix ccf --upstream OBSERVED_INTERNAL_DNS_NAME
# After review, apply the same command with sudo and --apply.
```

By default this writes `/etc/caddy/Caddyfile.d/ccf.caddyfile` only with `--apply`. The output directory must already exist, and the main Caddyfile must directly import that snippet or its `*.caddyfile` directory. A changed existing snippet requires `--allow-update`; identical reruns do not reload. Live writes validate the main configuration and reload Caddy, restoring the prior snippet on failure; recovery failures are reported. Do not edit the snippet concurrently or share ownership with another controller. `--out-dir` can write review files without validation or reload; use a directory that is not imported indirectly or by any other Caddy configuration. DNS and Caddy changes are separate, not transactional: review both previews, deploy and verify Caddy first, then apply the public A records. A public IP, firewall rule, working DNS, ACME listener and reachable upstream remain independent requirements.

[Certificate Manager](https://cloud.google.com/certificate-manager/docs/overview) certificates serve supported Google load balancers and cannot be substituted for certificates on this VM-hosted Caddy. Caddy must obtain its own certificates.

## CCF cloud credential prerequisites

Choose a unique `ccf_cloud_credential_name`, the GCP `project_id`, and the service-account email output by this deployment. Operational defaults generate a JSON key and local bundle. Transfer it immediately through an approved secret channel, then rotate/revoke and securely delete it. Terraform-managed key material remains in state. Secret values are marked sensitive and are never emitted in normal outputs, non-secret generated JSON, or reports.

Default project roles are empty. The [Cloudera preview role matrix](../docs/ccf-shared-vpc.md#3-iam-scopes-and-review) lists service-project, billing, host, and optional roles but flags unresolved engineering questions; confirm the applicable roles before granting them. Optional storage grants `roles/storage.objectAdmin` only on the created bucket, including multipart-upload permissions; it does not grant project-wide bucket administration. The documented CCF Google credential form requires the raw service-account JSON key, not the Terraform wrapper; see the [handoff instructions](../docs/ccf-shared-vpc.md#4-key-handoff-and-ccf-ui).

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

Run the mocked regression suite in a clean checkout **before** adding operator `terraform.tfvars`, auto-loaded variable files, or `TF_VAR_*` overrides. Google and local providers are mocked, but hosted script transport is a real `local-exec`; never enable it for a test run. No documentation-specific test runner is configured.

```bash
terraform fmt -check -recursive
terraform init -backend=false
terraform validate
terraform test
bash tests/cloud_dns_sync.sh
./scripts/check-sensitive-artifacts.sh
# Optional, when pre-commit and its hook dependencies are installed:
pre-commit run --all-files
```

`pre-commit` includes formatting and documentation-generation hooks that can modify files. To refresh generated documentation after changing Terraform definitions, run `terraform-docs .` (or `make docs`); its configured destination is `docs/terraform-reference.md`, not this README.

<!-- BEGIN_TF_DOCS -->
Run `terraform-docs .` to refresh the generated input/output reference.
<!-- END_TF_DOCS -->
