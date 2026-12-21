#!/usr/bin/env python3
"""Check YAML conversion and saved-plan routing without applying infrastructure."""

import hashlib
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
    if os.environ.get("TEST_REAL_WORKSPACE"):
        os.execv(os.environ["REAL_TERRAFORM"], [os.environ["REAL_TERRAFORM"],
                 "-chdir=" + os.environ["TEST_REAL_WORKSPACE"], *args])
    print(os.environ.get("TEST_WORKSPACE", "default"))
elif args[0] == "plan":
    varfile = next(x.split("=", 1)[1] for x in args if x.startswith("-var-file="))
    plan = next(x.split("=", 1)[1] for x in args if x.startswith("-out="))
    with open(os.environ["TRACE"], "a") as out:
        out.write(json.dumps({"action": "plan", "values": json.load(open(varfile)),
                              "varfile": varfile, "mode": os.stat(varfile).st_mode & 0o777}) + "\\n")
    open(plan, "w").write("saved")
elif args[:2] == ["show", "-json"]:
    if os.environ.get("TEST_REAL_SHOW"):
        os.execv(os.environ["REAL_TERRAFORM"], [os.environ["REAL_TERRAFORM"], *args])
    print(os.environ.get("TEST_SHOW_JSON") or json.dumps({
        "variables": {"prefix": {"value": os.environ.get("TEST_PLAN_PREFIX", os.environ["PREFIX"])}},
        "resource_changes": [{"address": "module.network.google_compute_instance.bastion[0]",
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

    def bind(self, prefix="test", workspace="default"):
        binding = {"version": 1, "prefix": prefix, "workspace": workspace,
                   "sha256": hashlib.sha256(self.plan.read_bytes()).hexdigest()}
        Path(f"{self.plan}.binding.json").write_text(json.dumps(binding))

    def test_fresh_rerun_and_saved_apply(self):
        self.source.write_text("prefix: test\nbastion_http01_enabled: false\nadmin_source_cidrs: [192.0.2.0/24]\n")
        result = self.make("plan")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.plan.stat().st_mode & 0o777, 0o600)
        binding = Path(f"{self.plan}.binding.json")
        self.assertEqual(binding.stat().st_mode & 0o777, 0o600)
        self.assertEqual(json.loads(binding.read_text())["workspace"], "default")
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
        self.bind()
        result = self.make("apply", {**self.env, "YAML_CONFIG": "", "TEST_VM_ACTION": "update"})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("changes or removes the existing bastion", result.stderr)
        self.assertTrue(self.plan.exists())

    def test_apply_requires_matching_well_formed_plan_prefix(self):
        self.plan.write_text("saved")
        self.bind()
        base = {**self.env, "YAML_CONFIG": ""}
        for contents in (
            {"resource_changes": []},
            {"variables": {"prefix": None}, "resource_changes": []},
            {"variables": {"prefix": {"value": ""}}, "resource_changes": []},
            {"variables": {"prefix": {"value": ["test"]}}, "resource_changes": []},
            {"variables": {"prefix": {"value": "other"}}, "resource_changes": []},
        ):
            with self.subTest(contents=contents):
                result = self.make("apply", {**base, "TEST_SHOW_JSON": json.dumps(contents)})
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("prefix", result.stderr)
                self.assertFalse(self.trace.exists())
        result = self.make("apply", {**base, "PREFIX": ""})
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.trace.exists())
        result = self.make("apply", {**base, "TEST_WORKSPACE": "other"})
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.trace.exists())

    def test_real_saved_plan_prefix_is_checked_before_apply(self):
        config = self.directory / "fixture"
        config.mkdir()
        (config / "main.tf").write_text(
            'variable "prefix" { type = string }\n'
            'resource "terraform_data" "example" { input = var.prefix }\n'
        )
        for command in (
            [REAL_TERRAFORM, "init", "-backend=false", "-input=false", "-no-color"],
            [REAL_TERRAFORM, "plan", "-input=false", "-no-color", "-var=prefix=actual", f"-out={self.plan}"],
        ):
            result = subprocess.run(command, cwd=config, capture_output=True, text=True, check=False)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        base = {**self.env, "YAML_CONFIG": "", "TEST_REAL_SHOW": "1"}
        self.bind()
        wrong = self.make("apply", base)
        self.assertNotEqual(wrong.returncode, 0)
        self.assertIn("Saved plan prefix does not match PREFIX", wrong.stderr)
        self.assertFalse(self.trace.exists())
        self.bind(prefix="actual")
        correct = self.make("apply", {**base, "PREFIX": "actual"})
        self.assertEqual(correct.returncode, 0, correct.stderr)
        self.assertEqual(json.loads(self.trace.read_text())["action"], "apply")

    def test_real_saved_plan_workspace_is_bound(self):
        config = self.directory / "fixture"
        config.mkdir()
        (config / "main.tf").write_text(
            'variable "prefix" { type = string }\n'
            'resource "terraform_data" "example" { input = var.prefix }\n'
        )
        for args in (
            ["init", "-backend=false", "-input=false", "-no-color"],
            ["workspace", "new", "original"],
            ["plan", "-input=false", "-no-color", "-var=prefix=test", f"-out={self.plan}"],
            ["workspace", "new", "other"],
        ):
            result = subprocess.run([REAL_TERRAFORM, *args], cwd=config,
                                    capture_output=True, text=True, check=False)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.bind(workspace="original")
        base = {**self.env, "YAML_CONFIG": "", "TEST_REAL_SHOW": "1",
                "TEST_REAL_WORKSPACE": str(config)}
        wrong = self.make("apply", {**base, "WORKSPACE": "other"})
        self.assertNotEqual(wrong.returncode, 0)
        self.assertIn("binding does not match", wrong.stderr)
        self.assertFalse(self.trace.exists())
        result = subprocess.run([REAL_TERRAFORM, "workspace", "select", "original"],
                                cwd=config, capture_output=True, text=True, check=False)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        correct = self.make("apply", {**base, "WORKSPACE": "original"})
        self.assertEqual(correct.returncode, 0, correct.stderr)
        self.assertEqual(json.loads(self.trace.read_text())["action"], "apply")

    def test_binding_enforces_workspace_digest_and_non_overwrite(self):
        self.plan.write_text("saved")
        base = {**self.env, "YAML_CONFIG": ""}
        self.assertIn("binding", self.make("apply", base).stderr)
        binding = Path(f"{self.plan}.binding.json")
        for contents in ("{", "[]", '{"version": true, "workspace": "default", "prefix": "test", "sha256": ""}'):
            binding.write_text(contents)
            self.assertNotEqual(self.make("apply", base).returncode, 0)
        self.bind(workspace="other")
        self.assertIn("binding", self.make("apply", base).stderr)
        self.bind()
        self.plan.write_text("modified")
        self.assertIn("does not match its binding", self.make("apply", base).stderr)
        self.assertFalse(self.trace.exists())
        self.plan.unlink()
        self.source.write_text("prefix: test\n")
        result = self.make("plan")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.plan.exists())
        self.assertTrue(Path(f"{self.plan}.binding.json").exists())

    def test_apply_rejects_malformed_bastion_resource_changes(self):
        self.plan.write_text("saved")
        self.bind()
        base = {**self.env, "YAML_CONFIG": ""}
        for changes in (None, [{}], [{"address": "module.network.google_compute_instance.bastion[0]"}],
                        [{"address": "module.network.google_compute_instance.bastion[0]",
                          "change": {"actions": ["delete", "create"]}}]):
            with self.subTest(changes=changes):
                data = {"variables": {"prefix": {"value": "test"}}, "resource_changes": changes}
                result = self.make("apply", {**base, "TEST_SHOW_JSON": json.dumps(data)})
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(self.trace.exists())

    def test_plan_rejects_mismatched_saved_prefix_and_removes_binding(self):
        self.source.write_text("prefix: test\n")
        result = self.make("plan", {**self.env, "TEST_PLAN_PREFIX": "other"})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Saved plan prefix does not match PREFIX", result.stderr)
        self.assertFalse(self.plan.exists())
        self.assertFalse(Path(f"{self.plan}.binding.json").exists())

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
