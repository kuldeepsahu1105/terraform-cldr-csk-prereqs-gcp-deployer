mock_provider "google" {}
mock_provider "local" {}

run "safe_defaults" {
  command = apply

  variables {
    project_id      = "example-csk-project"
    write_artifacts = false
  }

  assert {
    condition     = output.project_id == "example-csk-project"
    error_message = "The requested project context must be preserved."
  }

  assert {
    condition     = output.bastion == null
    error_message = "The bastion must be disabled by default."
  }

  assert {
    condition     = output.hosted_ccf_registration_status == "disabled"
    error_message = "Hosted CCF registration must be disabled by default."
  }

  assert {
    condition     = output.credential_bundle_status == "disabled"
    error_message = "The sensitive local credential bundle must be disabled by default."
  }

  assert {
    condition     = !strcontains(output.prerequisites_json, "robot_secret")
    error_message = "The generated prerequisites JSON must not contain CCF robot secrets."
  }
}

run "explicit_local_credential_bundle" {
  command = apply

  variables {
    project_id                    = "example-csk-project"
    create_service_account_key    = true
    write_local_credential_bundle = true
    write_artifacts               = false
  }

  override_resource {
    target = module.identity.google_service_account_key.this[0]
    values = {
      name        = "projects/example-csk-project/serviceAccounts/example/keys/test-key"
      private_key = "eyJwcml2YXRlX2tleSI6InRlc3Qtb25seSJ9"
    }
  }

  assert {
    condition     = output.credential_bundle_status == "written-sensitive-local-file"
    error_message = "The bundle status must report the explicit local write."
  }

  assert {
    condition     = endswith(nonsensitive(output.credential_bundle_file), "cldr-csk-gcp-credentials.json")
    error_message = "The bundle must use the deterministic gitignored filename."
  }

  assert {
    condition     = !strcontains(nonsensitive(local_sensitive_file.credential_bundle[0].content), "robot_secret")
    error_message = "The local credential bundle must never include robot credentials."
  }
}

run "reject_bundle_without_generated_key" {
  command = plan

  variables {
    project_id                    = "example-csk-project"
    write_local_credential_bundle = true
    write_artifacts               = false
  }

  expect_failures = [
    local_sensitive_file.credential_bundle,
  ]
}

run "existing_network" {
  command = apply

  variables {
    project_id       = "example-csk-project"
    create_vpc       = false
    existing_network = "existing-csk-vpc"
    enable_cloud_nat = false
    write_artifacts  = false
    subnets = {
      csk = {
        create             = false
        existing_self_link = "projects/example-csk-project/regions/us-central1/subnetworks/csk"
      }
    }
  }

  assert {
    condition     = output.subnet_self_links["csk"] == "projects/example-csk-project/regions/us-central1/subnetworks/csk"
    error_message = "Existing subnet self-links must flow through to outputs."
  }

  assert {
    condition     = length(module.network.internal_source_cidrs) > 0
    error_message = "Existing-subnet mode must retain internal firewall connectivity."
  }
}
