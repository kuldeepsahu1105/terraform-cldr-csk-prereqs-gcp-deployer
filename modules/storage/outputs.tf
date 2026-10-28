output "bucket_name" {
  value = google_storage_bucket.this.name
}

output "bucket_self_link" {
  value = google_storage_bucket.this.self_link
}

output "service_account_iam_role" {
  value = google_storage_bucket_iam_member.service_account.role
}
