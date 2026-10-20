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
    condition     = output.deployment_naming.service_account_id == "cldr-csk-deployer"
    error_message = "Default identity names must derive from the deployment prefix."
  }

  assert {
    condition     = output.deployment_naming.labels.deployment == "cldr-csk"
    error_message = "Common labels must carry the deployment prefix."
  }

  assert {
    condition     = output.deployment_naming.artifacts.prerequisites == "cldr-csk-csk-prerequisites.json"
    error_message = "Generated prerequisite artifacts must be prefix-scoped."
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

run "deterministic_long_names" {
  command = apply

  variables {
    project_id      = "abcdefghijklmnopqrstuvwx123456"
    name_prefix     = "abcdefghijklmnopqrstuvwx"
    enable_storage  = true
    write_artifacts = false
    subnets = {
      extraordinarily-long-private-subnet-component = {
        cidr = "10.40.0.0/20"
      }
    }
  }

  assert {
    condition     = output.deployment_naming.service_account_id == "${trim(substr("abcdefghijklmnopqrstuvwx-deployer", 0, 21), "-")}-${substr(sha256("abcdefghijklmnopqrstuvwx-deployer"), 0, 8)}"
    error_message = "Long service-account IDs must use deterministic hash truncation."
  }

  assert {
    condition     = output.deployment_naming.storage_bucket == "${trim(substr("abcdefghijklmnopqrstuvwx123456-abcdefghijklmnopqrstuvwx-artifacts", 0, 54), "-")}-${substr(sha256("abcdefghijklmnopqrstuvwx123456-abcdefghijklmnopqrstuvwx-artifacts"), 0, 8)}"
    error_message = "Long default bucket names must use deterministic hash truncation."
  }

  assert {
    condition     = output.deployment_naming.network.subnets["extraordinarily-long-private-subnet-component"] == "${trim(substr("abcdefghijklmnopqrstuvwx-extraordinarily-long-private-subnet-component", 0, 54), "-")}-${substr(sha256("abcdefghijklmnopqrstuvwx-extraordinarily-long-private-subnet-component"), 0, 8)}"
    error_message = "Long subnet names must use deterministic hash truncation."
  }

  assert {
    condition     = length(output.deployment_naming.network.subnets["extraordinarily-long-private-subnet-component"]) <= 63
    error_message = "Normalized subnet names must satisfy the GCP 63-character limit."
  }
}

run "explicit_naming_overrides" {
  command = apply

  variables {
    project_id         = "preserved-project-id"
    name_prefix        = "team-csk"
    service_account_id = "explicit-csk-identity"
    write_artifacts    = false
  }

  assert {
    condition     = output.project_id == "preserved-project-id"
    error_message = "Prefix naming must never rewrite an explicit project ID."
  }

  assert {
    condition     = output.deployment_naming.service_account_id == "explicit-csk-identity"
    error_message = "Explicit service-account naming overrides must be preserved."
  }
}

run "existing_identity_name" {
  command = apply

  variables {
    project_id                     = "preserved-project-id"
    name_prefix                    = "team-csk"
    create_service_account         = false
    existing_service_account_email = "existing-csk@preserved-project-id.iam.gserviceaccount.com"
    service_account_project_roles  = []
    write_artifacts                = false
  }

  assert {
    condition     = output.deployment_naming.service_account_id == "existing-csk"
    error_message = "Existing service-account identity must remain authoritative in naming outputs."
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
