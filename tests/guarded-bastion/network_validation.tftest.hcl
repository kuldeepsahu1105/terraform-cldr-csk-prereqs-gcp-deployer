mock_provider "google" {
  mock_resource "google_compute_instance" {
    defaults = { network_interface = { access_config = { nat_ip = "192.0.2.4", network_tier = "PREMIUM" } } }
  }
}

variables {
  project_id                    = "example-csk-project"
  region                        = "us-central1"
  prefix                        = "example"
  labels                        = {}
  create_vpc                    = true
  existing_network              = null
  network_project_id            = null
  routing_mode                  = "REGIONAL"
  subnets                       = { csk = { cidr = "10.40.0.0/20" } }
  enable_cloud_nat              = false
  nat_min_ports_per_vm          = 64
  enable_internal_ingress       = true
  enable_admin_ingress          = false
  admin_source_cidrs            = []
  admin_ports                   = [22]
  enable_targeted_ingress       = false
  targeted_ingress_source_cidrs = []
  targeted_ingress_target_tags  = []
  enable_iap_ssh                = false
  enable_bastion                = false
  enable_bastion_bootstrap      = false
  bastion_subnet_key            = "csk"
  bastion_machine_type          = "e2-micro"
  bastion_zone                  = "us-central1-a"
  bastion_assign_public_ip      = false
  enable_os_login               = true
  bastion_ssh_users             = []
}

run "reject_empty_admin_sources" {
  command = plan
  module { source = "./modules/network" }
  variables { enable_admin_ingress = true }
  expect_failures = [google_compute_firewall.admin]
}

run "reject_unrestricted_admin_ipv6" {
  command = plan
  module { source = "./modules/network" }
  variables {
    enable_admin_ingress = true
    admin_source_cidrs   = ["2001:db8::1/0"]
  }
  expect_failures = [var.admin_source_cidrs]
}

run "reject_mixed_admin_sources" {
  command = plan
  module { source = "./modules/network" }
  variables {
    enable_admin_ingress = true
    admin_source_cidrs   = ["192.0.2.0/24", "2001:db8::/32"]
  }
  expect_failures = [var.admin_source_cidrs]
}

run "reject_unrestricted_targeted_sources" {
  command = plan
  module { source = "./modules/network" }
  variables {
    enable_targeted_ingress       = true
    targeted_ingress_source_cidrs = ["192.0.2.1/0"]
  }
  expect_failures = [var.targeted_ingress_source_cidrs]
}

run "reject_empty_targeted_sources" {
  command = plan
  module { source = "./modules/network" }
  variables {
    enable_targeted_ingress      = true
    targeted_ingress_target_tags = ["approved-ccf-ingress"]
  }
  expect_failures = [var.targeted_ingress_source_cidrs]
}

run "reject_http01_without_public_ip" {
  command = plan
  module { source = "./modules/network" }
  variables {
    enable_bastion         = true
    bastion_http01_enabled = true
  }
  expect_failures = [var.bastion_http01_enabled]
}

run "reject_http01_without_bastion" {
  command = plan
  module { source = "./modules/network" }
  variables {
    bastion_http01_enabled   = true
    bastion_assign_public_ip = true
  }
  expect_failures = [var.bastion_http01_enabled]
}

run "reject_trusted_http_without_sources" {
  command = plan
  module { source = "./modules/network" }
  variables {
    enable_bastion      = true
    bastion_enable_http = true
  }
  expect_failures = [var.admin_source_cidrs]
}

run "trusted_http_rejects_unrestricted_sources" {
  command = plan
  module { source = "./modules/network" }
  variables {
    enable_bastion      = true
    bastion_enable_http = true
    admin_source_cidrs  = ["0.0.0.0/0"]
  }
  expect_failures = [var.admin_source_cidrs]
}

run "inactive_ingress_allows_stale_ranges" {
  command = plan
  module { source = "./modules/network" }
  variables {
    admin_source_cidrs            = ["192.0.2.1/0", "2001:db8::1/0"]
    targeted_ingress_source_cidrs = ["192.0.2.1/0"]
  }
  assert {
    condition = (
      length(google_compute_firewall.admin) == 0 &&
      length(google_compute_firewall.bastion_http) == 0 &&
      length(google_compute_firewall.targeted_ingress) == 0 &&
      length(google_compute_firewall.bastion_targeted_ingress) == 0
    )
    error_message = "Inactive ingress ranges must not create firewall rules."
  }
}

run "bastion_http_rules" {
  command = apply
  module { source = "./modules/network" }
  variables {
    create_vpc               = false
    existing_network         = "projects/example-host-project/global/networks/shared"
    network_project_id       = "example-host-project"
    subnets                  = { csk = { create = false, existing_self_link = "projects/example-host-project/regions/us-central1/subnetworks/csk" } }
    enable_bastion           = true
    bastion_assign_public_ip = true
    bastion_http01_enabled   = true
    bastion_enable_http      = true
    admin_source_cidrs       = ["192.0.2.0/24"]
  }
  override_resource {
    target = google_service_account.bastion[0]
    values = { email = "example-bastion@example-csk-project.iam.gserviceaccount.com" }
  }
  override_data {
    target = data.google_compute_network.existing[0]
    values = { self_link = "projects/example-host-project/global/networks/shared" }
  }
  override_data {
    target = data.google_compute_subnetwork.existing["csk"]
    values = { ip_cidr_range = "10.40.0.0/20", secondary_ip_range = [], region = "us-central1" }
  }
  assert {
    condition = (
      length(google_compute_address.bastion) == 1 &&
      google_compute_address.bastion[0].address == "192.0.2.4" &&
      google_compute_address.bastion[0].network_tier == "PREMIUM" &&
      google_compute_address.bastion[0].region == "us-central1" &&
      google_compute_firewall.bastion_http01[0].project == "example-host-project" &&
      google_compute_firewall.bastion_http01[0].network == output.network_self_link &&
      output.network_self_link == "projects/example-host-project/global/networks/shared" &&
      google_compute_firewall.bastion_http01[0].direction == "INGRESS" &&
      toset(google_compute_firewall.bastion_http01[0].source_ranges) == toset(["0.0.0.0/0"]) &&
      toset(google_compute_firewall.bastion_http01[0].target_service_accounts) == toset(["example-bastion@example-csk-project.iam.gserviceaccount.com"]) &&
      length(google_compute_firewall.bastion_http01[0].allow) == 1 &&
      one(google_compute_firewall.bastion_http01[0].allow).protocol == "tcp" &&
      toset(one(google_compute_firewall.bastion_http01[0].allow).ports) == toset(["80"])
    )
    error_message = "Public HTTP01 must be IPv4 TCP 80 on the selected VPC and bastion service account only."
  }
  assert {
    condition = (
      google_compute_firewall.bastion_http[0].network == output.network_self_link &&
      toset(google_compute_firewall.bastion_http[0].source_ranges) == toset(["192.0.2.0/24"]) &&
      toset(google_compute_firewall.bastion_http[0].target_service_accounts) == toset(["example-bastion@example-csk-project.iam.gserviceaccount.com"]) &&
      length(google_compute_firewall.bastion_http[0].allow) == 1 &&
      one(google_compute_firewall.bastion_http[0].allow).protocol == "tcp" &&
      toset(one(google_compute_firewall.bastion_http[0].allow).ports) == toset(["80"])
    )
    error_message = "Trusted HTTP must use only the selected source ranges and the bastion service account."
  }
}
