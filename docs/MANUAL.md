# Operator manual

Read it in the terminal with `make man`, or one topic with `make man TOPIC=<name>`.
Run commands from the repository root.

## quickstart

NAME
    Create the GCP prerequisites for one stack (Make + YAML).

SYNOPSIS
    gcloud auth login
    gcloud auth application-default login
    terraform init
    terraform workspace show
    cp -i terraform-inputs.yaml.sample terraform-inputs.<PREFIX>.yaml
    vi terraform-inputs.<PREFIX>.yaml
    make validate
    make safety
    make plan PREFIX=<PREFIX> WORKSPACE=<ws> YAML_CONFIG=terraform-inputs.<PREFIX>.yaml PLAN_FILE=<PREFIX>.tfplan
    terraform show <PREFIX>.tfplan
    make apply PREFIX=<PREFIX> WORKSPACE=<ws> PLAN_FILE=<PREFIX>.tfplan

VERIFY IN THE FILE
    project_id, region, prefix, subnet CIDRs, admin_source_cidrs,
    ccf_dns_base_domain, DNS delegation, bastion, storage and credentials.

## plan

NAME
    Review and apply changes.

COMMANDS
    make plan PREFIX=x WORKSPACE=w YAML_CONFIG=file PLAN_FILE=new.tfplan
    terraform show new.tfplan
    make apply PREFIX=x WORKSPACE=w PLAN_FILE=new.tfplan

EXPECTED OUTPUT
    With PLAN_FILE, `make apply` applies the reviewed saved plan. Without it,
    `make apply` creates a new plan; review that one before approving.

## outputs

NAME
    Results after apply.

COMMANDS
    terraform output

NOTE
    Apply does not wait for bastion bootstrap or certificate issuance.

## checks

NAME
    Local checks, no deployment.

COMMANDS
    make fmt-check
    make validate      Runs a backend-free init first
    make safety
    make test

## destroy

NAME
    Remove a stack. There is no `make destroy`.

BEFORE YOU RUN IT
    Remove the clusters and products first, then follow the teardown guidance in
    docs/gcp-detailed-reference.md.

## errors

NAME
    Frequent failures and the next command.

    Auth errors from Terraform but gcloud works
        gcloud auth application-default login

    Stale or reused plan file
        Create a new plan with a new PLAN_FILE name.

SEE ALSO
    README.md, docs/deployment-runbook.md
