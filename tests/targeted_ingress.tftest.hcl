mock_provider "google" {}
mock_provider "local" {}

variables {
  project_id                    = "example-csk-project"
  dns_base_domain               = "example.com"
  write_artifacts               = false
  create_service_account_key    = false
  write_local_credential_bundle = false
}

run "disabled_by_default" {
  command = plan

  assert {
    condition     = output.network.targeted_ingress == null
    error_message = "All-protocol ingress must be disabled by default."
  }
}

run "explicit_tagged_ingress" {
  command = apply

  variables {
    enable_targeted_ingress       = true
    targeted_ingress_source_cidrs = ["192.0.2.0/24", "198.51.100.0/24"]
    targeted_ingress_target_tags  = ["approved-ccf-ingress"]
  }

  assert {
    condition     = toset(output.network.targeted_ingress.source_ranges) == toset(["192.0.2.0/24", "198.51.100.0/24"]) && toset(output.network.targeted_ingress.target_tags) == toset(["approved-ccf-ingress"])
    error_message = "Ingress must use only the operator-supplied source CIDRs and VM tags."
  }

  assert {
    condition     = length(output.network.targeted_ingress.allow) == 1 && one(output.network.targeted_ingress.allow).protocol == "all" && one(output.network.targeted_ingress.allow).ports == null
    error_message = "The selected VMs must allow all IP protocols and ports."
  }
}

run "missing_selector" {
  command = plan
  variables {
    enable_targeted_ingress       = true
    targeted_ingress_source_cidrs = ["192.0.2.0/24"]
  }
  expect_failures = [terraform_data.targeted_ingress_configuration]
}

run "missing_cidr" {
  command = plan
  variables {
    enable_targeted_ingress      = true
    targeted_ingress_target_tags = ["approved-ccf-ingress"]
  }
  expect_failures = [terraform_data.targeted_ingress_configuration]
}

run "reject_unrestricted" {
  command = plan
  variables {
    targeted_ingress_source_cidrs = ["0.0.0.0/0"]
  }
  expect_failures = [var.targeted_ingress_source_cidrs]
}

run "reject_bad_tag" {
  command = plan
  variables {
    targeted_ingress_target_tags = ["Invalid Tag"]
  }
  expect_failures = [var.targeted_ingress_target_tags]
}
