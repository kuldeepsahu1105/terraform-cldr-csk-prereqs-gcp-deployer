terraform {
  required_version = ">= 1.7.0, < 2.0.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region              = var.aws_region
  allowed_account_ids = [var.aws_account_id]
}

data "aws_route53_zone" "parent" {
  zone_id = var.parent_zone_id
}

data "aws_route53_zone" "public_parent" {
  name         = data.aws_route53_zone.parent.name
  private_zone = false
}

locals {
  parent_name = lower(trimsuffix(data.aws_route53_zone.parent.name, "."))
  child_name  = lower(trimsuffix(var.child_dns_name, "."))
}

resource "aws_route53_record" "delegation" {
  zone_id         = var.parent_zone_id
  name            = "${local.child_name}."
  type            = "NS"
  ttl             = 300
  records         = var.name_servers
  allow_overwrite = false

  lifecycle {
    precondition {
      condition     = data.aws_route53_zone.public_parent.zone_id == var.parent_zone_id
      error_message = "The selected parent hosted-zone ID must identify the matching public zone."
    }
    precondition {
      condition     = local.child_name != local.parent_name && endswith(local.child_name, ".${local.parent_name}")
      error_message = "child_dns_name must be a strict subdomain of the selected parent hosted zone."
    }
    precondition {
      condition     = var.confirm_no_existing_ns_or_ds
      error_message = "Inspect the parent for existing child NS and DS records and confirm neither exists before creating a delegation."
    }
  }
}

output "delegation" {
  description = "Route 53 delegation managed by this independent state."
  value = {
    parent_zone_id = var.parent_zone_id
    child_dns_name = aws_route53_record.delegation.name
    name_servers   = aws_route53_record.delegation.records
  }
}
