#!/usr/bin/env python3
"""Check the last GCP bastion bootstrap and its installed tools on the VM."""

import argparse
from pathlib import Path
import shutil
import subprocess
import sys
import time


COMMANDS = (
    ("gcloud", "version"), ("docker", "--version"), ("podman", "--version"),
    ("tofu", "version"), ("oras", "version"), ("flux", "--version"),
    ("kubectl", "version", "--client"), ("helm", "version", "--short"),
    ("yq", "--version"), ("clusterctl", "version"), ("kind", "version"),
    ("k9s", "version"), ("caddy", "version"),
)


def bootstrap_status(log, marker):
    if not log.is_file():
        return "waiting", "bootstrap log does not exist"
    latest = None
    with log.open(encoding="utf-8", errors="replace") as stream:
        for line in stream:
            if "CSK bastion bootstrap starting:" in line:
                latest = "starting"
            elif "CSK bastion bootstrap FAILED at line " in line:
                latest = "failed"
            elif ("CSK bastion bootstrap completed:" in line
                  or "CSK bastion bootstrap already completed for this script" in line):
                latest = "completed"
    if latest == "failed":
        return "failed", "last bootstrap attempt failed; inspect the log"
    if latest == "completed" and marker.is_file() and marker.read_text(encoding="utf-8").strip():
        return "ready", "last bootstrap attempt completed"
    return "waiting", "bootstrap has not completed with a marker"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--wait-seconds", type=int, default=900)
    parser.add_argument("--poll-seconds", type=int, default=5)
    parser.add_argument("--log-file", type=Path, default=Path("/var/log/csk-bastion-bootstrap.log"))
    parser.add_argument("--marker-file", type=Path, default=Path("/var/lib/csk-bastion/completed"))
    parser.add_argument("--ansible", default="/opt/csk-venv/bin/ansible")
    args = parser.parse_args()
    if args.wait_seconds < 0 or args.poll_seconds <= 0:
        parser.error("wait-seconds must be nonnegative and poll-seconds positive")
    deadline = time.monotonic() + args.wait_seconds
    while True:
        status, message = bootstrap_status(args.log_file, args.marker_file)
        if status == "ready":
            break
        if status == "failed":
            raise RuntimeError(message)
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise RuntimeError(f"timed out: {message}")
        time.sleep(min(args.poll_seconds, remaining))
    for command in (*COMMANDS, (args.ansible, "--version"), ("systemctl", "is-active", "--quiet", "caddy")):
        try:
            subprocess.run(command, check=True, stdout=subprocess.DEVNULL, timeout=30)
        except (OSError, subprocess.SubprocessError) as error:
            raise RuntimeError(f"readiness command failed: {' '.join(command)}: {error}") from error
    if not shutil.which("csk-ccf-dns-sync"):
        raise RuntimeError("Cloud DNS sync helper is missing or not executable")
    status, message = bootstrap_status(args.log_file, args.marker_file)
    if status != "ready":
        raise RuntimeError(f"bootstrap changed during readiness checks: {message}")
    print("Bastion bootstrap completed and readiness checks passed.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, RuntimeError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        sys.exit(1)
