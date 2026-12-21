output "network_self_link" {
  value = local.network_self_link
}

output "network_project_id" {
  value = local.network_project_id
}

output "subnet_self_links" {
  value = local.subnet_self_links
}

output "internal_source_cidrs" {
  value = local.internal_cidrs
}

output "targeted_ingress" {
  value = var.enable_targeted_ingress && length(var.targeted_ingress_target_tags) > 0 ? {
    name          = google_compute_firewall.targeted_ingress[0].name
    source_ranges = google_compute_firewall.targeted_ingress[0].source_ranges
    target_tags   = google_compute_firewall.targeted_ingress[0].target_tags
    allow         = google_compute_firewall.targeted_ingress[0].allow
  } : null
}

output "bastion_targeted_ingress" {
  value = var.enable_targeted_ingress && var.enable_bastion ? {
    name                    = google_compute_firewall.bastion_targeted_ingress[0].name
    source_ranges           = google_compute_firewall.bastion_targeted_ingress[0].source_ranges
    target_service_accounts = google_compute_firewall.bastion_targeted_ingress[0].target_service_accounts
  } : null
}

output "firewall_rule_names" {
  value = compact([
    try(google_compute_firewall.internal[0].name, null),
    try(google_compute_firewall.admin[0].name, null),
    try(google_compute_firewall.targeted_ingress[0].name, null),
    try(google_compute_firewall.bastion_targeted_ingress[0].name, null),
    try(google_compute_firewall.bastion_http01[0].name, null),
    try(google_compute_firewall.bastion_http[0].name, null),
    try(google_compute_firewall.iap_ssh[0].name, null),
  ])
}

output "nat" {
  value = {
    enabled  = var.enable_cloud_nat
    routers  = { for region, router in google_compute_router.this : region => router.name }
    gateways = { for region, nat in google_compute_router_nat.this : region => nat.name }
  }
}

output "resource_names" {
  value = {
    network = var.create_vpc ? google_compute_network.this[0].name : local.existing_network_name
    subnets = merge(
      local.subnet_names,
      { for key, subnet in data.google_compute_subnetwork.existing : key => subnet.name }
    )
    firewall_rules = compact([
      try(google_compute_firewall.internal[0].name, null),
      try(google_compute_firewall.admin[0].name, null),
      try(google_compute_firewall.targeted_ingress[0].name, null),
      try(google_compute_firewall.bastion_targeted_ingress[0].name, null),
      try(google_compute_firewall.bastion_http01[0].name, null),
      try(google_compute_firewall.bastion_http[0].name, null),
      try(google_compute_firewall.iap_ssh[0].name, null),
    ])
    routers                    = { for region, router in google_compute_router.this : region => router.name }
    nat                        = { for region, gateway in google_compute_router_nat.this : region => gateway.name }
    bastion                    = try(google_compute_instance.bastion[0].name, null)
    bastion_service_account_id = var.enable_bastion ? local.bastion_service_account_id : null
  }
}

output "bastion" {
  value = var.enable_bastion ? {
    name            = google_compute_instance.bastion[0].name
    zone            = google_compute_instance.bastion[0].zone
    internal_ip     = google_compute_instance.bastion[0].network_interface[0].network_ip
    external_ip     = try(google_compute_instance.bastion[0].network_interface[0].access_config[0].nat_ip, null)
    iap_ssh_command = var.enable_iap_ssh ? "gcloud compute ssh ${google_compute_instance.bastion[0].name} --project ${var.project_id} --zone ${var.bastion_zone} --tunnel-through-iap" : null
  } : null
}
