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

run "preserve_managed_key" {
  command = plan
  variables {
    bastion_generated_key_path = "/existing/cldr-csk-bastion-ssh-key.pem"
  }
  assert {
    condition = (
      local.bastion_key_path == "/existing/cldr-csk-bastion-ssh-key.pem" &&
      length(local_sensitive_file.bastion_key) == 1 &&
      length(tls_private_key.bastion) == 1 &&
      length(data.tls_public_key.bastion) == 0
    )
    error_message = "The generated key path must retain the existing managed key resources."
  }
}

run "reject_relative_path" {
  command = plan
  variables {
    bastion_generated_key_path = "relative/key.pem"
  }
  expect_failures = [var.bastion_generated_key_path]
}

run "reject_both_key_modes" {
  command = plan
  variables {
    enable_bastion               = false
    bastion_generated_key_path   = "/existing/generated.pem"
    bastion_ssh_private_key_file = "/existing/external.pem"
  }
  expect_failures = [var.bastion_generated_key_path]
}
