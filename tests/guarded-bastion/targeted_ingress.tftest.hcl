mock_provider "aws" {}
mock_provider "google" {
  mock_resource "google_compute_instance" {
    defaults = { network_interface = { access_config = { nat_ip = "192.0.2.4", network_tier = "PREMIUM" } } }
  }
}
mock_provider "local" {}
mock_provider "tls" {}

variables {
  project_id                    = "example-csk-project"
  dns_base_domain               = "example.com"
  create_parent_dns_delegation  = false
  write_artifacts               = false
  create_service_account_key    = false
  write_local_credential_bundle = false
  enable_admin_ingress          = false
  enable_bastion                = false
  enable_storage                = false
  enable_filestore              = false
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

run "filestore_not_expanded_when_disabled" {
  command = apply
  variables {
    enable_filestore              = true
    targeted_ingress_source_cidrs = ["192.0.2.0/24"]
  }
  assert {
    condition     = !contains(module.filestore[0].nfs_allowed_cidrs, "192.0.2.0/24") && output.network.bastion_targeted_ingress == null
    error_message = "Without opt-in no additional NFS export or bastion ingress may be created."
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
    enable_targeted_ingress       = true
    targeted_ingress_source_cidrs = ["0.0.0.0/0"]
    targeted_ingress_target_tags  = ["approved-ccf-ingress"]
  }
  expect_failures = [var.targeted_ingress_source_cidrs]
}

run "reject_noncanonical_unrestricted_targeted_ingress" {
  command = plan
  variables {
    enable_targeted_ingress       = true
    targeted_ingress_source_cidrs = ["192.0.2.1/0"]
    targeted_ingress_target_tags  = ["approved-ccf-ingress"]
  }
  expect_failures = [var.targeted_ingress_source_cidrs]
}

run "reject_unrestricted_filestore_clients" {
  command = plan
  variables {
    filestore_allowed_cidrs = ["0.0.0.0/0"]
  }
  expect_failures = [var.filestore_allowed_cidrs]
}

run "reject_noncanonical_unrestricted_filestore_clients" {
  command = plan
  variables {
    filestore_allowed_cidrs = ["192.0.2.1/0"]
  }
  expect_failures = [var.filestore_allowed_cidrs]
}

run "reject_bad_tag" {
  command = plan
  variables {
    targeted_ingress_target_tags = ["Invalid Tag"]
  }

  expect_failures = [var.targeted_ingress_target_tags]
}

run "managed_bastion_and_filestore" {
  command = apply
  variables {
    enable_targeted_ingress       = true
    enable_bastion                = true
    enable_filestore              = true
    targeted_ingress_source_cidrs = ["192.0.2.0/24"]
  }
  override_resource {
    target = module.network.google_service_account.bastion[0]
    values = {
      email = "example-bastion@example-csk-project.iam.gserviceaccount.com"
    }
  }
  assert {
    condition = (
      output.network.targeted_ingress == null &&
      toset(output.network.bastion_targeted_ingress.source_ranges) == toset(["192.0.2.0/24"]) &&
      toset(output.network.bastion_targeted_ingress.target_service_accounts) == toset(["example-bastion@example-csk-project.iam.gserviceaccount.com"])
    )
    error_message = "The managed bastion rule must target only its dedicated service account and selected CIDRs."
  }
  assert {
    condition     = contains(module.filestore[0].nfs_allowed_cidrs, "192.0.2.0/24")
    error_message = "The selected source CIDR must reach the managed Filestore NFS export policy."
  }
}
