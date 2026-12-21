locals {
  bastion_metadata_ssh = var.enable_bastion && !var.enable_os_login
  bastion_key_path = var.bastion_ssh_private_key_file != null ? abspath(pathexpand(var.bastion_ssh_private_key_file)) : (
    var.bastion_generated_key_path != null ? var.bastion_generated_key_path : abspath("${path.root}/${var.prefix}-bastion-ssh-key.pem")
  )
  bastion_public_key  = !local.bastion_metadata_ssh ? null : var.bastion_ssh_private_key_file == null ? tls_private_key.bastion[0].public_key_openssh : data.tls_public_key.bastion[0].public_key_openssh
  bastion_ssh_command = local.bastion_metadata_ssh && var.bastion_assign_public_ip ? "ssh -i '${replace(local.bastion_key_path, "'", "'\"'\"'")}' ${var.bastion_ssh_username}@${module.network.bastion.external_ip}" : null
}

resource "tls_private_key" "bastion" {
  count     = local.bastion_metadata_ssh && var.bastion_ssh_private_key_file == null ? 1 : 0
  algorithm = "RSA"
  rsa_bits  = 4096
}

data "tls_public_key" "bastion" {
  count = local.bastion_metadata_ssh && var.bastion_ssh_private_key_file != null ? 1 : 0

  private_key_openssh = startswith(file(local.bastion_key_path), "-----BEGIN OPENSSH PRIVATE KEY-----") ? file(local.bastion_key_path) : null
  private_key_pem     = startswith(file(local.bastion_key_path), "-----BEGIN OPENSSH PRIVATE KEY-----") ? null : file(local.bastion_key_path)
}

resource "local_sensitive_file" "bastion_key" {
  count = local.bastion_metadata_ssh && var.bastion_ssh_private_key_file == null ? 1 : 0

  filename             = local.bastion_key_path
  content              = tls_private_key.bastion[0].private_key_pem
  file_permission      = "0600"
  directory_permission = "0700"
}
