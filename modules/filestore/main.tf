resource "google_filestore_instance" "this" {
  project     = var.project_id
  name        = "${var.prefix}-filestore"
  location    = var.location
  tier        = var.tier
  description = "Cloudera CSK/CCF shared NFS storage"
  labels      = var.labels

  file_shares {
    capacity_gb = var.capacity_gb
    name        = local.share_name

    nfs_export_options {
      ip_ranges   = var.allowed_cidrs
      access_mode = "READ_WRITE"
      squash_mode = "ROOT_SQUASH"
    }
  }

  networks {
    network      = var.network
    modes        = ["MODE_IPV4"]
    connect_mode = var.connect_mode
  }
}

locals {
  share_name = "${trim(substr(replace(var.prefix, "-", "_"), 0, 10), "_")}_share"
}
