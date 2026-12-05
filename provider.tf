provider "google" {
  project                     = var.project_id
  region                      = var.region
  impersonate_service_account = var.impersonate_service_account
}

provider "aws" {
  region = var.route53_region
  # Nonempty sentinels prevent the provider from falling back to ambient credentials before validation.
  access_key = var.create_parent_dns_delegation && var.parent_dns_provider == "route53" ? (trimspace(var.route53_access_key_id) != "" ? var.route53_access_key_id : "missing-route53-access-key") : null
  secret_key = var.create_parent_dns_delegation && var.parent_dns_provider == "route53" ? (trimspace(var.route53_secret_access_key) != "" ? var.route53_secret_access_key : "missing-route53-secret-key") : null
  token      = var.create_parent_dns_delegation && var.parent_dns_provider == "route53" ? var.route53_session_token : null
}
