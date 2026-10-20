locals {
  common_labels = merge(var.labels, {
    component  = "prerequisites"
    deployment = var.name_prefix
  })

  default_service_account_id_raw = "${var.name_prefix}-deployer"
  default_service_account_id = (
    length(local.default_service_account_id_raw) <= 30
    ? local.default_service_account_id_raw
    : "${trim(substr(local.default_service_account_id_raw, 0, 21), "-")}-${substr(sha256(local.default_service_account_id_raw), 0, 8)}"
  )
  effective_service_account_id = (
    var.create_service_account
    ? coalesce(var.service_account_id, local.default_service_account_id)
    : split("@", var.existing_service_account_email)[0]
  )

  credential_strategy = (
    length(var.workload_identity_principals) > 0 && var.create_service_account_key
    ? "workload_identity_with_service_account_key_fallback"
    : length(var.workload_identity_principals) > 0
    ? "workload_identity"
    : var.create_service_account_key
    ? "service_account_key"
    : "external"
  )

  required_services = toset(compact(concat(
    ["compute.googleapis.com", "iam.googleapis.com", "serviceusage.googleapis.com"],
    length(var.workload_identity_principals) > 0 || nonsensitive(var.ccf_gcp_workload_identity != null) ? ["iamcredentials.googleapis.com"] : [],
    length(var.dns_zones) > 0 ? ["dns.googleapis.com"] : [],
    var.enable_storage ? ["storage.googleapis.com"] : []
  )))

  project_dependency = var.create_project ? [google_project.this[0]] : []
}
