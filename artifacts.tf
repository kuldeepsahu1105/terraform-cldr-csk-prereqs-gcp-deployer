locals {
  prerequisites = {
    schema_version = 1
    cloud_provider = "gcp"
    generated_by   = "terraform-cldr-csk-prereqs-gcp-deployer"
    project = {
      id     = var.project_id
      region = var.region
    }
    network = {
      self_link = module.network.network_self_link
      subnets   = module.network.subnet_self_links
      cloud_nat = var.enable_cloud_nat
    }
    identity = {
      service_account_email = module.identity.service_account_email
      credential_form       = length(var.workload_identity_principals) > 0 ? "workload_identity" : (var.create_service_account_key ? "service_account_key" : "external")
      project_roles         = sort(tolist(var.service_account_project_roles))
    }
    storage = {
      enabled = var.enable_storage
      bucket  = try(module.storage[0].bucket_name, null)
    }
    dns = {
      for key, zone in module.dns : key => {
        dns_name     = zone.dns_name
        visibility   = zone.visibility
        name_servers = zone.name_servers
      }
    }
    administration = {
      bastion_enabled        = var.enable_bastion
      iap_ssh_enabled        = var.enable_iap_ssh
      direct_ingress_enabled = var.enable_admin_ingress
      os_login_enabled       = var.enable_os_login
    }
    hosted_ccf = {
      registration_enabled = var.enable_hosted_ccf_registration
      mode                 = var.enable_hosted_ccf_registration ? var.ccf_registration_mode : "disabled"
      credential_name      = var.enable_hosted_ccf_registration ? var.ccf_cloud_credential_name : null
    }
  }

  prerequisites_json = jsonencode(local.prerequisites)

  cost_assumptions_report = <<-EOT
  # GCP prerequisite cost and architecture assumptions

  This report is intentionally qualitative because GCP prices vary by region, usage, negotiated discounts, and time. Validate the design with the [Google Cloud Pricing Calculator](https://cloud.google.com/products/calculator) before production rollout.

  | Component | Enabled | Primary cost drivers / assumptions |
  |---|---:|---|
  | VPC and firewall rules | ${var.create_vpc || var.existing_network != null} | No hourly VPC charge; network egress and inter-region transfer are usage based. |
  | VPC flow logs | ${anytrue([for _, subnet in var.subnets : subnet.enable_flow_logs])} | Cloud Logging ingestion and retention depend on sampled traffic volume. |
  | Cloud NAT | ${var.enable_cloud_nat} | Gateway uptime, processed data, external IPs, and logging. |
  | Bastion VM | ${var.enable_bastion} | ${var.bastion_machine_type} compute, persistent disk, optional external IP, and egress. Prefer IAP without a public IP. |
  | Cloud Storage | ${var.enable_storage} | Regional stored bytes, operations, retrieval, lifecycle, and egress. |
  | Cloud DNS | ${length(var.dns_zones) > 0} | Managed-zone monthly charges and query volume. |
  | Service-account keys | ${var.create_service_account_key} | No direct charge, but key custody and rotation increase operational risk. Prefer workload identity. |

  ## Assumptions

  - Region: `${var.region}`.
  - Private subnets are used by default; direct internet administrative ingress is disabled by default.
  - Cloud NAT is enabled by default so private workloads can reach required external services without public IPs.
  - Hosted CCF registration is disabled unless an authenticated, verified endpoint and payload contract are supplied.
  - Downstream CSK/CCF/AWC service sizing and application costs are outside this prerequisite deployer.
  EOT
}

resource "local_file" "prerequisites" {
  count = var.write_artifacts ? 1 : 0

  filename        = "${path.root}/${var.artifacts_directory}/prerequisites.json"
  content         = local.prerequisites_json
  file_permission = "0600"
}

resource "local_file" "cost_assumptions" {
  count = var.write_artifacts ? 1 : 0

  filename        = "${path.root}/${var.artifacts_directory}/cost-assumptions.md"
  content         = local.cost_assumptions_report
  file_permission = "0600"
}
