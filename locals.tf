locals {
  common_labels = merge(var.labels, {
    component  = "prerequisites"
    deployment = var.prefix
  })

  default_service_account_id_raw = "${var.prefix}-deployer"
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
    var.enable_bastion && var.enable_iap_ssh ? ["iap.googleapis.com"] : [],
    length(var.dns_zones) > 0 || var.enable_ccf_public_dns || var.enable_ccf_private_dns ? ["dns.googleapis.com"] : [],
    var.enable_ccf_managed_certificate || var.retain_certificate_manager_api ? ["certificatemanager.googleapis.com"] : [],
    var.enable_storage ? ["storage.googleapis.com"] : [],
    var.enable_filestore ? ["file.googleapis.com", "servicenetworking.googleapis.com"] : []
  )))

  dns_parent_projects = toset([
    for zone in values(var.dns_zones) : zone.parent_project_id
    if zone.parent_zone_name != null && zone.parent_project_id != null && zone.parent_project_id != var.project_id
  ])

  ccf_dns_base_domain        = var.ccf_dns_base_domain != null ? var.ccf_dns_base_domain : var.dns_base_domain
  route53_parent_zone_domain = var.route53_parent_zone_domain != "" ? var.route53_parent_zone_domain : var.parent_dns_zone_name
  ccf_dns_name               = local.ccf_dns_base_domain == null ? null : "${var.prefix}.${trimsuffix(local.ccf_dns_base_domain, ".")}."
  ccf_certificate_domain     = local.ccf_dns_name == null ? null : trimsuffix(local.ccf_dns_name, ".")
  ccf_dns_visibilities = {
    for visibility, enabled in {
      public  = var.enable_ccf_public_dns
      private = var.enable_ccf_private_dns
    } : visibility => visibility if enabled
  }

  project_dependency = var.create_project ? [google_project.this[0]] : []
}
