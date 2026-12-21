#!/usr/bin/env python3
"""Verify removal of legacy open ingress with stale, disabled inputs."""

import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

from test_guarded_bastion import assert_mock_teardown_or_success


ROOT = Path(__file__).resolve().parents[1]
LEGACY_BYPASS = 'variable "test_allow_legacy_open" {\n  type = bool\n  default = false\n}\n'
TEST = """
mock_provider "google" {
  mock_resource "google_compute_instance" {
    defaults = { network_interface = { access_config = { nat_ip = "192.0.2.4", network_tier = "PREMIUM" } } }
  }
}
mock_provider "aws" {}
mock_provider "local" {}
mock_provider "tls" {}

variables {
  project_id                    = "example-csk-project"
  dns_base_domain               = "example.com"
  create_parent_dns_delegation  = false
  write_artifacts               = false
  write_local_credential_bundle = false
  create_service_account_key    = false
  enable_bastion                = true
  bastion_use_static_ip         = false
  enable_storage                = false
  enable_filestore              = true
  admin_source_cidrs            = ["0.0.0.0/0"]
  targeted_ingress_source_cidrs = ["0.0.0.0/0"]
  targeted_ingress_target_tags  = ["approved-ccf-ingress"]
}

run "legacy" {
  command = apply
  variables {
    test_allow_legacy_open  = true
    enable_admin_ingress    = true
    enable_targeted_ingress = true
  }
}
run "disable" {
  command = plan
  variables {
    test_allow_legacy_open   = false
    enable_admin_ingress    = false
    enable_targeted_ingress = false
  }
}
run "disable_apply" {
  command = apply
  variables {
    test_allow_legacy_open   = false
    enable_admin_ingress    = false
    enable_targeted_ingress = false
  }
}
run "rerun" {
  command = plan
  variables {
    test_allow_legacy_open   = false
    enable_admin_ingress    = false
    enable_targeted_ingress = false
  }
}
"""


def replace_once(path, old, new):
    content = path.read_text()
    if content.count(old) != 1:
        raise AssertionError(f"Expected one legacy test insertion point in {path}")
    path.write_text(content.replace(old, new))


class IngressRemediationTest(unittest.TestCase):
    def test_removes_legacy_rules_and_filestore_export(self):
        with tempfile.TemporaryDirectory(prefix="gcp-mock-ingress-") as directory:
            root = Path(directory) / "workspace"
            root.mkdir()
            for path in ROOT.glob("*.tf"):
                if path.name != "override.tf" and not path.name.endswith("_override.tf"):
                    shutil.copy2(path, root / path.name)
            shutil.copy2(ROOT / ".terraform.lock.hcl", root / ".terraform.lock.hcl")
            for name in ("modules", "scripts"):
                shutil.copytree(
                    ROOT / name, root / name,
                    ignore=shutil.ignore_patterns(
                        ".terraform", "__pycache__", "*.tfstate*", "*.tfvars",
                        "*.pem", "*.key", "override.tf", "*_override.tf",
                    ),
                )
            (root / ".terraform").symlink_to(ROOT / ".terraform", target_is_directory=True)
            for path in (root / "variables.tf", root / "modules/network/variables.tf"):
                content = path.read_text()
                content += "\n" + LEGACY_BYPASS
                content = content.replace(
                    "!(var.enable_admin_ingress || var.bastion_enable_http) || alltrue(",
                    "var.test_allow_legacy_open || !(var.enable_admin_ingress || var.bastion_enable_http) || alltrue(",
                )
                content = content.replace(
                    "!var.enable_targeted_ingress || alltrue(",
                    "var.test_allow_legacy_open || !var.enable_targeted_ingress || alltrue(",
                )
                path.write_text(content)
            with (root / "modules/filestore/variables.tf").open("a") as out:
                out.write("\n" + LEGACY_BYPASS)
            replace_once(
                root / "modules/filestore/main.tf",
                "condition     = alltrue([for cidr in var.allowed_cidrs",
                "condition     = var.test_allow_legacy_open || alltrue([for cidr in var.allowed_cidrs",
            )
            main = root / "main.tf"
            replace_once(main, 'module "network" {', 'module "network" {\n  test_allow_legacy_open = var.test_allow_legacy_open')
            replace_once(main, 'module "filestore" {', 'module "filestore" {\n  test_allow_legacy_open = var.test_allow_legacy_open')
            tests = root / "remediation-tests"
            tests.mkdir()
            (tests / "remediation.tftest.hcl").write_text(TEST)
            result = subprocess.run(
                ["terraform", "test", "-json", "-verbose", "-test-directory=remediation-tests"],
                cwd=root, text=True, capture_output=True, check=False,
            )
            events = [json.loads(line) for line in result.stdout.splitlines()]
            runs = {
                event["test_run"]["run"]: event["test_run"]["status"]
                for event in events
                if event["type"] == "test_run" and event["test_run"]["progress"] == "complete"
            }
            self.assertEqual(runs, {"legacy": "pass", "disable": "pass", "disable_apply": "pass", "rerun": "pass"})
            assert_mock_teardown_or_success(self, result, events)
            plan = next(
                e["test_plan"] for e in events
                if e["type"] == "test_plan" and e["@testrun"] == "disable"
            )
            changes = {resource["address"]: resource["change"] for resource in plan["resource_changes"]}
            for address in (
                "module.network.google_compute_firewall.admin[0]",
                "module.network.google_compute_firewall.targeted_ingress[0]",
                "module.network.google_compute_firewall.bastion_targeted_ingress[0]",
            ):
                self.assertEqual(changes[address]["actions"], ["delete"])
                self.assertEqual(changes[address]["before"]["source_ranges"], ["0.0.0.0/0"])
            self.assertEqual(changes["module.network.google_compute_instance.bastion[0]"]["actions"], ["no-op"])
            filestore = changes["module.filestore[0].google_filestore_instance.this"]
            self.assertEqual(filestore["actions"], ["update"])
            before = filestore["before"]["file_shares"][0]["nfs_export_options"][0]["ip_ranges"]
            after = filestore["after"]["file_shares"][0]["nfs_export_options"][0]["ip_ranges"]
            self.assertIn("0.0.0.0/0", before)
            self.assertNotIn("0.0.0.0/0", after)
            rerun = next(
                e["test_plan"] for e in events
                if e["type"] == "test_plan" and e["@testrun"] == "rerun"
            )
            changes = {resource["address"]: resource["change"] for resource in rerun["resource_changes"]}
            self.assertEqual(changes["module.network.google_compute_instance.bastion[0]"]["actions"], ["no-op"])
            self.assertEqual(changes["module.filestore[0].google_filestore_instance.this"]["actions"], ["no-op"])
            for address in (
                "module.network.google_compute_firewall.admin[0]",
                "module.network.google_compute_firewall.targeted_ingress[0]",
                "module.network.google_compute_firewall.bastion_targeted_ingress[0]",
            ):
                self.assertNotIn(address, changes)


if __name__ == "__main__":
    unittest.main()
