locals {
  prerequisites = merge({
    schema_version = 1
    cloud_provider = "gcp"
    generated_by   = "terraform-cldr-csk-prereqs-gcp-deployer"
    deployment     = var.prefix
    project = {
      id     = var.project_id
      region = var.region
    }
    network = {
      self_link      = module.network.network_self_link
      subnets        = module.network.subnet_self_links
      firewall_rules = module.network.firewall_rule_names
      cloud_nat      = module.network.nat
    }
    identity = {
      service_account_email     = module.identity.service_account_email
      service_account_unique_id = module.identity.service_account_unique_id
      credential_form           = local.credential_strategy
      project_roles             = sort(tolist(var.service_account_project_roles))
    }
    storage = {
      enabled  = var.enable_storage
      bucket   = try(module.storage[0].bucket_name, null)
      iam_role = try(module.storage[0].service_account_iam_role, null)
    }
    filestore = var.enable_filestore ? {
      name         = module.filestore[0].name
      share_name   = module.filestore[0].share_name
      location     = module.filestore[0].location
      connect_mode = module.filestore[0].connect_mode
      ip_addresses = module.filestore[0].ip_addresses
    } : null
    dns = {
      for key, zone in module.dns : key => {
        name            = zone.name
        project_id      = var.project_id
        dns_name        = zone.dns_name
        visibility      = zone.visibility
        name_servers    = zone.name_servers
        delegation_zone = zone.delegation_zone
      }
    }
    ccf_dns = {
      for key, zone in module.ccf_dns : key => {
        name         = zone.name
        project_id   = var.project_id
        dns_name     = zone.dns_name
        visibility   = zone.visibility
        name_servers = zone.name_servers
      }
    }
    administration = {
      bastion_enabled        = var.enable_bastion
      bastion                = module.network.bastion
      ssh_username           = local.bastion_metadata_ssh ? var.bastion_ssh_username : null
      ssh_private_key_path   = local.bastion_metadata_ssh ? local.bastion_key_path : null
      ssh_login_command      = local.bastion_ssh_command
      iap_ssh_enabled        = var.enable_iap_ssh
      direct_ingress_enabled = var.enable_admin_ingress
      os_login_enabled       = var.enable_os_login
    }
    hosted_ccf = {
      registration_enabled = var.enable_hosted_ccf_registration
      mode                 = var.enable_hosted_ccf_registration ? var.ccf_registration_mode : "disabled"
      credential_name      = var.enable_hosted_ccf_registration ? var.ccf_cloud_credential_name : null
    }
    }, var.enable_ccf_managed_certificate ? {
    ccf_managed_certificate = local.ccf_managed_certificate
  } : {})

  prerequisites_json = jsonencode(local.prerequisites)

  ccf_managed_certificate = var.enable_ccf_managed_certificate ? {
    certificate_id   = var.ccf_certificate_dns_ready ? google_certificate_manager_certificate.ccf[0].id : null
    domains          = local.ccf_certificate_domain == null ? [] : [local.ccf_certificate_domain, "*.${local.ccf_certificate_domain}"]
    authorization_id = google_certificate_manager_dns_authorization.ccf[0].id
    dns_record       = one(google_certificate_manager_dns_authorization.ccf[0].dns_resource_record)
  } : null

  credential_bundle_filename = coalesce(var.credential_bundle_filename, "${var.prefix}-gcp-credentials.json")
  credential_role_assignments = [
    for role in sort(tolist(var.service_account_project_roles)) : {
      name  = role
      scope = "//cloudresourcemanager.googleapis.com/projects/${var.project_id}"
    }
  ]
  credential_bundle = {
    schema_version = 1
    cloud = {
      provider        = "gcp"
      project_id      = var.project_id
      organization_id = var.organization_id
      folder_id       = var.folder_id
    }
    identity = {
      type                      = "service_account"
      service_account_email     = module.identity.service_account_email
      service_account_unique_id = module.identity.service_account_unique_id
    }
    authorization = {
      role_assignments = local.credential_role_assignments
      scopes           = distinct([for assignment in local.credential_role_assignments : assignment.scope])
    }
    credential = {
      type             = "service_account_key"
      key_resource_id  = module.identity.service_account_key_name
      private_key_json = module.identity.service_account_key
    }
    bastion = {
      name                 = try(module.network.bastion.name, null)
      username             = local.bastion_metadata_ssh ? var.bastion_ssh_username : null
      ssh_private_key_path = local.bastion_metadata_ssh ? local.bastion_key_path : null
      ssh_login_command    = local.bastion_ssh_command
    }
    hosted_ccf = {
      base_url              = var.ccf_base_url
      domain                = var.ccf_domain
      organization          = var.ccf_organization
      cloud_credential_name = var.ccf_cloud_credential_name
      registration_enabled  = var.enable_hosted_ccf_registration
      registration_mode     = var.enable_hosted_ccf_registration ? var.ccf_registration_mode : "disabled"
    }
    handling = {
      sensitive            = true
      rotation_required    = true
      recommended_strategy = "workload_identity_federation"
    }
  }
  credential_bundle_json = jsonencode(local.credential_bundle)

  cost_bastion_public_ipv4_count = var.enable_bastion && var.bastion_assign_public_ip ? 1 : 0
  modeled_costs = {
    schema_version            = 1
    currency                  = "USD"
    assumed_hours_month       = 730
    bastion_machine_type      = var.bastion_machine_type
    bastion_zone              = coalesce(var.bastion_zone, "${var.region}-b")
    bastion_boot_disk_gib     = var.enable_bastion ? 20 : 0
    bastion_public_ipv4_count = local.cost_bastion_public_ipv4_count
    filestore_capacity_gib    = var.enable_filestore ? var.filestore_capacity_gb : 0
    filestore_tier            = var.filestore_tier
    filestore_location        = coalesce(var.filestore_location, "${var.region}-b")
    supplied_rates_usd = {
      bastion_compute_hourly         = var.cost_bastion_compute_hourly_usd
      bastion_boot_disk_gib_monthly  = var.cost_bastion_boot_disk_gib_monthly_usd
      bastion_public_ipv4_hourly     = var.cost_bastion_public_ipv4_hourly_usd
      filestore_capacity_gib_monthly = var.cost_filestore_capacity_gib_monthly_usd
    }
    monthly_usd = {
      bastion_compute     = !var.enable_bastion ? 0 : (var.cost_bastion_compute_hourly_usd == null ? null : var.cost_bastion_compute_hourly_usd * 730)
      bastion_boot_disk   = !var.enable_bastion ? 0 : (var.cost_bastion_boot_disk_gib_monthly_usd == null ? null : var.cost_bastion_boot_disk_gib_monthly_usd * 20)
      bastion_public_ipv4 = local.cost_bastion_public_ipv4_count == 0 ? 0 : (var.cost_bastion_public_ipv4_hourly_usd == null ? null : var.cost_bastion_public_ipv4_hourly_usd * 730)
      filestore_capacity  = !var.enable_filestore ? 0 : (var.cost_filestore_capacity_gib_monthly_usd == null ? null : var.cost_filestore_capacity_gib_monthly_usd * var.filestore_capacity_gb)
    }
  }
  cost_bastion_public_ipv4_estimate = local.cost_bastion_public_ipv4_count == 0 ? "$0.00 (no bastion public IPv4 configured)" : (
    local.modeled_costs.monthly_usd.bastion_public_ipv4 == null ? "Unavailable (no operator-verified rate supplied)" :
    format("$%.2f/month", local.modeled_costs.monthly_usd.bastion_public_ipv4)
  )

  cost_assumptions_report = <<-EOT
  # GCP prerequisite cost and architecture assumptions

  Deployment prefix: `${var.prefix}`.

  Optional modeled lines use only operator-supplied rates and assume 730 running hours per month. Missing rates are unavailable, not zero. Other components remain qualitative. This is not a quote, complete deployment estimate, or actual bill. Validate the design with the [Google Cloud Pricing Calculator](https://cloud.google.com/products/calculator) before production rollout.

  | Component | Enabled | Primary cost drivers / assumptions |
  |---|---:|---|
  | VPC and firewall rules | ${var.create_vpc || var.existing_network != null} | No hourly VPC charge; network egress and inter-region transfer are usage based. |
  | VPC flow logs | ${anytrue([for _, subnet in var.subnets : subnet.enable_flow_logs])} | Cloud Logging ingestion and retention depend on sampled traffic volume. |
  | Cloud NAT | ${var.enable_cloud_nat} | Gateway uptime, processed data, external IPs, and logging. |
  | Bastion VM | ${var.enable_bastion} | ${var.bastion_machine_type} compute, persistent disk, optional external IP, and egress. Public IPv4 reservation enabled: ${var.enable_bastion && var.bastion_assign_public_ip && var.bastion_use_static_ip}. Prefer IAP without a public IP. |
  | Bastion public IPv4 | ${local.cost_bastion_public_ipv4_count} configured in-use address(es) | ${local.cost_bastion_public_ipv4_estimate}; 730 hours/month; operator rate: ${var.cost_bastion_public_ipv4_hourly_usd == null ? "not supplied" : format("$%.6f/hour", var.cost_bastion_public_ipv4_hourly_usd)}. A managed reservation and its attached IP are counted once. |
  | Bastion compute | ${var.enable_bastion} | ${local.modeled_costs.monthly_usd.bastion_compute == null ? "Unavailable (no operator-verified rate supplied)" : format("$%.2f/month", local.modeled_costs.monthly_usd.bastion_compute)}; ${var.bastion_machine_type}, 730 hours/month. |
  | Bastion boot disk | ${var.enable_bastion} | ${local.modeled_costs.monthly_usd.bastion_boot_disk == null ? "Unavailable (no operator-verified rate supplied)" : format("$%.2f/month", local.modeled_costs.monthly_usd.bastion_boot_disk)}; 20 GiB pd-balanced when enabled. |
  | Cloud Storage | ${var.enable_storage} | Regional stored bytes, operations, retrieval, lifecycle, and egress. |
  | Filestore | ${var.enable_filestore} | ${var.filestore_tier}, ${var.filestore_capacity_gb} GiB NFS share; tier, location, and capacity drive charges. |
  | Filestore capacity | ${var.enable_filestore} | ${local.modeled_costs.monthly_usd.filestore_capacity == null ? "Unavailable (no operator-verified rate supplied)" : format("$%.2f/month", local.modeled_costs.monthly_usd.filestore_capacity)}; provisioned capacity only. |
  | Cloud DNS | ${length(var.dns_zones) > 0 || length(local.ccf_dns_visibilities) > 0} | Managed-zone monthly charges and query volume. |
  | Service-account keys | ${var.create_service_account_key} | No direct charge, but key custody and rotation increase operational risk. Prefer workload identity. |

  ## Assumptions

  - Region: `${var.region}`.
  - GCP subnets do not have an intrinsic public/private classification; public IPs, routes, and firewall rules determine exposure.
  - Cloud NAT is enabled by default so workloads without public IPs can reach external services.
  - Hosted CCF registration is disabled unless an authenticated, verified endpoint and payload contract are supplied.
  - Downstream CSK/CCF/AWC service sizing and application costs are outside this prerequisite deployer.
  EOT
}

resource "local_file" "prerequisites" {
  count = var.write_artifacts ? 1 : 0

  filename        = "${path.root}/${var.artifacts_directory}/${var.prefix}-csk-prerequisites.json"
  content         = local.prerequisites_json
  file_permission = "0600"
}

resource "local_file" "cost_assumptions" {
  count = var.write_artifacts ? 1 : 0

  filename        = "${path.root}/${var.artifacts_directory}/${var.prefix}-cost-assumptions.md"
  content         = local.cost_assumptions_report
  file_permission = "0600"
}

resource "local_sensitive_file" "credential_bundle" {
  count = var.write_local_credential_bundle ? 1 : 0

  filename        = "${path.root}/${var.artifacts_directory}/${local.credential_bundle_filename}"
  content         = local.credential_bundle_json
  file_permission = "0600"

  depends_on = [terraform_data.identity_configuration]
}
