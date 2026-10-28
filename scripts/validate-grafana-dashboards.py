#!/usr/bin/env python3

import json
import re
import sys
from pathlib import Path
from typing import Any


DASHBOARD_DIRECTORY = Path(__file__).resolve().parents[1] / "dashboards" / "grafana"
FIXED_PROMETHEUS_UID = "76e5fbf42760b7befae6cdd95611838320038830"
PROMETHEUS_INPUT = "DS_PROMETHEUS"
PROMETHEUS_PLACEHOLDER = "${DS_PROMETHEUS}"
TIMESTAMPED_EXPORT = re.compile(r"-\d{10,}\.json$")


def contains_value(value: Any, expected: str) -> bool:
    if isinstance(value, dict):
        return any(contains_value(item, expected) for item in value.values())
    if isinstance(value, list):
        return any(contains_value(item, expected) for item in value)
    return value == expected


def validate_dashboard(path: Path, seen_uids: set[str], seen_titles: set[str]) -> list[str]:
    errors: list[str] = []

    if TIMESTAMPED_EXPORT.search(path.name):
        errors.append("uses a timestamped Grafana export filename")

    try:
        dashboard = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        return [f"cannot parse JSON: {error}"]

    if not isinstance(dashboard, dict):
        return ["top-level JSON value must be an object"]

    uid = dashboard.get("uid")
    if not isinstance(uid, str) or not uid.strip():
        errors.append("uid must be a nonempty string")
    elif uid in seen_uids:
        errors.append(f"uid {uid!r} is duplicated")
    else:
        seen_uids.add(uid)

    title = dashboard.get("title")
    if not isinstance(title, str) or not title.strip():
        errors.append("title must be a nonempty string")
    elif title in seen_titles:
        errors.append(f"title {title!r} is duplicated")
    else:
        seen_titles.add(title)

    panels = dashboard.get("panels")
    if not isinstance(panels, list) or not panels:
        errors.append("panels must be a nonempty array")

    if contains_value(dashboard, FIXED_PROMETHEUS_UID):
        errors.append("contains the original fixed Prometheus datasource UID")

    inputs = dashboard.get("__inputs")
    prometheus_input = next(
        (
            item
            for item in inputs
            if isinstance(item, dict) and item.get("name") == PROMETHEUS_INPUT
        ),
        None,
    ) if isinstance(inputs, list) else None
    if not prometheus_input:
        errors.append("does not declare the DS_PROMETHEUS import input")
    elif (
        prometheus_input.get("type") != "datasource"
        or prometheus_input.get("pluginId") != "prometheus"
    ):
        errors.append("DS_PROMETHEUS must be a Prometheus datasource input")

    if not contains_value(dashboard, PROMETHEUS_PLACEHOLDER):
        errors.append("does not use the ${DS_PROMETHEUS} datasource placeholder")

    return errors


def main() -> int:
    paths = sorted(DASHBOARD_DIRECTORY.glob("*.json"))
    if not paths:
        print(f"No Grafana dashboards found in {DASHBOARD_DIRECTORY}", file=sys.stderr)
        return 1

    failures: list[str] = []
    seen_uids: set[str] = set()
    seen_titles: set[str] = set()
    for path in paths:
        for error in validate_dashboard(path, seen_uids, seen_titles):
            failures.append(f"{path.relative_to(DASHBOARD_DIRECTORY.parent.parent)}: {error}")

    if failures:
        print("Grafana dashboard validation failed:", file=sys.stderr)
        for failure in failures:
            print(f"- {failure}", file=sys.stderr)
        return 1

    print(f"Validated {len(paths)} Grafana dashboard(s).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
