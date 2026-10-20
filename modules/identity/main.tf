resource "google_service_account" "this" {
  count = var.create_service_account ? 1 : 0

  project      = var.project_id
  account_id   = var.service_account_id
  display_name = "Cloudera CSK/CCF prerequisite identity"
  description  = "Least-privilege identity prepared for downstream Cloudera onboarding."
}

locals {
  service_account_email = var.create_service_account ? google_service_account.this[0].email : var.existing_service_account_email
  service_account_name  = "projects/${var.project_id}/serviceAccounts/${local.service_account_email}"
}

resource "google_project_iam_member" "roles" {
  for_each = var.project_roles

  project = var.project_id
  role    = each.value
  member  = "serviceAccount:${local.service_account_email}"
}

resource "google_service_account_iam_member" "workload_identity" {
  for_each = var.workload_identity_principals

  service_account_id = local.service_account_name
  role               = "roles/iam.workloadIdentityUser"
  member             = each.value
}

resource "google_service_account_key" "this" {
  count = var.create_service_account_key ? 1 : 0

  service_account_id = google_service_account.this[0].name
  public_key_type    = "TYPE_X509_PEM_FILE"
}
