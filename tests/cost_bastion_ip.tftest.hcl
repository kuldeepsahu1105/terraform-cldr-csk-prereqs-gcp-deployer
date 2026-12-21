mock_provider "google" {}
mock_provider "local" {}
mock_provider "tls" {}

variables {
  project_id                    = "example-csk-project"
  dns_base_domain               = "example.com"
  create_parent_dns_delegation  = false
  write_artifacts               = false
  write_local_credential_bundle = false
  create_service_account_key    = false
  enable_admin_ingress          = false
  enable_storage                = false
  enable_filestore              = false
}

run "missing_rate_is_unavailable" {
  command = plan
  assert {
    condition     = strcontains(output.cost_assumptions_report, "1 configured in-use address(es) | Unavailable (no operator-verified rate supplied)")
    error_message = "An unknown public-IP rate must not be reported as zero."
  }
}

run "static_ip_is_counted_once" {
  command = plan
  variables { cost_bastion_public_ipv4_hourly_usd = 0.005 }
  assert {
    condition     = strcontains(output.cost_assumptions_report, "1 configured in-use address(es) | $3.65/month")
    error_message = "The managed static reservation and attached public IP must be counted once."
  }
  assert {
    condition     = strcontains(output.cost_assumptions_report, "operator rate: $0.005000/hour")
    error_message = "The report must show the operator's rate and modeling assumption."
  }
}

run "ephemeral_ip_is_also_counted" {
  command = plan
  variables {
    bastion_use_static_ip               = false
    cost_bastion_public_ipv4_hourly_usd = 0.005
  }
  assert {
    condition     = strcontains(output.cost_assumptions_report, "1 configured in-use address(es) | $3.65/month")
    error_message = "An in-use ephemeral public IP must also be included."
  }
}

run "private_bastion_has_no_public_ip_charge" {
  command = plan
  variables {
    bastion_assign_public_ip            = false
    cost_bastion_public_ipv4_hourly_usd = 0.005
  }
  assert {
    condition     = strcontains(output.cost_assumptions_report, "0 configured in-use address(es) | $0.00 (no bastion public IPv4 configured)")
    error_message = "A private bastion must not incur a bastion public IPv4 estimate."
  }
}

run "negative_rate_is_rejected" {
  command = plan
  variables { cost_bastion_public_ipv4_hourly_usd = -1 }
  expect_failures = [var.cost_bastion_public_ipv4_hourly_usd]
}

run "other_negative_rates_are_rejected" {
  command = plan
  variables {
    cost_bastion_compute_hourly_usd         = -1
    cost_bastion_boot_disk_gib_monthly_usd  = -1
    cost_filestore_capacity_gib_monthly_usd = -1
  }
  expect_failures = [
    var.cost_bastion_compute_hourly_usd,
    var.cost_bastion_boot_disk_gib_monthly_usd,
    var.cost_filestore_capacity_gib_monthly_usd,
  ]
}

run "modeled_components_are_not_a_total" {
  command = plan
  variables {
    enable_filestore                        = true
    cost_bastion_compute_hourly_usd         = 0.02
    cost_bastion_boot_disk_gib_monthly_usd  = 0.1
    cost_filestore_capacity_gib_monthly_usd = 0.2
  }
  assert {
    condition = (
      abs(output.modeled_costs.monthly_usd.bastion_compute - 14.6) < 0.000001 &&
      output.modeled_costs.monthly_usd.bastion_boot_disk == 2 &&
      abs(output.modeled_costs.monthly_usd.filestore_capacity - 204.8) < 0.000001 &&
      output.modeled_costs.monthly_usd.bastion_public_ipv4 == null &&
      output.modeled_costs.bastion_boot_disk_gib == 20 &&
      output.modeled_costs.filestore_capacity_gib == 1024
    )
    error_message = "Fixed component estimates must use explicit rates and leave the unknown IP cost unavailable."
  }
}

run "disabled_components_are_zero" {
  command = plan
  variables { enable_bastion = false }
  assert {
    condition = (
      output.modeled_costs.monthly_usd.bastion_compute == 0 &&
      output.modeled_costs.monthly_usd.bastion_boot_disk == 0 &&
      output.modeled_costs.monthly_usd.bastion_public_ipv4 == 0 &&
      output.modeled_costs.monthly_usd.filestore_capacity == 0
    )
    error_message = "Disabled modeled components must not be billed."
  }
}
