resource "google_dns_managed_zone" "this" {
  project       = var.project_id
  name          = substr(var.name, 0, 63)
  dns_name      = var.dns_name
  description   = coalesce(var.description, "Cloudera CSK/CCF managed zone")
  visibility    = var.visibility
  force_destroy = var.force_destroy
  labels        = var.labels

  dynamic "private_visibility_config" {
    for_each = var.visibility == "private" ? [1] : []
    content {
      dynamic "networks" {
        for_each = toset(var.network_self_links)
        content {
          network_url = networks.value
        }
      }
    }
  }

  dynamic "dnssec_config" {
    for_each = var.visibility == "public" && var.enable_dnssec ? [1] : []
    content {
      state = "on"
    }
  }
}
