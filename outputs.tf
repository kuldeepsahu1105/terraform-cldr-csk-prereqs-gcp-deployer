output "project_id" {
  description = "Target GCP project ID."
  value       = var.project_id
}

output "resource_names" {
  description = "Prefix-driven effective names for created resources and generated artifacts."
  value = {
    prefix             = var.prefix
    labels             = local.common_labels
    network            = module.network.resource_names
    service_account_id = local.effective_service_account_id
    storage_bucket     = var.enable_storage ? try(module.storage[0].bucket_name, null) : null
    filestore          = var.enable_filestore ? try(module.filestore[0].name, null) : null
    dns_zones          = merge({ for key, zone in module.dns : key => zone.name }, { for key, zone in module.ccf_dns : "ccf-${key}" => zone.name })
    artifacts = {
      prerequisites    = "${var.prefix}-csk-prerequisites.json"
      cost_assumptions = "${var.prefix}-cost-assumptions.md"
      credentials      = local.credential_bundle_filename
    }
  }
}

output "network_self_link" {
  description = "Created or reused VPC self-link."
  value       = module.network.network_self_link
}

output "subnet_self_links" {
  description = "Configured subnet self-links by logical name."
  value       = module.network.subnet_self_links
}

output "network" {
  description = "Network, subnet, firewall, and NAT metadata."
  value = {
    self_link                = module.network.network_self_link
    subnets                  = module.network.subnet_self_links
    firewall_rules           = module.network.firewall_rule_names
    nat                      = module.network.nat
    targeted_ingress         = module.network.targeted_ingress
    bastion_targeted_ingress = module.network.bastion_targeted_ingress
  }
}

output "firewall_rule_names" {
  description = "Created firewall rule names."
  value       = module.network.firewall_rule_names
}

output "nat_status" {
  description = "Regional Cloud NAT enablement and resource names."
  value       = module.network.nat
}

output "service_account_email" {
  description = "Downstream CSK/CCF service account identity."
  value       = module.identity.service_account_email
}

output "identity" {
  description = "Non-secret downstream identity IDs, role assignments, scopes, and credential strategy."
  value = {
    service_account_email     = module.identity.service_account_email
    service_account_unique_id = module.identity.service_account_unique_id
    service_account_name      = module.identity.service_account_name
    role_assignments          = local.credential_role_assignments
    scopes                    = distinct([for assignment in local.credential_role_assignments : assignment.scope])
    credential_type           = local.credential_strategy
  }
}

output "storage_bucket" {
  description = "Optional downstream artifact bucket."
  value       = try(module.storage[0].bucket_name, null)
}

output "storage" {
  description = "Optional storage status and identifiers."
  value = {
    enabled   = var.enable_storage
    name      = try(module.storage[0].bucket_name, null)
    self_link = try(module.storage[0].bucket_self_link, null)
    iam_role  = try(module.storage[0].service_account_iam_role, null)
  }
}

output "filestore" {
  description = "Optional managed NFS share metadata and mount command."
  value = var.enable_filestore ? {
    name          = module.filestore[0].name
    share_name    = module.filestore[0].share_name
    location      = module.filestore[0].location
    tier          = module.filestore[0].tier
    connect_mode  = module.filestore[0].connect_mode
    capacity_gb   = module.filestore[0].capacity_gb
    ip_addresses  = module.filestore[0].ip_addresses
    mount_command = module.filestore[0].mount_command
  } : null
}

output "dns_zones" {
  description = "Cloud DNS zone metadata and delegation name servers."
  value = {
    for key, zone in module.dns : key => {
      name            = zone.name
      dns_name        = zone.dns_name
      visibility      = zone.visibility
      name_servers    = zone.name_servers
      delegation_zone = zone.delegation_zone
    }
  }
}

output "ccf_dns_zones" {
  description = "Default CCF Cloud DNS zone identifiers and public delegation name servers."
  value = {
    for key, zone in module.ccf_dns : key => {
      name         = zone.name
      project_id   = var.project_id
      dns_name     = zone.dns_name
      visibility   = zone.visibility
      name_servers = zone.name_servers
    }
  }
}

output "ccf_managed_certificate" {
  description = "Optional global Google load-balancer certificate ID and DNS authorization record; issuance is asynchronous."
  value       = local.ccf_managed_certificate
}

output "bastion" {
  description = "Optional bastion connection metadata."
  value       = module.network.bastion
}

output "bastion_ssh_private_key_file" {
  description = "Path to the generated or explicitly reused bastion SSH private key, or null when instance-metadata SSH is disabled."
  value       = local.bastion_metadata_ssh ? local.bastion_key_path : null
}

output "bastion_ssh_command" {
  description = "SSH command for a public bastion using instance-metadata SSH, or null otherwise."
  value       = local.bastion_ssh_command
}

output "admin_access" {
  description = "Optional bastion and administrative access metadata."
  value = {
    bastion                = module.network.bastion
    iap_ssh_enabled        = var.enable_iap_ssh
    os_login_enabled       = var.enable_os_login
    direct_ingress_enabled = var.enable_admin_ingress
  }
}

output "prerequisites_json" {
  description = "Non-secret prerequisites document for downstream automation."
  value       = local.prerequisites_json
}

output "prerequisites_json_file" {
  description = "Path to the generated non-secret prerequisites JSON file."
  value       = try(local_file.prerequisites[0].filename, null)
}

output "cost_assumptions_report" {
  description = "Human-readable cost and architecture assumptions."
  value       = local.cost_assumptions_report
}

output "modeled_costs" {
  description = "Configuration-based USD monthly cost components; null means an enabled component has no operator-supplied rate. This is not a total or actual bill."
  value       = local.modeled_costs
}

output "cost_report_file" {
  description = "Path to the generated cost and assumptions report."
  value       = try(local_file.cost_assumptions[0].filename, null)
}

output "credential_bundle_file" {
  description = "Path to the default-on mode-0600 local credential bundle. Treat the path and file as sensitive; disable key and bundle creation for WIF."
  value       = try(local_sensitive_file.credential_bundle[0].filename, null)
  sensitive   = true
}

output "credential_bundle_status" {
  description = "Non-secret local credential bundle status."
  value       = var.write_local_credential_bundle ? "written-sensitive-local-file" : "disabled"
}

output "hosted_ccf_registration_status" {
  description = "Non-secret status of the optional hosted CCF handoff."
  value       = try(module.hosted_ccf_registration[0].status, "disabled")
}
