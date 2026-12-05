mock_provider "google" {
  mock_data "google_dns_managed_zone" {
    defaults = {
      name       = "example-com"
      dns_name   = "example.com."
      visibility = "public"
      project    = "parent-project"
    }
  }
  mock_resource "google_dns_managed_zone" {
    defaults = {
      name_servers = ["ns1.example.net.", "ns2.example.net."]
    }
  }
}
mock_provider "local" {}
mock_provider "aws" {
  mock_data "aws_route53_zone" {
    defaults = {
      zone_id      = "Z123456"
      name         = "example.com."
      private_zone = false
    }
  }
}

variables {
  project_id                    = "example-csk-project"
  dns_base_domain               = "example.com"
  parent_dns_zone_name          = "example.com"
  route53_access_key_id         = "test-key"
  route53_secret_access_key     = "test-secret"
  write_artifacts               = false
  create_service_account_key    = false
  write_local_credential_bundle = false
}

run "route53_default" {
  command = apply
  assert {
    condition = (
      length(aws_route53_record.delegation) == 1 &&
      aws_route53_record.delegation[0].name == "cldr-csk.example.com." &&
      aws_route53_record.delegation[0].zone_id == "Z123456" &&
      toset(aws_route53_record.delegation[0].records) == toset(["ns1.example.net.", "ns2.example.net."]) &&
      !aws_route53_record.delegation[0].allow_overwrite &&
      length(google_dns_record_set.ccf_parent_delegation) == 0
    )
    error_message = "Default delegation must create only the child NS record in the selected public Route 53 zone without overwriting."
  }
}

run "credentials_required" {
  command = plan
  variables {
    route53_access_key_id     = ""
    route53_secret_access_key = ""
  }
  expect_failures = [var.route53_access_key_id, var.route53_secret_access_key]
}

run "parent_name_required" {
  command = plan
  variables {
    parent_dns_zone_name = ""
  }
  expect_failures = [var.parent_dns_zone_name]
}

run "unrelated_route53_parent_rejected" {
  command = plan
  variables {
    dns_base_domain = "other.example"
  }
  expect_failures = [aws_route53_record.delegation]
}

run "same_route53_parent_rejected" {
  command = plan
  variables {
    parent_dns_zone_name = "cldr-csk.example.com"
  }
  expect_failures = [aws_route53_record.delegation]
}

run "invalid_provider_rejected" {
  command = plan
  variables {
    parent_dns_provider = "other"
  }
  expect_failures = [var.parent_dns_provider]
}

run "public_zone_required" {
  command = plan
  variables {
    enable_ccf_public_dns = false
  }
  expect_failures = [var.create_parent_dns_delegation]
}

run "google_parent" {
  command = apply
  variables {
    parent_dns_provider                 = "google"
    parent_dns_managed_zone             = "example-com"
    parent_dns_project_id               = "parent-project"
    confirm_no_existing_parent_ns_or_ds = true
    route53_access_key_id               = ""
    route53_secret_access_key           = ""
  }
  assert {
    condition = (
      length(aws_route53_record.delegation) == 0 &&
      google_dns_record_set.ccf_parent_delegation[0].managed_zone == "example-com" &&
      google_dns_record_set.ccf_parent_delegation[0].project == "parent-project" &&
      google_dns_record_set.ccf_parent_delegation[0].name == "cldr-csk.example.com." &&
      toset(google_dns_record_set.ccf_parent_delegation[0].rrdatas) == toset(["ns1.example.net.", "ns2.example.net."])
    )
    error_message = "Google delegation must publish the public child name servers in the selected parent."
  }
}

run "google_requires_inspection" {
  command = plan
  variables {
    parent_dns_provider     = "google"
    parent_dns_managed_zone = "example-com"
  }
  expect_failures = [var.confirm_no_existing_parent_ns_or_ds]
}

run "google_rejects_private_parent" {
  command = plan
  variables {
    parent_dns_provider                 = "google"
    parent_dns_managed_zone             = "example-com"
    confirm_no_existing_parent_ns_or_ds = true
  }

  override_data {
    target = data.google_dns_managed_zone.parent[0]
    values = {
      name       = "example-com"
      dns_name   = "example.com."
      visibility = "private"
      project    = "parent-project"
    }
  }
  expect_failures = [google_dns_record_set.ccf_parent_delegation]
}

run "google_rejects_unrelated_parent" {
  command = plan
  variables {
    parent_dns_provider                 = "google"
    parent_dns_managed_zone             = "example-com"
    confirm_no_existing_parent_ns_or_ds = true
    dns_base_domain                     = "other.example"
  }
  expect_failures = [google_dns_record_set.ccf_parent_delegation]
}
