mock_provider "aws" {}
mock_provider "google" {
  mock_resource "google_compute_instance" {
    defaults = { network_interface = { access_config = { nat_ip = "192.0.2.4", network_tier = "PREMIUM" } } }
  }
}
mock_provider "local" {}
mock_provider "tls" {}

variables {
  dns_base_domain              = "example.com"
  create_parent_dns_delegation = false
}

run "missing_required_inputs" {
  command = plan

  variables {
    project_id                    = "example-csk-project"
    write_artifacts               = false
    write_local_credential_bundle = false
    dns_base_domain               = null
  }

  expect_failures = [terraform_data.network_configuration, terraform_data.ccf_dns_configuration]
}

run "reject_unrestricted_ssh" {
  command = plan

  variables {
    project_id                    = "example-csk-project"
    write_artifacts               = false
    write_local_credential_bundle = false
    admin_source_cidrs            = ["192.0.2.1/0", "::/0"]
  }

  expect_failures = [var.admin_source_cidrs]
}

run "reject_unrestricted_ipv4_ssh" {
  command = plan

  variables {
    project_id                    = "example-csk-project"
    write_artifacts               = false
    write_local_credential_bundle = false
    admin_source_cidrs            = ["0.0.0.0/0"]
  }

  expect_failures = [var.admin_source_cidrs]
}

run "reject_invalid_default_dns_domain" {
  command = plan

  variables {
    project_id                    = "example-csk-project"
    write_artifacts               = false
    write_local_credential_bundle = false
    enable_admin_ingress          = false
    dns_base_domain               = "<DELEGATED_DNS_NAME>."
  }

  expect_failures = [var.dns_base_domain]
}

run "full_baseline" {
  command = plan

  variables {
    project_id                    = "example-csk-project"
    write_artifacts               = false
    write_local_credential_bundle = false
    admin_source_cidrs            = ["192.0.2.0/24"]
  }

  assert {
    condition     = output.bastion.name == "cldr-csk-bastion" && var.bastion_assign_public_ip && output.admin_access.direct_ingress_enabled && output.admin_access.iap_ssh_enabled
    error_message = "The baseline must create a public-addressed bastion with restricted direct SSH and IAP."
  }

  assert {
    condition     = length(tls_private_key.bastion) == 1 && local_sensitive_file.bastion_key[0].file_permission == "0600" && endswith(output.bastion_ssh_private_key_file, "/cldr-csk-bastion-ssh-key.pem")
    error_message = "The baseline must generate a prefix-scoped SSH key."
  }

  assert {
    condition     = output.storage.enabled && output.filestore.capacity_gb == 1024 && output.nat_status.enabled
    error_message = "The baseline must enable object storage, Filestore, and NAT."
  }

  assert {
    condition     = output.ccf_dns_zones.public.dns_name == "cldr-csk.example.com." && output.ccf_dns_zones.public.visibility == "public" && output.ccf_dns_zones.private.dns_name == "cldr-csk.example.com." && output.ccf_dns_zones.private.visibility == "private"
    error_message = "The baseline must use the supplied domain for public and private DNS."
  }
}

run "private_bastion_override" {
  command = plan

  variables {
    project_id                    = "example-csk-project"
    write_artifacts               = false
    write_local_credential_bundle = false
    enable_admin_ingress          = false
    bastion_assign_public_ip      = false
    dns_zones                     = {}
  }

  assert {
    condition     = output.bastion.name == "cldr-csk-bastion" && !var.bastion_assign_public_ip && !output.admin_access.direct_ingress_enabled && output.admin_access.iap_ssh_enabled
    error_message = "Explicit private bastion overrides must disable public IP and direct SSH."
  }
}

run "os_login_override" {
  command = plan

  variables {
    project_id                    = "example-csk-project"
    write_artifacts               = false
    write_local_credential_bundle = false
    enable_admin_ingress          = false
    enable_os_login               = true
    bastion_assign_public_ip      = false
    bastion_ssh_users             = ["user:operator@example.com"]
    dns_zones                     = {}
  }

  assert {
    condition     = length(tls_private_key.bastion) == 0 && output.bastion_ssh_private_key_file == null && output.admin_access.os_login_enabled
    error_message = "OS Login must disable generated metadata SSH keys."
  }
}

run "reject_ignored_key_override" {
  command = plan

  variables {
    project_id                    = "example-csk-project"
    write_artifacts               = false
    write_local_credential_bundle = false
    enable_admin_ingress          = false
    enable_os_login               = true
    bastion_ssh_private_key_file  = "existing.pem"
    dns_zones                     = {}
  }

  expect_failures = [terraform_data.network_configuration]
}

run "explicit_opt_outs" {
  command = plan

  variables {
    project_id                    = "example-csk-project"
    write_artifacts               = false
    write_local_credential_bundle = false
    enable_admin_ingress          = false
    enable_bastion                = false
    enable_storage                = false
    enable_filestore              = false
    enable_ccf_public_dns         = false
    enable_ccf_private_dns        = false
    dns_zones                     = {}
  }

  assert {
    condition     = output.bastion == null && !output.storage.enabled && output.filestore == null && length(output.ccf_dns_zones) == 0 && length(output.dns_zones) == 0 && output.bastion_ssh_private_key_file == null && output.bastion_ssh_command == null
    error_message = "Explicit opt-outs must preserve the previous minimal profile."
  }
}

run "credential_handoff" {
  command = apply

  variables {
    project_id         = "example-csk-project"
    write_artifacts    = false
    admin_source_cidrs = ["192.0.2.0/24"]
  }

  override_resource {
    target = module.identity.google_service_account_key.this[0]
    values = {
      name        = "projects/example-csk-project/serviceAccounts/example/keys/test-key"
      private_key = "eyJwcml2YXRlX2tleSI6InRlc3Qtb25seSJ9"
    }
  }

  assert {
    condition     = nonsensitive(jsondecode(local_sensitive_file.credential_bundle[0].content).bastion.ssh_private_key_path) == output.bastion_ssh_private_key_file && nonsensitive(jsondecode(local_sensitive_file.credential_bundle[0].content).bastion.ssh_login_command) == output.bastion_ssh_command
    error_message = "The protected credential handoff must include the SSH key path and login command."
  }

  assert {
    condition     = nonsensitive(jsondecode(local_sensitive_file.credential_bundle[0].content).credential.private_key_json) == "{\"private_key\":\"test-only\"}"
    error_message = "The credential handoff must retain the GCP service account key."
  }
}
