## =============================================================================
## PROJECT AND DEPLOYMENT IDENTITY
## =============================================================================

variable "project_id" {
  description = "Required. Set to the GCP project ID to create or reuse."
  type        = string
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.project_id))
    error_message = "project_id must be a valid 6-30 character GCP project ID."
  }
}

variable "create_project" {
  description = "Optional. Keep false to reuse project_id. Set true only with billing_account and exactly one of organization_id or folder_id."
  type        = bool
  default     = false
}

variable "project_name" {
  description = "Optional. Set only when create_project=true and a display name different from project_id is required; otherwise leave null."
  type        = string
  default     = null
  validation {
    condition     = var.project_name == null ? true : length(trimspace(var.project_name)) > 0
    error_message = "project_name must be null or a non-empty string; use literal null to omit it."
  }
}

variable "billing_account" {
  description = "Conditional. Required when create_project=true; otherwise leave null."
  type        = string
  default     = null
  validation {
    condition     = var.billing_account == null ? true : can(regex("^[0-9A-F]{6}-[0-9A-F]{6}-[0-9A-F]{6}$", var.billing_account))
    error_message = "billing_account must be null or a valid billing account ID such as 012345-ABCDEF-6789AB."
  }
}

variable "organization_id" {
  description = "Conditional. When create_project=true, set this or folder_id, not both. Leave null when reusing a project or using folder_id."
  type        = string
  default     = null
  validation {
    condition     = var.organization_id == null ? true : can(regex("^[1-9][0-9]*$", var.organization_id))
    error_message = "organization_id must be null or a non-zero numeric GCP organization ID; use literal null to omit it."
  }
}

variable "folder_id" {
  description = "Conditional. When create_project=true, set this or organization_id, not both. Leave null when reusing a project or using organization_id."
  type        = string
  default     = null
  validation {
    condition     = var.folder_id == null ? true : can(regex("^[1-9][0-9]*$", var.folder_id))
    error_message = "folder_id must be null or a non-zero numeric GCP folder ID; use literal null to omit it."
  }
}

variable "region" {
  description = "Required deployment region used by regional resources unless a resource-specific region is provided."
  type        = string
  default     = "us-central1"
  validation {
    condition     = can(regex("^[a-z]+-[a-z]+[0-9]$", var.region))
    error_message = "region must be a valid GCP region name."
  }
}

variable "prefix" {
  description = "Required deployment identity. Update once per environment; it derives default names, labels, and artifact filenames."
  type        = string
  default     = "cldr-csk"
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,22}[a-z0-9]$", var.prefix))
    error_message = "prefix must be 3-24 lowercase letters, digits, or hyphens."
  }
}

variable "labels" {
  description = "Optional additional labels. Update to add organizational labels; deployment and component labels are enforced separately."
  type        = map(string)
  default = {
    managed_by = "terraform"
    workload   = "cloudera-csk"
  }
  validation {
    condition     = alltrue([for k, v in var.labels : can(regex("^[a-z][a-z0-9_-]{0,62}$", k)) && can(regex("^[a-z0-9_-]{0,63}$", v))])
    error_message = "Label keys and values must satisfy GCP label syntax."
  }
}

variable "impersonate_service_account" {
  description = "Optional. Set to a service-account email only when Terraform should use impersonation; otherwise leave null."
  type        = string
  default     = null
  validation {
    condition     = var.impersonate_service_account == null ? true : can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]@[a-z][a-z0-9-]{4,28}[a-z0-9]\\.iam\\.gserviceaccount\\.com$", var.impersonate_service_account))
    error_message = "impersonate_service_account must be null or a valid service-account email; use literal null to omit it."
  }
}

variable "enable_required_apis" {
  description = "Keep true to enable APIs required by selected features. Set false only when API lifecycle is managed externally."
  type        = bool
  default     = true
}

## =============================================================================
## NETWORK
## =============================================================================

variable "create_vpc" {
  description = "Keep true to create <prefix>-vpc. Set false only when reusing a VPC, and then set existing_network."
  type        = bool
  default     = true
}

variable "existing_network" {
  description = "Conditional. Required when create_vpc=false; set a network name/self-link. Leave null when creating the VPC."
  type        = string
  default     = null
  validation {
    condition     = var.existing_network == null ? true : length(trimspace(var.existing_network)) > 0
    error_message = "existing_network must be null or a non-empty network name/self-link; use literal null to omit it."
  }
}

variable "network_project_id" {
  description = "Optional Shared VPC host project. Set when network resources belong to another project; otherwise leave null."
  type        = string
  default     = null
  validation {
    condition     = var.network_project_id == null ? true : can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.network_project_id))
    error_message = "network_project_id must be null or a valid GCP project ID; use literal null to omit it."
  }
}

variable "routing_mode" {
  description = "Optional VPC dynamic routing mode. Keep REGIONAL unless GLOBAL routing is explicitly required."
  type        = string
  default     = "REGIONAL"
  validation {
    condition     = contains(["REGIONAL", "GLOBAL"], var.routing_mode)
    error_message = "routing_mode must be REGIONAL or GLOBAL."
  }
}

variable "subnets" {
  description = "Review before apply. Created entries require cidr; reused entries require create=false and a full existing_self_link."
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
  default = {
    csk = {
      cidr = "10.40.0.0/20"
    }
    services = {
      cidr = "10.40.16.0/22"
    }
  }
  validation {
    condition = alltrue([
      for _, subnet in var.subnets :
      subnet.create ? subnet.cidr != null && can(cidrhost(subnet.cidr, 1)) : subnet.existing_self_link != null && can(regex("^projects/[^/]+/regions/[^/]+/subnetworks/[^/]+$", subnet.existing_self_link))
    ])
    error_message = "Created subnets require a valid cidr; reused subnets require a full projects/.../regions/.../subnetworks/... self-link."
  }
  validation {
    condition     = alltrue([for _, subnet in var.subnets : subnet.flow_logs_sampling >= 0 && subnet.flow_logs_sampling <= 1])
    error_message = "flow_logs_sampling must be between 0 and 1."
  }
  validation {
    condition     = alltrue([for key in keys(var.subnets) : can(regex("^[a-z][a-z0-9-]*[a-z0-9]$|^[a-z]$", key))])
    error_message = "Subnet keys must be lowercase GCP name components starting with a letter and ending with a letter or digit."
  }
}

variable "enable_cloud_nat" {
  description = "Keep true for managed private egress. Set false only when another egress path already exists."
  type        = bool
  default     = true
}

variable "nat_min_ports_per_vm" {
  description = "Optional NAT sizing. Update only when workload port allocation requires it; must be a power of two from 32 to 65536."
  type        = number
  default     = 64
  validation {
    condition = (
      var.nat_min_ports_per_vm >= 32 &&
      var.nat_min_ports_per_vm <= 65536 &&
      floor(var.nat_min_ports_per_vm) == var.nat_min_ports_per_vm &&
      pow(2, floor(log(var.nat_min_ports_per_vm, 2))) == var.nat_min_ports_per_vm
    )
    error_message = "nat_min_ports_per_vm must be an integer power of two between 32 and 65536."
  }
}

variable "enable_admin_ingress" {
  description = "Direct admin ingress is enabled by default and requires restricted admin_source_cidrs. Set false for IAP-only access."
  type        = bool
  default     = true
}

variable "admin_source_cidrs" {
  description = "Required for direct admin ingress or bastion HTTP. Active rules require restricted CIDRs of one address family."
  type        = list(string)
  default     = []
  validation {
    condition     = !(var.enable_admin_ingress || var.bastion_enable_http) || alltrue([for cidr in var.admin_source_cidrs : can(cidrhost(cidr, 0)) && try(tonumber(split("/", cidr)[1]) > 0, false)])
    error_message = "admin_source_cidrs must contain valid restricted CIDRs; unrestricted /0 ranges are prohibited."
  }
  validation {
    condition     = !(var.enable_admin_ingress || var.bastion_enable_http) || length(distinct([for cidr in var.admin_source_cidrs : strcontains(cidr, ":")])) <= 1
    error_message = "admin_source_cidrs must contain only IPv4 or only IPv6 CIDRs; a GCP firewall rule cannot mix address families."
  }
  validation {
    condition     = !var.bastion_enable_http || length(var.admin_source_cidrs) > 0
    error_message = "bastion_enable_http requires nonempty restricted admin_source_cidrs."
  }
}

variable "enable_targeted_ingress" {
  description = "Opt in to specified CIDRs for the created bastion, Filestore NFS exports, and explicitly tagged VMs."
  type        = bool
  default     = false
}

variable "targeted_ingress_source_cidrs" {
  description = "Restricted IPv4 CIDRs allowed by the optional all-protocol VM firewall rule."
  type        = list(string)
  default     = []
  validation {
    condition = !var.enable_targeted_ingress || alltrue([for cidr in var.targeted_ingress_source_cidrs :
      can(cidrnetmask(cidr)) && try(tonumber(split("/", cidr)[1]) > 0, false)
    ])
    error_message = "targeted_ingress_source_cidrs must contain valid IPv4 CIDRs narrower than /0."
  }
}

variable "targeted_ingress_target_tags" {
  description = "Explicit VM network tags targeted by the optional all-protocol ingress rule; no tags are assigned by this module."
  type        = list(string)
  default     = []
  validation {
    condition = alltrue([for tag in var.targeted_ingress_target_tags :
      length(tag) <= 63 && can(regex("^[a-z]([-a-z0-9]*[a-z0-9])?$", tag))
    ])
    error_message = "targeted_ingress_target_tags must contain valid lowercase GCP network tags."
  }
}

variable "admin_ports" {
  description = "Conditional TCP ports used only when enable_admin_ingress=true. Update if administrative services use ports other than 22."
  type        = list(number)
  default     = [22]
  validation {
    condition     = alltrue([for port in var.admin_ports : port >= 1 && port <= 65535])
    error_message = "admin_ports values must be between 1 and 65535."
  }
}

variable "enable_internal_ingress" {
  description = "Keep true to allow internal traffic between configured subnet CIDRs. Set false only when firewall policy is managed externally."
  type        = bool
  default     = true
}

variable "enable_iap_ssh" {
  description = "Keep true for IAP-based SSH to admin-tagged instances. Set false only when IAP access is not used."
  type        = bool
  default     = true
}

## =============================================================================
## BASTION AND ADMINISTRATION
## =============================================================================

variable "enable_bastion" {
  description = "Create an administration VM by default. Review its subnet, zone, OS Login, users, and public access."
  type        = bool
  default     = true
}

variable "bastion_http01_enabled" {
  description = "Opt in to public IPv4 TCP 80 for bastion HTTP-01. Requires an enabled bastion with a public IPv4 address."
  type        = bool
  default     = false
  nullable    = false
  validation {
    condition     = !var.bastion_http01_enabled || (var.enable_bastion && var.bastion_assign_public_ip)
    error_message = "bastion_http01_enabled requires enable_bastion and bastion_assign_public_ip."
  }
}

variable "bastion_enable_http" {
  description = "Opt in to bastion TCP 80 from restricted admin_source_cidrs. Requires an enabled bastion and nonempty trusted CIDRs."
  type        = bool
  default     = false
  nullable    = false
  validation {
    condition     = !var.bastion_enable_http || var.enable_bastion
    error_message = "bastion_enable_http requires enable_bastion."
  }
}

variable "enable_bastion_bootstrap" {
  description = "Install the bastion startup tools at boot. Set false when VM setup is managed externally."
  type        = bool
  default     = true
}

variable "bastion_subnet_key" {
  description = "Conditional. When enable_bastion=true, set to a key present in subnets."
  type        = string
  default     = "services"
}

variable "bastion_machine_type" {
  description = "Bastion machine type. Review capacity for bootstrap and workload needs."
  type        = string
  default     = "e2-medium"
}

variable "bastion_zone" {
  description = "Optional bastion zone override. Leave null to use <region>-b."
  type        = string
  default     = null
}

variable "bastion_assign_public_ip" {
  description = "Assign a public IP to the bastion by default. Set false and disable direct admin ingress for private IAP access."
  type        = bool
  default     = true
}

variable "bastion_use_static_ip" {
  description = "Reserve the bastion's assigned public IPv4 address without changing the VM. Review existing reservations and import before applying."
  type        = bool
  default     = true
  nullable    = false
}

variable "bastion_static_ip_name" {
  description = "Existing or new regional address resource name; null uses <prefix>-bastion-ip."
  type        = string
  default     = null
  validation {
    condition     = var.bastion_static_ip_name == null ? true : can(regex("^[a-z]([-a-z0-9]{0,61}[a-z0-9])?$", var.bastion_static_ip_name))
    error_message = "bastion_static_ip_name must be null or a valid GCP address resource name."
  }
}

variable "cost_bastion_public_ipv4_hourly_usd" {
  description = "Optional operator-verified USD price per in-use bastion public IPv4 address per hour. Null reports the estimate as unavailable."
  type        = number
  default     = null
  validation {
    condition     = var.cost_bastion_public_ipv4_hourly_usd == null ? true : var.cost_bastion_public_ipv4_hourly_usd >= 0
    error_message = "cost_bastion_public_ipv4_hourly_usd must be null or a nonnegative price."
  }
}

variable "cost_bastion_compute_hourly_usd" {
  description = "Optional operator-verified USD hourly rate for the configured bastion machine type and zone."
  type        = number
  default     = null
  validation {
    condition     = var.cost_bastion_compute_hourly_usd == null ? true : var.cost_bastion_compute_hourly_usd >= 0
    error_message = "cost_bastion_compute_hourly_usd must be null or a nonnegative price."
  }
}

variable "cost_bastion_boot_disk_gib_monthly_usd" {
  description = "Optional operator-verified USD monthly rate per GiB for the bastion's pd-balanced boot disk."
  type        = number
  default     = null
  validation {
    condition     = var.cost_bastion_boot_disk_gib_monthly_usd == null ? true : var.cost_bastion_boot_disk_gib_monthly_usd >= 0
    error_message = "cost_bastion_boot_disk_gib_monthly_usd must be null or a nonnegative price."
  }
}

variable "cost_filestore_capacity_gib_monthly_usd" {
  description = "Optional operator-verified USD monthly rate per GiB for the configured Filestore tier and location."
  type        = number
  default     = null
  validation {
    condition     = var.cost_filestore_capacity_gib_monthly_usd == null ? true : var.cost_filestore_capacity_gib_monthly_usd >= 0
    error_message = "cost_filestore_capacity_gib_monthly_usd must be null or a nonnegative price."
  }
}

variable "enable_os_login" {
  description = "Set true for IAM-managed bastion access instead of the default instance-metadata SSH key."
  type        = bool
  default     = false
}

variable "bastion_ssh_username" {
  description = "Linux username for instance-metadata SSH access when OS Login is disabled."
  type        = string
  default     = "cloudera"
  validation {
    condition     = can(regex("^[a-z_][a-z0-9_-]{0,30}$", var.bastion_ssh_username)) && var.bastion_ssh_username != "root"
    error_message = "bastion_ssh_username must be a non-root Linux username."
  }
}

variable "bastion_ssh_private_key_file" {
  description = "Optional existing SSH private key path. Null generates a key in the execution directory when the bastion uses instance-metadata SSH."
  type        = string
  default     = null
  validation {
    condition     = var.bastion_ssh_private_key_file == null ? true : trimspace(var.bastion_ssh_private_key_file) != ""
    error_message = "bastion_ssh_private_key_file must be null or a non-empty path."
  }
}

variable "bastion_generated_key_path" {
  description = "Optional normalized absolute path for the Terraform-managed generated bastion SSH key; preserve the existing state filename when moving a checkout."
  type        = string
  default     = null
  validation {
    condition     = var.bastion_generated_key_path == null ? true : (var.bastion_generated_key_path != "" && abspath(var.bastion_generated_key_path) == var.bastion_generated_key_path)
    error_message = "bastion_generated_key_path must be null or a normalized absolute path."
  }
  validation {
    condition     = var.bastion_generated_key_path == null || var.bastion_ssh_private_key_file == null
    error_message = "bastion_generated_key_path cannot be combined with bastion_ssh_private_key_file."
  }
}

variable "bastion_ssh_users" {
  description = "Conditional. When enable_bastion=true, add user:, group:, or serviceAccount: members that need OS Login/IAP access."
  type        = set(string)
  default     = []
  validation {
    condition     = alltrue([for member in var.bastion_ssh_users : can(regex("^(user|group|serviceAccount):[^<>[:space:]@]+@[^<>[:space:]@]+$", member))])
    error_message = "bastion_ssh_users must use IAM member syntax with a valid account email, not a placeholder."
  }
}

## =============================================================================
## IDENTITY AND CREDENTIAL HANDOFF
## =============================================================================

variable "create_service_account" {
  description = "Operational default. Keep true to create the downstream identity. Set false only with existing_service_account_email and with key/bundle creation disabled."
  type        = bool
  default     = true
}

variable "service_account_id" {
  description = "Optional created-account ID override. Leave null for the prefix-derived value; set only when an explicit ID is required."
  type        = string
  default     = null
  validation {
    condition     = var.service_account_id == null ? true : can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.service_account_id))
    error_message = "service_account_id must satisfy GCP service account ID syntax."
  }
}

variable "existing_service_account_email" {
  description = "Conditional. Required when create_service_account=false; otherwise leave null."
  type        = string
  default     = null
  validation {
    condition     = var.existing_service_account_email == null ? true : can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]@[a-z][a-z0-9-]{4,28}[a-z0-9]\\.iam\\.gserviceaccount\\.com$", var.existing_service_account_email))
    error_message = "existing_service_account_email must be null or a valid service-account email; use literal null to omit it."
  }
}

variable "service_account_project_roles" {
  description = "Update only from authenticated Cloudera requirements. Empty grants no project-level permissions; do not add guessed broad roles."
  type        = set(string)
  default     = []
  validation {
    condition     = alltrue([for role in var.service_account_project_roles : startswith(role, "roles/") || startswith(role, "projects/") || startswith(role, "organizations/")])
    error_message = "service_account_project_roles must contain valid IAM role names."
  }
}

variable "create_service_account_key" {
  description = "Operational default creates a JSON key. Set false together with write_local_credential_bundle=false for WIF when the downstream consumer supports it; the documented CCF Google credential form requires a JSON key."
  type        = bool
  default     = true
}

variable "workload_identity_principals" {
  description = "Conditional WIF setting. Populate principal:// or principalSet:// members for keyless impersonation; otherwise leave empty."
  type        = set(string)
  default     = []
  validation {
    condition     = alltrue([for member in var.workload_identity_principals : startswith(member, "principal://") || startswith(member, "principalSet://")])
    error_message = "workload_identity_principals must be principal:// or principalSet:// IAM members."
  }
}

## =============================================================================
## OPTIONAL STORAGE AND DNS
## =============================================================================

variable "enable_storage" {
  description = "Create a managed GCS artifact bucket by default; set false to omit it."
  type        = bool
  default     = true
}

variable "storage_bucket_name" {
  description = "Optional bucket name override used only when enable_storage=true. Leave null for <project_id>-<prefix>-artifacts."
  type        = string
  default     = null
  validation {
    condition     = var.storage_bucket_name == null ? true : can(regex("^[a-z0-9][a-z0-9._-]{1,61}[a-z0-9]$", var.storage_bucket_name))
    error_message = "storage_bucket_name must be a valid 3-63 character GCS bucket name."
  }
}

variable "storage_force_destroy" {
  description = "Destructive option used only with storage. Keep false for production; set true only when deletion of non-empty buckets is intentional."
  type        = bool
  default     = false
}

variable "storage_retention_days" {
  description = "Optional storage retention lock in days. Leave null for no retention policy; set before creation when retention is required."
  type        = number
  default     = null
  validation {
    condition     = var.storage_retention_days == null ? true : var.storage_retention_days >= 1
    error_message = "storage_retention_days must be null or at least 1."
  }
}

variable "enable_filestore" {
  description = "Create a separately billed managed NFS share by default; set false to omit it."
  type        = bool
  default     = true
}

variable "filestore_location" {
  description = "Conditional Filestore zone. Leave null to use <region>-b; must be set to a supported zone when enable_filestore=true."
  type        = string
  default     = null
  validation {
    condition     = var.filestore_location == null ? true : can(regex("^[a-z][a-z0-9-]*[0-9]-[a-z]$", var.filestore_location))
    error_message = "filestore_location must be null or a valid zonal location such as us-central1-b."
  }
}

variable "filestore_tier" {
  description = "Conditional Filestore tier. BASIC_HDD and BASIC_SSD are supported when enable_filestore=true."
  type        = string
  default     = "BASIC_HDD"
  validation {
    condition     = contains(["BASIC_HDD", "BASIC_SSD"], var.filestore_tier)
    error_message = "filestore_tier must be BASIC_HDD or BASIC_SSD."
  }
}

variable "filestore_connect_mode" {
  description = "Filestore network connection mode. Use PRIVATE_SERVICE_ACCESS for a service-project instance on a Shared VPC; the host administrator must establish private services access first."
  type        = string
  default     = "DIRECT_PEERING"
  validation {
    condition     = contains(["DIRECT_PEERING", "PRIVATE_SERVICE_ACCESS"], var.filestore_connect_mode)
    error_message = "filestore_connect_mode must be DIRECT_PEERING or PRIVATE_SERVICE_ACCESS; Basic tiers do not support Private Service Connect."
  }
}

variable "filestore_capacity_gb" {
  description = "Conditional Filestore share capacity in GiB. BASIC_HDD requires 1024-65433; BASIC_SSD requires 2560-65433."
  type        = number
  default     = 1024
  validation {
    condition     = var.filestore_capacity_gb == floor(var.filestore_capacity_gb) && var.filestore_capacity_gb >= 1024 && var.filestore_capacity_gb <= 65433
    error_message = "filestore_capacity_gb must be a whole number between 1024 and 65433."
  }
}

variable "filestore_allowed_cidrs" {
  description = "Conditional restricted IPv4 NFS client CIDRs. Leave empty to allow only the configured subnet CIDRs; /0 ranges are rejected."
  type        = set(string)
  default     = []
  validation {
    condition     = alltrue([for cidr in var.filestore_allowed_cidrs : can(cidrnetmask(cidr)) && try(tonumber(split("/", cidr)[1]) > 0, false)])
    error_message = "filestore_allowed_cidrs must contain valid IPv4 CIDRs narrower than /0."
  }
}

variable "enable_ccf_public_dns" {
  description = "Create the CCF public Cloud DNS zone."
  type        = bool
  default     = true
}

variable "enable_ccf_private_dns" {
  description = "Create the CCF private Cloud DNS zone attached to the selected VPC."
  type        = bool
  default     = true
}

variable "retain_certificate_manager_api" {
  description = "Keep the Certificate Manager API managed independently of the optional certificate when enable_required_apis is true."
  type        = bool
  default     = false
}

variable "enable_ccf_managed_certificate" {
  description = "Create a DNS authorization for an optional global Google load-balancer certificate. Publish its CNAME before setting ccf_certificate_dns_ready."
  type        = bool
  default     = false
  validation {
    condition     = !var.enable_ccf_managed_certificate || var.enable_ccf_public_dns
    error_message = "enable_ccf_managed_certificate requires enable_ccf_public_dns."
  }
}

variable "ccf_certificate_dns_ready" {
  description = "After publishing and verifying the authorization CNAME, opt in to requesting the global apex and wildcard certificate."
  type        = bool
  default     = false
  validation {
    condition     = !var.ccf_certificate_dns_ready || var.enable_ccf_managed_certificate
    error_message = "ccf_certificate_dns_ready requires enable_ccf_managed_certificate."
  }
}

variable "ccf_dns_base_domain" {
  description = "Owned DNS base used to form the CCF child zone <prefix>.<ccf_dns_base_domain>; required when either CCF zone is enabled."
  type        = string
  default     = null
  validation {
    condition = var.ccf_dns_base_domain == null ? true : (
      length(trimsuffix(var.ccf_dns_base_domain, ".")) <= 253 &&
      alltrue([for label in split(".", trimsuffix(var.ccf_dns_base_domain, ".")) :
        length(label) <= 63 && can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?$", label))
      ]) &&
      length(split(".", trimsuffix(var.ccf_dns_base_domain, "."))) >= 2
    )
    error_message = "ccf_dns_base_domain must be a lowercase DNS domain with at least two valid labels and an optional trailing dot."
  }
  validation {
    condition = var.ccf_dns_base_domain == null || var.dns_base_domain == null ? true : (
      trimsuffix(var.ccf_dns_base_domain, ".") == trimsuffix(var.dns_base_domain, ".")
    )
    error_message = "ccf_dns_base_domain and its legacy alias dns_base_domain must match when both are set."
  }
}

variable "dns_base_domain" {
  description = "Legacy alias for ccf_dns_base_domain. Use ccf_dns_base_domain in new configurations."
  type        = string
  default     = null
  validation {
    condition = var.dns_base_domain == null ? true : (
      length(trimsuffix(var.dns_base_domain, ".")) <= 253 &&
      alltrue([for label in split(".", trimsuffix(var.dns_base_domain, ".")) :
        length(label) <= 63 && can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?$", label))
      ]) &&
      length(split(".", trimsuffix(var.dns_base_domain, "."))) >= 2
    )
    error_message = "dns_base_domain must be a lowercase DNS domain with at least two valid labels and an optional trailing dot."
  }
}

variable "create_parent_dns_delegation" {
  description = "Create the CCF public zone's parent NS delegation; disable for manual or separately managed delegation."
  type        = bool
  default     = true
  validation {
    condition     = !var.create_parent_dns_delegation || var.enable_ccf_public_dns
    error_message = "create_parent_dns_delegation requires enable_ccf_public_dns."
  }
}

variable "parent_dns_provider" {
  description = "Parent DNS provider: route53 or google."
  type        = string
  default     = "route53"
  validation {
    condition     = contains(["route53", "google"], var.parent_dns_provider)
    error_message = "parent_dns_provider must be route53 or google."
  }
}

variable "parent_dns_zone_name" {
  description = "Legacy alias for route53_parent_zone_domain. Use route53_parent_zone_domain in new configurations."
  type        = string
  default     = ""
  validation {
    condition = !(var.create_parent_dns_delegation && var.parent_dns_provider == "route53") || var.route53_parent_zone_domain != "" || (
      length(trimsuffix(var.parent_dns_zone_name, ".")) <= 253 &&
      length(split(".", trimsuffix(var.parent_dns_zone_name, "."))) >= 2 &&
      alltrue([for label in split(".", trimsuffix(var.parent_dns_zone_name, ".")) :
        length(label) <= 63 && can(regex("(?i)^[a-z0-9]([a-z0-9-]*[a-z0-9])?$", label))
      ])
    )
    error_message = "Set route53_parent_zone_domain (or its legacy alias parent_dns_zone_name) to a valid public Route 53 parent DNS name."
  }
}

variable "route53_parent_zone_domain" {
  description = "DNS name of the existing public Route 53 hosted zone where the CCF child NS delegation is created."
  type        = string
  default     = ""
  nullable    = false
  validation {
    condition = var.route53_parent_zone_domain == "" ? true : (
      length(trimsuffix(var.route53_parent_zone_domain, ".")) <= 253 &&
      length(split(".", trimsuffix(var.route53_parent_zone_domain, "."))) >= 2 &&
      alltrue([for label in split(".", trimsuffix(var.route53_parent_zone_domain, ".")) :
        length(label) <= 63 && can(regex("(?i)^[a-z0-9]([a-z0-9-]*[a-z0-9])?$", label))
      ])
    )
    error_message = "route53_parent_zone_domain must be a valid public Route 53 parent DNS name."
  }
}

variable "parent_dns_managed_zone" {
  description = "Existing public Cloud DNS parent managed-zone resource name."
  type        = string
  default     = ""
  validation {
    condition     = !(var.create_parent_dns_delegation && var.parent_dns_provider == "google") || length(trimspace(var.parent_dns_managed_zone)) > 0
    error_message = "Set parent_dns_managed_zone for Google parent delegation."
  }
}

variable "parent_dns_project_id" {
  description = "Project containing the Cloud DNS parent zone; empty uses project_id."
  type        = string
  default     = ""
}

variable "confirm_no_existing_parent_ns_or_ds" {
  description = "Confirm that the Google parent has no existing NS or DS record at the child name after inspecting it."
  type        = bool
  default     = false
  validation {
    condition     = !(var.create_parent_dns_delegation && var.parent_dns_provider == "google") || var.confirm_no_existing_parent_ns_or_ds
    error_message = "Inspect the Google parent for existing child NS and DS records and set confirm_no_existing_parent_ns_or_ds = true only if neither exists."
  }
}

variable "route53_region" {
  description = "AWS provider region for Route 53."
  type        = string
  default     = "us-east-1"
  validation {
    condition     = length(trimspace(var.route53_region)) > 0
    error_message = "route53_region must not be empty."
  }
}

variable "route53_access_key_id" {
  description = "Route 53 access key ID, supplied in protected tfvars or TF_VAR_route53_access_key_id."
  type        = string
  default     = ""
  sensitive   = true
  nullable    = false
  validation {
    condition     = !(var.create_parent_dns_delegation && var.parent_dns_provider == "route53") || length(trimspace(var.route53_access_key_id)) > 0
    error_message = "Set route53_access_key_id when Route 53 delegation is enabled."
  }
}

variable "route53_secret_access_key" {
  description = "Route 53 secret access key, supplied in protected tfvars or TF_VAR_route53_secret_access_key."
  type        = string
  default     = ""
  sensitive   = true
  nullable    = false
  validation {
    condition     = !(var.create_parent_dns_delegation && var.parent_dns_provider == "route53") || length(trimspace(var.route53_secret_access_key)) > 0
    error_message = "Set route53_secret_access_key when Route 53 delegation is enabled."
  }
}

variable "route53_session_token" {
  description = "Optional session token for temporary Route 53 credentials."
  type        = string
  default     = ""
  sensitive   = true
  nullable    = false
}

variable "dns_zones" {
  description = "Additional managed zones, independent of the default CCF zones."
  type = map(object({
    dns_name           = string
    visibility         = optional(string, "private")
    description        = optional(string)
    network_self_links = optional(list(string), [])
    force_destroy      = optional(bool, false)
    enable_dnssec      = optional(bool, true)
    labels             = optional(map(string), {})
    parent_zone_name   = optional(string)
    parent_project_id  = optional(string)
  }))
  default = {}
  validation {
    condition     = alltrue([for _, zone in var.dns_zones : endswith(zone.dns_name, ".") && contains(["private", "public"], zone.visibility)])
    error_message = "Each dns_name must end with a dot and visibility must be private or public."
  }
  validation {
    condition     = alltrue([for key in keys(var.dns_zones) : can(regex("^[a-z][a-z0-9-]*[a-z0-9]$|^[a-z]$", key))])
    error_message = "DNS zone keys must be lowercase GCP name components starting with a letter and ending with a letter or digit."
  }
  validation {
    condition = alltrue([
      for _, zone in var.dns_zones :
      (zone.parent_zone_name == null || (zone.visibility == "public" && zone.parent_zone_name != "")) &&
      (zone.parent_project_id == null || (zone.parent_zone_name != null && zone.parent_project_id != ""))
    ])
    error_message = "Parent-zone delegation requires a non-empty parent_zone_name on a public zone; parent_project_id requires parent_zone_name."
  }
}

## =============================================================================
## GENERATED ARTIFACTS
## =============================================================================

variable "write_artifacts" {
  description = "Keep true to write non-secret prerequisites and cost files. Set false when artifact generation is managed externally."
  type        = bool
  default     = true
}

variable "artifacts_directory" {
  description = "Optional artifact directory relative to the root module. Update when generated files must be stored elsewhere."
  type        = string
  default     = "generated"
}

variable "write_local_credential_bundle" {
  description = "Operational default writes the mode-0600 key bundle. Set false together with create_service_account_key=false for WIF/no-key."
  type        = bool
  default     = true
}

variable "credential_bundle_filename" {
  description = "Optional bundle filename override. Leave null for <prefix>-gcp-credentials.json; set only a .json basename, not a path."
  type        = string
  default     = null
  validation {
    condition     = var.credential_bundle_filename == null ? true : can(regex("^[A-Za-z0-9][A-Za-z0-9._-]*\\.json$", var.credential_bundle_filename))
    error_message = "credential_bundle_filename must be a basename ending in .json; directory traversal is not allowed."
  }
}

## =============================================================================
## OPTIONAL HOSTED CCF REGISTRATION HANDOFF
## =============================================================================

variable "enable_hosted_ccf_registration" {
  description = "Keep false until a verified hosted CCF API contract is available. When true, populate all required CCF and credential inputs."
  type        = bool
  default     = false
}

variable "ccf_registration_mode" {
  description = "Use manual for a no-call handoff. Use script only with a verified external transport, API path, and payload template."
  type        = string
  default     = "manual"
  validation {
    condition     = contains(["manual", "script"], var.ccf_registration_mode)
    error_message = "ccf_registration_mode must be manual or script."
  }
}

variable "ccf_base_url" {
  description = "Conditional. Required when hosted registration is enabled; set the HTTPS CCF base URL, otherwise leave null."
  type        = string
  default     = null
  validation {
    condition     = var.ccf_base_url == null ? true : can(regex("^https://[^[:space:]]+$", var.ccf_base_url))
    error_message = "ccf_base_url must be null or a non-empty HTTPS URL; use literal null to omit it."
  }
}

variable "ccf_domain" {
  description = "Conditional. Required when hosted registration is enabled; otherwise leave null."
  type        = string
  default     = null
  validation {
    condition     = var.ccf_domain == null ? true : length(trimspace(var.ccf_domain)) > 0
    error_message = "ccf_domain must be null or non-empty; use literal null to omit it."
  }
}

variable "ccf_organization" {
  description = "Conditional. Required when hosted registration is enabled; otherwise leave null."
  type        = string
  default     = null
  validation {
    condition     = var.ccf_organization == null ? true : length(trimspace(var.ccf_organization)) > 0
    error_message = "ccf_organization must be null or non-empty; use literal null to omit it."
  }
}

variable "ccf_robot_access_key" {
  description = "Sensitive conditional input. Required when hosted registration is enabled; otherwise leave null."
  type        = string
  sensitive   = true
  default     = null
  validation {
    condition     = var.ccf_robot_access_key == null ? true : length(trimspace(var.ccf_robot_access_key)) > 0
    error_message = "ccf_robot_access_key must be null or non-empty; use literal null to omit it."
  }
}

variable "ccf_robot_secret_key" {
  description = "Sensitive conditional input. Required when hosted registration is enabled; otherwise leave null."
  type        = string
  sensitive   = true
  default     = null
  validation {
    condition     = var.ccf_robot_secret_key == null ? true : length(trimspace(var.ccf_robot_secret_key)) > 0
    error_message = "ccf_robot_secret_key must be null or non-empty; use literal null to omit it."
  }
}

variable "ccf_cloud_credential_name" {
  description = "Conditional. Required when hosted registration is enabled; set the desired CCF-side credential name, otherwise leave null."
  type        = string
  default     = null
  validation {
    condition     = var.ccf_cloud_credential_name == null ? true : length(trimspace(var.ccf_cloud_credential_name)) > 0
    error_message = "ccf_cloud_credential_name must be null or non-empty; use literal null to omit it."
  }
}

variable "ccf_gcp_service_account_key_json" {
  description = "Conditional credential choice. When hosted registration is enabled, set this or ccf_gcp_workload_identity, not both; otherwise leave null."
  type        = string
  sensitive   = true
  default     = null
  validation {
    condition     = var.ccf_gcp_service_account_key_json == null ? true : can(jsondecode(var.ccf_gcp_service_account_key_json))
    error_message = "ccf_gcp_service_account_key_json must be null or valid non-empty JSON; use literal null to omit it."
  }
}

variable "ccf_gcp_workload_identity" {
  description = "Conditional credential choice. When hosted registration is enabled, set this or ccf_gcp_service_account_key_json, not both; otherwise leave null."
  type = object({
    audience                          = string
    service_account_impersonation_url = string
    subject_token_type                = string
    token_url                         = string
    credential_source_json            = string
  })
  sensitive = true
  default   = null
}

variable "ccf_transport_script" {
  description = "Required only in script mode. Set the verified transport executable path; otherwise leave null."
  type        = string
  default     = null
  validation {
    condition     = var.ccf_transport_script == null ? true : length(trimspace(var.ccf_transport_script)) > 0
    error_message = "ccf_transport_script must be null or non-empty; use literal null to omit it."
  }
}

variable "ccf_api_path" {
  description = "Required only in script mode. Set the verified absolute CCF API path beginning with /; otherwise leave null."
  type        = string
  default     = null
  validation {
    condition     = var.ccf_api_path == null ? true : startswith(var.ccf_api_path, "/")
    error_message = "ccf_api_path must be null or an absolute API path beginning with /; use literal null to omit it."
  }
}

variable "ccf_payload_template_path" {
  description = "Required only in script mode. Set the verified payload template path; otherwise leave null."
  type        = string
  default     = null
  validation {
    condition     = var.ccf_payload_template_path == null ? true : length(trimspace(var.ccf_payload_template_path)) > 0
    error_message = "ccf_payload_template_path must be null or non-empty; use literal null to omit it."
  }
}
