mock_provider "google" {}
mock_provider "local" {}
mock_provider "tls" {}

variables {
  project_id                    = "example-csk-project"
  dns_base_domain               = "example.com"
  create_parent_dns_delegation  = false
  write_artifacts               = false
  write_local_credential_bundle = false
  enable_admin_ingress          = false
}

run "defaults_are_disabled" {
  command = plan
  assert {
    condition     = !var.bastion_http01_enabled && !var.bastion_enable_http
    error_message = "Bastion HTTP inputs must be disabled by default."
  }
}

run "reject_http01_without_public_address" {
  command = plan
  variables {
    bastion_http01_enabled   = true
    bastion_assign_public_ip = false
  }
  expect_failures = [var.bastion_http01_enabled]
}

run "reject_http01_without_bastion" {
  command = plan
  variables {
    enable_bastion         = false
    bastion_http01_enabled = true
  }
  expect_failures = [var.bastion_http01_enabled]
}

run "reject_trusted_http_without_sources" {
  command = plan
  variables {
    bastion_enable_http = true
  }
  expect_failures = [var.admin_source_cidrs]
}

run "reject_trusted_http_without_bastion" {
  command = plan
  variables {
    enable_bastion      = false
    bastion_enable_http = true
    admin_source_cidrs  = ["192.0.2.0/24"]
  }
  expect_failures = [var.bastion_enable_http]
}

run "reject_mixed_admin_address_families" {
  command = plan
  variables {
    enable_admin_ingress = true
    admin_source_cidrs   = ["192.0.2.0/24", "2001:db8::/32"]
  }
  expect_failures = [var.admin_source_cidrs]
}

run "accept_restricted_ipv6_admin_cidr" {
  command = plan
  variables {
    enable_admin_ingress = true
    admin_source_cidrs   = ["2001:db8::/32"]
  }
  assert {
    condition     = contains(module.network.firewall_rule_names, "cldr-csk-allow-admin")
    error_message = "Restricted IPv6 sources must be accepted without asserting IPv6 connectivity."
  }
}

run "reject_noncanonical_ipv6_zero_prefix" {
  command = plan
  variables {
    enable_admin_ingress = true
    admin_source_cidrs   = ["2001:db8::1/0"]
  }
  expect_failures = [var.admin_source_cidrs]
}

run "trusted_http_rejects_stale_unrestricted_cidr" {
  command = plan
  variables {
    enable_admin_ingress = false
    bastion_enable_http  = true
    admin_source_cidrs   = ["0.0.0.0/0"]
  }
  expect_failures = [var.admin_source_cidrs]
}

run "filestore_targeted_ingress_rejects_unrestricted_cidr" {
  command = plan
  variables {
    enable_bastion                = false
    enable_filestore              = true
    enable_targeted_ingress       = true
    targeted_ingress_source_cidrs = ["192.0.2.1/0"]
  }
  expect_failures = [var.targeted_ingress_source_cidrs]
}

run "inactive_ingress_allows_stale_ranges_without_exposure" {
  command = plan
  variables {
    enable_admin_ingress          = false
    bastion_enable_http           = false
    enable_targeted_ingress       = false
    admin_source_cidrs            = ["192.0.2.1/0", "2001:db8::1/0"]
    targeted_ingress_source_cidrs = ["192.0.2.1/0"]
    enable_filestore              = true
  }
  assert {
    condition = (
      output.network.targeted_ingress == null &&
      output.network.bastion_targeted_ingress == null &&
      !contains(module.filestore[0].nfs_allowed_cidrs, "192.0.2.1/0")
    )
    error_message = "Inactive ingress ranges must not reach firewall rules or Filestore exports."
  }
}
