#!/usr/bin/env python3
"""Exercise read-only certificate validation with offline command fixtures."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
SCRIPT = ROOT / "scripts/check-ccf-certificate.py"
PUBLISH = ROOT / "scripts/publish-ccf-certificate-dns.py"
AUTH = "projects/example-project/locations/global/dnsAuthorizations/demo-ccf-dns-auth"
CERT = "projects/example-project/locations/global/certificates/demo-ccf-cert"
DOMAINS = ["demo.example.com", "*.demo.example.com"]
RECORD = {"name": "_acme-challenge_x.demo.example.com.", "type": "CNAME",
          "data": "token.authorize.certificatemanager.goog."}


class CertificateReadinessTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.output = self.root / "output.json"
        self.auth = self.root / "auth.json"
        self.cert = self.root / "cert.json"
        self.trace = self.root / "trace"
        self.output.write_text(json.dumps({"authorization_id": AUTH, "certificate_id": CERT,
                                           "domains": DOMAINS, "dns_record": RECORD}))
        self.auth.write_text(json.dumps({"name": AUTH, "domain": DOMAINS[0], "dnsResourceRecord": RECORD}))
        self.cert.write_text(json.dumps({"name": CERT, "managed": {"domains": DOMAINS,
                                          "dnsAuthorizations": [AUTH], "state": "ACTIVE"}}))
        self.executable("gcloud", """import json, os, sys
with open(os.environ["TRACE"], "a") as out:
    out.write("gcloud " + " ".join(sys.argv[1:]) + "\\n")
print(open(os.environ["AUTH" if sys.argv[2] == "dns-authorizations" else "CERT"]).read())
""")
        self.executable("dig", """import os, sys
with open(os.environ["TRACE"], "a") as out:
    out.write("dig " + " ".join(sys.argv[1:]) + "\\n")
print(os.environ["DIG_RESULT"])
""")
        self.env = {**os.environ, "PATH": f"{self.root}{os.pathsep}{os.environ['PATH']}",
                    "AUTH": str(self.auth), "CERT": str(self.cert), "TRACE": str(self.trace),
                    "DIG_RESULT": RECORD["data"]}

    def executable(self, name, body):
        path = self.root / name
        path.write_text(f"#!{sys.executable}\n{body}")
        path.chmod(0o700)

    def run_check(self, *args, env=None):
        return subprocess.run([sys.executable, str(SCRIPT), "--certificate-output", str(self.output),
                               "--resolver", "192.0.2.53", *args],
                              text=True, capture_output=True, env=env or self.env)

    def test_dns_and_active_certificate(self):
        result = self.run_check()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("ACTIVE", result.stdout)
        trace = self.trace.read_text().splitlines()
        self.assertEqual(len(trace), 3)
        self.assertIn("@192.0.2.53", trace[1])
        self.assertIn("certificates describe", trace[2])

    def test_dns_only_before_certificate_creation(self):
        output = json.loads(self.output.read_text())
        output["certificate_id"] = None
        self.output.write_text(json.dumps(output))
        self.assertNotEqual(self.run_check().returncode, 0)
        result = self.run_check("--dns-only")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("certificates describe", self.trace.read_text())

    def test_missing_dns_and_unready_or_failed_certificate(self):
        result = self.run_check(env={**self.env, "DIG_RESULT": ""})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Timed out", result.stderr)
        for state in ("PROVISIONING", "FAILED", "UNEXPECTED"):
            cert = json.loads(self.cert.read_text())
            cert["managed"]["state"] = state
            self.cert.write_text(json.dumps(cert))
            result = self.run_check()
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("FAILED" if state == "FAILED" else
                          "Timed out" if state == "PROVISIONING" else "unknown", result.stderr)

    def test_waits_until_dns_is_visible(self):
        self.executable("dig", """import os
from pathlib import Path
marker = Path(os.environ["TRACE"] + ".once")
if marker.exists():
    print(os.environ["DIG_RESULT"])
else:
    marker.touch()
""")
        result = self.run_check("--dns-only", "--wait-seconds", "3", "--poll-seconds", "1")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(Path(str(self.trace) + ".once").exists())

    def test_rejects_mismatched_remote_and_invalid_inputs(self):
        auth = json.loads(self.auth.read_text())
        auth["dnsResourceRecord"]["data"] = "other.example.com."
        self.auth.write_text(json.dumps(auth))
        self.assertNotEqual(self.run_check().returncode, 0)
        self.auth.write_text(json.dumps({"name": AUTH, "domain": None, "dnsResourceRecord": RECORD}))
        self.assertNotEqual(self.run_check().returncode, 0)
        output = json.loads(self.output.read_text())
        output["certificate_id"] = CERT.replace("example-project", "other-project")
        self.output.write_text(json.dumps(output))
        result = self.run_check()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("projects do not match", result.stderr)

    def test_rejects_different_certificate_authorization_and_resolver_name(self):
        cert = json.loads(self.cert.read_text())
        cert["managed"]["dnsAuthorizations"] = ["projects/example-project/locations/global/dnsAuthorizations/other"]
        self.cert.write_text(json.dumps(cert))
        self.assertNotEqual(self.run_check().returncode, 0)
        result = self.run_check("--resolver", "resolver.example.com")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("does not appear to be an IPv4 or IPv6 address", result.stderr)

    def test_command_failures_do_not_report_success(self):
        self.executable("gcloud", "raise SystemExit(1)\n")
        result = self.run_check("--dns-only")
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn("visible", result.stdout)


class CertificateDnsPublicationTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.output = self.root / "output.json"
        self.zone = self.root / "zone.json"
        self.records = self.root / "records.json"
        self.auth = self.root / "auth.json"
        self.trace = self.root / "trace"
        self.output.write_text(json.dumps({"authorization_id": AUTH, "certificate_id": None,
                                           "domains": DOMAINS, "dns_record": RECORD}))
        self.zone.write_text(json.dumps({"name": "public-zone", "visibility": "public",
                                         "dnsName": "demo.example.com."}))
        self.auth.write_text(json.dumps({"name": AUTH, "domain": DOMAINS[0], "dnsResourceRecord": RECORD}))
        self.records.write_text("[]")
        binary = self.root / "gcloud"
        binary.write_text(f"""#!{sys.executable}
import json, os, sys
args = sys.argv[1:]
with open(os.environ["TRACE"], "a") as out:
    out.write(" ".join(args) + "\\n")
if args[:3] == ["certificate-manager", "dns-authorizations", "describe"]:
    print(open(os.environ["AUTH"]).read())
elif args[:3] == ["dns", "managed-zones", "describe"]:
    print(open(os.environ["ZONE"]).read())
elif args[:3] == ["dns", "record-sets", "list"]:
    if os.environ.get("FAIL_LIST"):
        sys.exit(1)
    print(open(os.environ["RECORDS"]).read())
elif args[:3] == ["dns", "record-sets", "create"]:
    if os.environ.get("RACE"):
        with open(os.environ["RECORDS"], "w") as out:
            json.dump([{{"name": args[3], "type": "CNAME", "rrdatas": ["racer.example.com."]}}], out)
        sys.exit(1)
    if json.load(open(os.environ["RECORDS"])):
        sys.exit(1)
    record = {{"name": args[3], "type": "CNAME", "rrdatas": [next(x.split("=", 1)[1] for x in args if x.startswith("--rrdatas="))]}}
    with open(os.environ["RECORDS"], "w") as out:
        json.dump([record], out)
    print(json.dumps(record))
else:
    sys.exit(2)
""")
        binary.chmod(0o700)
        self.env = {**os.environ, "PATH": f"{self.root}{os.pathsep}{os.environ['PATH']}",
                    "AUTH": str(self.auth), "ZONE": str(self.zone), "RECORDS": str(self.records),
                    "TRACE": str(self.trace)}

    def publish(self, *args, env=None):
        return subprocess.run([sys.executable, str(PUBLISH), "--certificate-output", str(self.output),
                               "--zone", "public-zone", "--zone-project", "example-project", *args],
                              text=True, capture_output=True, env=env or self.env)

    def test_preview_create_and_rerun_never_adopt(self):
        preview = self.publish()
        self.assertEqual(preview.returncode, 0, preview.stderr)
        self.assertIn("Would create", preview.stdout)
        self.assertEqual(json.loads(self.records.read_text()), [])
        created = self.publish("--apply")
        self.assertEqual(created.returncode, 0, created.stderr)
        self.assertIn("CNAME created", created.stdout)
        record = json.loads(self.records.read_text())
        rerun = self.publish("--apply")
        self.assertEqual(rerun.returncode, 0, rerun.stderr)
        self.assertIn("not modified or adopted", rerun.stdout)
        self.assertEqual(json.loads(self.records.read_text()), record)
        trace = self.trace.read_text()
        self.assertEqual(trace.count("dns record-sets create"), 1)
        self.assertNotIn("dns record-sets delete", trace)
        self.assertNotIn("dns record-sets update", trace)

    def test_conflict_and_atomic_create_race_do_not_overwrite(self):
        for conflict in (
            [{"name": RECORD["name"], "type": "CNAME", "rrdatas": ["other.example.com."]}],
            [{"name": RECORD["name"], "type": "TXT", "rrdatas": ['"existing"']}],
        ):
            self.records.write_text(json.dumps(conflict))
            result = self.publish("--apply")
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("conflicts", result.stderr)
            self.assertEqual(json.loads(self.records.read_text()), conflict)
        self.assertNotIn("dns record-sets create", self.trace.read_text())
        self.records.write_text("[]")
        result = self.publish("--apply", env={**self.env, "RACE": "1"})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("outcome is uncertain", result.stderr)
        self.assertEqual(json.loads(self.records.read_text())[0]["rrdatas"], ["racer.example.com."])

    def test_existing_matching_unmanaged_record_is_not_adopted(self):
        record = [{"name": RECORD["name"], "type": "CNAME", "rrdatas": [RECORD["data"]]}]
        self.records.write_text(json.dumps(record))
        result = self.publish("--apply")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("not modified or adopted", result.stdout)
        self.assertEqual(json.loads(self.records.read_text()), record)
        self.assertNotIn("dns record-sets create", self.trace.read_text())

    def test_private_wrong_zone_and_list_failure_never_create(self):
        for zone in (
            {"name": "public-zone", "visibility": "private", "dnsName": "demo.example.com."},
            {"name": "public-zone", "visibility": "public", "dnsName": "other.example.com."},
            {"name": "other-zone", "visibility": "public", "dnsName": "demo.example.com."},
        ):
            self.zone.write_text(json.dumps(zone))
            self.assertNotEqual(self.publish("--apply").returncode, 0)
        self.zone.write_text(json.dumps({"name": "public-zone", "visibility": "public",
                                         "dnsName": "demo.example.com."}))
        self.assertNotEqual(self.publish("--apply", env={**self.env, "FAIL_LIST": "1"}).returncode, 0)
        self.assertNotIn("dns record-sets create", self.trace.read_text())

    def test_stale_authorization_never_creates_record(self):
        auth = json.loads(self.auth.read_text())
        auth["dnsResourceRecord"]["data"] = "different.example.com."
        self.auth.write_text(json.dumps(auth))
        result = self.publish("--apply")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("does not match", result.stderr)
        self.assertNotIn("dns record-sets create", self.trace.read_text())


if __name__ == "__main__":
    unittest.main()
