output "name" {
  value = google_filestore_instance.this.name
}

output "nfs_allowed_cidrs" {
  value = google_filestore_instance.this.file_shares[0].nfs_export_options[0].ip_ranges
}

output "share_name" {
  value = local.share_name
}

output "location" {
  value = google_filestore_instance.this.location
}

output "tier" {
  value = google_filestore_instance.this.tier
}

output "connect_mode" {
  value = google_filestore_instance.this.networks[0].connect_mode
}

output "capacity_gb" {
  value = google_filestore_instance.this.file_shares[0].capacity_gb
}

output "ip_addresses" {
  value = google_filestore_instance.this.networks[0].ip_addresses
}

output "mount_command" {
  value = length(google_filestore_instance.this.networks[0].ip_addresses) > 0 ? "sudo mount -t nfs ${google_filestore_instance.this.networks[0].ip_addresses[0]}:/${local.share_name} /mnt/${local.share_name}" : null
}
