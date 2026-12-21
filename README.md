# Google Cloud prerequisites for CSK, CCF & AWC

Prepare GCP networking, access, storage and DNS with Terraform. This deployer does **not** install CSK, CCF or AWC.

## 🧭 Before you begin

- **Tools:** Terraform `>= 1.9.0, < 2.0.0`, Google Cloud CLI and an authorized GCP identity.
- **Inputs:** a project, region, deployment prefix, approved subnet CIDRs, restricted SSH CIDR and an owned DNS domain.
- **State:** configure an encrypted, access-controlled backend with locking before a live plan. State and saved plans can contain secrets.
- **Cost:** defaults include Cloud NAT, a public bastion, GCS, Filestore and DNS. Filestore is separately billed; its default BASIC_HDD minimum is 1024 GiB.
- **Secrets:** the default creates a service-account key and local credential bundle. For keyless operation, disable both and configure approved workload identity access where supported.

> **Existing deployment?** Preserve its inputs, backend and workspace. Review [upgrade, DNS and bastion migration guidance](docs/gcp-detailed-reference.md#platform-parity-and-limitations) before planning; defaults may differ from earlier versions.

## 🛠️ 1. Configure

Choose **one** input format. For a **new** environment only, prepare HCL:

```bash
cp -i terraform.tfvars.sample terraform.tfvars
chmod 600 terraform.tfvars
```

Or prepare YAML for the `make` saved-plan workflow:

```bash
cp -i terraform-inputs.yaml.sample terraform-inputs.awcdev.yaml
chmod 600 terraform-inputs.awcdev.yaml
```

Edit the chosen file:

- Set `project_id`, `region`, `prefix` and non-overlapping subnet CIDRs. The prefix identifies this deployment in resource names; it is not the project ID or Terraform workspace. Choose a unique, stable prefix and retain it on reruns.
- Replace `<TRUSTED_SSH_CIDR>` with a restricted operator CIDR, or disable direct admin ingress.
- Set `ccf_dns_base_domain` and the parent delegation inputs, or explicitly disable the DNS features you will not use.
- Review bastion, NAT, storage, Filestore, identity and credential options before applying.

For example, in the copied YAML (replace all values with your own):

```yaml
project_id: "my-project"
region: "us-central1"
prefix: "awcdev"
admin_source_cidrs: ["203.0.113.0/24"] # Example only; use your trusted CIDR.
ccf_dns_base_domain: "example.com"      # Use a domain you own.
```

`awcdev` is an example, not a required prefix. The copied sample defaults to `cldr-csk`; change it to your chosen prefix. If using the same parent domain across clouds, choose distinct prefixes or coordinate shared DNS ownership. These are only selected fields; complete the DNS delegation and remaining settings in the sample.

Use the [input checklist](docs/README-full-reference.md#before-running-edit-and-verify-inputs) for create/reuse, DNS and credential requirements.

## 🔐 2. Authenticate

For local Terraform authentication, sign in to the CLI and list accessible projects:

```bash
gcloud auth login
gcloud auth list
gcloud projects list --format='table(projectId,name)'
```

Then create separate Application Default Credentials for Terraform. Replace `MY_PROJECT` with an approved quota project on which your identity has quota-project permissions:

```bash
gcloud auth application-default login
gcloud auth application-default set-quota-project MY_PROJECT
```

CLI login alone does not configure Terraform's ADC. Set the target `project_id` in your chosen input file. For CI, prefer Workload Identity Federation and service-account impersonation.

The default Route 53 parent delegation also requires explicit AWS access key and secret inputs; AWS CLI login alone does not supply these Terraform variables. Retrieve them through an approved secret channel, or disable delegation if it is managed separately. See [DNS credentials and ownership](docs/gcp-detailed-reference.md#ccf-dns-zones-and-delegation) and [authentication and secret handling](docs/README-full-reference.md#authentication-environment-and-secrets).

## 📋 3. Validate and plan

Run from the repository root. Validate with **Make**:

```bash
make validate
make safety
```

Or use **Terraform** and the safety script directly:

```bash
terraform init -backend=false
terraform fmt -check -recursive
terraform validate
./scripts/check-sensitive-artifacts.sh
```

Both validation paths use backend-free initialization; neither configures protected state. Configure the intended backend and select the **existing** workspace before planning:

```bash
terraform init
terraform workspace show
```

`make init` is backend-free and is not a substitute for this live backend initialization.

For HCL inputs, create a saved plan with **Terraform**:

```bash
terraform plan -out=reviewed.tfplan
terraform show reviewed.tfplan
```

Or preview with **Make**:

```bash
make plan
```

With `YAML_CONFIG` and `PLAN_FILE` unset, `make plan` does not save a plan. `make apply` below creates a fresh plan for review instead of applying this preview.

For YAML, first migrate and safely store any `terraform.tfvars`, `terraform.tfvars.json` and `*.auto.tfvars[.json]` outside the root; the wrapper rejects them. Unset `TF_CLI_ARGS`, `TF_CLI_ARGS_show`, `TF_CLI_ARGS_plan` and `TF_CLI_ARGS_apply`. Replace the example prefix and workspace with the YAML prefix and the **already selected** workspace:

```bash
make plan PREFIX=awcdev WORKSPACE=default YAML_CONFIG=terraform-inputs.awcdev.yaml PLAN_FILE=reviewed.tfplan
terraform show reviewed.tfplan
```

Use a new plan filename for each run. Keep its `.binding.json` file with the plan. Terraform does not accept YAML directly as a variable file; use HCL for the direct Terraform path or the Make wrapper for YAML and its bastion and plan-binding checks. See [YAML preparation and saved-plan details](docs/gcp-detailed-reference.md#alternative-yaml-saved-plan-workflow).

Review the project, workspace, costs, ingress, DNS ownership, credentials and every proposed change. Stop on errors or failed-check warnings. Never approve unexpected bastion updates, replacement or deletion. Protect the saved plan.

## ✅ 4. Apply and verify

After explicit approval, apply an **HCL saved plan** with Terraform:

```bash
terraform apply reviewed.tfplan
```

Or use Make with HCL inputs and `YAML_CONFIG` and `PLAN_FILE` unset; it creates a **new** plan that must be reviewed and approved:

```bash
make apply
```

For a YAML saved plan, use the Make wrapper to preserve its safety checks:

```bash
make apply PREFIX=awcdev WORKSPACE=default PLAN_FILE=reviewed.tfplan
```

Use the same prefix and workspace as the YAML plan. Do not pass an HCL saved plan to this wrapper: its required binding is created only by the YAML workflow.

Then inspect the handoff outputs:

```bash
terraform output
```

Verify DNS delegation, access and the generated handoff artifacts separately. Apply does **not** wait for bastion bootstrap or certificate issuance. See [bastion readiness](docs/gcp-detailed-reference.md#bastion-access-and-bootstrap) and [certificate checks](docs/gcp-detailed-reference.md#optional-google-managed-certificate).

## 📚 Guides

| Need | Guide |
|---|---|
| Detailed features, migration and teardown | [Detailed reference](docs/gcp-detailed-reference.md) |
| Input checklist, security and workflow details | [Full reference](docs/README-full-reference.md) |
| Terraform, Console and `gcloud` procedures | [Deployment runbook](docs/deployment-runbook.md) |
| Shared VPC, IAM and credential handoff | [CCF Shared VPC](docs/ccf-shared-vpc.md) |
| Inputs and outputs | [Terraform reference](docs/terraform-reference.md) |
| YAML saved plans | [YAML workflow](docs/gcp-detailed-reference.md#alternative-yaml-saved-plan-workflow) |
| DNS, HTTP and certificates | [DNS and delegation](docs/gcp-detailed-reference.md#ccf-dns-zones-and-delegation) · [Bastion HTTP](docs/gcp-detailed-reference.md#bastion-access-and-bootstrap) · [Certificates](docs/gcp-detailed-reference.md#optional-google-managed-certificate) |
| Cost estimates and monitoring | [Cost report](docs/cost-report.md) · [Grafana dashboard](dashboards/grafana/README.md) |

[Changelog](CHANGELOG.md) · [Cloudera GCP requirements](https://docs.cloudera.com/cloudera-cloud-factory/2.0/prerequisites/topics/ccf-gcp-gcp-requirements.html)
