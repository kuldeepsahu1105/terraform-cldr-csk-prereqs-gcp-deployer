variable "mode" { type = string }
variable "base_url" { type = string }
variable "domain" { type = string }
variable "organization" { type = string }
variable "robot_access_key" {
  type      = string
  sensitive = true
}
variable "robot_secret_key" {
  type      = string
  sensitive = true
}
variable "cloud_credential_name" { type = string }
variable "gcp_project_id" { type = string }
variable "gcp_service_account_email" { type = string }
variable "gcp_service_account_key_json" {
  type      = string
  sensitive = true
}
variable "gcp_workload_identity" {
  type = object({
    audience                          = string
    service_account_impersonation_url = string
    subject_token_type                = string
    token_url                         = string
    credential_source_json            = string
  })
  sensitive = true
}
variable "transport_script" { type = string }
variable "api_path" { type = string }
variable "payload_template_path" { type = string }
