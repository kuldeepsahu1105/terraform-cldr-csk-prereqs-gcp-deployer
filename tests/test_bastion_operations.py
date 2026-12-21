import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
CADDY = ROOT / "scripts/ccf-dns/caddy-routes.py"
READY = ROOT / "scripts/check-bastion-readiness.py"


class BastionOperationsTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.events = self.root / "events"
        self.env = dict(os.environ, PATH=f"{self.bin}{os.pathsep}{os.environ['PATH']}", EVENTS=str(self.events))

    def command(self, name, body='exit 0'):
        path = self.bin / name
        path.write_text(f"#!/bin/sh\n{body}\n", encoding="utf-8")
        path.chmod(0o755)
        return path

    def run_script(self, script, *args):
        return subprocess.run([sys.executable, str(script), *map(str, args)], env=self.env,
                              text=True, capture_output=True)

    def caddy_args(self):
        return ["--fqdn", "app.ccf.example.com", "--upstream", "private.example.net",
                "--out-dir", self.root, "--live-dir", self.root, "--main-config", self.root / "Caddyfile"]

    def test_caddy_fresh_rerun_update_and_failure_rollback(self):
        (self.root / "Caddyfile").write_text(f"import {self.root}/*.caddyfile\n")
        self.command("caddy", 'echo validate >> "$EVENTS"')
        self.command("systemctl", 'echo reload >> "$EVENTS"')
        output = self.root / "ccf.caddyfile"
        args = self.caddy_args()
        self.assertEqual(self.run_script(CADDY, *args).returncode, 0)
        self.assertFalse(output.exists())
        self.assertEqual(self.run_script(CADDY, *args, "--apply").returncode, 0)
        first = output.read_text()
        self.assertIn("tls_server_name app.ccf.example.com", first)
        self.assertEqual(self.events.read_text().splitlines(), ["validate", "reload"])
        self.assertEqual(self.run_script(CADDY, *args, "--apply").returncode, 0)
        self.assertEqual(self.events.read_text().splitlines(), ["validate", "reload"])
        changed = args.copy()
        changed[changed.index("private.example.net")] = "other.example.net"
        self.assertNotEqual(self.run_script(CADDY, *changed, "--apply").returncode, 0)
        self.assertEqual(output.read_text(), first)
        self.command("caddy", 'echo validate >> "$EVENTS"; exit 1')
        result = self.run_script(CADDY, *changed, "--apply", "--allow-update")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("restored", result.stderr)
        self.assertEqual(output.read_text(), first)
        self.assertEqual(self.events.read_text().splitlines(), ["validate", "reload", "validate"])

    def test_caddy_reload_failure_recovers_old_content(self):
        (self.root / "Caddyfile").write_text(f"import {self.root}/*.caddyfile\n")
        output = self.root / "ccf.caddyfile"
        output.write_text("previous\n")
        self.command("caddy", 'echo validate >> "$EVENTS"')
        self.command("systemctl", 'echo reload >> "$EVENTS"; '
                     'if [ ! -f "$EVENTS.once" ]; then touch "$EVENTS.once"; exit 1; fi')
        result = self.run_script(CADDY, *self.caddy_args(), "--allow-update", "--apply")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(output.read_text(), "previous\n")
        self.assertEqual(self.events.read_text().splitlines(), ["validate", "reload", "validate", "reload"])

    def test_caddy_rejects_bad_names_symlinks_and_missing_import(self):
        (self.root / "Caddyfile").write_text("http://localhost { respond ok }\n")
        self.assertNotEqual(self.run_script(CADDY, *self.caddy_args(), "--apply").returncode, 0)
        self.assertFalse((self.root / "ccf.caddyfile").exists())
        args = self.caddy_args()
        args[1] = "x.example.com { respond bad }"
        self.assertNotEqual(self.run_script(CADDY, *args).returncode, 0)
        (self.root / "ccf.caddyfile").symlink_to(self.root / "other")
        self.assertNotEqual(self.run_script(CADDY, *self.caddy_args(), "--apply").returncode, 0)

    def test_imported_custom_directory_is_treated_as_live(self):
        (self.root / "Caddyfile").write_text(f"import {self.root}/*.caddyfile\n")
        self.command("caddy", 'echo validate >> "$EVENTS"')
        self.command("systemctl", 'echo reload >> "$EVENTS"')
        args = self.caddy_args()
        args[args.index("--live-dir") + 1] = self.root / "other"
        result = self.run_script(CADDY, *args, "--apply")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.events.read_text().splitlines(), ["validate", "reload"])

    def test_bootstrap_readiness_fresh_rerun_failure_and_missing_tool(self):
        log, marker = self.root / "log", self.root / "marker"
        args = ["--log-file", log, "--marker-file", marker, "--wait-seconds", "0",
                "--ansible", self.bin / "ansible"]
        log.write_text("CSK bastion bootstrap starting: now\n")
        self.assertNotEqual(self.run_script(READY, *args).returncode, 0)
        marker.write_text("recorded-bootstrap-hash\n")
        log.write_text(log.read_text() + "CSK bastion bootstrap completed: now\n")
        for name in ("gcloud", "docker", "podman", "tofu", "oras", "flux", "kubectl", "helm", "yq",
                     "clusterctl", "kind", "k9s", "caddy", "systemctl", "ansible", "csk-ccf-dns-sync"):
            self.command(name)
        self.assertEqual(self.run_script(READY, *args).returncode, 0)
        log.write_text(log.read_text() + "CSK bastion bootstrap starting: later\n"
                       "CSK bastion bootstrap already completed for this script\n")
        self.assertEqual(self.run_script(READY, *args).returncode, 0)
        log.write_text(log.read_text() + "CSK bastion bootstrap starting: later\n"
                       "CSK bastion bootstrap FAILED at line 42 (exit 1)\n")
        self.assertIn("failed", self.run_script(READY, *args).stderr)
        log.write_text(log.read_text() + "CSK bastion bootstrap starting: retry\n"
                       "CSK bastion bootstrap completed: retry\n")
        self.command("systemctl", "exit 1")
        self.assertIn("readiness command failed", self.run_script(READY, *args).stderr)


if __name__ == "__main__":
    unittest.main()
