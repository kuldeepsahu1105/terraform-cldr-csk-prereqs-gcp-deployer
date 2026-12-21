# Google Cloud prerequisites

Prepare networking, bastion access, storage and DNS for **CSK → CCF → AWC**. This repository does not install those products.

**Start here:** [Prerequisites](#-before-you-start) · [Sign in](#-1-sign-in) · [Configure](#-2-configure) · [Deploy](#-3-validate-plan-and-apply) · [Cloudera docs](#-cloudera-references)

## 🧭 Before you start

| You need | Check |
|---|---|
| Tools | Terraform `>= 1.9.0, < 2.0.0` and Google Cloud CLI |
| GCP | An authorized identity, project, region and approved subnet CIDRs |
| Access & DNS | A restricted SSH CIDR, owned DNS domain and delegation plan |
| State | An encrypted, access-controlled backend with locking; state and plans can contain secrets |

> [!IMPORTANT]
> Defaults create a public bastion, NAT, GCS, Filestore, DNS, a service-account key and a local credential bundle. Filestore is separately billed (default BASIC_HDD minimum: 1024 GiB). Review access, costs and credential choices before planning.

> [!CAUTION]
> For an existing deployment, preserve its inputs, backend and workspace. Review [upgrade and bastion migration guidance](docs/gcp-detailed-reference.md#platform-parity-and-limitations); never approve unexpected bastion updates, replacement or deletion.

## 🔐 1. Sign in

List projects available to your CLI identity:

```bash
gcloud auth login
gcloud auth list
gcloud projects list --format='table(projectId,name)'
```

Terraform uses **separate Application Default Credentials**. Replace `MY_PROJECT` with an approved quota project:

```bash
gcloud auth application-default login
gcloud auth application-default set-quota-project MY_PROJECT
```

The default Route 53 delegation also needs explicit AWS access key and secret inputs; AWS CLI login alone is not enough. See [DNS credentials and ownership](docs/gcp-detailed-reference.md#ccf-dns-zones-and-delegation). For CI, prefer [workload identity federation](docs/README-full-reference.md#authentication-environment-and-secrets).

## 📝 2. Configure

Choose **one** input format for a new environment; do not overwrite existing inputs.

| Workflow | Prepare inputs |
|---|---|
| Terraform / HCL | `cp -i terraform.tfvars.sample terraform.tfvars && chmod 600 terraform.tfvars` |
| Make / YAML | `cp -i terraform-inputs.yaml.sample terraform-inputs.awcdev.yaml && chmod 600 terraform-inputs.awcdev.yaml` |

Edit your chosen file: set the project, region, prefix, subnet CIDRs, restricted SSH CIDR and owned DNS domain; review delegation, bastion, storage and credentials. See the [complete input checklist](docs/README-full-reference.md#before-running-edit-and-verify-inputs).

Example YAML excerpt — replace these values and complete the remaining sample:

```yaml
project_id: "my-project"
region: "us-central1"
prefix: "awcdev"
admin_source_cidrs: ["203.0.113.0/24"] # Replace with your trusted CIDR.
ccf_dns_base_domain: "example.com"      # Replace with a domain you own.
```

`awcdev` is an example deployment identifier, not a project or workspace. The sample defaults to `cldr-csk`: choose a unique, stable prefix and keep it for reruns. If clouds share a parent domain, use distinct prefixes or coordinate DNS ownership.

## 🚀 3. Validate, plan and apply

Run from the repository root. **Make** and direct **Terraform** validation are equivalent:

```bash
# Make
make validate
make safety

# OR Terraform
terraform init -backend=false
terraform fmt -check -recursive
terraform validate
./scripts/check-sensitive-artifacts.sh
```

Both use backend-free initialization. Configure the protected backend, then initialize and check the **existing** workspace before either deployment path:

```bash
terraform init
terraform workspace show
```

`make init` is backend-free; it does not replace live backend initialization.

### Option A — HCL inputs

Use Terraform to review and apply the **same saved plan**:

```bash
terraform plan -out=reviewed.tfplan
terraform show reviewed.tfplan
# Only after approval:
terraform apply reviewed.tfplan
```

Or, with `YAML_CONFIG` and `PLAN_FILE` unset, use Make:

```bash
make plan
# Review and approve the new plan displayed by:
make apply
```

`make plan` is a preview; `make apply` creates a **new plan**. Review that new plan before approving it.

### Option B — YAML inputs

First migrate and safely store any `terraform.tfvars`, `terraform.tfvars.json` and `*.auto.tfvars[.json]` outside the root. Unset `TF_CLI_ARGS`, `TF_CLI_ARGS_show`, `TF_CLI_ARGS_plan` and `TF_CLI_ARGS_apply`. Replace the example prefix and workspace with the YAML prefix and the **already selected** workspace:

```bash
make plan PREFIX=awcdev WORKSPACE=default YAML_CONFIG=terraform-inputs.awcdev.yaml PLAN_FILE=reviewed.tfplan
terraform show reviewed.tfplan
# Only after approval:
make apply PREFIX=awcdev WORKSPACE=default PLAN_FILE=reviewed.tfplan
```

Keep the plan and its `.binding.json` together; use a new filename on each run. Terraform cannot consume YAML directly: use the Make wrapper for its bastion and plan-binding checks. Do not pass an HCL saved plan to this wrapper. See [YAML workflow details](docs/gcp-detailed-reference.md#alternative-yaml-saved-plan-workflow).

> [!WARNING]
> Review project, workspace, ingress, DNS ownership, credentials, costs and **every** planned change. Stop on errors or failed-check warnings. Plans are sensitive.

## ✅ 4. Verify and hand off

```bash
terraform output
```

Verify DNS delegation, access and generated artifacts separately. Apply does **not** wait for [bastion bootstrap](docs/gcp-detailed-reference.md#bastion-access-and-bootstrap) or [certificate issuance](docs/gcp-detailed-reference.md#optional-google-managed-certificate).

## 📚 Guides

| Topic | Guide |
|---|---|
| Features, migration and teardown | [Detailed reference](docs/gcp-detailed-reference.md) |
| Inputs, authentication and security | [Full reference](docs/README-full-reference.md) · [Terraform inputs and outputs](docs/terraform-reference.md) |
| Terraform, Console and `gcloud` procedures | [Deployment runbook](docs/deployment-runbook.md) |
| Shared VPC, IAM and credentials | [CCF Shared VPC](docs/ccf-shared-vpc.md) |
| Costs and monitoring | [Cost report](docs/cost-report.md) · [Grafana dashboard](dashboards/grafana/README.md) |

## 🔗 Cloudera references

- **CCF:** [GCP requirements](https://docs.cloudera.com/cloudera-cloud-factory/2.0/prerequisites/topics/ccf-gcp-gcp-requirements.html) · [Installation prerequisites](https://docs.cloudera.com/cloudera-cloud-factory/2.0/prerequisites/topics/ccf-prereq-prerequisites-for-installing-cloudera-cloud-factory.html) · [CSK cluster prerequisites](https://docs.cloudera.com/cloudera-cloud-factory/2.0/prerequisites/topics/ccf-prereq-ag-cloudera-service-for-kubernetes-cluster-for-cloudera-cloud-factory.html)
- **AWC:** [Infrastructure overview](https://docs.cloudera.com/cloudera-anywhere-cloud/2.0/installation/topics/awc-setting-up-infrastructure-overview.html) · [GCP infrastructure requirements](https://docs.cloudera.com/cloudera-anywhere-cloud/2.0/installation/topics/ccf-gcp-gcp-requirements.html) · [Prepare CCF for AWC](https://docs.cloudera.com/cloudera-anywhere-cloud/2.0/installation/topics/awc-preparing-ccf-for-awc.html)

**Maintainer:** Kuldeep Sahu · [Changelog](CHANGELOG.md)
