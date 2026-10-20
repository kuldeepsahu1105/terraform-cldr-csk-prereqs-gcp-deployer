output "status" {
  value = var.mode == "manual" ? "manual-contract-required" : "external-transport-configured"
}
