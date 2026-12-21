#!/usr/bin/env python3
"""Verify a CCF DNS authorization and, optionally, its issued certificate."""

import argparse
import ipaddress
from pathlib import Path
import subprocess
import sys
import time

from ccf_certificate import check_authorization, command, describe, dns_name, read_output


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
