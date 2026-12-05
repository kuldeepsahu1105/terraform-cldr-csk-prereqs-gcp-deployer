data "aws_route53_zone" "parent" {
  count = var.create_parent_dns_delegation && var.parent_dns_provider == "route53" ? 1 : 0

  name         = local.route53_parent_zone_domain
  private_zone = false
}

resource "aws_route53_record" "delegation" {
  count = var.create_parent_dns_delegation && var.parent_dns_provider == "route53" ? 1 : 0

  zone_id         = data.aws_route53_zone.parent[0].zone_id
  name            = local.ccf_dns_name
  type            = "NS"
  ttl             = 300
  records         = try(module.ccf_dns["public"].name_servers, [])
  allow_overwrite = false

  lifecycle {
    precondition {
      condition = local.ccf_dns_name == null ? false : (
        !data.aws_route53_zone.parent[0].private_zone &&
        endswith(lower(trimsuffix(local.ccf_dns_name, ".")), ".${lower(trimsuffix(data.aws_route53_zone.parent[0].name, "."))}")
      )
      error_message = "The public child zone must be strictly below the selected public Route 53 parent zone."
    }
  }
}

data "google_dns_managed_zone" "parent" {
  count = var.create_parent_dns_delegation && var.parent_dns_provider == "google" ? 1 : 0

  name    = var.parent_dns_managed_zone
  project = var.parent_dns_project_id != "" ? var.parent_dns_project_id : var.project_id
}

resource "google_dns_record_set" "ccf_parent_delegation" {
  count = var.create_parent_dns_delegation && var.parent_dns_provider == "google" ? 1 : 0

  project      = data.google_dns_managed_zone.parent[0].project
  managed_zone = data.google_dns_managed_zone.parent[0].name
  name         = local.ccf_dns_name
  type         = "NS"
  ttl          = 300
  rrdatas      = try(module.ccf_dns["public"].name_servers, [])

  lifecycle {
    precondition {
      condition = local.ccf_dns_name == null ? false : (
        data.google_dns_managed_zone.parent[0].visibility == "public" &&
        endswith(lower(trimsuffix(local.ccf_dns_name, ".")), ".${lower(trimsuffix(data.google_dns_managed_zone.parent[0].dns_name, "."))}")
      )
      error_message = "The public child zone must be strictly below the selected public Cloud DNS parent zone."
    }
  }
}
