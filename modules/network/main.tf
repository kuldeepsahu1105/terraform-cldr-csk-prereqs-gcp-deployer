resource "google_compute_network" "this" {
  count = var.create_vpc ? 1 : 0

  project                 = local.network_project_id
  name                    = "${var.prefix}-vpc"
  auto_create_subnetworks = false
  routing_mode            = var.routing_mode
}

data "google_compute_network" "existing" {
  count = var.create_vpc ? 0 : 1

  project = local.network_project_id
  name    = local.existing_network_name
}

locals {
  inferred_network_project_id = var.existing_network == null ? null : try(regex("^projects/([^/]+)/", var.existing_network)[0], null)
  network_project_id          = coalesce(var.network_project_id, local.inferred_network_project_id, var.project_id)
  existing_network_name       = var.existing_network == null ? null : element(reverse(split("/", var.existing_network)), 0)
  network_self_link           = var.create_vpc ? google_compute_network.this[0].self_link : data.google_compute_network.existing[0].self_link
  created_subnets             = { for key, subnet in var.subnets : key => subnet if subnet.create }
  reused_subnets              = { for key, subnet in var.subnets : key => subnet if !subnet.create }
  subnet_name_candidates      = { for key in keys(local.created_subnets) : key => "${var.prefix}-${key}" }
  subnet_names = {
    for key, name in local.subnet_name_candidates : key => (
      length(name) <= 63 ? name : "${trim(substr(name, 0, 54), "-")}-${substr(sha256(name), 0, 8)}"
    )
  }
  bastion_service_account_id_candidate = "${var.prefix}-bastion"
  bastion_service_account_id = (
    length(local.bastion_service_account_id_candidate) <= 30
    ? local.bastion_service_account_id_candidate
    : "${trim(substr(local.bastion_service_account_id_candidate, 0, 21), "-")}-${substr(sha256(local.bastion_service_account_id_candidate), 0, 8)}"
  )
  subnet_self_links = merge(
    { for key, subnet in google_compute_subnetwork.this : key => subnet.self_link },
    { for key, subnet in local.reused_subnets : key => subnet.existing_self_link }
  )
  internal_cidrs = distinct(concat(
    [for _, subnet in var.subnets : subnet.cidr if subnet.create],
    flatten([for _, subnet in var.subnets : values(subnet.secondary_ip_ranges) if subnet.create]),
    [for _, subnet in data.google_compute_subnetwork.existing : subnet.ip_cidr_range],
    flatten([for _, subnet in data.google_compute_subnetwork.existing : [for secondary in subnet.secondary_ip_range : secondary.ip_cidr_range]])
  ))
  subnet_regions = {
    for key, subnet in var.subnets : key => subnet.create ? coalesce(subnet.region, var.region) : data.google_compute_subnetwork.existing[key].region
  }
  nat_regions = var.enable_cloud_nat ? toset(values(local.subnet_regions)) : toset([])
}

data "google_compute_subnetwork" "existing" {
  for_each = local.reused_subnets

  project = split("/", each.value.existing_self_link)[1]
  region  = split("/", each.value.existing_self_link)[3]
  name    = split("/", each.value.existing_self_link)[5]
}

resource "google_compute_subnetwork" "this" {
  for_each = local.created_subnets

  project                  = local.network_project_id
  name                     = local.subnet_names[each.key]
  region                   = coalesce(each.value.region, var.region)
  network                  = local.network_self_link
  ip_cidr_range            = each.value.cidr
  private_ip_google_access = each.value.private_google_access
  purpose                  = each.value.purpose
  role                     = each.value.role

  dynamic "secondary_ip_range" {
    for_each = each.value.secondary_ip_ranges
    content {
      range_name    = secondary_ip_range.key
      ip_cidr_range = secondary_ip_range.value
    }
  }

  dynamic "log_config" {
    for_each = each.value.enable_flow_logs ? [1] : []
    content {
      aggregation_interval = "INTERVAL_5_SEC"
      flow_sampling        = each.value.flow_logs_sampling
      metadata             = each.value.flow_logs_metadata
    }
  }
}

resource "google_compute_router" "this" {
  for_each = local.nat_regions

  project = local.network_project_id
  name    = "${var.prefix}-${each.key}-router"
  region  = each.key
  network = local.network_self_link
}

resource "google_compute_router_nat" "this" {
  for_each = local.nat_regions

  project                            = local.network_project_id
  name                               = "${var.prefix}-${each.key}-nat"
  region                             = each.key
  router                             = google_compute_router.this[each.key].name
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "LIST_OF_SUBNETWORKS"
  min_ports_per_vm                   = var.nat_min_ports_per_vm

  dynamic "subnetwork" {
    for_each = {
      for key, self_link in local.subnet_self_links : key => self_link
      if local.subnet_regions[key] == each.key
    }
    content {
      name                    = subnetwork.value
      source_ip_ranges_to_nat = ["ALL_IP_RANGES"]
    }
  }

  log_config {
    enable = true
    filter = "ERRORS_ONLY"
  }
}

resource "google_compute_firewall" "internal" {
  count = var.enable_internal_ingress && length(local.internal_cidrs) > 0 ? 1 : 0

  project       = local.network_project_id
  name          = "${var.prefix}-allow-internal"
  network       = local.network_self_link
  direction     = "INGRESS"
  source_ranges = local.internal_cidrs

  lifecycle {
    precondition {
      condition     = alltrue([for cidr in local.internal_cidrs : can(cidrnetmask(cidr)) && try(tonumber(split("/", cidr)[1]) > 0, false)])
      error_message = "Internal ingress source ranges must be valid IPv4 CIDRs narrower than /0."
    }
  }

  allow {
    protocol = "tcp"
  }
  allow {
    protocol = "udp"
  }
  allow {
    protocol = "icmp"
  }
}

resource "google_compute_firewall" "admin" {
  count = var.enable_admin_ingress ? 1 : 0

  project       = local.network_project_id
  name          = "${var.prefix}-allow-admin"
  network       = local.network_self_link
  direction     = "INGRESS"
  source_ranges = var.admin_source_cidrs
  target_tags   = ["${var.prefix}-admin"]

  lifecycle {
    precondition {
      condition     = length(var.admin_source_cidrs) > 0
      error_message = "Set restricted admin_source_cidrs when enable_admin_ingress is true."
    }
  }

  allow {
    protocol = "tcp"
    ports    = [for port in var.admin_ports : tostring(port)]
  }
}

resource "google_compute_firewall" "targeted_ingress" {
  count = var.enable_targeted_ingress && length(var.targeted_ingress_target_tags) > 0 ? 1 : 0

  project       = local.network_project_id
  name          = "${var.prefix}-allow-targeted-ingress"
  network       = local.network_self_link
  direction     = "INGRESS"
  source_ranges = var.targeted_ingress_source_cidrs
  target_tags   = var.targeted_ingress_target_tags

  allow {
    protocol = "all"
  }
}

resource "google_compute_firewall" "bastion_targeted_ingress" {
  count = var.enable_targeted_ingress && var.enable_bastion ? 1 : 0

  project                 = local.network_project_id
  name                    = "${var.prefix}-allow-bastion-ingress"
  network                 = local.network_self_link
  direction               = "INGRESS"
  source_ranges           = var.targeted_ingress_source_cidrs
  target_service_accounts = [google_service_account.bastion[0].email]

  allow {
    protocol = "all"
  }
}

resource "google_compute_firewall" "bastion_http01" {
  count = var.bastion_http01_enabled && var.enable_bastion ? 1 : 0

  project                 = local.network_project_id
  name                    = "${var.prefix}-bastion-http01"
  network                 = local.network_self_link
  direction               = "INGRESS"
  source_ranges           = ["0.0.0.0/0"]
  target_service_accounts = [google_service_account.bastion[0].email]

  allow {
    protocol = "tcp"
    ports    = ["80"]
  }
}

resource "google_compute_firewall" "bastion_http" {
  count = var.bastion_enable_http && var.enable_bastion ? 1 : 0

  project                 = local.network_project_id
  name                    = "${var.prefix}-bastion-http"
  network                 = local.network_self_link
  direction               = "INGRESS"
  source_ranges           = var.admin_source_cidrs
  target_service_accounts = [google_service_account.bastion[0].email]

  allow {
    protocol = "tcp"
    ports    = ["80"]
  }
}

resource "google_compute_firewall" "iap_ssh" {
  count = var.enable_iap_ssh ? 1 : 0

  project       = local.network_project_id
  name          = "${var.prefix}-allow-iap-ssh"
  network       = local.network_self_link
  direction     = "INGRESS"
  source_ranges = ["35.235.240.0/20"]
  target_tags   = ["${var.prefix}-admin"]

  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}

resource "google_service_account" "bastion" {
  count = var.enable_bastion ? 1 : 0

  project      = var.project_id
  account_id   = local.bastion_service_account_id
  display_name = "${var.prefix} CSK prerequisite bastion"
}

resource "google_compute_instance" "bastion" {
  count = var.enable_bastion ? 1 : 0

  lifecycle {
    prevent_destroy = true
  }

  project      = var.project_id
  name         = "${var.prefix}-bastion"
  zone         = var.bastion_zone
  machine_type = var.bastion_machine_type
  tags         = ["${var.prefix}-admin"]
  labels       = var.labels

  boot_disk {
    initialize_params {
      image = "projects/debian-cloud/global/images/family/debian-12"
      size  = 20
      type  = "pd-balanced"
    }
  }

  network_interface {
    subnetwork = try(local.subnet_self_links[var.bastion_subnet_key], null)
    dynamic "access_config" {
      for_each = var.bastion_assign_public_ip ? [1] : []
      content {}
    }
  }

  metadata = merge({
    enable-oslogin         = var.enable_os_login ? "TRUE" : "FALSE"
    block-project-ssh-keys = "TRUE"
    }, var.enable_bastion_bootstrap ? {
    startup-script   = file("${path.module}/bastion-startup.sh")
    csk-ccf-dns-sync = file("${path.module}/../../scripts/ccf-dns/sync-records.sh")
    } : {}, !var.enable_os_login && var.bastion_ssh_public_key != null ? {
    ssh-keys = "${var.bastion_ssh_username}:${trimspace(var.bastion_ssh_public_key)}"
  } : {})

  service_account {
    email  = google_service_account.bastion[0].email
    scopes = ["https://www.googleapis.com/auth/cloud-platform"]
  }

  shielded_instance_config {
    enable_integrity_monitoring = true
    enable_secure_boot          = true
    enable_vtpm                 = true
  }

  can_ip_forward = false
}

resource "google_compute_address" "bastion" {
  count = var.enable_bastion && var.bastion_assign_public_ip && var.bastion_use_static_ip ? 1 : 0

  project      = var.project_id
  name         = coalesce(var.bastion_static_ip_name, "${var.prefix}-bastion-ip")
  region       = replace(var.bastion_zone, "/-[a-z]$/", "")
  address      = google_compute_instance.bastion[0].network_interface[0].access_config[0].nat_ip
  address_type = "EXTERNAL"
  network_tier = google_compute_instance.bastion[0].network_interface[0].access_config[0].network_tier
}

resource "google_project_iam_member" "bastion_os_login" {
  for_each = var.enable_bastion && var.enable_os_login ? var.bastion_ssh_users : toset([])

  project = var.project_id
  role    = "roles/compute.osLogin"
  member  = each.value
}

resource "google_iap_tunnel_instance_iam_member" "bastion" {
  for_each = var.enable_bastion && var.enable_iap_ssh ? var.bastion_ssh_users : toset([])

  project  = var.project_id
  zone     = var.bastion_zone
  instance = google_compute_instance.bastion[0].name
  role     = "roles/iap.tunnelResourceAccessor"
  member   = each.value
}
