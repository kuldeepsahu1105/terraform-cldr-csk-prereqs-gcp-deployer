locals {
  common_labels = merge(var.labels, {
    component = "prerequisites"
  })

  required_services = toset(compact(concat(
    ["compute.googleapis.com", "iam.googleapis.com", "serviceusage.googleapis.com"],
    length(var.workload_identity_principals) > 0 || nonsensitive(var.ccf_gcp_workload_identity != null) ? ["iamcredentials.googleapis.com"] : [],
    length(var.dns_zones) > 0 ? ["dns.googleapis.com"] : [],
    var.enable_storage ? ["storage.googleapis.com"] : []
  )))

  project_dependency = var.create_project ? [google_project.this[0]] : []
}
