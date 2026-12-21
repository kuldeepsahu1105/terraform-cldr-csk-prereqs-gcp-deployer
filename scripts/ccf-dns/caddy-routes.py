#!/usr/bin/env python3
"""Preview or safely deploy explicit Caddy HTTPS reverse-proxy routes."""

import argparse
import ipaddress
import os
from pathlib import Path
import re
import shlex
import stat
import subprocess
import sys
import tempfile


def hostname(value):
    value = value.rstrip(".").lower()
    if len(value) > 253 or not value:
        raise ValueError("invalid hostname")
    labels = value.split(".")
    if len(labels) < 2 or any(not re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", label)
                              for label in labels):
        raise ValueError("invalid hostname")
    return value


def upstream(value):
    try:
        return str(ipaddress.IPv4Address(value))
    except ipaddress.AddressValueError:
        if re.fullmatch(r"[0-9.]+", value):
            raise ValueError("invalid upstream IPv4 address")
        return hostname(value)


def inventory_names(kind, prefix, domain):
    domain = hostname(domain)
    if not re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", prefix):
        raise ValueError("invalid cluster prefix")
    if kind in ("ccf", "awc-core"):
        labels = (("app", "api", "hub", "grafana", "prometheus", "eks-proxy", "tekton", "agent", "storybook")
                  if kind == "ccf" else ("console", "knox", "registry"))
        return [f"{label}.{prefix}.{domain}" for label in labels]
    names = []
    for service in ("cai", "cde", "cdf"):
        if service == "cdf":
            names.append(f"cdf.console-{prefix}-cdf.apps.{prefix}-cdf-cluster.{domain}")
        names.extend((f"console-{prefix}-{service}.apps.{prefix}-{service}-cluster.{domain}",
                      f"knox.{prefix}-{service}-cluster.{domain}",
                      f"vault-{prefix}-{service}.apps.{prefix}-{service}-cluster.{domain}"))
    for service in ("cdv", "cdx"):
        names.extend((f"{prefix}-{service}.{prefix}-{service}-cluster.{domain}",
                      f"knox.{prefix}-{service}-cluster.{domain}"))
    names.extend((
        f"{prefix}-cle-admin.{prefix}-cle-cluster.{domain}", f"{prefix}-cle.{prefix}-cle-cluster.{domain}",
        f"knox.{prefix}-cle-cluster.{domain}", f"{prefix}-cos-s3.{prefix}-cos.{domain}",
        f"knox.{prefix}-cos.{domain}", f"{prefix}-csa-ssb-sse.{prefix}-csa-cluster.{domain}",
        f"knox.{prefix}-csa-cluster.{domain}",
    ))
    for suffix in ("0-broker", "1-broker", "2-broker", ""):
        names.append(f"{prefix}-csm-kafka{'-' + suffix if suffix else ''}.{prefix}-csm-cluster.{domain}")
    names.extend((f"{prefix}-csm-surveyor.{prefix}-csm-cluster.{domain}",
                  f"knox.{prefix}-csm-cluster.{domain}",
                  f"{prefix}-cwo-airflow-api-server.{prefix}-cwo-cluster.{domain}",
                  f"knox.{prefix}-cwo-cluster.{domain}"))
    return names


def atomic_write(path, data, mode, owner=None):
    fd, temporary = tempfile.mkstemp(prefix=".caddy-routes-", dir=path.parent)
    try:
        with os.fdopen(fd, "wb") as stream:
            stream.write(data)
            os.fchmod(stream.fileno(), mode)
            if owner is not None:
                os.fchown(stream.fileno(), *owner)
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


def run_check(command):
    try:
        subprocess.run(command, check=True)
    except (OSError, subprocess.CalledProcessError) as error:
        raise RuntimeError(f"command failed: {' '.join(command)}: {error}") from error


def imports_file(main_config, target):
    for line in main_config.read_text(encoding="utf-8").splitlines():
        try:
            parts = shlex.split(line, comments=True)
        except ValueError:
            continue
        if len(parts) != 2 or parts[0] != "import":
            continue
        imported = Path(parts[1])
        if not imported.is_absolute():
            imported = main_config.parent / imported
        if (imported.name == "*.caddyfile" and imported.parent.resolve() == target.parent.resolve()
                or imported.resolve() == target.resolve()):
            return True
    return False


def deploy(path, data, live, main_config, service, allow_update):
    if not path.parent.is_dir():
        raise ValueError("output directory must already exist")
    if path.is_symlink() or (path.exists() and not path.is_file()):
        raise ValueError("output must be a regular file, not a symlink")
    previous = path.read_bytes() if path.exists() else None
    if live and not imports_file(main_config, path):
        raise ValueError("main Caddyfile must directly import the snippet or its *.caddyfile directory")
    if previous == data:
        print("Caddy snippet already matches; no change.")
        return
    if previous is not None and not allow_update:
        raise ValueError("existing Caddy snippet differs; review and use --allow-update")
    original = path.stat() if previous is not None else None
    mode = stat.S_IMODE(original.st_mode) if original else 0o644
    owner = (original.st_uid, original.st_gid) if original else None
    atomic_write(path, data, mode, owner)
    if not live:
        print(f"Wrote {path}; custom output was not activated.")
        return
    reload_attempted = False
    try:
        run_check(["caddy", "validate", "--config", str(main_config)])
        reload_attempted = True
        run_check(["systemctl", "reload", service])
    except RuntimeError as error:
        if path.is_symlink() or not path.is_file() or path.read_bytes() != data:
            raise RuntimeError(f"{error}; snippet changed externally, so rollback was not attempted") from error
        if previous is None:
            path.unlink()
        else:
            atomic_write(path, previous, mode, owner)
        if not reload_attempted:
            raise RuntimeError(f"{error}; previous snippet restored without reloading Caddy") from error
        try:
            run_check(["caddy", "validate", "--config", str(main_config)])
            run_check(["systemctl", "reload", service])
        except RuntimeError as rollback_error:
            raise RuntimeError(f"{error}; file restored but Caddy recovery failed: {rollback_error}") from error
        raise RuntimeError(f"{error}; previous snippet restored and Caddy reloaded") from error
    print(f"Wrote {path} and reloaded Caddy.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--fqdn", action="append", help="Public service name; repeat as needed")
    parser.add_argument("--inventory", choices=("ccf", "awc-core", "awc-data-services"))
    parser.add_argument("--base-domain", help="Exact Cloud DNS zone for an inventory")
    parser.add_argument("--prefix", default="ccf", help="Cluster label (default: ccf)")
    parser.add_argument("--upstream", required=True, help="HTTPS upstream DNS name or IPv4")
    parser.add_argument("--out-dir", type=Path, default=Path("/etc/caddy/Caddyfile.d"))
    parser.add_argument("--live-dir", type=Path, default=Path("/etc/caddy/Caddyfile.d"))
    parser.add_argument("--main-config", type=Path, default=Path("/etc/caddy/Caddyfile"))
    parser.add_argument("--service", default="caddy")
    parser.add_argument("--file", default="ccf.caddyfile")
    parser.add_argument("--allow-update", action="store_true")
    parser.add_argument("--apply", action="store_true", help="Write and, for live output, validate and reload")
    args = parser.parse_args()
    if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_.-]*\.caddyfile", args.file):
        raise ValueError("file must be a simple .caddyfile name")
    if not re.fullmatch(r"[A-Za-z0-9_.@-]+", args.service):
        raise ValueError("invalid systemd service name")
    if bool(args.fqdn) == bool(args.inventory) or (args.inventory and not args.base_domain):
        raise ValueError("use --fqdn or --inventory with --base-domain, not both")
    names = [hostname(name) for name in (args.fqdn or inventory_names(args.inventory, args.prefix, args.base_domain))]
    if len(set(names)) != len(names):
        raise ValueError("duplicate public FQDN")
    target = upstream(args.upstream)
    data = "".join(f"{name} {{\n    reverse_proxy https://{target}:443 {{\n"
                   f"        transport http {{\n            tls_server_name {name}\n"
                   f"        }}\n    }}\n}}\n\n" for name in names).encode()
    path = args.out_dir / args.file
    live = (args.out_dir.resolve() in (Path("/etc/caddy/Caddyfile.d").resolve(), args.live_dir.resolve())
            or args.main_config.is_file() and imports_file(args.main_config, path))
    if not args.apply:
        print(f"Dry run: {path} ({'live' if live else 'custom output'})")
        print(data.decode(), end="")
        return
    deploy(path, data, live, args.main_config, args.service, args.allow_update)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, RuntimeError, OSError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        sys.exit(1)
