variable "project_id" {
  type = string
}

variable "prefix" {
  type = string
}

variable "location" {
  type = string
}

variable "tier" {
  type = string
}

variable "connect_mode" {
  type = string
}

variable "capacity_gb" {
  type = number
}

variable "network" {
  type = string
}

variable "allowed_cidrs" {
  type = list(string)
}

variable "labels" {
  type = map(string)
}
