#!/usr/bin/env python3
"""Plan from YAML or apply its saved plan without changing Terraform workspaces."""

import base64
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parent.parent
TF = os.environ.get("TF") or "terraform"


def run(args, **kwargs):
    return subprocess.run([TF, *args], cwd=ROOT, check=True, **kwargs)


def required(name):
    value = os.environ.get(name, "")
    if not value:
        raise ValueError(f"{name} is required")
    return value


def check_workspace():
    expected = required("WORKSPACE")
    current = run(["workspace", "show", "-no-color"], text=True, capture_output=True).stdout.strip()
    if current != expected:
        raise ValueError(f"Current workspace is {current!r}, not WORKSPACE={expected!r}; select it explicitly first")


def yaml_values(source):
    source = source.resolve(strict=True)
    encoded = base64.b64encode(os.fsencode(source)).decode("ascii")
    expression = f'jsonencode(yamldecode(file(base64decode("{encoded}"))))\n'
    with tempfile.TemporaryDirectory(prefix="gcp-yaml-console-") as directory:
        result = subprocess.run(
            [TF, f"-chdir={directory}", "console", "-no-color"],
            input=expression, text=True, capture_output=True, check=False,
        )
    if result.returncode:
        raise ValueError("Could not decode YAML with Terraform; check its syntax and supported types")
    values = json.loads(json.loads(result.stdout))
    if not isinstance(values, dict) or not all(isinstance(key, str) for key in values):
        raise ValueError("YAML must contain a mapping of Terraform variable names")
    if values.get("prefix") != required("PREFIX"):
        raise ValueError("YAML prefix must exactly match PREFIX")
    names = {
        name for path in ROOT.glob("*.tf")
        for name in re.findall(r'(?m)^variable\s+"([^"]+)"\s*\{', path.read_text(encoding="utf-8"))
    }
    unknown = sorted(set(values) - names)
    if unknown:
        raise ValueError(f"Unknown Terraform input names: {', '.join(unknown)}")
    return values


def check_bastion_plan(plan):
    result = run(["show", "-json", str(plan)], text=True, capture_output=True)
    data = json.loads(result.stdout)
    if not isinstance(data, dict):
        raise ValueError("Saved plan JSON must be an object")
    variables = data.get("variables")
    prefix = variables.get("prefix") if isinstance(variables, dict) else None
    prefix = prefix.get("value") if isinstance(prefix, dict) else None
    if not isinstance(prefix, str) or not prefix:
        raise ValueError("Saved plan has a missing or malformed prefix")
    if prefix != required("PREFIX"):
        raise ValueError("Saved plan prefix does not match PREFIX")
    if not isinstance(data.get("resource_changes"), list):
        raise ValueError("Saved plan has no inspectable resource changes")
    changes = []
    for item in data["resource_changes"]:
        if not isinstance(item, dict) or not isinstance(item.get("address"), str):
            raise ValueError("Saved plan contains a malformed resource change")
        if item["address"] == "module.network.google_compute_instance.bastion[0]":
            change = item.get("change")
            changes.append(change.get("actions") if isinstance(change, dict) else None)
    if any(actions not in (["no-op"], ["create"]) for actions in changes):
        raise ValueError("Saved plan changes or removes the existing bastion; review separately without this workflow")


def binding_path(plan):
    return Path(f"{plan}.binding.json")


def plan_digest(plan):
    digest = hashlib.sha256()
    with plan.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def check_binding(plan):
    path = binding_path(plan)
    if path.is_symlink() or not path.is_file():
        raise ValueError("Saved plan binding is missing or not a regular file; create a new plan")
    binding = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(binding, dict) or set(binding) != {"version", "workspace", "prefix", "sha256"} or type(binding["version"]) is not int or binding["version"] != 1:
        raise ValueError("Saved plan binding is malformed; create a new plan")
    if binding["workspace"] != required("WORKSPACE") or binding["prefix"] != required("PREFIX"):
        raise ValueError("Saved plan binding does not match WORKSPACE and PREFIX")
    if binding["sha256"] != plan_digest(plan):
        raise ValueError("Saved plan does not match its binding; create a new plan")


def main():
    if len(sys.argv) != 2 or sys.argv[1] not in ("plan", "apply"):
        raise ValueError("Usage: yaml_plan.py plan|apply")
    action = sys.argv[1]
    if any(os.environ.get(key) for key in ("TF_CLI_ARGS", "TF_CLI_ARGS_show", f"TF_CLI_ARGS_{action}")):
        raise ValueError("Unset TF_CLI_ARGS and action-specific TF_CLI_ARGS for saved-plan workflows")
    plan = Path(required("PLAN_FILE")).absolute()
    if action == "apply":
        if os.environ.get("YAML_CONFIG"):
            raise ValueError("YAML_CONFIG is supported for plan only; apply the saved plan")
        if not plan.is_file():
            raise ValueError("PLAN_FILE must be an existing saved plan")
        check_workspace()
        check_binding(plan)
        check_bastion_plan(plan)
        check_workspace()
        run(["apply", str(plan)])
        return

    source = Path(required("YAML_CONFIG"))
    auto_vars = [path for path in ROOT.iterdir() if path.name in ("terraform.tfvars", "terraform.tfvars.json") or path.name.endswith((".auto.tfvars", ".auto.tfvars.json"))]
    if auto_vars:
        raise ValueError("Remove or explicitly migrate auto-loaded tfvars before using YAML; they would alter omitted inputs")
    values = yaml_values(source)
    check_workspace()
    with tempfile.TemporaryDirectory(prefix="gcp-yaml-input-") as directory:
        varfile = Path(directory) / "inputs.tfvars.json"
        fd = os.open(varfile, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            json.dump(values, handle)
        fd = os.open(plan, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
        os.close(fd)
        completed = False
        binding_created = False
        try:
            binding_fd = os.open(binding_path(plan), os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
            binding_created = True
            with os.fdopen(binding_fd, "w", encoding="utf-8") as binding:
                run(["plan", f"-var-file={varfile}", f"-out={plan}"])
                check_bastion_plan(plan)
                check_workspace()
                json.dump({"version": 1, "prefix": required("PREFIX"), "workspace": required("WORKSPACE"),
                           "sha256": plan_digest(plan)}, binding)
            completed = True
        finally:
            if not completed:
                plan.unlink(missing_ok=True)
                if binding_created:
                    binding_path(plan).unlink(missing_ok=True)


if __name__ == "__main__":
    try:
        os.umask(0o077)
        main()
    except (OSError, ValueError, json.JSONDecodeError, subprocess.CalledProcessError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        sys.exit(1)
