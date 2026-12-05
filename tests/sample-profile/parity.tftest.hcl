mock_provider "google" {}
mock_provider "local" {}
mock_provider "tls" {}

variables {
  create_parent_dns_delegation = false
}

run "sample_requires_operator_inputs" {
  command = plan

  variables {
    project_id                    = "example-csk-project"
    write_artifacts               = false
    write_local_credential_bundle = false
  }

  expect_failures = [var.admin_source_cidrs, terraform_data.ccf_dns_configuration]
}

run "sample_resources" {
  command = plan

  variables {
    project_id                    = "example-csk-project"
    write_artifacts               = false
    write_local_credential_bundle = false
    admin_source_cidrs            = ["192.0.2.0/24"]
    ccf_dns_base_domain           = "example.com"
  }

  assert {
    condition     = toset(keys(output.subnet_self_links)) == toset(["csk", "services"]) && output.nat_status.enabled && contains(keys(output.nat_status.gateways), "us-central1")
    error_message = "The sample must configure both regional subnets and Cloud NAT."
  }

  assert {
    condition     = output.bastion.name == "cldr-csk-bastion" && output.admin_access.iap_ssh_enabled && output.admin_access.direct_ingress_enabled && var.bastion_assign_public_ip
    error_message = "The sample must provide a public bastion with restricted direct SSH and IAP."
  }

  assert {
    condition     = endswith(output.bastion_ssh_private_key_file, "/cldr-csk-bastion-ssh-key.pem") && !var.enable_os_login && var.bastion_ssh_username == "cloudera"
    error_message = "The sample must configure its generated bastion SSH key and login."
  }

  assert {
    condition     = output.storage.enabled && output.resource_names.storage_bucket == "example-csk-project-cldr-csk-artifacts"
    error_message = "The sample must create a prefix-derived artifact bucket."
  }

  assert {
    condition     = output.filestore.name == "cldr-csk-filestore" && output.filestore.capacity_gb == 1024
    error_message = "The sample must create the BASIC_HDD minimum-capacity Filestore share."
  }

  assert {
    condition     = output.ccf_dns_zones.public.dns_name == "cldr-csk.example.com." && output.ccf_dns_zones.public.visibility == "public" && output.ccf_dns_zones.private.dns_name == "cldr-csk.example.com." && output.ccf_dns_zones.private.visibility == "private" && length(output.identity.role_assignments) == 0
    error_message = "The sample must create the supplied public/private zones without inventing project roles."
  }
}

run "explicit_opt_outs" {
  command = plan

  variables {
    project_id                    = "example-csk-project"
    write_artifacts               = false
    write_local_credential_bundle = false
    enable_bastion                = false
    enable_storage                = false
    enable_filestore              = false
    enable_cloud_nat              = false
    enable_admin_ingress          = false
    admin_source_cidrs            = []
    bastion_ssh_users             = []
    ccf_dns_base_domain           = null
    enable_ccf_public_dns         = false
    enable_ccf_private_dns        = false
    dns_zones                     = {}
    subnets = {
      custom = {
        cidr = "10.80.0.0/24"
      }
    }
  }

  assert {
    condition     = output.bastion == null && !output.storage.enabled && output.filestore == null && !output.nat_status.enabled && length(output.ccf_dns_zones) == 0 && length(output.dns_zones) == 0 && output.bastion_ssh_private_key_file == null && output.bastion_ssh_command == null
    error_message = "Explicit feature opt-outs must override the sample."
  }

  assert {
    condition     = toset(keys(output.subnet_self_links)) == toset(["custom"])
    error_message = "An explicit subnet map must replace the sample subnets."
  }
}
