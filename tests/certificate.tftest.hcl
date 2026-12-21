mock_provider "google" {
  mock_resource "google_certificate_manager_dns_authorization" {
    defaults = {
      id = "projects/example-csk-project/locations/global/dnsAuthorizations/cldr-csk-ccf-dns-auth"
      dns_resource_record = [{
        name = "_acme-challenge_example.cldr-csk.example.com."
        type = "CNAME"
        data = "authorization.example.net."
      }]
    }
  }
  mock_resource "google_certificate_manager_certificate" {
    defaults = {
      id = "projects/example-csk-project/locations/global/certificates/cldr-csk-ccf-cert"
    }
  }
}
mock_provider "local" {}
mock_provider "tls" {}

variables {
  project_id                    = "example-csk-project"
  ccf_dns_base_domain           = "example.com."
  create_parent_dns_delegation  = false
  write_artifacts               = false
  write_local_credential_bundle = false
  create_service_account_key    = false
  enable_admin_ingress          = false
  enable_bastion                = false
  enable_storage                = false
  enable_filestore              = false
}

run "disabled_by_default" {
  command = apply

  assert {
    condition     = output.ccf_managed_certificate == null && !contains(keys(google_project_service.required), "certificatemanager.googleapis.com")
    error_message = "Disabled certificate must not request the API or expose certificate data."
  }
  assert {
    condition     = !contains(keys(jsondecode(output.prerequisites_json)), "ccf_managed_certificate")
    error_message = "The disabled certificate must preserve the existing prerequisites JSON shape."
  }
}

run "authorization_only" {
  command = apply
  variables {
    enable_ccf_managed_certificate = true
  }

  assert {
    condition     = output.ccf_managed_certificate.certificate_id == null && output.ccf_managed_certificate.dns_record.type == "CNAME" && length(google_certificate_manager_certificate.ccf) == 0
    error_message = "The first stage must expose the CNAME without requesting a certificate."
  }
}

run "enabled" {
  command = apply
  variables {
    enable_ccf_managed_certificate = true
    ccf_certificate_dns_ready      = true
  }

  assert {
    condition = (
      google_certificate_manager_dns_authorization.ccf[0].domain == "cldr-csk.example.com" &&
      google_certificate_manager_dns_authorization.ccf[0].type == "PER_PROJECT_RECORD" &&
      google_certificate_manager_certificate.ccf[0].managed[0].domains == tolist(["cldr-csk.example.com", "*.cldr-csk.example.com"]) &&
      google_certificate_manager_certificate.ccf[0].managed[0].dns_authorizations[0] == google_certificate_manager_dns_authorization.ccf[0].id &&
      contains(keys(google_project_service.required), "certificatemanager.googleapis.com")
    )
    error_message = "The opt-in certificate must use per-project DNS authorization and cover the CCF apex and wildcard."
  }
  assert {
    condition = (
      output.ccf_managed_certificate.dns_record.type == "CNAME" &&
      output.ccf_managed_certificate.dns_record.name == "_acme-challenge_example.cldr-csk.example.com." &&
      jsondecode(output.prerequisites_json).ccf_managed_certificate.certificate_id == output.ccf_managed_certificate.certificate_id
    )
    error_message = "The operator must receive the authorization record and certificate identifier."
  }
}

run "reject_without_public_zone" {
  command = plan
  variables {
    enable_ccf_managed_certificate = true
    enable_ccf_public_dns          = false
  }
  expect_failures = [var.enable_ccf_managed_certificate]
}

run "reject_overlong_wildcard" {
  command = plan
  variables {
    enable_ccf_managed_certificate = true
    ccf_certificate_dns_ready      = true
    prefix                         = "abc"
    ccf_dns_base_domain            = join(".", [for n in [63, 63, 63, 23] : join("", [for i in range(n) : "a"])])
  }
  expect_failures = [terraform_data.ccf_dns_configuration]
}

run "accept_maximum_wildcard_length" {
  command = plan
  variables {
    enable_ccf_managed_certificate = true
    ccf_certificate_dns_ready      = true
    prefix                         = "abc"
    ccf_dns_base_domain            = join(".", [for n in [63, 63, 63, 22] : join("", [for i in range(n) : "a"])])
  }
  assert {
    condition     = length(google_certificate_manager_certificate.ccf[0].managed[0].domains[1]) == 220
    error_message = "A 220-character wildcard name must be accepted."
  }
}

run "reject_missing_domain" {
  command = plan
  variables {
    enable_ccf_managed_certificate = true
    ccf_certificate_dns_ready      = true
    ccf_dns_base_domain            = null
  }
  expect_failures = [terraform_data.ccf_dns_configuration]
}

run "reject_certificate_without_authorization" {
  command = plan
  variables {
    ccf_certificate_dns_ready = true
  }
  expect_failures = [var.ccf_certificate_dns_ready]
}

run "external_api_management" {
  command = plan
  variables {
    enable_ccf_managed_certificate = true
    enable_required_apis           = false
  }
  assert {
    condition     = length(google_project_service.required) == 0 && length(google_certificate_manager_dns_authorization.ccf) == 1
    error_message = "External API management must not enable Certificate Manager on the operator's behalf."
  }
}

run "retain_api_without_certificate" {
  command = plan
  variables {
    retain_certificate_manager_api = true
  }
  assert {
    condition     = contains(keys(google_project_service.required), "certificatemanager.googleapis.com") && output.ccf_managed_certificate == null
    error_message = "The API must remain managed independently of the certificate."
  }
}

run "retain_api_respects_external_management" {
  command = plan
  variables {
    retain_certificate_manager_api = true
    enable_required_apis           = false
  }
  assert {
    condition     = length(google_project_service.required) == 0
    error_message = "External API management must remain authoritative."
  }
}
