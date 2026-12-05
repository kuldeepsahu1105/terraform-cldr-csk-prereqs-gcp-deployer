mock_provider "google" {
  mock_data "google_dns_managed_zone" {
    defaults = {
      name       = "example-com"
      dns_name   = "example.com."
      visibility = "public"
      project    = "example-csk-project"
    }
  }
}
mock_provider "local" {}
mock_provider "tls" {}

variables {
  project_id                    = "example-csk-project"
  dns_base_domain               = "example.com"
  write_artifacts               = false
  create_service_account_key    = false
  write_local_credential_bundle = false
  enable_admin_ingress          = false
  enable_bastion                = false
  enable_storage                = false
  enable_filestore              = false
}

run "disabled_needs_no_aws_credentials" {
  command = plan
  variables {
    create_parent_dns_delegation = false
  }
  assert {
    condition     = length(aws_route53_record.delegation) == 0
    error_message = "Disabled delegation must not require AWS credentials."
  }
}

run "google_needs_no_aws_credentials" {
  command = plan
  variables {
    parent_dns_provider                 = "google"
    parent_dns_managed_zone             = "example-com"
    confirm_no_existing_parent_ns_or_ds = true
  }
  assert {
    condition     = length(aws_route53_record.delegation) == 0
    error_message = "Google delegation must not require AWS credentials."
  }
}
