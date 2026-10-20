resource "google_service_account" "this" {
  count = var.create_service_account ? 1 : 0

  project      = var.project_id
  account_id   = var.service_account_id
  display_name = "${var.prefix} CSK/CCF deployer"
  description  = "${var.prefix} least-privilege identity prepared for downstream Cloudera onboarding."
}

data "google_service_account" "existing" {
  count = var.create_service_account ? 0 : 1

  project    = var.project_id
  account_id = var.existing_service_account_email
}

locals {
  service_account_email     = var.create_service_account ? google_service_account.this[0].email : var.existing_service_account_email
  service_account_name      = "projects/${var.project_id}/serviceAccounts/${local.service_account_email}"
  service_account_unique_id = var.create_service_account ? google_service_account.this[0].unique_id : data.google_service_account.existing[0].unique_id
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
  count = var.create_service_account && var.create_service_account_key ? 1 : 0

  service_account_id = google_service_account.this[0].name
  public_key_type    = "TYPE_X509_PEM_FILE"
}
