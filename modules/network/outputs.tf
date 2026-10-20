output "network_self_link" {
  value = local.network_self_link
}

output "subnet_self_links" {
  value = local.subnet_self_links
}

output "internal_source_cidrs" {
  value = local.internal_cidrs
}

output "firewall_rule_names" {
  value = compact([
    try(google_compute_firewall.internal[0].name, null),
    try(google_compute_firewall.admin[0].name, null),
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

output "bastion" {
  value = var.enable_bastion ? {
    name            = google_compute_instance.bastion[0].name
    zone            = google_compute_instance.bastion[0].zone
    internal_ip     = google_compute_instance.bastion[0].network_interface[0].network_ip
    external_ip     = try(google_compute_instance.bastion[0].network_interface[0].access_config[0].nat_ip, null)
    iap_ssh_command = var.enable_iap_ssh ? "gcloud compute ssh ${google_compute_instance.bastion[0].name} --project ${var.project_id} --zone ${var.bastion_zone} --tunnel-through-iap" : null
  } : null
}
