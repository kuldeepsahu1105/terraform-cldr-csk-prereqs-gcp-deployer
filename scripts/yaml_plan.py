#!/usr/bin/env python3
"""Plan from YAML or apply its saved plan without changing Terraform workspaces."""

import base64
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
    if not isinstance(data.get("resource_changes"), list):
        raise ValueError("Saved plan has no inspectable resource changes")
    changes = [
        item["change"]["actions"] for item in data["resource_changes"]
        if item["address"] == "module.network.google_compute_instance.bastion[0]"
    ]
    if any(actions not in (["no-op"], ["create"]) for actions in changes):
        raise ValueError("Saved plan changes or removes the existing bastion; review separately without this workflow")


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
        check_bastion_plan(plan)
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
        try:
            run(["plan", f"-var-file={varfile}", f"-out={plan}"])
            check_bastion_plan(plan)
            completed = True
        finally:
            if not completed:
                plan.unlink(missing_ok=True)


if __name__ == "__main__":
    try:
        os.umask(0o077)
        main()
    except (OSError, ValueError, json.JSONDecodeError, subprocess.CalledProcessError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        sys.exit(1)
