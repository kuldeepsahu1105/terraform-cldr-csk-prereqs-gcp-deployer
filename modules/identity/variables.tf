variable "project_id" { type = string }
variable "name_prefix" { type = string }
variable "create_service_account" { type = bool }
variable "service_account_id" { type = string }
variable "existing_service_account_email" { type = string }
variable "project_roles" { type = set(string) }
variable "create_service_account_key" { type = bool }
variable "workload_identity_principals" { type = set(string) }
