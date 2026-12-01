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

resource "google_dns_record_set" "parent_delegation" {
  count = var.parent_zone_name == null ? 0 : 1

  project      = var.parent_project_id
  managed_zone = var.parent_zone_name
  name         = google_dns_managed_zone.this.dns_name
  type         = "NS"
  ttl          = 300
  rrdatas      = google_dns_managed_zone.this.name_servers
}
