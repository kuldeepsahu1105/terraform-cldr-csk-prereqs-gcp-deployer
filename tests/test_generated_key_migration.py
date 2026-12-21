#!/usr/bin/env python3
"""Verify generated-key checkout migration with real local-only providers."""

import json
import hashlib
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
OLD_PATH = '  bastion_key_path     = var.bastion_ssh_private_key_file == null ? abspath("${path.root}/${var.prefix}-bastion-ssh-key.pem") : abspath(pathexpand(var.bastion_ssh_private_key_file))'
NEW_PATH = """  bastion_key_path = var.bastion_ssh_private_key_file != null ? abspath(pathexpand(var.bastion_ssh_private_key_file)) : (
    var.bastion_generated_key_path != null ? var.bastion_generated_key_path : abspath("${path.root}/${var.prefix}-bastion-ssh-key.pem")
  )"""
CONFIG = """
terraform {
  required_providers {
    local = { source = "hashicorp/local", version = "~> 2.5" }
    tls = { source = "hashicorp/tls", version = "~> 4.0" }
  }
}
variable "prefix" { default = "fixture" }
variable "enable_bastion" { default = true }
variable "enable_os_login" { default = false }
variable "bastion_assign_public_ip" { default = true }
variable "bastion_ssh_username" { default = "cloudera" }
variable "bastion_ssh_private_key_file" { default = null }
variable "bastion_generated_key_path" { default = null }
module "network" { source = "./network" }
output "key_path" { value = local.bastion_key_path }
"""


class GeneratedKeyMigrationTest(unittest.TestCase):
    def run_terraform(self, directory, *args):
        result = subprocess.run(["terraform", *args], cwd=directory, text=True,
                                capture_output=True, check=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout

    def test_move_preserves_managed_key_and_interrupted_rerun(self):
        with tempfile.TemporaryDirectory(prefix="csk-key-migration-") as directory:
            root = Path(directory)
            old, new = root / "old", root / "new"
            source = (ROOT / "bastion-ssh.tf").read_text()
            self.assertEqual(source.count(NEW_PATH), 1)
            for path, ssh in ((old, source.replace(NEW_PATH, OLD_PATH)), (new, source)):
                path.mkdir()
                (path / "network").mkdir()
                (path / "network/outputs.tf").write_text(
                    'output "bastion" { value = { external_ip = "192.0.2.4" } }\n'
                )
                (path / "main.tf").write_text(CONFIG)
                (path / "bastion-ssh.tf").write_text(ssh)
                shutil.copyfile(ROOT / ".terraform.lock.hcl", path / ".terraform.lock.hcl")
                self.run_terraform(path, "init", "-backend=false", "-input=false", "-no-color",
                                   f"-plugin-dir={ROOT / '.terraform/providers'}")

            self.run_terraform(old, "apply", "-auto-approve", "-input=false", "-no-color")
            key = (old / "fixture-bastion-ssh-key.pem").resolve()
            original = key.read_bytes()
            state = json.loads((old / "terraform.tfstate").read_text())
            resources = {r["type"]: r["instances"][0]["attributes"] for r in state["resources"]}
            file_state, tls_state = resources["local_sensitive_file"], resources["tls_private_key"]
            self.assertEqual(file_state["filename"], str(key))
            self.assertEqual(file_state["file_permission"], "0600")
            self.assertEqual(file_state["directory_permission"], "0700")
            self.assertEqual(file_state["content_sha256"], hashlib.sha256(original).hexdigest())
            self.assertEqual(file_state["content"].encode(), original)
            self.assertEqual(tls_state["private_key_pem"].encode(), original)
            shutil.copyfile(old / "terraform.tfstate", new / "terraform.tfstate")

            def plan(filename, *variables):
                self.run_terraform(new, "plan", "-input=false", "-no-color", f"-out={filename}", *variables)
                return json.loads(self.run_terraform(new, "show", "-json", filename))

            unbound = plan("unbound.tfplan")
            actions = {r["address"]: r["change"]["actions"] for r in unbound["resource_changes"]}
            self.assertEqual(actions["local_sensitive_file.bastion_key[0]"], ["delete", "create"])
            self.assertEqual(key.read_bytes(), original)
            binding = f"-var=bastion_generated_key_path={key}"
            first = plan("interrupted.tfplan", binding)
            second = plan("reviewed.tfplan", binding)
            for saved in (first, second):
                actions = {r["address"]: r["change"]["actions"] for r in saved["resource_changes"]}
                key_change = next(r for r in saved["resource_changes"] if r["address"] == "local_sensitive_file.bastion_key[0]")
                self.assertEqual(actions["local_sensitive_file.bastion_key[0]"], ["no-op"],
                                 str({"reason": key_change.get("action_reason"),
                                      "replace_paths": key_change["change"].get("replace_paths"),
                                      "before_filename": key_change["change"]["before"]["filename"],
                                      "after_filename": key_change["change"]["after"]["filename"],
                                      "all_actions": actions}))
                self.assertEqual(actions["tls_private_key.bastion[0]"], ["no-op"])
                self.assertEqual(saved["output_changes"]["key_path"]["actions"], ["no-op"])
            self.assertEqual(key.read_bytes(), original)
            self.run_terraform(new, "apply", "-input=false", "-no-color", "reviewed.tfplan")
            rerun = plan("rerun.tfplan", binding)
            self.assertTrue(all(r["change"]["actions"] == ["no-op"] for r in rerun["resource_changes"]))
            self.assertEqual(key.read_bytes(), original)
            self.assertFalse((new / key.name).exists())


if __name__ == "__main__":
    unittest.main()
