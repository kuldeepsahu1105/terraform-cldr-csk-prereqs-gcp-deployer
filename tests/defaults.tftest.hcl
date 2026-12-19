mock_provider "google" {}
mock_provider "local" {}
mock_provider "tls" {}

variables {
  dns_base_domain              = "example.com"
  create_parent_dns_delegation = false
  enable_bastion               = false
  enable_admin_ingress         = false
  enable_storage               = false
  enable_filestore             = false
  dns_zones                    = {}
}

run "legacy_opt_outs" {
  command = apply

  variables {
    project_id      = "example-csk-project"
    write_artifacts = false
  }

  override_resource {
    target = module.ccf_dns["public"].google_dns_managed_zone.this
    values = {
      name_servers = ["ns1.example.net.", "ns2.example.net."]
    }
  }

  assert {
    condition     = output.project_id == "example-csk-project"
    error_message = "The requested project context must be preserved."
  }

  assert {
    condition     = output.resource_names.service_account_id == "cldr-csk-deployer"
    error_message = "Default identity names must derive from the deployment prefix."
  }

  assert {
    condition     = output.resource_names.labels.deployment == "cldr-csk"
    error_message = "Common labels must carry the deployment prefix."
  }

  assert {
    condition     = output.resource_names.artifacts.prerequisites == "cldr-csk-csk-prerequisites.json"
    error_message = "Generated prerequisite artifacts must be prefix-scoped."
  }

  assert {
    condition     = output.bastion == null
    error_message = "Explicitly disabling the bastion must omit it."
  }

  assert {
    condition     = output.filestore == null
    error_message = "Explicitly disabling Filestore must omit it."
  }

  assert {
    condition     = output.hosted_ccf_registration_status == "disabled"
    error_message = "Hosted CCF registration must be disabled by default."
  }

  assert {
    condition     = output.ccf_dns_zones.public.dns_name == "cldr-csk.example.com." && output.ccf_dns_zones.private.dns_name == "cldr-csk.example.com."
    error_message = "Both default CCF zones must use the prefix-derived DNS name."
  }

  assert {
    condition     = output.ccf_dns_zones.public.name == "cldr-csk-ccf-public" && output.ccf_dns_zones.private.name == "cldr-csk-ccf-private"
    error_message = "The CCF zones must expose stable identifiers."
  }

  assert {
    condition     = length(module.ccf_dns["private"].network_self_links) == 1 && module.ccf_dns["private"].network_self_links[0] == module.network.network_self_link && !module.ccf_dns["private"].force_destroy && !module.ccf_dns["public"].force_destroy
    error_message = "The private zone must use the selected VPC and neither zone may force-delete records."
  }

  assert {
    condition     = jsondecode(output.prerequisites_json).ccf_dns.public.name == output.ccf_dns_zones.public.name
    error_message = "Downstream prerequisites must include CCF zone identifiers."
  }

  assert {
    condition     = output.ccf_dns_zones.public.name_servers[0] == "ns1.example.net." && jsondecode(output.prerequisites_json).ccf_dns.public.name_servers[1] == "ns2.example.net."
    error_message = "Public authoritative servers must be exposed in outputs and prerequisites."
  }

  assert {
    condition     = output.credential_bundle_status == "written-sensitive-local-file"
    error_message = "Operational defaults must write the local credential bundle."
  }

  assert {
    condition     = endswith(nonsensitive(output.credential_bundle_file), "generated/cldr-csk-gcp-credentials.json")
    error_message = "Default apply must target the deterministic generated credential bundle path."
  }

  assert {
    condition     = length(output.identity.role_assignments) == 0
    error_message = "Default credentials must have no invented project role assignments."
  }

  assert {
    condition     = !strcontains(output.prerequisites_json, "robot_secret")
    error_message = "The generated prerequisites JSON must not contain CCF robot secrets."
  }
}

run "ccf_dns_flags_and_fqdn" {
  command = apply

  variables {
    project_id             = "example-csk-project"
    prefix                 = "test-team"
    dns_base_domain        = "example.org."
    enable_ccf_private_dns = false
    write_artifacts        = false
  }

  assert {
    condition     = length(output.ccf_dns_zones) == 1 && output.ccf_dns_zones.public.dns_name == "test-team.example.org."
    error_message = "Disabling private DNS must leave the public zone and normalize a trailing dot."
  }
}

run "ccf_dns_disabled_without_domain" {
  command = plan

  variables {
    project_id             = "example-csk-project"
    dns_base_domain        = null
    enable_ccf_public_dns  = false
    enable_ccf_private_dns = false
    write_artifacts        = false
  }

  assert {
    condition     = length(output.ccf_dns_zones) == 0 && !contains(keys(google_project_service.required), "dns.googleapis.com")
    error_message = "Disabling both CCF zones must not require a domain or enable Cloud DNS."
  }
}

run "ccf_dns_private_only_shared_vpc" {
  command = apply

  variables {
    project_id            = "example-csk-project"
    create_vpc            = false
    existing_network      = "projects/example-host-project/global/networks/shared-vpc"
    enable_cloud_nat      = false
    enable_ccf_public_dns = false
    write_artifacts       = false
  }

  assert {
    condition     = length(output.ccf_dns_zones) == 1 && output.ccf_dns_zones.private.visibility == "private" && module.ccf_dns["private"].network_self_links[0] == output.network_self_link
    error_message = "Private-only DNS must attach to the selected reused VPC."
  }
}

run "ccf_dns_missing_domain" {
  command = plan

  variables {
    project_id      = "example-csk-project"
    dns_base_domain = null
    write_artifacts = false
  }

  expect_failures = [terraform_data.ccf_dns_configuration]
}

run "ccf_dns_invalid_domain" {
  command = plan

  variables {
    project_id      = "example-csk-project"
    dns_base_domain = "Bad..example.com"
    write_artifacts = false
  }

  expect_failures = [var.dns_base_domain]
}

run "ccf_dns_maximum_name_length" {
  command = plan

  variables {
    project_id      = "example-csk-project"
    prefix          = "abc"
    dns_base_domain = join(".", [for n in [63, 63, 63, 57] : join("", [for i in range(n) : "a"])])
    write_artifacts = false
  }

  assert {
    condition     = length(local.ccf_dns_name) == 254
    error_message = "A 253-character DNS name, excluding the trailing dot, must be accepted."
  }
}

run "ccf_dns_name_too_long" {
  command = plan

  variables {
    project_id      = "example-csk-project"
    prefix          = "abc"
    dns_base_domain = join(".", [for n in [63, 63, 63, 58] : join("", [for i in range(n) : "a"])])
    write_artifacts = false
  }

  expect_failures = [terraform_data.ccf_dns_configuration]
}

run "ccf_dns_conflicting_zone_key" {
  command = plan

  variables {
    project_id      = "example-csk-project"
    write_artifacts = false
    dns_zones = {
      ccf-public = { dns_name = "other.example.com.", visibility = "public" }
    }
  }

  expect_failures = [terraform_data.ccf_dns_configuration]
}

run "bastion_enables_iap_api" {
  command = plan

  variables {
    project_id      = "example-csk-project"
    enable_bastion  = true
    write_artifacts = false
  }

  assert {
    condition     = google_project_service.required["iap.googleapis.com"].service == "iap.googleapis.com"
    error_message = "The IAP API must be enabled when an IAP-protected bastion is selected."
  }
}

run "deterministic_long_names" {
  command = apply

  variables {
    project_id      = "abcdefghijklmnopqrstuvwx123456"
    prefix          = "abcdefghijklmnopqrstuvwx"
    enable_storage  = true
    write_artifacts = false
    subnets = {
      extraordinarily-long-private-subnet-component = {
        cidr = "10.40.0.0/20"
      }
    }
  }

  assert {
    condition     = output.resource_names.service_account_id == "${trim(substr("abcdefghijklmnopqrstuvwx-deployer", 0, 21), "-")}-${substr(sha256("abcdefghijklmnopqrstuvwx-deployer"), 0, 8)}"
    error_message = "Long service-account IDs must use deterministic hash truncation."
  }

  assert {
    condition     = output.resource_names.storage_bucket == "${trim(substr("abcdefghijklmnopqrstuvwx123456-abcdefghijklmnopqrstuvwx-artifacts", 0, 54), "-")}-${substr(sha256("abcdefghijklmnopqrstuvwx123456-abcdefghijklmnopqrstuvwx-artifacts"), 0, 8)}"
    error_message = "Long default bucket names must use deterministic hash truncation."
  }

  assert {
    condition     = output.resource_names.network.subnets["extraordinarily-long-private-subnet-component"] == "${trim(substr("abcdefghijklmnopqrstuvwx-extraordinarily-long-private-subnet-component", 0, 54), "-")}-${substr(sha256("abcdefghijklmnopqrstuvwx-extraordinarily-long-private-subnet-component"), 0, 8)}"
    error_message = "Long subnet names must use deterministic hash truncation."
  }

  assert {
    condition     = length(output.resource_names.network.subnets["extraordinarily-long-private-subnet-component"]) <= 63
    error_message = "Normalized subnet names must satisfy the GCP 63-character limit."
  }
}

run "filestore_long_share_name" {
  command = apply

  variables {
    project_id       = "example-csk-project"
    prefix           = "abcdefghij-klmnopqrstuv"
    enable_filestore = true
    write_artifacts  = false
  }

  assert {
    condition     = output.filestore.share_name == "abcdefghij_share"
    error_message = "Long prefixes must produce a valid Basic-tier share name no longer than 16 characters."
  }
}

run "storage_multipart_upload_prerequisite" {
  command = apply

  variables {
    project_id      = "example-csk-project"
    enable_storage  = true
    write_artifacts = false
  }

  assert {
    condition     = output.storage.iam_role == "roles/storage.objectAdmin"
    error_message = "Storage must grant the bucket-scoped predefined role that includes storage.multipartUploads.list."
  }
}

run "filestore_nfs_prerequisite" {
  command = apply

  variables {
    project_id       = "example-csk-project"
    enable_filestore = true
    write_artifacts  = false
  }

  assert {
    condition     = output.filestore.capacity_gb == 1024
    error_message = "The optional NFS share must expose its configured Filestore capacity."
  }

  assert {
    condition     = output.filestore.tier == "BASIC_HDD"
    error_message = "The optional NFS share must use its selected Filestore tier."
  }

  assert {
    condition     = output.filestore.share_name == "cldr_csk_share"
    error_message = "The Filestore share name must use valid characters and fit the Basic tier limit."
  }

  assert {
    condition     = google_project_service.required["servicenetworking.googleapis.com"].service == "servicenetworking.googleapis.com"
    error_message = "Filestore requires the Service Networking API in the service project."
  }
}

run "shared_vpc_filestore_private_services_access" {
  command = plan

  variables {
    project_id             = "example-csk-project"
    create_vpc             = false
    existing_network       = "projects/example-host-project/global/networks/shared-vpc"
    enable_cloud_nat       = false
    enable_filestore       = true
    filestore_connect_mode = "PRIVATE_SERVICE_ACCESS"
    write_artifacts        = false
  }

  assert {
    condition     = module.filestore[0].connect_mode == "PRIVATE_SERVICE_ACCESS"
    error_message = "Shared VPC Filestore must use private services access."
  }
}

run "reject_shared_vpc_direct_peering" {
  command = plan

  variables {
    project_id       = "example-csk-project"
    create_vpc       = false
    existing_network = "projects/example-host-project/global/networks/shared-vpc"
    enable_cloud_nat = false
    enable_filestore = true
    write_artifacts  = false
  }

  expect_failures = [terraform_data.filestore_configuration]
}

run "reject_basic_filestore_psc" {
  command = plan

  variables {
    project_id             = "example-csk-project"
    enable_filestore       = true
    filestore_connect_mode = "PRIVATE_SERVICE_CONNECT"
    write_artifacts        = false
  }

  expect_failures = [var.filestore_connect_mode]
}

run "filestore_external_api_management" {
  command = plan

  variables {
    project_id           = "example-csk-project"
    enable_required_apis = false
    enable_filestore     = true
    write_artifacts      = false
  }

  assert {
    condition     = length(google_project_service.required) == 0
    error_message = "Disabling API management must also leave Service Networking to the operator."
  }
}

run "reject_undersized_filestore_ssd" {
  command = plan

  variables {
    project_id            = "example-csk-project"
    enable_filestore      = true
    filestore_tier        = "BASIC_SSD"
    filestore_capacity_gb = 1024
    write_artifacts       = false
  }

  expect_failures = [
    terraform_data.filestore_configuration,
  ]
}

run "dns_parent_zone_delegation" {
  command = apply

  variables {
    project_id      = "example-csk-project"
    write_artifacts = false
    dns_zones = {
      public = {
        dns_name         = "csk.example.com."
        visibility       = "public"
        parent_zone_name = "example-com"
      }
    }
  }

  assert {
    condition     = output.dns_zones.public.delegation_zone == "example-com"
    error_message = "Public DNS zones must optionally publish their NS delegation in the configured parent zone."
  }
}

run "explicit_naming_overrides" {
  command = apply

  variables {
    project_id         = "preserved-project-id"
    prefix             = "team-csk"
    service_account_id = "explicit-csk-identity"
    write_artifacts    = false
  }

  assert {
    condition     = output.project_id == "preserved-project-id"
    error_message = "Prefix naming must never rewrite an explicit project ID."
  }

  assert {
    condition     = output.resource_names.service_account_id == "explicit-csk-identity"
    error_message = "Explicit service-account naming overrides must be preserved."
  }
}

run "existing_identity_name" {
  command = apply

  variables {
    project_id                     = "preserved-project-id"
    prefix                         = "team-csk"
    create_service_account         = false
    create_service_account_key     = false
    write_local_credential_bundle  = false
    existing_service_account_email = "existing-csk@preserved-project-id.iam.gserviceaccount.com"
    service_account_project_roles  = []
    write_artifacts                = false
  }

  assert {
    condition     = output.resource_names.service_account_id == "existing-csk"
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
    create_service_account_key    = false
    write_local_credential_bundle = true
    write_artifacts               = false
  }

  expect_failures = [
    terraform_data.identity_configuration,
  ]
}

run "recommended_no_key_posture" {
  command = apply

  variables {
    project_id                    = "example-csk-project"
    create_service_account_key    = false
    write_local_credential_bundle = false
    write_artifacts               = false
  }

  assert {
    condition     = output.credential_bundle_status == "disabled"
    error_message = "Recommended WIF posture must not write local key material."
  }

  assert {
    condition     = output.identity.credential_type == "external"
    error_message = "No-key posture must require an external keyless credential strategy such as WIF."
  }
}

run "existing_network" {
  command = apply

  override_data {
    target = module.network.data.google_compute_subnetwork.existing["csk"]
    values = {
      ip_cidr_range      = "10.40.0.0/20"
      secondary_ip_range = []
    }
  }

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

run "reject_empty_optional_ids" {
  command = plan

  variables {
    project_id                     = "example-csk-project"
    organization_id                = ""
    folder_id                      = ""
    existing_service_account_email = ""
    ccf_cloud_credential_name      = ""
    write_artifacts                = false
  }

  expect_failures = [
    var.organization_id,
    var.folder_id,
    var.existing_service_account_email,
    var.ccf_cloud_credential_name,
  ]
}
