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
    condition     = !strcontains(output.prerequisites_json, "robot_secret")
    error_message = "The generated prerequisites JSON must not contain CCF robot secrets."
  }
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
