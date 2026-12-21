#!/usr/bin/env python3
"""Check YAML conversion and saved-plan routing without applying infrastructure."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
SAMPLE = ROOT / "terraform-inputs.yaml.sample"
REAL_TERRAFORM = shutil.which("terraform")


class YamlPlanTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.directory = Path(self.tmp.name)
        self.source = self.directory / "input.yaml"
        self.plan = self.directory / "reviewed.tfplan"
        self.trace = self.directory / "trace.jsonl"
        self.fake = self.directory / "terraform"
        self.fake.write_text("""#!/usr/bin/env python3
import json, os, sys
args = sys.argv[1:]
if "console" in args:
    os.execv(os.environ["REAL_TERRAFORM"], [os.environ["REAL_TERRAFORM"], *args])
if args[:2] == ["workspace", "show"]:
    print(os.environ.get("TEST_WORKSPACE", "default"))
elif args[0] == "plan":
    varfile = next(x.split("=", 1)[1] for x in args if x.startswith("-var-file="))
    plan = next(x.split("=", 1)[1] for x in args if x.startswith("-out="))
    with open(os.environ["TRACE"], "a") as out:
        out.write(json.dumps({"action": "plan", "values": json.load(open(varfile)),
                              "varfile": varfile, "mode": os.stat(varfile).st_mode & 0o777}) + "\\n")
    open(plan, "w").write("saved")
elif args[:2] == ["show", "-json"]:
    print(json.dumps({"resource_changes": [{"address": "module.network.google_compute_instance.bastion[0]",
                                            "change": {"actions": [os.environ.get("TEST_VM_ACTION", "no-op")]}}]}))
elif args[0] == "apply":
    with open(os.environ["TRACE"], "a") as out:
        out.write(json.dumps({"action": "apply", "args": args}) + "\\n")
else:
    sys.exit(2)
""")
        self.fake.chmod(0o700)
        self.env = {
            **os.environ, "TF": str(self.fake), "REAL_TERRAFORM": REAL_TERRAFORM,
            "TRACE": str(self.trace), "PREFIX": "test", "WORKSPACE": "default",
            "YAML_CONFIG": str(self.source), "PLAN_FILE": str(self.plan),
        }

    def make(self, action, env=None):
        return subprocess.run(
            ["make", "-s", action], cwd=ROOT, env=env or self.env,
            capture_output=True, text=True, check=False,
        )

    def test_fresh_rerun_and_saved_apply(self):
        self.source.write_text("prefix: test\nbastion_http01_enabled: false\nadmin_source_cidrs: [192.0.2.0/24]\n")
        result = self.make("plan")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.plan.stat().st_mode & 0o777, 0o600)
        self.source.write_text("prefix: test\nbastion_http01_enabled: true\n")
        env = {**self.env, "YAML_CONFIG": ""}
        result = self.make("apply", env)
        self.assertEqual(result.returncode, 0, result.stderr)
        events = [json.loads(line) for line in self.trace.read_text().splitlines()]
        self.assertFalse(events[0]["values"]["bastion_http01_enabled"])
        self.assertEqual(events[0]["mode"], 0o600)
        self.assertFalse(Path(events[0]["varfile"]).exists())
        self.assertEqual(events[1], {"action": "apply", "args": ["apply", str(self.plan)]})
        rerun = self.directory / "rerun.tfplan"
        result = self.make("plan", {**self.env, "PLAN_FILE": str(rerun)})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(json.loads(self.trace.read_text().splitlines()[-1])["values"]["bastion_http01_enabled"])

    def test_rejects_bad_inputs_and_workspace(self):
        for content in (
            "prefix: wrong\n", "prefix: test\nbastion_http01_enabld: true\n",
            "prefix: [unterminated\n", "- not-a-mapping\n",
            "prefix: test\n---\nprefix: other\n",
        ):
            with self.subTest(content=content):
                self.source.write_text(content)
                self.assertNotEqual(self.make("plan").returncode, 0)
                self.assertFalse(self.plan.exists())
        self.source.write_text("prefix: test\n")
        result = self.make("plan", {**self.env, "TEST_WORKSPACE": "other"})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("select it explicitly", result.stderr)
        self.assertFalse(self.plan.exists())
        self.plan.write_text("existing")
        self.assertNotEqual(self.make("plan").returncode, 0)
        self.assertEqual(self.plan.read_text(), "existing")
        self.assertNotEqual(self.make("apply").returncode, 0)
        self.assertFalse(self.trace.exists())

    def test_bastion_changes_are_blocked(self):
        self.source.write_text("prefix: test\n")
        for action in ("update", "delete"):
            result = self.make("plan", {**self.env, "TEST_VM_ACTION": action})
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("changes or removes the existing bastion", result.stderr)
            self.assertFalse(self.plan.exists())
        self.plan.write_text("saved")
        result = self.make("apply", {**self.env, "YAML_CONFIG": "", "TEST_VM_ACTION": "update"})
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue(self.plan.exists())

    def test_auto_loaded_inputs_and_cli_overrides_are_rejected(self):
        self.source.write_text("prefix: test\n")
        with tempfile.NamedTemporaryFile(dir=ROOT, prefix=".yaml-test-", suffix=".auto.tfvars"):
            result = self.make("plan")
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("auto-loaded tfvars", result.stderr)
            self.assertFalse(self.plan.exists())
        result = self.make("plan", {**self.env, "TF_CLI_ARGS_show": "-no-color"})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Unset TF_CLI_ARGS", result.stderr)

    def test_sample_is_valid_yaml_and_matches_sample_profile(self):
        self.source.write_text(SAMPLE.read_text())
        result = self.make("plan", {**self.env, "PREFIX": "cldr-csk"})
        self.assertEqual(result.returncode, 0, result.stderr)
        event = json.loads(self.trace.read_text())
        varfile = self.directory / "sample.tfvars.json"
        varfile.write_text(json.dumps(event["values"]))
        result = subprocess.run(
            [REAL_TERRAFORM, "test", "-no-color", "-test-directory=tests/sample-profile", f"-var-file={varfile}"],
            cwd=ROOT, capture_output=True, text=True, check=False,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
