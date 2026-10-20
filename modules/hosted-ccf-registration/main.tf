locals {
  transport_environment = {
    CCF_BASE_URL                      = var.base_url
    CCF_DOMAIN                        = var.domain
    CCF_ORGANIZATION                  = var.organization
    CCF_ROBOT_ACCESS_KEY              = var.robot_access_key
    CCF_ROBOT_SECRET_KEY              = var.robot_secret_key
    CCF_API_PATH                      = coalesce(var.api_path, "")
    CCF_PAYLOAD_TEMPLATE_PATH         = coalesce(var.payload_template_path, "")
    CCF_CLOUD_CREDENTIAL_NAME         = var.cloud_credential_name
    GCP_PROJECT_ID                    = var.gcp_project_id
    GCP_SERVICE_ACCOUNT_EMAIL         = var.gcp_service_account_email
    GCP_SERVICE_ACCOUNT_KEY_JSON      = coalesce(var.gcp_service_account_key_json, "")
    GCP_WORKLOAD_IDENTITY_CONFIG_JSON = var.gcp_workload_identity == null ? "" : jsonencode(var.gcp_workload_identity)
  }
}

resource "terraform_data" "register" {
  count = var.mode == "script" ? 1 : 0

  triggers_replace = sensitive([
    sha256(jsonencode(local.transport_environment)),
  ])

  input = sensitive({
    contract = sha256(join("|", [
      var.base_url,
      var.domain,
      var.organization,
      var.cloud_credential_name,
      var.gcp_project_id,
      var.gcp_service_account_email,
      coalesce(var.api_path, ""),
      coalesce(var.payload_template_path, ""),
    ]))
  })

  provisioner "local-exec" {
    command     = var.transport_script
    environment = local.transport_environment
    quiet       = true
  }
}
