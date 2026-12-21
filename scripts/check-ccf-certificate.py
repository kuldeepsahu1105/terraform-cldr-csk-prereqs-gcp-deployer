#!/usr/bin/env python3
"""Verify a CCF DNS authorization and, optionally, its issued certificate."""

import argparse
import ipaddress
import json
from pathlib import Path
import re
import subprocess
import sys
import time


RESOURCE = re.compile(r"projects/([^/]+)/locations/global/(dnsAuthorizations|certificates)/([^/]+)")
DNS_LABEL = re.compile(r"[A-Za-z0-9_-]{1,63}")


def dns_name(value):
    if not isinstance(value, str) or not value.endswith(".") or len(value) > 254:
        raise ValueError("Expected an absolute DNS name ending in a dot")
    labels = value[:-1].split(".")
    if not labels or any(not DNS_LABEL.fullmatch(label) for label in labels):
        raise ValueError("Invalid DNS name in certificate output")
    return value.lower()


def resource_id(value, kind):
    match = RESOURCE.fullmatch(value) if isinstance(value, str) else None
    if not match or match.group(2) != kind:
        raise ValueError(f"Invalid global {kind} resource ID")
    return match.group(1)


def read_output(path, dns_only):
    output = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(output, dict):
        raise ValueError("Certificate output must be an object")
    authorization = output.get("authorization_id")
    project = resource_id(authorization, "dnsAuthorizations")
    certificate = output.get("certificate_id")
    if not dns_only:
        if resource_id(certificate, "certificates") != project:
            raise ValueError("Certificate and authorization projects do not match")
    domains = output.get("domains")
    if not isinstance(domains, list) or len(domains) != 2 or not all(isinstance(item, str) for item in domains):
        raise ValueError("Expected apex and wildcard certificate domains")
    apex = dns_name(domains[0] + ".")
    if domains[1].lower() != "*." + apex[:-1]:
        raise ValueError("Certificate domains do not match the apex and wildcard")
    record = output.get("dns_record")
    if not isinstance(record, dict) or record.get("type") != "CNAME":
        raise ValueError("Expected a CNAME DNS authorization record")
    name = dns_name(record.get("name"))
    data = dns_name(record.get("data"))
    if not name.endswith("." + apex):
        raise ValueError("Authorization record is outside the certificate domain")
    return authorization, certificate, domains, name, data


def command(args):
    result = subprocess.run(args, text=True, capture_output=True, check=True, timeout=30)
    return result.stdout


def describe(kind, resource):
    response = json.loads(command([
        "gcloud", "certificate-manager", kind, "describe", resource,
        "--location=global", "--format=json", "--quiet",
    ]))
    if not isinstance(response, dict) or response.get("name") != resource:
        raise ValueError(f"Unexpected {kind} response identity")
    return response


def check_authorization(resource, domains, name, data):
    response = describe("dns-authorizations", resource)
    record = response.get("dnsResourceRecord")
    domain = response.get("domain")
    if (not isinstance(domain, str) or domain.lower() != domains[0].lower()
            or not isinstance(record, dict) or record.get("type") != "CNAME"
            or dns_name(record.get("name")) != name or dns_name(record.get("data")) != data):
        raise ValueError("Live DNS authorization does not match the Terraform output")


def check_certificate(resource, authorization, domains):
    response = describe("certificates", resource)
    managed = response.get("managed")
    if (not isinstance(managed, dict) or managed.get("domains") != domains
            or managed.get("dnsAuthorizations") != [authorization]):
        raise ValueError("Live certificate does not match the Terraform output")
    state = managed.get("state")
    if state == "FAILED":
        raise ValueError("Certificate Manager reports FAILED; inspect provisioning issues")
    if state not in ("ACTIVE", "PROVISIONING"):
        raise ValueError("Certificate Manager returned an unknown certificate state")
    return state == "ACTIVE"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--certificate-output", type=Path, required=True,
                        help="JSON file from terraform output -json ccf_managed_certificate")
    parser.add_argument("--resolver", required=True, help="Operator-selected DNS resolver IP address")
    parser.add_argument("--dns-only", action="store_true", help="Check authorization and DNS before requesting the certificate")
    parser.add_argument("--wait-seconds", type=int, default=0)
    parser.add_argument("--poll-seconds", type=int, default=15)
    args = parser.parse_args()
    if args.wait_seconds < 0 or args.poll_seconds <= 0:
        parser.error("wait-seconds must be nonnegative and poll-seconds positive")
    resolver = str(ipaddress.ip_address(args.resolver))
    authorization, certificate, domains, name, data = read_output(args.certificate_output, args.dns_only)
    deadline = time.monotonic() + args.wait_seconds
    while True:
        check_authorization(authorization, domains, name, data)
        answer = command(["dig", f"@{resolver}", "+time=2", "+tries=1", "+short", name, "CNAME"])
        records = answer.split()
        dns_ready = len(records) == 1 and dns_name(records[0].strip()) == data
        cert_ready = args.dns_only or check_certificate(certificate, authorization, domains)
        if dns_ready and cert_ready:
            print("DNS authorization is visible on the selected resolver."
                  if args.dns_only else "DNS authorization is visible and the managed certificate is ACTIVE.")
            return
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            pending = "DNS record" if not dns_ready else "certificate to become ACTIVE"
            raise ValueError(f"Timed out waiting for {pending}")
        time.sleep(min(args.poll_seconds, remaining))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        sys.exit(1)
