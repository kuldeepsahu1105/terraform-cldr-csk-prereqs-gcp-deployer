mock_provider "google" {}
mock_provider "local" {}
mock_provider "tls" {}

variable "test_key_file" {
  type = string
}

run "reuse_private_key" {
  command = plan

  variables {
    project_id                    = "example-csk-project"
    write_artifacts               = false
    write_local_credential_bundle = false
    enable_admin_ingress          = false
    create_parent_dns_delegation  = false
    dns_base_domain               = "example.com"
    enable_storage                = false
    enable_filestore              = false
    dns_zones                     = {}
    bastion_ssh_private_key_file  = var.test_key_file
  }

  override_data {
    target = data.tls_public_key.bastion[0]
    values = {
      public_key_openssh = "ssh-ed25519 mock-public-key"
    }
  }

  assert {
    condition     = length(tls_private_key.bastion) == 0 && length(local_sensitive_file.bastion_key) == 0 && output.bastion_ssh_private_key_file == var.test_key_file
    error_message = "An explicitly supplied SSH key must be reused, not replaced."
  }

  assert {
    condition     = trimspace(local.bastion_public_key) == "ssh-ed25519 mock-public-key"
    error_message = "The bastion must use the public key derived from the supplied private key."
  }

  assert {
    condition     = nonsensitive(data.tls_public_key.bastion[0].private_key_openssh) == file(var.test_key_file)
    error_message = "The existing private key must be read to derive the bastion public key."
  }
}
