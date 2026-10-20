output "project_id" {
  description = "Target GCP project ID."
  value       = var.project_id
}

output "network_self_link" {
  description = "Created or reused VPC self-link."
  value       = module.network.network_self_link
}

output "subnet_self_links" {
  description = "Configured subnet self-links by logical name."
  value       = module.network.subnet_self_links
}

output "service_account_email" {
  description = "Downstream CSK/CCF service account identity."
  value       = module.identity.service_account_email
}

output "service_account_key" {
  description = "Generated service-account private key data, when explicitly enabled. Prefer workload identity."
  value       = module.identity.service_account_key
  sensitive   = true
}

output "storage_bucket" {
  description = "Optional downstream artifact bucket."
  value       = try(module.storage[0].bucket_name, null)
}

output "dns_zones" {
  description = "Cloud DNS zone metadata and delegation name servers."
  value = {
    for key, zone in module.dns : key => {
      name         = zone.name
      dns_name     = zone.dns_name
      visibility   = zone.visibility
      name_servers = zone.name_servers
    }
  }
}

output "bastion" {
  description = "Optional bastion connection metadata."
  value       = module.network.bastion
}

output "prerequisites_json" {
  description = "Non-secret prerequisites document for downstream automation."
  value       = local.prerequisites_json
}

output "cost_assumptions_report" {
  description = "Human-readable cost and architecture assumptions."
  value       = local.cost_assumptions_report
}

output "hosted_ccf_registration_status" {
  description = "Non-secret status of the optional hosted CCF handoff."
  value       = try(module.hosted_ccf_registration[0].status, "disabled")
}
