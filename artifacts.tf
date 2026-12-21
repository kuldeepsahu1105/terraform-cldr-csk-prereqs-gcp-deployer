locals {
  prerequisites = {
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
  }

  prerequisites_json = jsonencode(local.prerequisites)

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

  cost_assumptions_report = <<-EOT
  # GCP prerequisite cost and architecture assumptions

  Deployment prefix: `${var.prefix}`.

  This report is intentionally qualitative because GCP prices vary by region, usage, negotiated discounts, and time. Validate the design with the [Google Cloud Pricing Calculator](https://cloud.google.com/products/calculator) before production rollout.

  | Component | Enabled | Primary cost drivers / assumptions |
  |---|---:|---|
  | VPC and firewall rules | ${var.create_vpc || var.existing_network != null} | No hourly VPC charge; network egress and inter-region transfer are usage based. |
  | VPC flow logs | ${anytrue([for _, subnet in var.subnets : subnet.enable_flow_logs])} | Cloud Logging ingestion and retention depend on sampled traffic volume. |
  | Cloud NAT | ${var.enable_cloud_nat} | Gateway uptime, processed data, external IPs, and logging. |
  | Bastion VM | ${var.enable_bastion} | ${var.bastion_machine_type} compute, persistent disk, optional external IP, and egress. Public IPv4 reservation enabled: ${var.enable_bastion && var.bastion_assign_public_ip && var.bastion_use_static_ip}. Prefer IAP without a public IP. |
  | Cloud Storage | ${var.enable_storage} | Regional stored bytes, operations, retrieval, lifecycle, and egress. |
  | Filestore | ${var.enable_filestore} | ${var.filestore_tier}, ${var.filestore_capacity_gb} GiB NFS share; tier, location, and capacity drive charges. |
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
