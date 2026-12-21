# Terraform input/output reference

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.9.0, < 2.0.0 |
| <a name="requirement_aws"></a> [aws](#requirement\_aws) | ~> 5.0 |
| <a name="requirement_google"></a> [google](#requirement\_google) | ~> 6.0 |
| <a name="requirement_local"></a> [local](#requirement\_local) | ~> 2.5 |
| <a name="requirement_tls"></a> [tls](#requirement\_tls) | ~> 4.0 |

## Providers

| Name | Version |
|------|---------|
| <a name="provider_aws"></a> [aws](#provider\_aws) | ~> 5.0 |
| <a name="provider_google"></a> [google](#provider\_google) | ~> 6.0 |
| <a name="provider_local"></a> [local](#provider\_local) | ~> 2.5 |
| <a name="provider_terraform"></a> [terraform](#provider\_terraform) | n/a |
| <a name="provider_tls"></a> [tls](#provider\_tls) | ~> 4.0 |

## Modules

| Name | Source | Version |
|------|--------|---------|
| <a name="module_ccf_dns"></a> [ccf\_dns](#module\_ccf\_dns) | ./modules/dns | n/a |
| <a name="module_dns"></a> [dns](#module\_dns) | ./modules/dns | n/a |
| <a name="module_filestore"></a> [filestore](#module\_filestore) | ./modules/filestore | n/a |
| <a name="module_hosted_ccf_registration"></a> [hosted\_ccf\_registration](#module\_hosted\_ccf\_registration) | ./modules/hosted-ccf-registration | n/a |
| <a name="module_identity"></a> [identity](#module\_identity) | ./modules/identity | n/a |
| <a name="module_network"></a> [network](#module\_network) | ./modules/network | n/a |
| <a name="module_storage"></a> [storage](#module\_storage) | ./modules/storage | n/a |

## Resources

| Name | Type |
|------|------|
| [aws_route53_record.delegation](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/route53_record) | resource |
| [google_dns_record_set.ccf_parent_delegation](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/dns_record_set) | resource |
| [google_project.this](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/project) | resource |
| [google_project_service.dns_parent](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/project_service) | resource |
| [google_project_service.required](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/project_service) | resource |
| [local_file.cost_assumptions](https://registry.terraform.io/providers/hashicorp/local/latest/docs/resources/file) | resource |
| [local_file.prerequisites](https://registry.terraform.io/providers/hashicorp/local/latest/docs/resources/file) | resource |
| [local_sensitive_file.bastion_key](https://registry.terraform.io/providers/hashicorp/local/latest/docs/resources/sensitive_file) | resource |
| [local_sensitive_file.credential_bundle](https://registry.terraform.io/providers/hashicorp/local/latest/docs/resources/sensitive_file) | resource |
| [terraform_data.ccf_dns_configuration](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [terraform_data.filestore_configuration](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [terraform_data.identity_configuration](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [terraform_data.network_configuration](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [terraform_data.targeted_ingress_configuration](https://registry.terraform.io/providers/hashicorp/terraform/latest/docs/resources/data) | resource |
| [tls_private_key.bastion](https://registry.terraform.io/providers/hashicorp/tls/latest/docs/resources/private_key) | resource |
| [aws_route53_zone.parent](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/data-sources/route53_zone) | data source |
| [google_dns_managed_zone.parent](https://registry.terraform.io/providers/hashicorp/google/latest/docs/data-sources/dns_managed_zone) | data source |
| [tls_public_key.bastion](https://registry.terraform.io/providers/hashicorp/tls/latest/docs/data-sources/public_key) | data source |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| <a name="input_admin_ports"></a> [admin\_ports](#input\_admin\_ports) | Conditional TCP ports used only when enable\_admin\_ingress=true. Update if administrative services use ports other than 22. | `list(number)` | <pre>[<br/>  22<br/>]</pre> | no |
| <a name="input_admin_source_cidrs"></a> [admin\_source\_cidrs](#input\_admin\_source\_cidrs) | Required when enable\_admin\_ingress=true. Use trusted restricted CIDRs of one address family; unrestricted /0 ranges are rejected. | `list(string)` | `[]` | no |
| <a name="input_artifacts_directory"></a> [artifacts\_directory](#input\_artifacts\_directory) | Optional artifact directory relative to the root module. Update when generated files must be stored elsewhere. | `string` | `"generated"` | no |
| <a name="input_bastion_assign_public_ip"></a> [bastion\_assign\_public\_ip](#input\_bastion\_assign\_public\_ip) | Assign a public IP to the bastion by default. Set false and disable direct admin ingress for private IAP access. | `bool` | `true` | no |
| <a name="input_bastion_enable_http"></a> [bastion\_enable\_http](#input\_bastion\_enable\_http) | Opt in to bastion TCP 80 from restricted admin\_source\_cidrs. Requires an enabled bastion and nonempty trusted CIDRs. | `bool` | `false` | no |
| <a name="input_bastion_http01_enabled"></a> [bastion\_http01\_enabled](#input\_bastion\_http01\_enabled) | Opt in to public IPv4 TCP 80 for bastion HTTP-01. Requires an enabled bastion with a public IPv4 address. | `bool` | `false` | no |
| <a name="input_bastion_machine_type"></a> [bastion\_machine\_type](#input\_bastion\_machine\_type) | Bastion machine type. Review capacity for bootstrap and workload needs. | `string` | `"e2-medium"` | no |
| <a name="input_bastion_ssh_private_key_file"></a> [bastion\_ssh\_private\_key\_file](#input\_bastion\_ssh\_private\_key\_file) | Optional existing SSH private key path. Null generates a key in the execution directory when the bastion uses instance-metadata SSH. | `string` | `null` | no |
| <a name="input_bastion_ssh_username"></a> [bastion\_ssh\_username](#input\_bastion\_ssh\_username) | Linux username for instance-metadata SSH access when OS Login is disabled. | `string` | `"cloudera"` | no |
| <a name="input_bastion_ssh_users"></a> [bastion\_ssh\_users](#input\_bastion\_ssh\_users) | Conditional. When enable\_bastion=true, add user:, group:, or serviceAccount: members that need OS Login/IAP access. | `set(string)` | `[]` | no |
| <a name="input_bastion_static_ip_name"></a> [bastion\_static\_ip\_name](#input\_bastion\_static\_ip\_name) | Existing or new regional address resource name; null uses <prefix>-bastion-ip. | `string` | `null` | no |
| <a name="input_bastion_subnet_key"></a> [bastion\_subnet\_key](#input\_bastion\_subnet\_key) | Conditional. When enable\_bastion=true, set to a key present in subnets. | `string` | `"services"` | no |
| <a name="input_bastion_use_static_ip"></a> [bastion\_use\_static\_ip](#input\_bastion\_use\_static\_ip) | Reserve the bastion's assigned public IPv4 address without changing the VM. Review existing reservations and import before applying. | `bool` | `true` | no |
| <a name="input_bastion_zone"></a> [bastion\_zone](#input\_bastion\_zone) | Optional bastion zone override. Leave null to use <region>-b. | `string` | `null` | no |
| <a name="input_cost_bastion_boot_disk_gib_monthly_usd"></a> [cost\_bastion\_boot\_disk\_gib\_monthly\_usd](#input\_cost\_bastion\_boot\_disk\_gib\_monthly\_usd) | Optional operator-verified USD monthly rate per GiB for the bastion's pd-balanced boot disk. | `number` | `null` | no |
| <a name="input_cost_bastion_compute_hourly_usd"></a> [cost\_bastion\_compute\_hourly\_usd](#input\_cost\_bastion\_compute\_hourly\_usd) | Optional operator-verified USD hourly rate for the configured bastion machine type and zone. | `number` | `null` | no |
| <a name="input_cost_bastion_public_ipv4_hourly_usd"></a> [cost\_bastion\_public\_ipv4\_hourly\_usd](#input\_cost\_bastion\_public\_ipv4\_hourly\_usd) | Optional operator-verified USD price per in-use bastion public IPv4 address per hour. Null reports the estimate as unavailable. | `number` | `null` | no |
| <a name="input_cost_filestore_capacity_gib_monthly_usd"></a> [cost\_filestore\_capacity\_gib\_monthly\_usd](#input\_cost\_filestore\_capacity\_gib\_monthly\_usd) | Optional operator-verified USD monthly rate per GiB for the configured Filestore tier and location. | `number` | `null` | no |
| <a name="input_billing_account"></a> [billing\_account](#input\_billing\_account) | Conditional. Required when create\_project=true; otherwise leave null. | `string` | `null` | no |
| <a name="input_ccf_api_path"></a> [ccf\_api\_path](#input\_ccf\_api\_path) | Required only in script mode. Set the verified absolute CCF API path beginning with /; otherwise leave null. | `string` | `null` | no |
| <a name="input_ccf_base_url"></a> [ccf\_base\_url](#input\_ccf\_base\_url) | Conditional. Required when hosted registration is enabled; set the HTTPS CCF base URL, otherwise leave null. | `string` | `null` | no |
| <a name="input_ccf_cloud_credential_name"></a> [ccf\_cloud\_credential\_name](#input\_ccf\_cloud\_credential\_name) | Conditional. Required when hosted registration is enabled; set the desired CCF-side credential name, otherwise leave null. | `string` | `null` | no |
| <a name="input_ccf_dns_base_domain"></a> [ccf\_dns\_base\_domain](#input\_ccf\_dns\_base\_domain) | Owned DNS base used to form the CCF child zone <prefix>.<ccf\_dns\_base\_domain>; required when either CCF zone is enabled. | `string` | `null` | no |
| <a name="input_ccf_domain"></a> [ccf\_domain](#input\_ccf\_domain) | Conditional. Required when hosted registration is enabled; otherwise leave null. | `string` | `null` | no |
| <a name="input_ccf_gcp_service_account_key_json"></a> [ccf\_gcp\_service\_account\_key\_json](#input\_ccf\_gcp\_service\_account\_key\_json) | Conditional credential choice. When hosted registration is enabled, set this or ccf\_gcp\_workload\_identity, not both; otherwise leave null. | `string` | `null` | no |
| <a name="input_ccf_gcp_workload_identity"></a> [ccf\_gcp\_workload\_identity](#input\_ccf\_gcp\_workload\_identity) | Conditional credential choice. When hosted registration is enabled, set this or ccf\_gcp\_service\_account\_key\_json, not both; otherwise leave null. | <pre>object({<br/>    audience                          = string<br/>    service_account_impersonation_url = string<br/>    subject_token_type                = string<br/>    token_url                         = string<br/>    credential_source_json            = string<br/>  })</pre> | `null` | no |
| <a name="input_ccf_organization"></a> [ccf\_organization](#input\_ccf\_organization) | Conditional. Required when hosted registration is enabled; otherwise leave null. | `string` | `null` | no |
| <a name="input_ccf_payload_template_path"></a> [ccf\_payload\_template\_path](#input\_ccf\_payload\_template\_path) | Required only in script mode. Set the verified payload template path; otherwise leave null. | `string` | `null` | no |
| <a name="input_ccf_registration_mode"></a> [ccf\_registration\_mode](#input\_ccf\_registration\_mode) | Use manual for a no-call handoff. Use script only with a verified external transport, API path, and payload template. | `string` | `"manual"` | no |
| <a name="input_ccf_robot_access_key"></a> [ccf\_robot\_access\_key](#input\_ccf\_robot\_access\_key) | Sensitive conditional input. Required when hosted registration is enabled; otherwise leave null. | `string` | `null` | no |
| <a name="input_ccf_robot_secret_key"></a> [ccf\_robot\_secret\_key](#input\_ccf\_robot\_secret\_key) | Sensitive conditional input. Required when hosted registration is enabled; otherwise leave null. | `string` | `null` | no |
| <a name="input_ccf_transport_script"></a> [ccf\_transport\_script](#input\_ccf\_transport\_script) | Required only in script mode. Set the verified transport executable path; otherwise leave null. | `string` | `null` | no |
| <a name="input_confirm_no_existing_parent_ns_or_ds"></a> [confirm\_no\_existing\_parent\_ns\_or\_ds](#input\_confirm\_no\_existing\_parent\_ns\_or\_ds) | Confirm that the Google parent has no existing NS or DS record at the child name after inspecting it. | `bool` | `false` | no |
| <a name="input_create_parent_dns_delegation"></a> [create\_parent\_dns\_delegation](#input\_create\_parent\_dns\_delegation) | Create the CCF public zone's parent NS delegation; disable for manual or separately managed delegation. | `bool` | `true` | no |
| <a name="input_create_project"></a> [create\_project](#input\_create\_project) | Optional. Keep false to reuse project\_id. Set true only with billing\_account and exactly one of organization\_id or folder\_id. | `bool` | `false` | no |
| <a name="input_create_service_account"></a> [create\_service\_account](#input\_create\_service\_account) | Operational default. Keep true to create the downstream identity. Set false only with existing\_service\_account\_email and with key/bundle creation disabled. | `bool` | `true` | no |
| <a name="input_create_service_account_key"></a> [create\_service\_account\_key](#input\_create\_service\_account\_key) | Operational default creates a JSON key. Set false together with write\_local\_credential\_bundle=false for WIF when the downstream consumer supports it; the documented CCF Google credential form requires a JSON key. | `bool` | `true` | no |
| <a name="input_create_vpc"></a> [create\_vpc](#input\_create\_vpc) | Keep true to create <prefix>-vpc. Set false only when reusing a VPC, and then set existing\_network. | `bool` | `true` | no |
| <a name="input_credential_bundle_filename"></a> [credential\_bundle\_filename](#input\_credential\_bundle\_filename) | Optional bundle filename override. Leave null for <prefix>-gcp-credentials.json; set only a .json basename, not a path. | `string` | `null` | no |
| <a name="input_dns_base_domain"></a> [dns\_base\_domain](#input\_dns\_base\_domain) | Legacy alias for ccf\_dns\_base\_domain. Use ccf\_dns\_base\_domain in new configurations. | `string` | `null` | no |
| <a name="input_dns_zones"></a> [dns\_zones](#input\_dns\_zones) | Additional managed zones, independent of the default CCF zones. | <pre>map(object({<br/>    dns_name           = string<br/>    visibility         = optional(string, "private")<br/>    description        = optional(string)<br/>    network_self_links = optional(list(string), [])<br/>    force_destroy      = optional(bool, false)<br/>    enable_dnssec      = optional(bool, true)<br/>    labels             = optional(map(string), {})<br/>    parent_zone_name   = optional(string)<br/>    parent_project_id  = optional(string)<br/>  }))</pre> | `{}` | no |
| <a name="input_enable_admin_ingress"></a> [enable\_admin\_ingress](#input\_enable\_admin\_ingress) | Direct admin ingress is enabled by default and requires restricted admin\_source\_cidrs. Set false for IAP-only access. | `bool` | `true` | no |
| <a name="input_enable_bastion"></a> [enable\_bastion](#input\_enable\_bastion) | Create an administration VM by default. Review its subnet, zone, OS Login, users, and public access. | `bool` | `true` | no |
| <a name="input_enable_bastion_bootstrap"></a> [enable\_bastion\_bootstrap](#input\_enable\_bastion\_bootstrap) | Install the bastion startup tools at boot. Set false when VM setup is managed externally. | `bool` | `true` | no |
| <a name="input_enable_ccf_private_dns"></a> [enable\_ccf\_private\_dns](#input\_enable\_ccf\_private\_dns) | Create the CCF private Cloud DNS zone attached to the selected VPC. | `bool` | `true` | no |
| <a name="input_enable_ccf_public_dns"></a> [enable\_ccf\_public\_dns](#input\_enable\_ccf\_public\_dns) | Create the CCF public Cloud DNS zone. | `bool` | `true` | no |
| <a name="input_enable_cloud_nat"></a> [enable\_cloud\_nat](#input\_enable\_cloud\_nat) | Keep true for managed private egress. Set false only when another egress path already exists. | `bool` | `true` | no |
| <a name="input_enable_filestore"></a> [enable\_filestore](#input\_enable\_filestore) | Create a separately billed managed NFS share by default; set false to omit it. | `bool` | `true` | no |
| <a name="input_enable_hosted_ccf_registration"></a> [enable\_hosted\_ccf\_registration](#input\_enable\_hosted\_ccf\_registration) | Keep false until a verified hosted CCF API contract is available. When true, populate all required CCF and credential inputs. | `bool` | `false` | no |
| <a name="input_enable_iap_ssh"></a> [enable\_iap\_ssh](#input\_enable\_iap\_ssh) | Keep true for IAP-based SSH to admin-tagged instances. Set false only when IAP access is not used. | `bool` | `true` | no |
| <a name="input_enable_internal_ingress"></a> [enable\_internal\_ingress](#input\_enable\_internal\_ingress) | Keep true to allow internal traffic between configured subnet CIDRs. Set false only when firewall policy is managed externally. | `bool` | `true` | no |
| <a name="input_enable_os_login"></a> [enable\_os\_login](#input\_enable\_os\_login) | Set true for IAM-managed bastion access instead of the default instance-metadata SSH key. | `bool` | `false` | no |
| <a name="input_enable_required_apis"></a> [enable\_required\_apis](#input\_enable\_required\_apis) | Keep true to enable APIs required by selected features. Set false only when API lifecycle is managed externally. | `bool` | `true` | no |
| <a name="input_enable_storage"></a> [enable\_storage](#input\_enable\_storage) | Create a managed GCS artifact bucket by default; set false to omit it. | `bool` | `true` | no |
| <a name="input_enable_targeted_ingress"></a> [enable\_targeted\_ingress](#input\_enable\_targeted\_ingress) | Opt in to specified CIDRs for the created bastion, Filestore NFS exports, and explicitly tagged VMs. | `bool` | `false` | no |
| <a name="input_existing_network"></a> [existing\_network](#input\_existing\_network) | Conditional. Required when create\_vpc=false; set a network name/self-link. Leave null when creating the VPC. | `string` | `null` | no |
| <a name="input_existing_service_account_email"></a> [existing\_service\_account\_email](#input\_existing\_service\_account\_email) | Conditional. Required when create\_service\_account=false; otherwise leave null. | `string` | `null` | no |
| <a name="input_filestore_allowed_cidrs"></a> [filestore\_allowed\_cidrs](#input\_filestore\_allowed\_cidrs) | Conditional restricted IPv4 NFS client CIDRs. Leave empty to allow only the configured subnet CIDRs; /0 ranges are rejected. | `set(string)` | `[]` | no |
| <a name="input_filestore_capacity_gb"></a> [filestore\_capacity\_gb](#input\_filestore\_capacity\_gb) | Conditional Filestore share capacity in GiB. BASIC\_HDD requires 1024-65433; BASIC\_SSD requires 2560-65433. | `number` | `1024` | no |
| <a name="input_filestore_connect_mode"></a> [filestore\_connect\_mode](#input\_filestore\_connect\_mode) | Filestore network connection mode. Use PRIVATE\_SERVICE\_ACCESS for a service-project instance on a Shared VPC; the host administrator must establish private services access first. | `string` | `"DIRECT_PEERING"` | no |
| <a name="input_filestore_location"></a> [filestore\_location](#input\_filestore\_location) | Conditional Filestore zone. Leave null to use <region>-b; must be set to a supported zone when enable\_filestore=true. | `string` | `null` | no |
| <a name="input_filestore_tier"></a> [filestore\_tier](#input\_filestore\_tier) | Conditional Filestore tier. BASIC\_HDD and BASIC\_SSD are supported when enable\_filestore=true. | `string` | `"BASIC_HDD"` | no |
| <a name="input_folder_id"></a> [folder\_id](#input\_folder\_id) | Conditional. When create\_project=true, set this or organization\_id, not both. Leave null when reusing a project or using organization\_id. | `string` | `null` | no |
| <a name="input_impersonate_service_account"></a> [impersonate\_service\_account](#input\_impersonate\_service\_account) | Optional. Set to a service-account email only when Terraform should use impersonation; otherwise leave null. | `string` | `null` | no |
| <a name="input_labels"></a> [labels](#input\_labels) | Optional additional labels. Update to add organizational labels; deployment and component labels are enforced separately. | `map(string)` | <pre>{<br/>  "managed_by": "terraform",<br/>  "workload": "cloudera-csk"<br/>}</pre> | no |
| <a name="input_nat_min_ports_per_vm"></a> [nat\_min\_ports\_per\_vm](#input\_nat\_min\_ports\_per\_vm) | Optional NAT sizing. Update only when workload port allocation requires it; must be a power of two from 32 to 65536. | `number` | `64` | no |
| <a name="input_network_project_id"></a> [network\_project\_id](#input\_network\_project\_id) | Optional Shared VPC host project. Set when network resources belong to another project; otherwise leave null. | `string` | `null` | no |
| <a name="input_organization_id"></a> [organization\_id](#input\_organization\_id) | Conditional. When create\_project=true, set this or folder\_id, not both. Leave null when reusing a project or using folder\_id. | `string` | `null` | no |
| <a name="input_parent_dns_managed_zone"></a> [parent\_dns\_managed\_zone](#input\_parent\_dns\_managed\_zone) | Existing public Cloud DNS parent managed-zone resource name. | `string` | `""` | no |
| <a name="input_parent_dns_project_id"></a> [parent\_dns\_project\_id](#input\_parent\_dns\_project\_id) | Project containing the Cloud DNS parent zone; empty uses project\_id. | `string` | `""` | no |
| <a name="input_parent_dns_provider"></a> [parent\_dns\_provider](#input\_parent\_dns\_provider) | Parent DNS provider: route53 or google. | `string` | `"route53"` | no |
| <a name="input_parent_dns_zone_name"></a> [parent\_dns\_zone\_name](#input\_parent\_dns\_zone\_name) | Legacy alias for route53\_parent\_zone\_domain. Use route53\_parent\_zone\_domain in new configurations. | `string` | `""` | no |
| <a name="input_prefix"></a> [prefix](#input\_prefix) | Required deployment identity. Update once per environment; it derives default names, labels, and artifact filenames. | `string` | `"cldr-csk"` | no |
| <a name="input_project_id"></a> [project\_id](#input\_project\_id) | Required. Set to the GCP project ID to create or reuse. | `string` | n/a | yes |
| <a name="input_project_name"></a> [project\_name](#input\_project\_name) | Optional. Set only when create\_project=true and a display name different from project\_id is required; otherwise leave null. | `string` | `null` | no |
| <a name="input_region"></a> [region](#input\_region) | Required deployment region used by regional resources unless a resource-specific region is provided. | `string` | `"us-central1"` | no |
| <a name="input_route53_access_key_id"></a> [route53\_access\_key\_id](#input\_route53\_access\_key\_id) | Route 53 access key ID, supplied in protected tfvars or TF\_VAR\_route53\_access\_key\_id. | `string` | `""` | no |
| <a name="input_route53_parent_zone_domain"></a> [route53\_parent\_zone\_domain](#input\_route53\_parent\_zone\_domain) | DNS name of the existing public Route 53 hosted zone where the CCF child NS delegation is created. | `string` | `""` | no |
| <a name="input_route53_region"></a> [route53\_region](#input\_route53\_region) | AWS provider region for Route 53. | `string` | `"us-east-1"` | no |
| <a name="input_route53_secret_access_key"></a> [route53\_secret\_access\_key](#input\_route53\_secret\_access\_key) | Route 53 secret access key, supplied in protected tfvars or TF\_VAR\_route53\_secret\_access\_key. | `string` | `""` | no |
| <a name="input_route53_session_token"></a> [route53\_session\_token](#input\_route53\_session\_token) | Optional session token for temporary Route 53 credentials. | `string` | `""` | no |
| <a name="input_routing_mode"></a> [routing\_mode](#input\_routing\_mode) | Optional VPC dynamic routing mode. Keep REGIONAL unless GLOBAL routing is explicitly required. | `string` | `"REGIONAL"` | no |
| <a name="input_service_account_id"></a> [service\_account\_id](#input\_service\_account\_id) | Optional created-account ID override. Leave null for the prefix-derived value; set only when an explicit ID is required. | `string` | `null` | no |
| <a name="input_service_account_project_roles"></a> [service\_account\_project\_roles](#input\_service\_account\_project\_roles) | Update only from authenticated Cloudera requirements. Empty grants no project-level permissions; do not add guessed broad roles. | `set(string)` | `[]` | no |
| <a name="input_storage_bucket_name"></a> [storage\_bucket\_name](#input\_storage\_bucket\_name) | Optional bucket name override used only when enable\_storage=true. Leave null for <project\_id>-<prefix>-artifacts. | `string` | `null` | no |
| <a name="input_storage_force_destroy"></a> [storage\_force\_destroy](#input\_storage\_force\_destroy) | Destructive option used only with storage. Keep false for production; set true only when deletion of non-empty buckets is intentional. | `bool` | `false` | no |
| <a name="input_storage_retention_days"></a> [storage\_retention\_days](#input\_storage\_retention\_days) | Optional storage retention lock in days. Leave null for no retention policy; set before creation when retention is required. | `number` | `null` | no |
| <a name="input_subnets"></a> [subnets](#input\_subnets) | Review before apply. Created entries require cidr; reused entries require create=false and a full existing\_self\_link. | <pre>map(object({<br/>    region                = optional(string)<br/>    cidr                  = optional(string)<br/>    create                = optional(bool, true)<br/>    existing_self_link    = optional(string)<br/>    private_google_access = optional(bool, true)<br/>    secondary_ip_ranges   = optional(map(string), {})<br/>    enable_flow_logs      = optional(bool, true)<br/>    flow_logs_sampling    = optional(number, 0.5)<br/>    flow_logs_metadata    = optional(string, "INCLUDE_ALL_METADATA")<br/>    purpose               = optional(string)<br/>    role                  = optional(string)<br/>  }))</pre> | <pre>{<br/>  "csk": {<br/>    "cidr": "10.40.0.0/20"<br/>  },<br/>  "services": {<br/>    "cidr": "10.40.16.0/22"<br/>  }<br/>}</pre> | no |
| <a name="input_targeted_ingress_source_cidrs"></a> [targeted\_ingress\_source\_cidrs](#input\_targeted\_ingress\_source\_cidrs) | Restricted IPv4 CIDRs allowed by the optional all-protocol VM firewall rule. | `list(string)` | `[]` | no |
| <a name="input_targeted_ingress_target_tags"></a> [targeted\_ingress\_target\_tags](#input\_targeted\_ingress\_target\_tags) | Explicit VM network tags targeted by the optional all-protocol ingress rule; no tags are assigned by this module. | `list(string)` | `[]` | no |
| <a name="input_workload_identity_principals"></a> [workload\_identity\_principals](#input\_workload\_identity\_principals) | Conditional WIF setting. Populate principal:// or principalSet:// members for keyless impersonation; otherwise leave empty. | `set(string)` | `[]` | no |
| <a name="input_write_artifacts"></a> [write\_artifacts](#input\_write\_artifacts) | Keep true to write non-secret prerequisites and cost files. Set false when artifact generation is managed externally. | `bool` | `true` | no |
| <a name="input_write_local_credential_bundle"></a> [write\_local\_credential\_bundle](#input\_write\_local\_credential\_bundle) | Operational default writes the mode-0600 key bundle. Set false together with create\_service\_account\_key=false for WIF/no-key. | `bool` | `true` | no |

## Outputs

| Name | Description |
|------|-------------|
| <a name="output_admin_access"></a> [admin\_access](#output\_admin\_access) | Optional bastion and administrative access metadata. |
| <a name="output_bastion"></a> [bastion](#output\_bastion) | Optional bastion connection metadata. |
| <a name="output_bastion_ssh_command"></a> [bastion\_ssh\_command](#output\_bastion\_ssh\_command) | SSH command for a public bastion using instance-metadata SSH, or null otherwise. |
| <a name="output_bastion_ssh_private_key_file"></a> [bastion\_ssh\_private\_key\_file](#output\_bastion\_ssh\_private\_key\_file) | Path to the generated or explicitly reused bastion SSH private key, or null when instance-metadata SSH is disabled. |
| <a name="output_ccf_dns_zones"></a> [ccf\_dns\_zones](#output\_ccf\_dns\_zones) | Default CCF Cloud DNS zone identifiers and public delegation name servers. |
| <a name="output_cost_assumptions_report"></a> [cost\_assumptions\_report](#output\_cost\_assumptions\_report) | Human-readable cost and architecture assumptions. |
| <a name="output_cost_report_file"></a> [cost\_report\_file](#output\_cost\_report\_file) | Path to the generated cost and assumptions report. |
| <a name="output_credential_bundle_file"></a> [credential\_bundle\_file](#output\_credential\_bundle\_file) | Path to the default-on mode-0600 local credential bundle. Treat the path and file as sensitive; disable key and bundle creation for WIF. |
| <a name="output_credential_bundle_status"></a> [credential\_bundle\_status](#output\_credential\_bundle\_status) | Non-secret local credential bundle status. |
| <a name="output_dns_zones"></a> [dns\_zones](#output\_dns\_zones) | Cloud DNS zone metadata and delegation name servers. |
| <a name="output_filestore"></a> [filestore](#output\_filestore) | Optional managed NFS share metadata and mount command. |
| <a name="output_firewall_rule_names"></a> [firewall\_rule\_names](#output\_firewall\_rule\_names) | Created firewall rule names. |
| <a name="output_hosted_ccf_registration_status"></a> [hosted\_ccf\_registration\_status](#output\_hosted\_ccf\_registration\_status) | Non-secret status of the optional hosted CCF handoff. |
| <a name="output_identity"></a> [identity](#output\_identity) | Non-secret downstream identity IDs, role assignments, scopes, and credential strategy. |
| <a name="output_modeled_costs"></a> [modeled\_costs](#output\_modeled\_costs) | Configuration-based USD monthly cost components; null means an enabled component has no operator-supplied rate. This is not a total or actual bill. |
| <a name="output_nat_status"></a> [nat\_status](#output\_nat\_status) | Regional Cloud NAT enablement and resource names. |
| <a name="output_network"></a> [network](#output\_network) | Network, subnet, firewall, and NAT metadata. |
| <a name="output_network_self_link"></a> [network\_self\_link](#output\_network\_self\_link) | Created or reused VPC self-link. |
| <a name="output_prerequisites_json"></a> [prerequisites\_json](#output\_prerequisites\_json) | Non-secret prerequisites document for downstream automation. |
| <a name="output_prerequisites_json_file"></a> [prerequisites\_json\_file](#output\_prerequisites\_json\_file) | Path to the generated non-secret prerequisites JSON file. |
| <a name="output_project_id"></a> [project\_id](#output\_project\_id) | Target GCP project ID. |
| <a name="output_resource_names"></a> [resource\_names](#output\_resource\_names) | Prefix-driven effective names for created resources and generated artifacts. |
| <a name="output_service_account_email"></a> [service\_account\_email](#output\_service\_account\_email) | Downstream CSK/CCF service account identity. |
| <a name="output_storage"></a> [storage](#output\_storage) | Optional storage status and identifiers. |
| <a name="output_storage_bucket"></a> [storage\_bucket](#output\_storage\_bucket) | Optional downstream artifact bucket. |
| <a name="output_subnet_self_links"></a> [subnet\_self\_links](#output\_subnet\_self\_links) | Configured subnet self-links by logical name. |
<!-- END_TF_DOCS -->
