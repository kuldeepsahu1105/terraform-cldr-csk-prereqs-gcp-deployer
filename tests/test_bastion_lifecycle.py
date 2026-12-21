#!/usr/bin/env python3
"""Exercise destructive plans using Terraform's mock provider and isolated test state."""

import json
import pathlib
import subprocess
import tempfile
import unittest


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


class BastionLifecycleTest(unittest.TestCase):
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
