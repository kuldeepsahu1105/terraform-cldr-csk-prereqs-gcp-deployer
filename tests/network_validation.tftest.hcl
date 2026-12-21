mock_provider "google" {}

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
  variables { admin_source_cidrs = ["2001:db8::1/0"] }
  expect_failures = [var.admin_source_cidrs]
}

run "reject_mixed_admin_sources" {
  command = plan
  module { source = "./modules/network" }
  variables { admin_source_cidrs = ["192.0.2.0/24", "2001:db8::/32"] }
  expect_failures = [var.admin_source_cidrs]
}

run "reject_unrestricted_targeted_sources" {
  command = plan
  module { source = "./modules/network" }
  variables { targeted_ingress_source_cidrs = ["192.0.2.1/0"] }
  expect_failures = [var.targeted_ingress_source_cidrs]
}

run "reject_http01" {
  command = plan
  module { source = "./modules/network" }
  variables { bastion_http01_enabled = true }
  expect_failures = [var.bastion_http01_enabled]
}

run "reject_trusted_http" {
  command = plan
  module { source = "./modules/network" }
  variables { bastion_enable_http = true }
  expect_failures = [var.bastion_enable_http]
}
