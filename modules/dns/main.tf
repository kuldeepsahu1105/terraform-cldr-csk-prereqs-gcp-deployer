locals {
  normalized_name = (
    length(var.name) <= 63
    ? var.name
    : "${trim(substr(var.name, 0, 54), "-")}-${substr(sha256(var.name), 0, 8)}"
  )
}

resource "google_dns_managed_zone" "this" {
  project       = var.project_id
  name          = local.normalized_name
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
