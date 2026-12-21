resource "google_project" "this" {
  count = var.create_project ? 1 : 0

  project_id          = var.project_id
  name                = coalesce(var.project_name, var.project_id)
  billing_account     = var.billing_account
  org_id              = var.organization_id
  folder_id           = var.folder_id
  auto_create_network = false
  labels              = local.common_labels
}

resource "google_project_service" "required" {
  for_each = var.enable_required_apis ? local.required_services : toset([])

  project            = var.project_id
  service            = each.value
  disable_on_destroy = false

  depends_on = [google_project.this]
}

resource "google_project_service" "dns_parent" {
  for_each = var.enable_required_apis ? local.dns_parent_projects : toset([])

  project            = each.value
  service            = "dns.googleapis.com"
  disable_on_destroy = false
}

module "network" {
  source = "./modules/network"

  project_id                    = var.project_id
  region                        = var.region
  prefix                        = var.prefix
  labels                        = local.common_labels
  create_vpc                    = var.create_vpc
  existing_network              = var.existing_network
  network_project_id            = var.network_project_id
  routing_mode                  = var.routing_mode
  subnets                       = var.subnets
  enable_cloud_nat              = var.enable_cloud_nat
  nat_min_ports_per_vm          = var.nat_min_ports_per_vm
  enable_internal_ingress       = var.enable_internal_ingress
  enable_admin_ingress          = var.enable_admin_ingress
  admin_source_cidrs            = var.admin_source_cidrs
  admin_ports                   = var.admin_ports
  enable_targeted_ingress       = var.enable_targeted_ingress
  targeted_ingress_source_cidrs = var.targeted_ingress_source_cidrs
  targeted_ingress_target_tags  = var.targeted_ingress_target_tags
  enable_iap_ssh                = var.enable_iap_ssh
  enable_bastion                = var.enable_bastion
  bastion_http01_enabled        = var.bastion_http01_enabled
  bastion_enable_http           = var.bastion_enable_http
  enable_bastion_bootstrap      = var.enable_bastion_bootstrap
  bastion_subnet_key            = var.bastion_subnet_key
  bastion_machine_type          = var.bastion_machine_type
  bastion_zone                  = coalesce(var.bastion_zone, "${var.region}-b")
  bastion_assign_public_ip      = var.bastion_assign_public_ip
  bastion_use_static_ip         = var.bastion_use_static_ip
  bastion_static_ip_name        = var.bastion_static_ip_name
  enable_os_login               = var.enable_os_login
  bastion_ssh_users             = var.bastion_ssh_users
  bastion_ssh_username          = var.bastion_ssh_username
  bastion_ssh_public_key        = local.bastion_public_key

  depends_on = [google_project_service.required, terraform_data.targeted_ingress_configuration, terraform_data.network_configuration, local_sensitive_file.bastion_key]
}

resource "terraform_data" "targeted_ingress_configuration" {
  input = var.enable_targeted_ingress

  lifecycle {
    precondition {
      condition     = !var.enable_targeted_ingress || (length(var.targeted_ingress_source_cidrs) > 0 && (length(var.targeted_ingress_target_tags) > 0 || var.enable_bastion || var.enable_filestore))
      error_message = "enable_targeted_ingress requires source CIDRs and at least one target: explicit VM tags, an enabled bastion, or enabled Filestore."
    }
  }
}

module "identity" {
  source = "./modules/identity"

  project_id                     = var.project_id
  prefix                         = var.prefix
  create_service_account         = var.create_service_account
  service_account_id             = local.effective_service_account_id
  existing_service_account_email = var.existing_service_account_email
  project_roles                  = var.service_account_project_roles
  create_service_account_key     = var.create_service_account_key
  workload_identity_principals   = var.workload_identity_principals

  depends_on = [
    google_project_service.required,
    terraform_data.identity_configuration,
  ]
}

module "storage" {
  source = "./modules/storage"
  count  = var.enable_storage ? 1 : 0

  project_id      = var.project_id
  region          = var.region
  prefix          = var.prefix
  labels          = local.common_labels
  bucket_name     = var.storage_bucket_name
  force_destroy   = var.storage_force_destroy
  retention_days  = var.storage_retention_days
  service_account = module.identity.service_account_email

  depends_on = [google_project_service.required]
}

module "filestore" {
  source = "./modules/filestore"
  count  = var.enable_filestore ? 1 : 0

  project_id   = var.project_id
  prefix       = var.prefix
  location     = coalesce(var.filestore_location, "${var.region}-b")
  tier         = var.filestore_tier
  connect_mode = var.filestore_connect_mode
  capacity_gb  = var.filestore_capacity_gb
  network      = module.network.network_self_link
  allowed_cidrs = distinct(concat(
    module.network.internal_source_cidrs,
    tolist(var.filestore_allowed_cidrs),
    var.enable_targeted_ingress ? var.targeted_ingress_source_cidrs : []
  ))
  labels = local.common_labels

  depends_on = [
    google_project_service.required,
    terraform_data.filestore_configuration,
  ]
}

module "dns" {
  source   = "./modules/dns"
  for_each = var.dns_zones

  project_id         = var.project_id
  name               = "${var.prefix}-${each.key}"
  dns_name           = each.value.dns_name
  visibility         = each.value.visibility
  description        = each.value.description
  network_self_links = length(each.value.network_self_links) > 0 ? each.value.network_self_links : [module.network.network_self_link]
  force_destroy      = each.value.force_destroy
  enable_dnssec      = each.value.enable_dnssec
  labels             = merge(each.value.labels, local.common_labels)
  parent_zone_name   = each.value.parent_zone_name
  parent_project_id  = each.value.parent_project_id

  depends_on = [
    google_project_service.required,
    google_project_service.dns_parent,
  ]
}

resource "terraform_data" "ccf_dns_configuration" {
  input = local.ccf_dns_name

  lifecycle {
    precondition {
      condition = var.route53_parent_zone_domain == "" || var.parent_dns_zone_name == "" ? true : (
        lower(trimsuffix(var.route53_parent_zone_domain, ".")) == lower(trimsuffix(var.parent_dns_zone_name, "."))
      )
      error_message = "route53_parent_zone_domain and its legacy alias parent_dns_zone_name must match when both are set."
    }
    precondition {
      condition     = length(local.ccf_dns_visibilities) == 0 || local.ccf_dns_base_domain != null
      error_message = "Set ccf_dns_base_domain when either CCF DNS zone is enabled, or disable both CCF DNS flags."
    }
    precondition {
      condition     = local.ccf_dns_name == null ? true : length(local.ccf_dns_name) <= 254
      error_message = "The complete CCF DNS name must be at most 253 characters excluding its trailing dot."
    }
    precondition {
      condition     = alltrue([for visibility in keys(local.ccf_dns_visibilities) : !contains(keys(var.dns_zones), "ccf-${visibility}")])
      error_message = "Additional dns_zones keys ccf-public and ccf-private are reserved while their corresponding CCF zones are enabled."
    }
    precondition {
      condition     = !var.enable_ccf_managed_certificate || (local.ccf_certificate_domain != null && try(length(local.ccf_certificate_domain) <= 218, false))
      error_message = "The CCF apex must be at most 218 characters for its wildcard to fit the 220-character per-project DNS authorization limit."
    }
  }
}

module "ccf_dns" {
  source   = "./modules/dns"
  for_each = local.ccf_dns_visibilities

  project_id         = var.project_id
  name               = "${var.prefix}-ccf-${each.key}"
  dns_name           = local.ccf_dns_name
  visibility         = each.value
  description        = "Cloudera CCF ${each.value} zone"
  network_self_links = each.value == "private" ? [module.network.network_self_link] : []
  force_destroy      = false
  enable_dnssec      = false
  labels             = local.common_labels
  parent_zone_name   = null
  parent_project_id  = null

  depends_on = [google_project_service.required, terraform_data.ccf_dns_configuration]
}

resource "google_certificate_manager_dns_authorization" "ccf" {
  count = var.enable_ccf_managed_certificate ? 1 : 0

  project  = var.project_id
  location = "global"
  name     = "${var.prefix}-ccf-dns-auth"
  domain   = local.ccf_certificate_domain
  type     = "PER_PROJECT_RECORD"
  labels   = local.common_labels

  depends_on = [google_project_service.required, terraform_data.ccf_dns_configuration]
}

resource "google_certificate_manager_certificate" "ccf" {
  count = var.enable_ccf_managed_certificate && var.ccf_certificate_dns_ready ? 1 : 0

  project  = var.project_id
  location = "global"
  name     = "${var.prefix}-ccf-cert"
  scope    = "DEFAULT"
  labels   = local.common_labels
  managed {
    domains            = local.ccf_certificate_domain == null ? [] : [local.ccf_certificate_domain, "*.${local.ccf_certificate_domain}"]
    dns_authorizations = [google_certificate_manager_dns_authorization.ccf[0].id]
  }
}

module "hosted_ccf_registration" {
  source = "./modules/hosted-ccf-registration"
  count  = var.enable_hosted_ccf_registration ? 1 : 0

  mode                         = var.ccf_registration_mode
  base_url                     = var.ccf_base_url
  domain                       = var.ccf_domain
  organization                 = var.ccf_organization
  robot_access_key             = var.ccf_robot_access_key
  robot_secret_key             = var.ccf_robot_secret_key
  cloud_credential_name        = var.ccf_cloud_credential_name
  gcp_project_id               = var.project_id
  gcp_service_account_email    = module.identity.service_account_email
  gcp_service_account_key_json = var.ccf_gcp_service_account_key_json
  gcp_workload_identity        = var.ccf_gcp_workload_identity
  transport_script             = var.ccf_transport_script
  api_path                     = var.ccf_api_path
  payload_template_path        = var.ccf_payload_template_path
}

check "project_creation_inputs" {
  assert {
    condition     = !var.create_project || var.billing_account != null
    error_message = "billing_account is required when create_project is true."
  }
  assert {
    condition     = !var.create_project || (var.organization_id != null) != (var.folder_id != null)
    error_message = "Exactly one of organization_id or folder_id is required when creating a project."
  }
}

check "network_mode" {
  assert {
    condition     = var.create_vpc != (var.existing_network != null)
    error_message = "Set existing_network only when create_vpc is false."
  }
}

resource "terraform_data" "network_configuration" {
  lifecycle {
    precondition {
      condition     = !var.enable_admin_ingress || length(var.admin_source_cidrs) > 0
      error_message = "Set restricted admin_source_cidrs when enable_admin_ingress is true, or disable direct ingress."
    }
    precondition {
      condition     = !var.enable_bastion || contains(keys(var.subnets), var.bastion_subnet_key)
      error_message = "bastion_subnet_key must identify a configured subnet when the bastion is enabled."
    }
    precondition {
      condition     = !var.enable_bastion || !var.enable_os_login || var.bastion_ssh_private_key_file == null
      error_message = "bastion_ssh_private_key_file cannot be used with OS Login; select instance-metadata SSH or remove the key override."
    }
  }
}

resource "terraform_data" "identity_configuration" {
  input = {
    create_service_account      = var.create_service_account
    create_service_account_key  = var.create_service_account_key
    write_local_credential_file = var.write_local_credential_bundle
  }

  lifecycle {
    precondition {
      condition     = var.create_service_account != (var.existing_service_account_email != null)
      error_message = "Set existing_service_account_email only when create_service_account is false."
    }
    precondition {
      condition     = !var.create_service_account_key || var.create_service_account
      error_message = "create_service_account_key requires create_service_account."
    }
    precondition {
      condition     = !var.write_local_credential_bundle || (var.create_service_account && var.create_service_account_key)
      error_message = "write_local_credential_bundle requires create_service_account=true and create_service_account_key=true."
    }
  }
}

resource "terraform_data" "filestore_configuration" {
  count = var.enable_filestore ? 1 : 0

  input = {
    tier        = var.filestore_tier
    capacity_gb = var.filestore_capacity_gb
  }

  lifecycle {
    precondition {
      condition     = var.filestore_tier != "BASIC_SSD" || var.filestore_capacity_gb >= 2560
      error_message = "BASIC_SSD Filestore requires filestore_capacity_gb of at least 2560."
    }
    precondition {
      condition     = module.network.network_project_id == var.project_id || var.filestore_connect_mode == "PRIVATE_SERVICE_ACCESS"
      error_message = "Filestore in a service project using a Shared VPC requires PRIVATE_SERVICE_ACCESS and a host-managed private services access connection."
    }
    precondition {
      condition     = length(module.network.internal_source_cidrs) > 0
      error_message = "Filestore requires at least one configured subnet CIDR for NFS access."
    }
  }
}

check "hosted_ccf_inputs" {
  assert {
    condition = !var.enable_hosted_ccf_registration || alltrue([
      var.ccf_base_url != null,
      var.ccf_domain != null,
      var.ccf_organization != null,
      nonsensitive(var.ccf_robot_access_key != null),
      nonsensitive(var.ccf_robot_secret_key != null),
      var.ccf_cloud_credential_name != null,
    ])
    error_message = "Hosted CCF registration requires base URL, domain, organization, robot credentials, and cloud credential name."
  }
  assert {
    condition     = !var.enable_hosted_ccf_registration || nonsensitive((var.ccf_gcp_service_account_key_json != null) != (var.ccf_gcp_workload_identity != null))
    error_message = "Hosted CCF registration requires exactly one GCP credential form: service-account key JSON or workload identity."
  }
  assert {
    condition = !var.enable_hosted_ccf_registration || var.ccf_registration_mode != "script" || alltrue([
      var.ccf_transport_script != null,
      var.ccf_api_path != null,
      var.ccf_payload_template_path != null,
    ])
    error_message = "Script mode requires transport_script, api_path, and payload_template_path from a verified CCF contract."
  }
}
