variable "project_id" { type = string }
variable "region" { type = string }
variable "prefix" { type = string }
variable "labels" { type = map(string) }
variable "create_vpc" { type = bool }
variable "existing_network" { type = string }
variable "network_project_id" { type = string }
variable "routing_mode" { type = string }
variable "subnets" {
  type = map(object({
    region                = optional(string)
    cidr                  = optional(string)
    create                = optional(bool, true)
    existing_self_link    = optional(string)
    private_google_access = optional(bool, true)
    secondary_ip_ranges   = optional(map(string), {})
    enable_flow_logs      = optional(bool, true)
    flow_logs_sampling    = optional(number, 0.5)
    flow_logs_metadata    = optional(string, "INCLUDE_ALL_METADATA")
    purpose               = optional(string)
    role                  = optional(string)
  }))
}
variable "enable_cloud_nat" { type = bool }
variable "nat_min_ports_per_vm" { type = number }
variable "enable_internal_ingress" { type = bool }
variable "enable_admin_ingress" { type = bool }
variable "admin_source_cidrs" {
  type = list(string)
  validation {
    condition     = !(var.enable_admin_ingress || var.bastion_enable_http) || alltrue([for cidr in var.admin_source_cidrs : can(cidrhost(cidr, 0)) && try(tonumber(split("/", cidr)[1]) > 0, false)])
    error_message = "admin_source_cidrs must contain valid restricted CIDRs; unrestricted /0 ranges are prohibited."
  }
  validation {
    condition     = !(var.enable_admin_ingress || var.bastion_enable_http) || length(distinct([for cidr in var.admin_source_cidrs : strcontains(cidr, ":")])) <= 1
    error_message = "admin_source_cidrs must contain only IPv4 or only IPv6 CIDRs."
  }
  validation {
    condition     = !var.bastion_enable_http || length(var.admin_source_cidrs) > 0
    error_message = "bastion_enable_http requires nonempty restricted admin_source_cidrs."
  }
}
variable "admin_ports" { type = list(number) }
variable "enable_targeted_ingress" { type = bool }
variable "targeted_ingress_source_cidrs" {
  type = list(string)
  validation {
    condition     = !var.enable_targeted_ingress || alltrue([for cidr in var.targeted_ingress_source_cidrs : can(cidrnetmask(cidr)) && try(tonumber(split("/", cidr)[1]) > 0, false)])
    error_message = "targeted_ingress_source_cidrs must contain valid IPv4 CIDRs narrower than /0."
  }
  validation {
    condition     = !var.enable_targeted_ingress || length(var.targeted_ingress_source_cidrs) > 0
    error_message = "enable_targeted_ingress requires nonempty targeted_ingress_source_cidrs."
  }
}
variable "targeted_ingress_target_tags" { type = list(string) }
variable "enable_iap_ssh" { type = bool }
variable "enable_bastion" { type = bool }
variable "bastion_http01_enabled" {
  type     = bool
  default  = false
  nullable = false
  validation {
    condition     = !var.bastion_http01_enabled || (var.enable_bastion && var.bastion_assign_public_ip)
    error_message = "bastion_http01_enabled requires enable_bastion and bastion_assign_public_ip."
  }
}
variable "bastion_enable_http" {
  type     = bool
  default  = false
  nullable = false
  validation {
    condition     = !var.bastion_enable_http || var.enable_bastion
    error_message = "bastion_enable_http requires enable_bastion."
  }
}
variable "enable_bastion_bootstrap" {
  type     = bool
  nullable = false
}
variable "bastion_subnet_key" { type = string }
variable "bastion_machine_type" { type = string }
variable "bastion_zone" { type = string }
variable "bastion_assign_public_ip" { type = bool }
variable "bastion_use_static_ip" {
  type     = bool
  default  = true
  nullable = false
}
variable "bastion_static_ip_name" {
  type    = string
  default = null
  validation {
    condition     = var.bastion_static_ip_name == null ? true : can(regex("^[a-z]([-a-z0-9]{0,61}[a-z0-9])?$", var.bastion_static_ip_name))
    error_message = "bastion_static_ip_name must be null or a valid GCP address resource name."
  }
}
variable "enable_os_login" { type = bool }
variable "bastion_ssh_users" { type = set(string) }
variable "bastion_ssh_username" {
  type    = string
  default = "cloudera"
}
variable "bastion_ssh_public_key" {
  type    = string
  default = null
}
