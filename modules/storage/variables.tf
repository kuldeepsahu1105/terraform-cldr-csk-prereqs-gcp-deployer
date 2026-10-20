variable "project_id" { type = string }
variable "region" { type = string }
variable "prefix" { type = string }
variable "labels" { type = map(string) }
variable "bucket_name" { type = string }
variable "force_destroy" { type = bool }
variable "retention_days" { type = number }
variable "service_account" { type = string }
