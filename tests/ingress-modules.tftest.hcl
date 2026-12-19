mock_provider "google" {}

run "reject_unrestricted_internal_ingress" {
  command = plan
  module {
    source = "./modules/network"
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
    subnets                       = { csk = { cidr = "10.40.0.0/20", secondary_ip_ranges = { unsafe = "192.0.2.1/0" } } }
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
  expect_failures = [google_compute_firewall.internal]
}

run "reject_unrestricted_filestore_export" {
  command = plan
  module {
    source = "./modules/filestore"
  }
  variables {
    project_id   = "example-csk-project"
    prefix       = "example"
    location     = "us-central1-a"
    tier         = "BASIC_HDD"
    connect_mode = "DIRECT_PEERING"
    capacity_gb  = 1024
    network      = "example-network"
    allowed_cidrs = [
      "10.40.0.0/20",
      "192.0.2.1/0"
    ]
    labels = {}
  }
  expect_failures = [google_filestore_instance.this]
}
