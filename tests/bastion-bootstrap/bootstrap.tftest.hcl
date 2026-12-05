mock_provider "google" {}

variables {
  project_id                    = "example-project"
  region                        = "us-central1"
  prefix                        = "test-csk"
  labels                        = {}
  create_vpc                    = true
  existing_network              = null
  network_project_id            = null
  routing_mode                  = "REGIONAL"
  subnets                       = { private = { cidr = "10.0.0.0/24" } }
  enable_cloud_nat              = false
  nat_min_ports_per_vm          = 64
  enable_internal_ingress       = false
  enable_admin_ingress          = false
  admin_source_cidrs            = []
  admin_ports                   = []
  enable_iap_ssh                = false
  enable_targeted_ingress       = false
  targeted_ingress_source_cidrs = []
  targeted_ingress_target_tags  = []
  enable_bastion                = true
  enable_bastion_bootstrap      = true
  bastion_subnet_key            = "private"
  bastion_machine_type          = "e2-standard-2"
  bastion_zone                  = "us-central1-a"
  bastion_assign_public_ip      = false
  enable_os_login               = true
  bastion_ssh_users             = []
}

run "bootstrap_enabled" {
  command = plan
  module {
    source = "./modules/network"
  }

  assert {
    condition     = google_compute_instance.bastion[0].metadata["startup-script"] == file("modules/network/bastion-startup.sh")
    error_message = "Enabled bootstrap must attach the startup script."
  }
  assert {
    condition     = google_compute_instance.bastion[0].metadata["csk-ccf-dns-sync"] == file("scripts/ccf-dns/sync-records.sh")
    error_message = "Enabled bootstrap must provide the GCP Cloud DNS helper."
  }
  assert {
    condition     = google_compute_instance.bastion[0].metadata["enable-oslogin"] == "TRUE" && google_compute_instance.bastion[0].metadata["block-project-ssh-keys"] == "TRUE"
    error_message = "Bootstrap must preserve OS Login metadata."
  }
}

run "bootstrap_disabled" {
  command = plan
  module {
    source = "./modules/network"
  }
  variables {
    enable_bastion_bootstrap = false
  }
  assert {
    condition     = !contains(keys(google_compute_instance.bastion[0].metadata), "startup-script") && !contains(keys(google_compute_instance.bastion[0].metadata), "csk-ccf-dns-sync")
    error_message = "Disabled bootstrap must not attach a startup script."
  }
}

run "metadata_ssh_key" {
  command = plan
  module {
    source = "./modules/network"
  }
  variables {
    enable_os_login        = false
    bastion_ssh_username   = "cloudera"
    bastion_ssh_public_key = "ssh-rsa example"
  }
  assert {
    condition     = google_compute_instance.bastion[0].metadata["ssh-keys"] == "cloudera:ssh-rsa example" && google_compute_instance.bastion[0].metadata["block-project-ssh-keys"] == "TRUE"
    error_message = "Instance SSH must use the supplied key and block project-wide metadata keys."
  }
}

run "no_bastion" {
  command = plan
  module {
    source = "./modules/network"
  }
  variables {
    enable_bastion = false
  }
  assert {
    condition     = length(google_compute_instance.bastion) == 0
    error_message = "Bootstrap must not create a bastion by itself."
  }
}

run "missing_subnet" {
  command = plan
  module {
    source = "./modules/network"
  }
  variables {
    bastion_subnet_key = "missing"
  }
  assert {
    condition     = try(local.subnet_self_links[var.bastion_subnet_key], null) == null
    error_message = "An unknown subnet key must not cause an invalid-index error."
  }
}
