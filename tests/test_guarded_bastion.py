#!/usr/bin/env python3
"""Run mock-only tests despite Terraform 1.9's prevent_destroy teardown limitation."""

import json
from pathlib import Path
import subprocess
import unittest


ROOT = Path(__file__).resolve().parents[1]


def assert_mock_teardown_or_success(test, result, events):
    if result.returncode == 0:
        return
    teardown = set()
    errors = 0
    for event in events:
        if event["type"] == "test_file" and event["test_file"]["progress"] == "teardown":
            teardown.add(event["@testfile"])
        if event["type"] == "diagnostic" and event["diagnostic"]["severity"] == "error":
            errors += 1
            diagnostic = event["diagnostic"]
            test.assertIn(event.get("@testfile"), teardown)
            test.assertEqual(diagnostic["summary"], "Instance cannot be destroyed")
            test.assertIn("google_compute_instance.bastion[0]", diagnostic["detail"])
            test.assertIn("lifecycle.prevent_destroy", diagnostic["detail"])
    test.assertGreater(errors, 0, result.stderr)


class GuardedBastionTest(unittest.TestCase):
    def test_mocked_runs(self):
        test_directory = ROOT / "tests" / "guarded-bastion"
        for path in test_directory.glob("*.tftest.hcl"):
            text = path.read_text()
            self.assertIn('mock_provider "google" {}', text)
            if path.name != "network_validation.tftest.hcl":
                for provider in ("aws", "local", "tls"):
                    self.assertIn(f'mock_provider "{provider}" {{}}', text)
        result = subprocess.run(
            ["terraform", "test", "-json", "-test-directory=tests/guarded-bastion"],
            cwd=ROOT, text=True, capture_output=True, check=False,
        )
        events = [json.loads(line) for line in result.stdout.splitlines()]
        summary = next(event["test_summary"] for event in events if event["type"] == "test_summary")
        self.assertGreater(summary["passed"], 0)
        self.assertEqual(summary["failed"], 0)
        self.assertEqual(summary["errored"], 0)
        self.assertEqual(summary["skipped"], 0)
        assert_mock_teardown_or_success(self, result, events)


if __name__ == "__main__":
    unittest.main()
