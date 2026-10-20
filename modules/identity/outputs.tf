output "service_account_email" {
  value = local.service_account_email
}

output "service_account_unique_id" {
  value = local.service_account_unique_id
}

output "service_account_name" {
  value = local.service_account_name
}

output "service_account_key" {
  value     = try(base64decode(google_service_account_key.this[0].private_key), null)
  sensitive = true
}

output "service_account_key_name" {
  value = try(google_service_account_key.this[0].name, null)
}
