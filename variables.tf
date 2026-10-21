variable "project_id" {
  description = "GCP project ID to create or reuse."
  type        = string
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.project_id))
    error_message = "project_id must be a valid 6-30 character GCP project ID."
  }
}

variable "create_project" {
  description = "Create the target GCP project. When false, project_id must already exist."
  type        = bool
  default     = false
}

variable "project_name" {
  description = "Display name used when create_project is true."
  type        = string
  default     = null
  validation {
    condition     = var.project_name == null || length(trimspace(var.project_name)) > 0
    error_message = "project_name must be null or a non-empty string; use literal null to omit it."
  }
}

variable "billing_account" {
  description = "Billing account ID required when creating a project."
  type        = string
  default     = null
  validation {
    condition     = var.billing_account == null || can(regex("^[0-9A-F]{6}-[0-9A-F]{6}-[0-9A-F]{6}$", var.billing_account))
    error_message = "billing_account must be null or a valid billing account ID such as 012345-ABCDEF-6789AB."
  }
}

variable "organization_id" {
  description = "Organization ID for a newly created project. Mutually exclusive with folder_id."
  type        = string
  default     = null
  validation {
    condition     = var.organization_id == null || can(regex("^[1-9][0-9]*$", var.organization_id))
    error_message = "organization_id must be null or a non-zero numeric GCP organization ID; use literal null to omit it."
  }
}

variable "folder_id" {
  description = "Folder ID for a newly created project. Mutually exclusive with organization_id."
  type        = string
  default     = null
  validation {
    condition     = var.folder_id == null || can(regex("^[1-9][0-9]*$", var.folder_id))
    error_message = "folder_id must be null or a non-zero numeric GCP folder ID; use literal null to omit it."
  }
}

variable "region" {
  description = "Primary GCP region."
  type        = string
  default     = "us-central1"
  validation {
    condition     = can(regex("^[a-z]+-[a-z]+[0-9]$", var.region))
    error_message = "region must be a valid GCP region name."
  }
}

variable "prefix" {
  description = "Validated deployment identity used to derive every default resource name, label, and artifact filename."
  type        = string
  default     = "cldr-csk"
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{1,22}[a-z0-9]$", var.prefix))
    error_message = "prefix must be 3-24 lowercase letters, digits, or hyphens."
  }
}

variable "labels" {
  description = "Labels applied to supported resources."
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
  description = "Optional service account email Terraform should impersonate."
  type        = string
  default     = null
  validation {
    condition     = var.impersonate_service_account == null || can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]@[a-z][a-z0-9-]{4,28}[a-z0-9]\\.iam\\.gserviceaccount\\.com$", var.impersonate_service_account))
    error_message = "impersonate_service_account must be null or a valid service-account email; use literal null to omit it."
  }
}

variable "enable_required_apis" {
  description = "Enable APIs required by selected features."
  type        = bool
  default     = true
}

variable "create_vpc" {
  description = "Create a VPC. Set false to use existing_network."
  type        = bool
  default     = true
}

variable "existing_network" {
  description = "Existing VPC self-link or name when create_vpc is false."
  type        = string
  default     = null
  validation {
    condition     = var.existing_network == null || length(trimspace(var.existing_network)) > 0
    error_message = "existing_network must be null or a non-empty network name/self-link; use literal null to omit it."
  }
}

variable "network_project_id" {
  description = "Project that owns the VPC, subnets, routers, NAT, and firewall rules. Defaults to project_id or is inferred from an existing network self-link."
  type        = string
  default     = null
  validation {
    condition     = var.network_project_id == null || can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.network_project_id))
    error_message = "network_project_id must be null or a valid GCP project ID; use literal null to omit it."
  }
}

variable "routing_mode" {
  description = "VPC dynamic routing mode."
  type        = string
  default     = "REGIONAL"
  validation {
    condition     = contains(["REGIONAL", "GLOBAL"], var.routing_mode)
    error_message = "routing_mode must be REGIONAL or GLOBAL."
  }
}

variable "subnets" {
  description = "Regional private subnet definitions. Existing-network mode may reuse subnets by setting create=false and existing_self_link."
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
  description = "Create Cloud Router and Cloud NAT for private subnet egress."
  type        = bool
  default     = true
}

variable "nat_min_ports_per_vm" {
  description = "Minimum Cloud NAT ports per VM."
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
  description = "Allow direct administrative ingress to tagged instances."
  type        = bool
  default     = false
}

variable "admin_source_cidrs" {
  description = "Trusted IPv4 CIDRs for administrative ingress. Never defaults to the internet."
  type        = list(string)
  default     = []
  validation {
    condition     = alltrue([for cidr in var.admin_source_cidrs : can(cidrhost(cidr, 0)) && cidr != "0.0.0.0/0"])
    error_message = "admin_source_cidrs must contain valid restricted CIDRs; 0.0.0.0/0 is prohibited."
  }
}

variable "admin_ports" {
  description = "TCP ports exposed by the optional admin firewall rule."
  type        = list(number)
  default     = [22]
  validation {
    condition     = alltrue([for port in var.admin_ports : port >= 1 && port <= 65535])
    error_message = "admin_ports values must be between 1 and 65535."
  }
}

variable "enable_internal_ingress" {
  description = "Allow internal traffic between configured subnet CIDRs."
  type        = bool
  default     = true
}

variable "enable_iap_ssh" {
  description = "Allow SSH from Google IAP TCP forwarding addresses to admin-tagged instances."
  type        = bool
  default     = true
}

variable "enable_bastion" {
  description = "Create an optional private administration VM."
  type        = bool
  default     = false
}

variable "bastion_subnet_key" {
  description = "Key in subnets used by the bastion."
  type        = string
  default     = "services"
}

variable "bastion_machine_type" {
  description = "Machine type for the bastion."
  type        = string
  default     = "e2-small"
}

variable "bastion_zone" {
  description = "Zone for the bastion. Defaults to <region>-b."
  type        = string
  default     = null
}

variable "bastion_assign_public_ip" {
  description = "Assign a public IP to the bastion. Prefer IAP with the default false."
  type        = bool
  default     = false
}

variable "enable_os_login" {
  description = "Enable OS Login on the bastion."
  type        = bool
  default     = true
}

variable "bastion_ssh_users" {
  description = "IAM members granted OS Login access when the bastion is enabled."
  type        = set(string)
  default     = []
  validation {
    condition     = alltrue([for member in var.bastion_ssh_users : can(regex("^(user|group|serviceAccount):", member))])
    error_message = "bastion_ssh_users must use IAM member syntax."
  }
}

variable "create_service_account" {
  description = "Create the downstream CSK/CCF service account."
  type        = bool
  default     = true
}

variable "service_account_id" {
  description = "Optional explicit account ID override. Defaults to a deterministic name derived from prefix."
  type        = string
  default     = null
  validation {
    condition     = var.service_account_id == null || can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.service_account_id))
    error_message = "service_account_id must satisfy GCP service account ID syntax."
  }
}

variable "existing_service_account_email" {
  description = "Existing service account email when create_service_account is false."
  type        = string
  default     = null
  validation {
    condition     = var.existing_service_account_email == null || can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]@[a-z][a-z0-9-]{4,28}[a-z0-9]\\.iam\\.gserviceaccount\\.com$", var.existing_service_account_email))
    error_message = "existing_service_account_email must be null or a valid service-account email; use literal null to omit it."
  }
}

variable "service_account_project_roles" {
  description = "Explicit project roles granted to the downstream service account. Empty by default because no authoritative public CCF GCP role contract is available."
  type        = set(string)
  default     = []
  validation {
    condition     = alltrue([for role in var.service_account_project_roles : startswith(role, "roles/") || startswith(role, "projects/") || startswith(role, "organizations/")])
    error_message = "service_account_project_roles must contain valid IAM role names."
  }
}

variable "create_service_account_key" {
  description = "Create a JSON service-account key for operational handoff. Defaults on for parity; disable for the recommended production WIF/no-key posture."
  type        = bool
  default     = true
}

variable "workload_identity_principals" {
  description = "Principal/principalSet members allowed to impersonate the downstream service account."
  type        = set(string)
  default     = []
  validation {
    condition     = alltrue([for member in var.workload_identity_principals : startswith(member, "principal://") || startswith(member, "principalSet://")])
    error_message = "workload_identity_principals must be principal:// or principalSet:// IAM members."
  }
}

variable "enable_storage" {
  description = "Create a regional GCS bucket for downstream artifacts."
  type        = bool
  default     = false
}

variable "storage_bucket_name" {
  description = "Globally unique bucket name. Defaults to <project_id>-<prefix>-artifacts."
  type        = string
  default     = null
  validation {
    condition = (
      var.storage_bucket_name == null ||
      can(regex("^[a-z0-9][a-z0-9._-]{1,61}[a-z0-9]$", var.storage_bucket_name))
    )
    error_message = "storage_bucket_name must be a valid 3-63 character GCS bucket name."
  }
}

variable "storage_force_destroy" {
  description = "Allow Terraform to delete a non-empty bucket."
  type        = bool
  default     = false
}

variable "storage_retention_days" {
  description = "Optional bucket retention in days."
  type        = number
  default     = null
  validation {
    condition     = var.storage_retention_days == null || var.storage_retention_days >= 1
    error_message = "storage_retention_days must be null or at least 1."
  }
}

variable "dns_zones" {
  description = "Optional Cloud DNS public or private managed zones."
  type = map(object({
    dns_name           = string
    visibility         = optional(string, "private")
    description        = optional(string)
    network_self_links = optional(list(string), [])
    force_destroy      = optional(bool, false)
    enable_dnssec      = optional(bool, true)
    labels             = optional(map(string), {})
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
}

variable "write_artifacts" {
  description = "Write non-secret prerequisites.json and cost-assumptions.md files locally."
  type        = bool
  default     = true
}

variable "artifacts_directory" {
  description = "Local directory for generated non-secret artifacts."
  type        = string
  default     = "generated"
}

variable "write_local_credential_bundle" {
  description = "Write generated GCP service-account key material to a mode-0600 local bundle. Defaults on for operational parity; disable with key creation for recommended production WIF."
  type        = bool
  default     = true
}

variable "credential_bundle_filename" {
  description = "Optional deterministic filename for the sensitive local credential bundle. Defaults to <prefix>-gcp-credentials.json."
  type        = string
  default     = null
  validation {
    condition = (
      var.credential_bundle_filename == null ||
      can(regex("^[A-Za-z0-9][A-Za-z0-9._-]*\\.json$", var.credential_bundle_filename))
    )
    error_message = "credential_bundle_filename must be a basename ending in .json; directory traversal is not allowed."
  }
}

variable "enable_hosted_ccf_registration" {
  description = "Enable hosted/managed CCF credential registration preparation. Default is intentionally off."
  type        = bool
  default     = false
}

variable "ccf_registration_mode" {
  description = "manual writes no secrets and performs no API call; script invokes an externally supplied verified transport."
  type        = string
  default     = "manual"
  validation {
    condition     = contains(["manual", "script"], var.ccf_registration_mode)
    error_message = "ccf_registration_mode must be manual or script."
  }
}

variable "ccf_base_url" {
  description = "Hosted CCF base URL."
  type        = string
  default     = null
  validation {
    condition     = var.ccf_base_url == null || can(regex("^https://[^[:space:]]+$", var.ccf_base_url))
    error_message = "ccf_base_url must be null or a non-empty HTTPS URL; use literal null to omit it."
  }
}

variable "ccf_domain" {
  description = "Hosted CCF domain."
  type        = string
  default     = null
  validation {
    condition     = var.ccf_domain == null || length(trimspace(var.ccf_domain)) > 0
    error_message = "ccf_domain must be null or non-empty; use literal null to omit it."
  }
}

variable "ccf_organization" {
  description = "Hosted CCF organization."
  type        = string
  default     = null
  validation {
    condition     = var.ccf_organization == null || length(trimspace(var.ccf_organization)) > 0
    error_message = "ccf_organization must be null or non-empty; use literal null to omit it."
  }
}

variable "ccf_robot_access_key" {
  description = "Hosted CCF robot access key."
  type        = string
  sensitive   = true
  default     = null
  validation {
    condition     = var.ccf_robot_access_key == null || length(trimspace(var.ccf_robot_access_key)) > 0
    error_message = "ccf_robot_access_key must be null or non-empty; use literal null to omit it."
  }
}

variable "ccf_robot_secret_key" {
  description = "Hosted CCF robot secret key."
  type        = string
  sensitive   = true
  default     = null
  validation {
    condition     = var.ccf_robot_secret_key == null || length(trimspace(var.ccf_robot_secret_key)) > 0
    error_message = "ccf_robot_secret_key must be null or non-empty; use literal null to omit it."
  }
}

variable "ccf_cloud_credential_name" {
  description = "Name assigned to the hosted CCF GCP cloud credential."
  type        = string
  default     = null
  validation {
    condition     = var.ccf_cloud_credential_name == null || length(trimspace(var.ccf_cloud_credential_name)) > 0
    error_message = "ccf_cloud_credential_name must be null or non-empty; use literal null to omit it."
  }
}

variable "ccf_gcp_service_account_key_json" {
  description = "Optional GCP service-account key JSON supplied to a verified CCF transport. Prefer workload identity."
  type        = string
  sensitive   = true
  default     = null
  validation {
    condition     = var.ccf_gcp_service_account_key_json == null || can(jsondecode(var.ccf_gcp_service_account_key_json))
    error_message = "ccf_gcp_service_account_key_json must be null or valid non-empty JSON; use literal null to omit it."
  }
}

variable "ccf_gcp_workload_identity" {
  description = "Optional workload identity configuration supplied to a verified CCF transport."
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
  description = "Absolute or module-relative path to an externally supplied executable implementing the verified CCF API contract."
  type        = string
  default     = null
  validation {
    condition     = var.ccf_transport_script == null || length(trimspace(var.ccf_transport_script)) > 0
    error_message = "ccf_transport_script must be null or non-empty; use literal null to omit it."
  }
}

variable "ccf_api_path" {
  description = "Verified CCF credential API path passed to the external transport."
  type        = string
  default     = null
  validation {
    condition     = var.ccf_api_path == null || startswith(var.ccf_api_path, "/")
    error_message = "ccf_api_path must be null or an absolute API path beginning with /; use literal null to omit it."
  }
}

variable "ccf_payload_template_path" {
  description = "Path to an externally maintained payload template matching the verified CCF contract."
  type        = string
  default     = null
  validation {
    condition     = var.ccf_payload_template_path == null || length(trimspace(var.ccf_payload_template_path)) > 0
    error_message = "ccf_payload_template_path must be null or non-empty; use literal null to omit it."
  }
}
