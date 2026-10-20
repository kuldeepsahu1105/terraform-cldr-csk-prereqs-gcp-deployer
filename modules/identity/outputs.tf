output "service_account_email" {
  value = local.service_account_email
}

output "service_account_key" {
  value     = try(base64decode(google_service_account_key.this[0].private_key), null)
  sensitive = true
}
