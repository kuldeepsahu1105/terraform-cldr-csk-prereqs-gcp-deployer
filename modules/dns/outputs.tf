output "name" {
  value = google_dns_managed_zone.this.name
}
output "dns_name" {
  value = google_dns_managed_zone.this.dns_name
}
output "visibility" {
  value = google_dns_managed_zone.this.visibility
}
output "name_servers" {
  value = google_dns_managed_zone.this.name_servers
}

output "delegation_zone" {
  value = try(google_dns_record_set.parent_delegation[0].managed_zone, null)
}
