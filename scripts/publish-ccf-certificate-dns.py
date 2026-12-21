#!/usr/bin/env python3
"""Optionally create a Certificate Manager CNAME without taking over existing records."""

import argparse
import json
from pathlib import Path
import re
import subprocess
import sys

from ccf_certificate import check_authorization, command, dns_name, read_output


IDENTIFIER = re.compile(r"[a-z0-9][a-z0-9-]{0,62}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--certificate-output", type=Path, required=True)
    parser.add_argument("--zone", required=True, help="Existing public Cloud DNS managed-zone name")
    parser.add_argument("--zone-project", required=True, help="Project containing the managed zone")
    parser.add_argument("--apply", action="store_true", help="Create the record if absent; default is read-only")
    args = parser.parse_args()
    if not IDENTIFIER.fullmatch(args.zone) or not IDENTIFIER.fullmatch(args.zone_project):
        raise ValueError("Zone and project must be simple Cloud DNS identifiers")

    authorization, _, domains, name, data = read_output(args.certificate_output, dns_only=True)
    check_authorization(authorization, domains, name, data)
    common = [f"--project={args.zone_project}", "--format=json", "--quiet"]
    zone = json.loads(command(["gcloud", "dns", "managed-zones", "describe", args.zone, *common]))
    if not isinstance(zone, dict) or zone.get("name") != args.zone or zone.get("visibility") != "public":
        raise ValueError("The specified managed zone is not the expected public zone")
    suffix = dns_name(zone.get("dnsName"))
    if not name.endswith("." + suffix):
        raise ValueError("Authorization record is not below the specified zone")
    records = json.loads(command([
        "gcloud", "dns", "record-sets", "list", f"--zone={args.zone}", f"--name={name}", *common,
    ]))
    if not isinstance(records, list):
        raise ValueError("Unexpected record-set list response")
    if records:
        if (len(records) != 1 or not isinstance(records[0], dict)
                or dns_name(records[0].get("name")) != name or records[0].get("type") != "CNAME"
                or not isinstance(records[0].get("rrdatas"), list) or len(records[0]["rrdatas"]) != 1
                or dns_name(records[0]["rrdatas"][0]) != data):
            raise ValueError("An existing record conflicts; no DNS change was made")
        print("The expected CNAME already exists; it was not modified or adopted.")
        return
    if not args.apply:
        print(f"Would create CNAME {name} -> {data} in {args.zone_project}/{args.zone}; no DNS change was made.")
        return

    try:
        created = json.loads(command([
            "gcloud", "dns", "record-sets", "create", name, f"--zone={args.zone}",
            "--type=CNAME", f"--rrdatas={data}", "--ttl=60", *common,
        ]))
        if (not isinstance(created, dict) or dns_name(created.get("name")) != name
                or created.get("type") != "CNAME" or not isinstance(created.get("rrdatas"), list)
                or len(created["rrdatas"]) != 1 or dns_name(created["rrdatas"][0]) != data):
            raise ValueError("Unexpected create response")
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        raise ValueError("Create failed or its outcome is uncertain; inspect the zone before retrying") from error
    print("CNAME created; it is not managed or deleted by Terraform. Verify public DNS separately.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        sys.exit(1)
