variable "aws_account_id" {
  description = "Expected AWS account ID for the operator's AWS credentials."
  type        = string
  validation {
    condition     = can(regex("^[0-9]{12}$", var.aws_account_id))
    error_message = "aws_account_id must be a 12-digit AWS account ID."
  }
}

variable "aws_region" {
  description = "AWS provider region."
  type        = string
  validation {
    condition     = length(trimspace(var.aws_region)) > 0
    error_message = "aws_region must not be empty."
  }
}

variable "parent_zone_id" {
  description = "Explicit public Route 53 parent hosted-zone ID."
  type        = string
  validation {
    condition     = can(regex("^Z[A-Z0-9]+$", var.parent_zone_id))
    error_message = "parent_zone_id must be a Route 53 hosted-zone ID without a path prefix."
  }
}

variable "child_dns_name" {
  description = "Exact public CCF zone DNS name from GCP output."
  type        = string
  validation {
    condition = (
      length(trimsuffix(var.child_dns_name, ".")) <= 253 &&
      alltrue([for label in split(".", trimsuffix(var.child_dns_name, ".")) :
        length(label) <= 63 && can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?$", label))
      ])
    )
    error_message = "child_dns_name must be a lowercase DNS name with an optional trailing dot."
  }
}

variable "name_servers" {
  description = "Exact authoritative name servers returned by the GCP public zone."
  type        = list(string)
  validation {
    condition = length(var.name_servers) > 0 && alltrue([for server in var.name_servers :
      length(trimsuffix(server, ".")) <= 253 &&
      alltrue([for label in split(".", trimsuffix(server, ".")) :
        length(label) <= 63 && can(regex("^[a-zA-Z0-9]([a-zA-Z0-9-]*[a-zA-Z0-9])?$", label))
      ])
    ])
    error_message = "name_servers must contain valid authoritative DNS names."
  }
}

variable "confirm_no_existing_ns_or_ds" {
  description = "Operator confirmation that the selected parent has no existing NS or DS record at the child name."
  type        = bool
  default     = false
}
