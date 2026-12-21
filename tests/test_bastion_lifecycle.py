#!/usr/bin/env python3
"""Exercise destructive plans using Terraform's mock provider and isolated test state."""

import json
import pathlib
import shutil
import subprocess
import tempfile
import unittest

from test_guarded_bastion import assert_mock_teardown_or_success


ROOT = pathlib.Path(__file__).resolve().parents[1]

TEST = """
mock_provider "google" {}
mock_provider "local" {}
mock_provider "tls" {}

variables {
  project_id                    = "example-csk-project"
  dns_base_domain               = "example.com"
  create_parent_dns_delegation  = false
  write_artifacts               = false
  write_local_credential_bundle = false
  create_service_account_key    = false
  enable_admin_ingress          = false
  enable_storage                = false
  enable_filestore              = false
}

run "fresh" {
  command = apply
}

run "rerun" {
  command = plan
}

run "unsafe_change" {
  command = plan
  %s
}
"""

FIREWALL_TEST = """
mock_provider "google" {}
mock_provider "local" {}
mock_provider "tls" {}

variables {
  project_id                    = "example-csk-project"
  dns_base_domain               = "example.com"
  create_parent_dns_delegation  = false
  write_artifacts               = false
  write_local_credential_bundle = false
  create_service_account_key    = false
  enable_admin_ingress          = false
  admin_source_cidrs            = ["192.0.2.0/24"]
  enable_storage                = false
  enable_filestore              = false
}

run "fresh" { command = apply }
run "enable_plan" {
  command = plan
  variables {
    bastion_http01_enabled = true
    bastion_enable_http = true
  }
}
run "enable" {
  command = apply
  variables {
    bastion_http01_enabled = true
    bastion_enable_http = true
  }
}
run "rerun" {
  command = plan
  variables {
    bastion_http01_enabled = true
    bastion_enable_http = true
  }
}
run "disable_plan" { command = plan }
"""

GOOGLE_MOCK = """
mock_provider "google" {
  mock_resource "google_compute_instance" {
    defaults = { network_interface = { access_config = { nat_ip = "192.0.2.4", network_tier = "PREMIUM" } } }
  }
}
"""
TEST = TEST.replace('mock_provider "google" {}', GOOGLE_MOCK)
FIREWALL_TEST = FIREWALL_TEST.replace('mock_provider "google" {}', GOOGLE_MOCK)

STATIC_TEST = GOOGLE_MOCK + """
mock_provider "local" {}
mock_provider "tls" {}
variables {
  project_id                    = "example-csk-project"
  dns_base_domain               = "example.com"
  create_parent_dns_delegation  = false
  write_artifacts               = false
  write_local_credential_bundle = false
  create_service_account_key    = false
  enable_admin_ingress          = false
  enable_storage                = false
  enable_filestore              = false
}
run "legacy" {
  command = apply
  variables { bastion_use_static_ip = false }
}
run "promote_plan" { command = plan }
run "promote" { command = apply }
run "rerun" { command = plan }
run "release_plan" {
  command = plan
  variables { bastion_use_static_ip = false }
}
"""

CERTIFICATE_TEST = GOOGLE_MOCK + """
mock_provider "local" {}
mock_provider "tls" {}
variables {
  project_id                    = "example-csk-project"
  ccf_dns_base_domain           = "example.com"
  create_parent_dns_delegation  = false
  write_artifacts               = false
  write_local_credential_bundle = false
  create_service_account_key    = false
  enable_admin_ingress          = false
  enable_storage                = false
  enable_filestore              = false
}
run "fresh" { command = apply }
run "authorization_plan" {
  command = plan
  variables { enable_ccf_managed_certificate = true }
}
run "authorization" {
  command = apply
  variables { enable_ccf_managed_certificate = true }
}
run "authorization_rerun" {
  command = plan
  variables { enable_ccf_managed_certificate = true }
}
run "enable_plan" {
  command = plan
  variables {
    enable_ccf_managed_certificate = true
    ccf_certificate_dns_ready = true
  }
}
run "enable" {
  command = apply
  variables {
    enable_ccf_managed_certificate = true
    ccf_certificate_dns_ready = true
  }
}
run "rerun" {
  command = plan
  variables {
    enable_ccf_managed_certificate = true
    ccf_certificate_dns_ready = true
  }
}
run "revoke_certificate_plan" {
  command = plan
  variables { enable_ccf_managed_certificate = true }
}
run "disable_plan" { command = plan }
run "revoke_certificate" {
  command = apply
  variables { enable_ccf_managed_certificate = true }
}
run "disable_retaining_api" {
  command = plan
  variables { retain_certificate_manager_api = true }
}
"""

DESTROY_TEST = GOOGLE_MOCK + """
mock_provider "local" {}
mock_provider "tls" {}
variables {
  project_id                    = "example-csk-project"
  dns_base_domain               = "example.com"
  create_parent_dns_delegation  = false
  write_artifacts               = false
  write_local_credential_bundle = false
  create_service_account_key    = false
  enable_admin_ingress          = false
  enable_storage                = false
  enable_filestore              = false
}
run "fresh" { command = apply }
run "destroy_plan" {
  command = plan
  variables { enable_bastion = false }
}
run "partial_cleanup" {
  command = apply
  variables { bastion_use_static_ip = false }
}
run "resume_plan" {
  command = plan
  variables { enable_bastion = false }
}
run "destroy" {
  command = apply
  variables { enable_bastion = false }
}
run "completed_plan" {
  command = plan
  variables { enable_bastion = false }
}
"""


class BastionLifecycleTest(unittest.TestCase):
    def test_certificate_enable_rerun_and_removal_preserve_bastion_and_dns(self):
        with tempfile.TemporaryDirectory(prefix=".bastion-lifecycle-", dir=ROOT) as directory:
            pathlib.Path(directory, "safety.tftest.hcl").write_text(CERTIFICATE_TEST)
            result = subprocess.run(
                ["terraform", "test", "-json", "-verbose", "-test-directory=" + pathlib.Path(directory).name],
                cwd=ROOT, text=True, capture_output=True, check=False,
            )
            events = [json.loads(line) for line in result.stdout.splitlines()]
            runs = {
                event["test_run"]["run"]: event["test_run"]["status"]
                for event in events
                if event["type"] == "test_run" and event["test_run"]["progress"] == "complete"
            }
            self.assertEqual(runs, {
                "fresh": "pass", "authorization_plan": "pass", "authorization": "pass",
                "authorization_rerun": "pass", "enable_plan": "pass", "enable": "pass",
                "rerun": "pass", "revoke_certificate_plan": "pass", "disable_plan": "pass",
                "revoke_certificate": "pass", "disable_retaining_api": "pass",
            })
            assert_mock_teardown_or_success(self, result, events)
            plans = {
                event["@testrun"]: {
                    resource["address"]: resource["change"]
                    for resource in event["test_plan"]["resource_changes"]
                }
                for event in events if event["type"] == "test_plan"
            }
            resources = [
                "google_certificate_manager_certificate.ccf[0]",
                "google_certificate_manager_dns_authorization.ccf[0]",
            ]
            for run in ("authorization_plan", "authorization_rerun", "enable_plan", "rerun",
                        "revoke_certificate_plan", "disable_plan", "disable_retaining_api"):
                self.assertEqual(plans[run]["module.network.google_compute_instance.bastion[0]"]["actions"], ["no-op"])
                for address, change in plans[run].items():
                    if "google_dns_" in address:
                        self.assertEqual(change["actions"], ["no-op"], address)
            self.assertEqual(plans["authorization_plan"][resources[1]]["actions"], ["create"])
            self.assertNotIn(resources[0], plans["authorization_plan"])
            self.assertEqual(plans["authorization_rerun"][resources[1]]["actions"], ["no-op"])
            self.assertEqual(plans["enable_plan"][resources[0]]["actions"], ["create"])
            self.assertEqual(plans["enable_plan"][resources[1]]["actions"], ["no-op"])
            self.assertEqual(plans["revoke_certificate_plan"][resources[0]]["actions"], ["delete"])
            self.assertEqual(plans["revoke_certificate_plan"][resources[1]]["actions"], ["no-op"])
            for address in resources:
                self.assertEqual(plans["rerun"][address]["actions"], ["no-op"])
                self.assertEqual(plans["disable_plan"][address]["actions"], ["delete"])
            self.assertEqual(plans["disable_retaining_api"][resources[1]]["actions"], ["delete"])
            self.assertEqual(
                plans["disable_retaining_api"]['google_project_service.required["certificatemanager.googleapis.com"]']["actions"],
                ["no-op"],
            )
            self.assertNotIn(resources[0], plans["disable_retaining_api"])

    def test_explicit_destroy_override_and_resume(self):
        with tempfile.TemporaryDirectory(prefix="gcp-mock-destroy-") as directory:
            root = pathlib.Path(directory) / "workspace"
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
            (root / "modules/network/destroy_override.tf").write_text(
                'resource "google_compute_instance" "bastion" {\n'
                '  lifecycle { prevent_destroy = false }\n}\n'
            )
            tests = root / "destroy-tests"
            tests.mkdir()
            (tests / "destroy.tftest.hcl").write_text(DESTROY_TEST)
            result = subprocess.run(
                ["terraform", "test", "-json", "-verbose", "-test-directory=destroy-tests"],
                cwd=root, text=True, capture_output=True, check=False,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            events = [json.loads(line) for line in result.stdout.splitlines()]
            runs = {
                event["test_run"]["run"]: event["test_run"]["status"]
                for event in events
                if event["type"] == "test_run" and event["test_run"]["progress"] == "complete"
            }
            self.assertEqual(runs, {
                "fresh": "pass", "destroy_plan": "pass", "partial_cleanup": "pass",
                "resume_plan": "pass", "destroy": "pass", "completed_plan": "pass",
            })
            plans = {
                event["@testrun"]: {
                    resource["address"]: resource["change"]
                    for resource in event["test_plan"]["resource_changes"]
                }
                for event in events if event["type"] == "test_plan"
            }
            self.assertEqual(plans["destroy_plan"]["module.network.google_compute_instance.bastion[0]"]["actions"], ["delete"])
            self.assertEqual(plans["destroy_plan"]["module.network.google_compute_address.bastion[0]"]["actions"], ["delete"])
            self.assertEqual(plans["resume_plan"]["module.network.google_compute_instance.bastion[0]"]["actions"], ["delete"])
            self.assertNotIn("module.network.google_compute_address.bastion[0]", plans["resume_plan"])
            self.assertNotIn("module.network.google_compute_instance.bastion[0]", plans["completed_plan"])

    def test_promote_and_release_preserve_bastion(self):
        with tempfile.TemporaryDirectory(prefix=".bastion-lifecycle-", dir=ROOT) as directory:
            pathlib.Path(directory, "safety.tftest.hcl").write_text(STATIC_TEST)
            result = subprocess.run(
                ["terraform", "test", "-json", "-verbose", "-test-directory=" + pathlib.Path(directory).name],
                cwd=ROOT, text=True, capture_output=True, check=False,
            )
            events = [json.loads(line) for line in result.stdout.splitlines()]
            runs = {
                event["test_run"]["run"]: event["test_run"]["status"]
                for event in events
                if event["type"] == "test_run" and event["test_run"]["progress"] == "complete"
            }
            self.assertEqual(runs, {
                "legacy": "pass", "promote_plan": "pass", "promote": "pass",
                "rerun": "pass", "release_plan": "pass",
            })
            assert_mock_teardown_or_success(self, result, events)
            plans = {
                event["@testrun"]: {
                    resource["address"]: resource["change"]
                    for resource in event["test_plan"]["resource_changes"]
                }
                for event in events if event["type"] == "test_plan"
            }
            vm = "module.network.google_compute_instance.bastion[0]"
            address = "module.network.google_compute_address.bastion[0]"
            for run in ("promote_plan", "rerun", "release_plan"):
                self.assertEqual(plans[run][vm]["actions"], ["no-op"])
            self.assertEqual(plans["promote_plan"][address]["actions"], ["create"])
            self.assertEqual(plans["promote_plan"][address]["after"]["address"], "192.0.2.4")
            self.assertEqual(plans["promote_plan"][address]["after"]["network_tier"], "PREMIUM")
            self.assertEqual(plans["rerun"][address]["actions"], ["no-op"])
            self.assertEqual(plans["release_plan"][address]["actions"], ["delete"])

    def test_firewall_enable_rerun_and_removal_do_not_change_bastion(self):
        with tempfile.TemporaryDirectory(prefix=".bastion-lifecycle-", dir=ROOT) as directory:
            pathlib.Path(directory, "safety.tftest.hcl").write_text(FIREWALL_TEST)
            result = subprocess.run(
                ["terraform", "test", "-json", "-verbose", "-test-directory=" + pathlib.Path(directory).name],
                cwd=ROOT, text=True, capture_output=True, check=False,
            )
            events = [json.loads(line) for line in result.stdout.splitlines()]
            runs = {
                event["test_run"]["run"]: event["test_run"]["status"]
                for event in events
                if event["type"] == "test_run"
                and event["test_run"]["progress"] == "complete"
            }
            self.assertEqual(runs, {
                "fresh": "pass", "enable_plan": "pass", "enable": "pass",
                "rerun": "pass", "disable_plan": "pass",
            })
            assert_mock_teardown_or_success(self, result, events)
            plans = {
                event["@testrun"]: {
                    resource["address"]: resource["change"]
                    for resource in event["test_plan"]["resource_changes"]
                }
                for event in events if event["type"] == "test_plan"
            }
            vm = "module.network.google_compute_instance.bastion[0]"
            rules = [
                "module.network.google_compute_firewall.bastion_http01[0]",
                "module.network.google_compute_firewall.bastion_http[0]",
            ]
            for run in ("enable_plan", "rerun", "disable_plan"):
                self.assertEqual(plans[run][vm]["actions"], ["no-op"])
            for rule in rules:
                self.assertEqual(plans["enable_plan"][rule]["actions"], ["create"])
                self.assertEqual(plans["rerun"][rule]["actions"], ["no-op"])
                self.assertEqual(plans["disable_plan"][rule]["actions"], ["delete"])

    def test_removal_and_replacement_are_blocked(self):
        for change in (
            "variables { enable_bastion = false }",
            "plan_options { replace = [module.network.google_compute_instance.bastion[0]] }",
        ):
            with self.subTest(change=change), tempfile.TemporaryDirectory(
                prefix=".bastion-lifecycle-", dir=ROOT
            ) as directory:
                pathlib.Path(directory, "safety.tftest.hcl").write_text(TEST % change)
                result = subprocess.run(
                    [
                        "terraform", "test", "-json", "-verbose",
                        "-test-directory=" + pathlib.Path(directory).name,
                    ],
                    cwd=ROOT,
                    text=True,
                    capture_output=True,
                    check=False,
                )
                output = result.stdout + result.stderr
                self.assertNotEqual(result.returncode, 0, output)
                events = [json.loads(line) for line in result.stdout.splitlines()]
                runs = {
                    event["test_run"]["run"]: event["test_run"]["status"]
                    for event in events
                    if event["type"] == "test_run"
                    and event["test_run"]["progress"] == "complete"
                }
                self.assertEqual(runs, {"fresh": "pass", "rerun": "pass", "unsafe_change": "error"})
                plan = next(event["test_plan"] for event in events if event["type"] == "test_plan" and event["@testrun"] == "rerun")
                bastion = next(change for change in plan["resource_changes"] if change["address"] == "module.network.google_compute_instance.bastion[0]")
                self.assertEqual(bastion["change"]["actions"], ["no-op"])
                diagnostics = [event["diagnostic"] for event in events if event["type"] == "diagnostic"]
                self.assertTrue(any(
                    diagnostic["summary"] == "Instance cannot be destroyed"
                    and "module.network.google_compute_instance.bastion[0]" in diagnostic["detail"]
                    for diagnostic in diagnostics
                ))


if __name__ == "__main__":
    unittest.main()
