#!/usr/bin/env python3
"""Offline GCP cost reports. No Terraform, credential discovery, or cloud calls."""

import argparse
import csv
from datetime import datetime, timezone
from decimal import Decimal, InvalidOperation, localcontext
import hashlib
import io
import json
import os
from pathlib import Path
import re
import sys
import tempfile
from urllib.error import HTTPError, URLError
from urllib.parse import urlencode
from urllib.request import HTTPRedirectHandler, Request, build_opener


class InputError(ValueError):
    pass


def require(condition, message):
    if not condition:
        raise InputError(message)


def obj(value, where):
    require(isinstance(value, dict), f"{where}: expected object")
    return value


def array(value, where):
    require(isinstance(value, list), f"{where}: expected array")
    return value


def text(value, where):
    require(isinstance(value, str) and bool(value.strip()), f"{where}: expected nonempty string")
    return value


def decimal(value, where, signed=False):
    require(isinstance(value, (str, int, Decimal)) and not isinstance(value, bool),
            f"{where}: expected decimal string or number")
    try:
        result = Decimal(value)
    except InvalidOperation as exc:
        raise InputError(f"{where}: invalid decimal") from exc
    require(result.is_finite() and (signed or result >= 0), f"{where}: invalid decimal range")
    require(len(result.as_tuple().digits) <= 28 and -18 <= result.as_tuple().exponent <= 18,
            f"{where}: exceeds supported decimal precision (28 digits, exponent +/-18)")
    return result


def divide(numerator, denominator):
    with localcontext() as context:
        context.prec = 60
        return numerator / denominator


def stamp(value, where):
    text(value, where)
    require(re.fullmatch(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,9})?(?:Z|[+-]\d{2}:\d{2})", value) is not None,
            f"{where}: expected RFC3339 timestamp with timezone")
    fractional = re.search(r"\.(\d+)", value)
    require(not fractional or not fractional[1][6:].strip("0"),
            f"{where}: sub-microsecond timestamps are unsupported; refusing truncation")
    try:
        result = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError as exc:
        raise InputError(f"{where}: expected RFC3339 timestamp") from exc
    require(result.tzinfo is not None, f"{where}: timezone required")
    return result.astimezone(timezone.utc)


def timestamp(value):
    return value.isoformat().replace("+00:00", "Z")


def encode(value):
    if isinstance(value, Decimal):
        return format(value, "f")
    raise TypeError(f"Unsupported JSON type: {type(value).__name__}")


def dumps(value):
    return json.dumps(value, default=encode, sort_keys=True, indent=2) + "\n"


def unique_keys(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, "JSON: duplicate object key")
        result[key] = value
    return result


def load(path):
    try:
        with Path(path).open(encoding="utf-8") as stream:
            return json.load(stream, parse_float=Decimal, object_pairs_hook=unique_keys,
                             parse_constant=invalid_constant)
    except (OSError, json.JSONDecodeError) as exc:
        raise InputError(f"Cannot read valid JSON from {path}: {exc}") from exc


def invalid_constant(_value):
    raise InputError("JSON: nonfinite number")


def envelope(value, where):
    obj(value, where)
    require(type(value.get("schema_version")) is int and value["schema_version"] == 1,
            f"{where}: schema_version must be 1")
    text(value.get("source"), f"{where}.source")
    stamp(value.get("retrieved_at"), f"{where}.retrieved_at")
    return value


def labels(value, where):
    obj(value, where)
    for key, val in value.items():
        text(key, where)
        require(isinstance(val, str), f"{where}: label values must be strings")
    return value


def scope(value, where):
    obj(value, where)
    projects = array(value.get("project_ids"), f"{where}.project_ids")
    require(bool(projects), f"{where}: at least one project is required")
    for project in projects:
        text(project, f"{where}.project_ids")
    require(len(set(projects)) == len(projects), f"{where}: duplicate project")
    labels(value.get("labels"), f"{where}.labels")
    return value


def period(value, where):
    obj(value, where)
    start, end = stamp(value.get("start"), where), stamp(value.get("end"), where)
    require(start < end, f"{where}: start must precede end")
    return start, end


def validate_inventory(value):
    envelope(value, "inventory")
    require(value.get("basis") in ("planned", "deployed"), "inventory.basis: planned or deployed required")
    resources = array(value.get("resources"), "inventory.resources")
    seen = set()
    for resource in resources:
        obj(resource, "resource")
        for key in ("id", "project_id", "region", "kind"):
            text(resource.get(key), f"resource.{key}")
        require(resource["id"].startswith(f"gcp/{resource['project_id']}/{resource['region']}/"),
                "resource.id must be gcp/PROJECT/REGION/RESOURCE_ID")
        require(resource["id"] not in seen, "inventory: duplicate resource ID (including shared resources)")
        seen.add(resource["id"])
        count = decimal(resource.get("count", 1), "resource.count")
        require(count > 0 and count == count.to_integral_value(), "resource.count must be a positive integer, not usage units")
        specs = obj(resource.get("specs", {}), "resource.specs")
        for key in ("role", "machine_type", "disk_type"):
            if specs.get(key) is not None:
                text(specs[key], f"resource.specs.{key}")
        for key in ("vcpu", "ram_gib", "disk_gib", "disk_iops", "disk_throughput_mibps"):
            if specs.get(key) is not None:
                decimal(specs[key], f"resource.specs.{key}")
        components = array(resource.get("components"), "resource.components")
        ids = set()
        for component in components:
            obj(component, "component")
            name = text(component.get("id"), "component.id")
            require(name not in ids, "inventory: duplicate component")
            ids.add(name)
            text(component.get("unit"), "component.unit")
            if component.get("quantity") is not None:
                quantity = decimal(component["quantity"], "component.quantity")
                if name in ("compute_cpu", "compute_memory") and component["unit"] == "instance":
                    require(quantity == count, "compute inventory instance quantity must equal physical resource.count")
        if not components:
            text(resource.get("exclusion"), "resource.exclusion")
    return resources


def price_for(sku, config, region):
    obj(sku, "SKU")
    regions = array(sku.get("serviceRegions"), "SKU.serviceRegions")
    require(region in regions or "global" in regions, "SKU does not cover resource region")
    versions = array(sku.get("pricingInfo"), "SKU.pricingInfo")
    at = stamp(config["price_at"], "price_at")
    eligible = []
    seen = set()
    for version in versions:
        obj(version, "pricingInfo entry")
        effective = stamp(version.get("effectiveTime"), "pricingInfo.effectiveTime")
        require(effective not in seen, "SKU: ambiguous duplicate pricing effectiveTime")
        seen.add(effective)
        if effective <= at:
            eligible.append((effective, version))
    require(bool(eligible), "SKU: no price effective at price_at")
    effective, version = max(eligible, key=lambda pair: pair[0])
    expression = obj(version.get("pricingExpression"), "pricingExpression")
    usage_unit = text(expression.get("usageUnit"), "pricingExpression.usageUnit")
    base_unit = text(expression.get("baseUnit"), "pricingExpression.baseUnit")
    factor = decimal(expression.get("baseUnitConversionFactor"), "baseUnitConversionFactor")
    require(factor > 0, "baseUnitConversionFactor must be positive")
    # displayQuantity affects presentation, not the unitPrice billing denominator.
    if "displayQuantity" in expression:
        require(decimal(expression["displayQuantity"], "displayQuantity") > 0, "displayQuantity must be positive")
    tiers = []
    for tier in array(expression.get("tieredRates"), "tieredRates"):
        obj(tier, "tier")
        start = decimal(tier.get("startUsageAmount"), "tier.startUsageAmount")
        money = obj(tier.get("unitPrice"), "tier.unitPrice")
        require(money.get("currencyCode") == config["currency"], "SKU currency differs from requested currency")
        units = decimal(money.get("units", "0"), "unitPrice.units")
        nanos = decimal(money.get("nanos", 0), "unitPrice.nanos")
        require(units == units.to_integral_value() and nanos == nanos.to_integral_value() and nanos < 1000000000,
                "unitPrice: units/nanos must be integers; nanos must be < 1e9")
        tiers.append((start, units + nanos / Decimal(1000000000)))
    require(bool(tiers), "tieredRates must not be empty")
    require(all(a[0] < b[0] for a, b in zip(tiers, tiers[1:])), "tieredRates must be strictly ascending")
    if tiers[0][0] > 0:
        tiers.insert(0, (Decimal(0), Decimal(0)))
    return {
        "effective_at": timestamp(effective),
        "usage_unit": usage_unit, "base_unit": base_unit, "base_unit_conversion_factor": factor,
        "tiers": tiers, "aggregation": version.get("aggregationInfo"),
    }


BREAKDOWN_DIMENSIONS = ["kind", "project_id", "region", "node_role", "node_type",
                        "vcpu_per_node", "ram_gib_per_node", "disk_type", "disk_gib_per_node",
                        "disk_iops_per_node", "disk_throughput_mibps_per_node"]


def infrastructure_breakdown(resources, estimate, config):
    """Attribute linear pools only; keep shared tier pools intact, never split free tiers."""
    breakdown = {}
    groups = {}
    membership = {}
    for resource in sorted(resources, key=lambda r: r["id"]):
        specs = resource.get("specs", {})
        count = decimal(resource.get("count", 1), "resource.count")
        row = {
            "resource_id": resource["id"], "kind": resource["kind"],
            "project_id": resource["project_id"], "region": resource["region"],
            "node_role": specs.get("role"), "node_type": specs.get("machine_type"),
            "count": count, "disk_type": specs.get("disk_type"),
            "currency": config["currency"], "estimate_hours": decimal(config["estimate_hours"], "estimate_hours"),
            "estimate_calendar_month": config.get("estimate_calendar_month"),
            "priced_subtotal": None, "complete_total": None,
            "per_node_priced_subtotal": None, "per_node_complete_total": None,
            "meters": [], "unallocated_pool_ids": [], "excluded": not resource["components"],
        }
        for source, target in (("vcpu", "vcpu_per_node"), ("ram_gib", "ram_gib_per_node"),
                               ("disk_gib", "disk_gib_per_node"), ("disk_iops", "disk_iops_per_node"),
                               ("disk_throughput_mibps", "disk_throughput_mibps_per_node")):
            row[target] = decimal(specs[source], source).normalize() if specs.get(source) is not None else None
        breakdown[resource["id"]] = row
        group_id = hashlib.sha256(dumps({k: row[k] for k in BREAKDOWN_DIMENSIONS}).encode()).hexdigest()[:16]
        membership[resource["id"]] = group_id
        if group_id not in groups:
            groups[group_id] = {k: row[k] for k in BREAKDOWN_DIMENSIONS}
            groups[group_id].update(
                group_id=group_id, allocation="type_group", count=Decimal(0), resource_ids=[],
                priced_subtotal=None, complete_total=None, per_node_priced_subtotal=None,
                per_node_complete_total=None, pool_ids=[], currency=config["currency"],
                estimate_hours=row["estimate_hours"], estimate_calendar_month=row["estimate_calendar_month"],
            )
        groups[group_id]["count"] += count
        groups[group_id]["resource_ids"].append(resource["id"])
    incomplete = {r["id"] for r in resources if not r["components"]}
    nonlinear_resources = set()
    nonlinear_groups = set()
    shared_groups = []

    def add_amount(target, amount):
        target["priced_subtotal"] = (target["priced_subtotal"] or Decimal(0)) + amount

    for index, pool in enumerate(estimate["rows"]):
        pool_id = f"estimate-{index + 1:04d}"
        pool["pool_id"] = pool_id
        ids = pool["resource_ids"]
        if pool["status"] != "priced":
            incomplete.update(ids)
            continue
        flat = len(pool["pricing"]["tiers"]) == 1
        if flat:
            unit_price = pool["pricing"]["tiers"][0][1]
            for item in pool["inputs"]:
                target = breakdown[item["resource_id"]]
                amount = item["usage_quantity"] * unit_price
                add_amount(target, amount)
                target["meters"].append({
                    **item, "pool_id": pool_id, "unit": pool["unit"], "unit_price": unit_price,
                    "amount": amount, "per_node_amount": divide(amount, target["count"]),
                    "per_node_usage_quantity": divide(item["usage_quantity"], target["count"]),
                })
        elif len(ids) == 1:
            target = breakdown[ids[0]]
            add_amount(target, pool["amount"])
            target["meters"].append({"pool_id": pool_id, "unit": pool["unit"], "unit_price": None,
                                     "amount": pool["amount"], "per_node_amount": None,
                                     "reason": "Progressive tiers; no single per-node unit rate"})
            nonlinear_resources.add(ids[0])
        else:
            for identity in ids:
                breakdown[identity]["unallocated_pool_ids"].append(pool_id)
                nonlinear_resources.add(identity)
        group_ids = {membership[identity] for identity in ids}
        if len(group_ids) == 1:
            group = groups[next(iter(group_ids))]
            add_amount(group, pool["amount"])
            group["pool_ids"].append(pool_id)
            if not flat:
                nonlinear_groups.add(group["group_id"])
        elif flat:
            for item in pool["inputs"]:
                group = groups[membership[item["resource_id"]]]
                add_amount(group, item["usage_quantity"] * pool["pricing"]["tiers"][0][1])
                group["pool_ids"].append(pool_id)
        else:
            shared_groups.append({
                "group_id": pool_id, "allocation": "shared_tier_pool_not_allocated",
                "resource_ids": ids, "count": None, "priced_subtotal": pool["amount"],
                "complete_total": pool["amount"], "per_node_priced_subtotal": None,
                "per_node_complete_total": None, "pool_ids": [pool_id], "currency": config["currency"],
                "estimate_hours": decimal(config["estimate_hours"], "estimate_hours"),
                "estimate_calendar_month": config.get("estimate_calendar_month"),
                **{k: None for k in BREAKDOWN_DIMENSIONS},
            })
            for group_id in group_ids:
                nonlinear_groups.add(group_id)
    for identity, row in breakdown.items():
        row["vcpu_total"] = (decimal(row["vcpu_per_node"], "vcpu") * row["count"]
                             if row["vcpu_per_node"] is not None else None)
        row["ram_gib_total"] = (decimal(row["ram_gib_per_node"], "RAM") * row["count"]
                               if row["ram_gib_per_node"] is not None else None)
        if identity not in incomplete and not row["unallocated_pool_ids"]:
            row["complete_total"] = row["priced_subtotal"]
        if identity not in nonlinear_resources and row["priced_subtotal"] is not None:
            row["per_node_priced_subtotal"] = divide(row["priced_subtotal"], row["count"])
            if row["complete_total"] is not None:
                row["per_node_complete_total"] = divide(row["complete_total"], row["count"])
    for group_id, group in groups.items():
        group["vcpu_total"] = (decimal(group["vcpu_per_node"], "vcpu") * group["count"]
                              if group["vcpu_per_node"] is not None else None)
        group["ram_gib_total"] = (decimal(group["ram_gib_per_node"], "RAM") * group["count"]
                                 if group["ram_gib_per_node"] is not None else None)
        group["pool_ids"] = sorted(set(group["pool_ids"]))
        if all(identity not in incomplete for identity in group["resource_ids"]):
            # Cross-type tier pools are represented separately, never double-counted.
            if not any(set(group["resource_ids"]) & set(shared["resource_ids"]) for shared in shared_groups):
                group["complete_total"] = group["priced_subtotal"]
        if group_id not in nonlinear_groups and group["priced_subtotal"] is not None:
            group["per_node_priced_subtotal"] = divide(group["priced_subtotal"], group["count"])
            if group["complete_total"] is not None:
                group["per_node_complete_total"] = divide(group["complete_total"], group["count"])
    estimate["resource_breakdown"] = list(breakdown.values())
    estimate["type_rollups"] = [groups[k] for k in sorted(groups)] + shared_groups


def tier_cost(quantity, tiers):
    total = Decimal(0)
    for index, (start, rate) in enumerate(tiers):
        end = tiers[index + 1][0] if index + 1 < len(tiers) else quantity
        total += max(Decimal(0), min(quantity, end) - start) * rate
    return total


def estimates(resources, catalog, config):
    meters = array(config.get("meters"), "config.meters")
    lookup = {(r["id"], c["id"]): (r, c) for r in resources for c in r["components"]}
    bindings = {}
    identities = set()
    for meter in meters:
        obj(meter, "meter")
        key = (text(meter.get("resource_id"), "meter.resource_id"),
               text(meter.get("component"), "meter.component"))
        require(key in lookup, "meter references unknown resource/component")
        name = text(meter.get("id"), "meter.id")
        require(name not in identities, "duplicate meter ID")
        identities.add(name)
        text(meter.get("sku"), "meter.sku")
        text(meter.get("input_unit"), "meter.input_unit")
        decimal(meter.get("units_per_quantity"), "meter.units_per_quantity")
        text(meter.get("assumption"), "meter.assumption")
        require(meter.get("time_basis") in ("hour", "period"), "meter.time_basis must be hour or period")
        bindings.setdefault(key, []).append(meter)
    skus = {}
    if catalog is not None:
        envelope(catalog, "catalog")
        require(not catalog.get("nextPageToken"), "catalog: incomplete page; collect all pages first")
        for sku in array(catalog.get("skus"), "catalog.skus"):
            obj(sku, "SKU")
            name = text(sku.get("name"), "SKU.name")
            require(name not in skus, "catalog: duplicate SKU")
            skus[name] = sku
    pools = {}
    aggregation_scopes = {}
    missing = []
    priced_meters = 0
    expected_meters = 0
    for key, (resource, component) in sorted(lookup.items()):
        assigned = bindings.get(key, [])
        expected_meters += max(1, len(assigned))
        if not assigned:
            missing.append({"resource_ids": [key[0]], "component": key[1], "status": "unavailable",
                            "reason": "No exact SKU/usage binding", "amount": None})
            continue
        used_skus = set()
        for meter in assigned:
            require(meter["sku"] not in used_skus, "duplicate SKU binding for a resource/component")
            used_skus.add(meter["sku"])
            row = {"resource_ids": [key[0]], "component": key[1], "meter_ids": [meter["id"]],
                   "sku": meter["sku"], "status": "unavailable", "amount": None}
            if component.get("quantity") is None:
                row["reason"] = "Inventory quantity is unknown"
                missing.append(row)
                continue
            if meter["sku"] not in skus:
                row["reason"] = "SKU absent from supplied catalog"
                missing.append(row)
                continue
            # Invalid provider records are errors, never a success-shaped unpriced result.
            pricing = price_for(skus[meter["sku"]], config, resource["region"])
            quantity = decimal(component["quantity"], "quantity") * decimal(meter["units_per_quantity"], "units")
            if meter["time_basis"] == "hour":
                quantity *= decimal(config["estimate_hours"], "estimate_hours")
            if meter["input_unit"] == pricing["base_unit"] and meter["input_unit"] != pricing["usage_unit"]:
                quantity = divide(quantity, pricing["base_unit_conversion_factor"])
            else:
                require(meter["input_unit"] == pricing["usage_unit"], "meter unit does not match SKU usage/base unit")
            aggregation = pricing["aggregation"]
            pool_scope = resource["project_id"]
            if len(pricing["tiers"]) > 1:
                require(isinstance(aggregation, dict), "tiered SKU requires aggregationInfo")
                require(aggregation.get("aggregationInterval") == "MONTHLY"
                        and type(aggregation.get("aggregationCount")) is int
                        and aggregation["aggregationCount"] == 1,
                        "only single monthly tier aggregation is supported")
                level = aggregation.get("aggregationLevel")
                require(level in ("PROJECT", "ACCOUNT"), "unsupported tier aggregation level")
                tier_scope = obj(meter.get("tier_scope"), "tier_scope (required for tiered SKU)")
                require(tier_scope.get("complete") is True, "tiered SKU requires complete aggregation usage attestation")
                require(tier_scope.get("level") == level, "tier_scope level differs from provider aggregation")
                pool_scope = text(tier_scope.get("id"), "tier_scope.id")
                if level == "PROJECT":
                    require(pool_scope == resource["project_id"], "tier project does not match resource")
                scope_key = (meter["sku"], resource["project_id"])
                require(aggregation_scopes.get(scope_key, pool_scope) == pool_scope,
                        "same project/SKU assigned to different aggregation accounts")
                aggregation_scopes[scope_key] = pool_scope
                require(all(c.get("quantity") is not None
                            for k, (r, c) in lookup.items()
                            if (level == "ACCOUNT" or r["project_id"] == pool_scope)
                            and any(m["sku"] == meter["sku"] for m in bindings.get(k, []))),
                        "tier scope contains an unknown inventory quantity")
                require(config.get("estimate_calendar_month") is not None, "tiered SKU requires estimate_calendar_month")
                require(re.fullmatch(r"\d{4}-(0[1-9]|1[0-2])",
                                     text(config["estimate_calendar_month"], "estimate_calendar_month")) is not None,
                        "estimate_calendar_month must be YYYY-MM")
            # Group once per SKU and provider aggregation scope, across regions/resources.
            pool_key = (meter["sku"], pool_scope, pricing["effective_at"])
            if pool_key not in pools:
                pools[pool_key] = {
                    "status": "priced", "sku": meter["sku"], "scope": pool_scope,
                    "resource_ids": [], "meter_ids": [], "quantity": Decimal(0),
                    "currency": config["currency"], "pricing": pricing, "inputs": [],
                }
            pool = pools[pool_key]
            require(pool["pricing"] == pricing, "inconsistent price within SKU aggregation pool")
            pool["resource_ids"].append(key[0])
            pool["meter_ids"].append(meter["id"])
            pool["quantity"] += quantity
            pool["inputs"].append({
                "resource_id": key[0], "component": key[1], "inventory_quantity": component["quantity"],
                "inventory_unit": component["unit"], "units_per_quantity": meter["units_per_quantity"],
                "input_unit": meter["input_unit"], "time_basis": meter["time_basis"],
                "assumption": meter["assumption"], "usage_quantity": quantity,
            })
            priced_meters += 1
    rows = []
    for _, pool in sorted(pools.items()):
        pool["resource_ids"] = sorted(set(pool["resource_ids"]))
        pool["meter_ids"].sort()
        pool["amount"] = tier_cost(pool["quantity"], pool["pricing"]["tiers"])
        pool["unit"] = pool["pricing"]["usage_unit"]
        rows.append(pool)
    rows.extend(missing)
    subtotal = sum((row["amount"] for row in rows if row["amount"] is not None), Decimal(0))
    excluded = [{"resource_id": r["id"], "reason": r["exclusion"]} for r in resources if not r["components"]]
    complete = expected_meters > 0 and priced_meters == expected_meters and not excluded
    return {
        "classification": "ESTIMATE", "currency": config["currency"], "rows": rows,
        "priced_subtotal": subtotal if priced_meters else None,
        "complete_total": subtotal if complete else None,
        "status": "complete" if complete else ("partial" if priced_meters else "unavailable"),
    }, {
        "expected_meters": expected_meters, "priced_meters": priced_meters,
        "unavailable_meters": expected_meters - priced_meters,
        "priced_meter_percent": divide(Decimal(priced_meters) * 100, Decimal(expected_meters)) if expected_meters else None,
        "exclusions": excluded,
        "boundary": "Inventory components only; downstream CSK/CCF/AWC, tax, discounts, and unlisted usage are excluded.",
    }


def billing_labels(value):
    result = {}
    for item in array(value, "billing labels"):
        obj(item, "billing label")
        key = text(item.get("key"), "billing label key")
        require(key not in result, "billing row: duplicate label key")
        require(isinstance(item.get("value"), str), "billing label value must be a string")
        result[key] = item["value"]
    return result


def actuals(billing, config):
    requested = scope(config.get("actual_scope"), "actual_scope")
    start, end = period(config.get("actual_period"), "actual_period")
    result = {
        "classification": "BILLED", "metric": "usage-period cost; not invoice total",
        "period": {"start": timestamp(start), "end": timestamp(end), "bounds": "[start,end)"},
        "scope": requested, "currency": config["currency"], "status": "unavailable",
        "gross_cost": None, "credits": None, "net_cost": None, "complete_total": None,
        "rows": [], "source": None, "retrieved_at": None, "latest_export_time": None,
        "reason": "No billing export supplied",
    }
    if billing is None:
        return result
    envelope(billing, "billing")
    exported_scope = scope(billing.get("scope"), "billing.scope")
    require(set(requested["project_ids"]) <= set(exported_scope["project_ids"]),
            "billing export does not cover requested projects")
    require(all(requested["labels"].get(k) == v for k, v in exported_scope["labels"].items()),
            "billing export labels are narrower than requested scope")
    cover_start, cover_end = period(billing.get("coverage_period"), "billing.coverage_period")
    require(cover_start <= start and end <= cover_end, "billing export does not cover requested period")
    require(type(billing.get("complete")) is bool, "billing.complete must be explicit boolean")
    retrieved = stamp(billing["retrieved_at"], "billing.retrieved_at")
    require(cover_end <= retrieved, "billing coverage ends after retrieval")
    result.update(source=billing["source"], retrieved_at=billing["retrieved_at"],
                  export_scope=exported_scope, export_coverage_period=billing["coverage_period"],
                  export_complete=billing["complete"])
    fingerprints = set()
    identities = set()
    resource_intervals = {}
    latest = None
    selected = []
    for raw in array(billing.get("rows"), "billing.rows"):
        obj(raw, "billing row")
        fingerprint = hashlib.sha256(dumps(raw).encode()).hexdigest()
        require(fingerprint not in fingerprints, "billing export contains duplicate rows; overlapping snapshots are forbidden")
        fingerprints.add(fingerprint)
        project = text(obj(raw.get("project"), "billing.project").get("id"), "billing.project.id")
        row_labels = billing_labels(raw.get("labels"))
        row_start = stamp(raw.get("usage_start_time"), "usage_start_time")
        row_end = stamp(raw.get("usage_end_time"), "usage_end_time")
        require(row_start < row_end, "billing row usage period is invalid")
        if project not in requested["project_ids"] or any(row_labels.get(k) != v for k, v in requested["labels"].items()):
            continue
        if row_end <= start or row_start >= end:
            continue
        require(start <= row_start and row_end <= end, "billing row straddles period boundary; no cost proration allowed")
        require(raw.get("currency") == config["currency"], "billing currency differs from requested currency")
        exported = stamp(raw.get("export_time"), "billing.export_time")
        require(exported <= retrieved, "billing row exported after snapshot retrieval")
        latest = max(latest, exported) if latest else exported
        gross = decimal(raw.get("cost"), "billing.cost", signed=True)
        credit_rows = array(raw.get("credits"), "billing.credits")
        credit_total = sum((decimal(obj(c, "credit").get("amount"), "credit.amount", signed=True)
                            for c in credit_rows), Decimal(0))
        sku = obj(raw.get("sku"), "billing.sku")
        cost_type = text(raw.get("cost_type"), "billing.cost_type")
        require(cost_type in ("regular", "tax", "adjustment", "rounding_error"), "unknown billing cost_type")
        invoice_month = text(obj(raw.get("invoice"), "billing.invoice").get("month"), "invoice.month")
        require(re.fullmatch(r"\d{4}(0[1-9]|1[0-2])", invoice_month) is not None, "invoice.month must be YYYYMM")
        sku_id = text(sku.get("id"), "billing.sku.id")
        account = text(raw.get("billing_account_id"), "billing.billing_account_id")
        resource = obj(raw.get("resource", {}), "billing.resource")
        resource_name = resource.get("global_name") or resource.get("name")
        if resource_name is not None:
            text(resource_name, "billing.resource name")
        # Export time is not a charge identity: re-exporting a row cannot add cost.
        identity = dumps({
            "project": project, "sku": sku_id, "start": timestamp(row_start), "end": timestamp(row_end),
            "labels": row_labels, "cost_type": cost_type, "invoice_month": invoice_month,
            "billing_account": account, "resource": resource_name, "usage": raw.get("usage"),
            "cost": format(gross.normalize(), "f"), "credits": format(credit_total.normalize(), "f"),
        })
        require(identity not in identities, "billing export contains duplicate charge identities across snapshots")
        identities.add(identity)
        if resource_name and cost_type == "regular":
            interval_key = (account, project, resource_name, sku_id, invoice_month, dumps(row_labels))
            previous = resource_intervals.setdefault(interval_key, [])
            require(not any(row_start < other_end and other_start < row_end for other_start, other_end in previous),
                    "billing export contains overlapping resource/SKU usage intervals")
            previous.append((row_start, row_end))
        selected.append({
            "row_fingerprint": fingerprint, "project_id": project, "labels": row_labels,
            "billing_account_id": account, "resource_name": resource_name,
            "sku": sku_id, "cost_type": cost_type, "invoice_month": invoice_month,
            "usage_start": timestamp(row_start), "usage_end": timestamp(row_end),
            "export_time": timestamp(exported), "gross_cost": gross, "credits": credit_total,
            "credit_details": credit_rows, "net_cost": gross + credit_total,
        })
    if selected:
        gross = sum((r["gross_cost"] for r in selected), Decimal(0))
        credits = sum((r["credits"] for r in selected), Decimal(0))
        result.update(rows=sorted(selected, key=lambda r: r["row_fingerprint"]),
                      status="available" if billing["complete"] else "partial",
                      gross_cost=gross, credits=credits, net_cost=gross + credits,
                      complete_total=gross + credits if billing["complete"] else None,
                      latest_export_time=timestamp(latest),
                      reason="Export snapshot only; late charges/credits may change costs.")
    else:
        result["reason"] = "No matching billing rows; absence is not a measured zero"
    return result


def build_report(inventory, catalog, billing, config, now=None):
    with localcontext() as context:
        context.prec = 200
        resources = validate_inventory(inventory)
        obj(config, "config")
        require(type(config.get("schema_version")) is int and config["schema_version"] == 1, "config.schema_version must be 1")
        require(re.fullmatch(r"[A-Z]{3}", text(config.get("currency"), "currency")) is not None,
                "currency must be a three-letter uppercase code")
        text(config.get("deployment"), "deployment")
        hours = decimal(config.get("estimate_hours"), "estimate_hours")
        at = stamp(config.get("price_at"), "price_at")
        generated = now or datetime.now(timezone.utc)
        require(at <= generated, "price_at cannot be in the future")
        require(stamp(inventory["retrieved_at"], "inventory.retrieved_at") <= generated, "inventory retrieval is in the future")
        if catalog:
            retrieved = stamp(catalog.get("retrieved_at"), "catalog.retrieved_at")
            require(at <= retrieved <= generated, "price_at must not exceed catalog retrieval; retrieval cannot be future")
        estimate, coverage = estimates(resources, catalog, config)
        infrastructure_breakdown(resources, estimate, config)
        billed = actuals(billing, config)
        if billing:
            require(stamp(billing["retrieved_at"], "billing.retrieved_at") <= generated, "billing retrieval is in the future")
        warnings = [
            "Provider-priced ESTIMATES are not quotes, live prices, or billed charges.",
            "BILLED costs are a usage-period export snapshot, not an invoice or resource-level attribution.",
            "Never add estimates to actuals; coverage percentages count meters, not spend.",
            "Tiered usage must cover the entire provider aggregation scope/month, including shared usage.",
        ]
        if coverage["exclusions"] or coverage["unavailable_meters"]:
            warnings.append("Incomplete estimate: priced subtotal is not a complete infrastructure total.")
        for name, data in (("inventory", inventory), ("catalog", catalog), ("billing", billing)):
            if data:
                age = (generated - stamp(data["retrieved_at"], name)).total_seconds()
                warnings.append(f"{name} snapshot age at generation: {int(age // 3600)} hours; no live freshness guarantee.")
        return {
            "schema_version": 1,
            "metadata": {
                "provider": "gcp", "deployment": config["deployment"],
                "generated_at": timestamp(generated), "currency": config["currency"],
                "inventory_basis": inventory["basis"],
                "sources": {name: {"source": value["source"], "retrieved_at": value["retrieved_at"]}
                            for name, value in (("inventory", inventory), ("catalog", catalog), ("billing", billing)) if value},
                "input_sha256": {
                    name: hashlib.sha256(dumps(value).encode()).hexdigest()
                    for name, value in (("inventory", inventory), ("catalog", catalog), ("billing", billing),
                                        ("config", config)) if value is not None
                },
                "assumptions": {"estimate_hours": hours, "price_at": config["price_at"],
                                "estimate_calendar_month": config.get("estimate_calendar_month")},
            },
            "resources": sorted(resources, key=lambda r: r["id"]), "estimates": estimate, "actuals": billed,
            "coverage": coverage, "warnings": warnings,
        }


CSV_FIELDS = ["section", "row_type", "status", "resource_ids", "meter_ids", "component", "sku", "scope",
              "quantity", "unit", "kind", "count", "node_role", "node_type", "vcpu_per_node", "ram_gib_per_node",
              "vcpu_total", "ram_gib_total",
              "disk_type", "disk_gib_per_node", "disk_iops_per_node", "disk_throughput_mibps_per_node",
              "hours", "month", "currency", "unit_price", "amount", "complete_amount",
              "per_node_amount", "per_node_complete_amount", "gross_cost", "credits", "net_cost", "detail"]


def report_rows(report):
    result = []
    for row in report["estimates"]["rows"]:
        result.append({
            "section": "ESTIMATE", "row_type": "item", "status": row["status"],
            "resource_ids": ";".join(row["resource_ids"]), "meter_ids": ";".join(row.get("meter_ids", [])),
            "component": row.get("component") or ";".join(sorted({v["component"] for v in row.get("inputs", [])})),
            "sku": row.get("sku", ""), "scope": row.get("scope", ""),
            "quantity": row.get("quantity"), "unit": row.get("unit", ""),
            "currency": report["metadata"]["currency"], "amount": row["amount"],
            "unit_price": (row["pricing"]["tiers"][0][1]
                           if row.get("pricing") and len(row["pricing"]["tiers"]) == 1 else None),
            "detail": row.get("reason", json.dumps(
                {"pricing": row.get("pricing", {}), "inputs": row.get("inputs", [])},
                default=encode, sort_keys=True)),
        })
    for row in report["actuals"]["rows"]:
        result.append({
            "section": "BILLED", "row_type": "item", "status": "observed", "sku": row["sku"],
            "scope": row["project_id"], "currency": report["metadata"]["currency"],
            "gross_cost": row["gross_cost"], "credits": row["credits"], "net_cost": row["net_cost"],
            "detail": json.dumps({k: row[k] for k in ("row_fingerprint", "labels", "cost_type", "invoice_month",
                                                     "billing_account_id", "resource_name",
                                                     "usage_start", "usage_end", "export_time")}, sort_keys=True),
        })
    for row_type, key in (("resource", "resource_breakdown"), ("type_rollup", "type_rollups")):
        for row in report["estimates"][key]:
            result.append({
                "section": "INFRASTRUCTURE", "row_type": row_type,
                "status": "complete" if row["complete_total"] is not None else "partial_or_unavailable",
                "resource_ids": row.get("resource_id") or ";".join(row["resource_ids"]),
                "scope": f"{row.get('project_id')}/{row.get('region')}",
                "kind": row.get("kind"),
                "count": row["count"], **{k: row.get(k) for k in BREAKDOWN_DIMENSIONS if k not in ("kind", "project_id", "region")},
                "vcpu_total": row.get("vcpu_total"), "ram_gib_total": row.get("ram_gib_total"),
                "hours": row["estimate_hours"], "month": row["estimate_calendar_month"], "currency": row["currency"],
                "amount": row["priced_subtotal"], "complete_amount": row["complete_total"],
                "per_node_amount": row["per_node_priced_subtotal"],
                "per_node_complete_amount": row["per_node_complete_total"],
                "detail": json.dumps(row, default=encode, sort_keys=True),
            })
    for field in ("priced_subtotal", "complete_total"):
        result.append({"section": "ESTIMATE", "row_type": field, "status": report["estimates"]["status"],
                       "currency": report["metadata"]["currency"], "amount": report["estimates"][field]})
    result.append({"section": "BILLED", "row_type": "subtotal", "status": report["actuals"]["status"],
                   "currency": report["metadata"]["currency"],
                   **{k: report["actuals"][k] for k in ("gross_cost", "credits", "net_cost")},
                   "detail": report["actuals"]["reason"]})
    result.append({"section": "BILLED", "row_type": "complete_total", "status": report["actuals"]["status"],
                   "currency": report["metadata"]["currency"], "net_cost": report["actuals"]["complete_total"]})
    for resource in report["coverage"]["exclusions"]:
        result.append({"section": "COVERAGE", "row_type": "exclusion", "resource_ids": resource["resource_id"],
                       "detail": resource["reason"]})
    for name in ("metadata", "coverage", "warnings"):
        result.append({"section": name.upper(), "row_type": "context",
                       "detail": json.dumps(report[name], default=encode, sort_keys=True)})
    result.append({"section": "BILLED", "row_type": "context",
                   "detail": json.dumps({k: v for k, v in report["actuals"].items() if k != "rows"},
                                        default=encode, sort_keys=True)})
    # Inventory and assumptions remain accessible even when no SKU is priced.
    result.append({"section": "RESOURCES", "row_type": "context",
                   "detail": json.dumps(report["resources"], default=encode, sort_keys=True)})
    return result


def cell(value):
    if value is None:
        return "UNAVAILABLE"
    return encode(value) if isinstance(value, Decimal) else str(value)


def render_csv(rows):
    stream = io.StringIO(newline="")
    writer = csv.DictWriter(stream, fieldnames=CSV_FIELDS, lineterminator="\n")
    writer.writeheader()
    for row in rows:
        values = {k: cell(row.get(k, "")) for k in CSV_FIELDS}
        for key, value in values.items():
            if key not in ("quantity", "count", "hours", "amount", "complete_amount", "unit_price",
                           "per_node_amount", "per_node_complete_amount", "gross_cost", "credits", "net_cost") and value.startswith(("=", "+", "-", "@")):
                values[key] = "'" + value
        writer.writerow(values)
    return stream.getvalue()


def render_txt(rows):
    columns = ["section", "row_type", "status", "component", "sku", "quantity", "unit", "unit_price",
               "currency", "amount", "gross_cost", "credits", "net_cost"]
    table = [[cell(row.get(k, "")) for k in columns] for row in rows
             if row["row_type"] != "context" and row["section"] != "INFRASTRUCTURE"]
    # JSON-escaped cells keep embedded newlines/control characters out of the table.
    table = [[v.encode("unicode_escape").decode("ascii") for v in row] for row in table]
    widths = [max(len(name), *(len(row[i]) for row in table)) for i, name in enumerate(columns)]
    lines = ["GCP infrastructure costs | ESTIMATE and BILLED are separate | UNAVAILABLE is not zero",
             " | ".join(k.ljust(w) for k, w in zip(columns, widths)),
             "-+-".join("-" * w for w in widths)]
    lines.extend(" | ".join(v.ljust(w) for v, w in zip(row, widths)) for row in table)
    infra_columns = ["row_type", "kind", "node_role", "node_type", "count", "vcpu_per_node", "ram_gib_per_node",
                     "disk_type", "disk_gib_per_node", "disk_iops_per_node", "disk_throughput_mibps_per_node",
                     "hours", "month", "currency", "amount", "complete_amount", "per_node_amount"]
    infra = [[cell(row.get(k)) for k in infra_columns] for row in rows if row["section"] == "INFRASTRUCTURE"]
    if infra:
        sizes = [max(len(k), *(len(row[i]) for row in infra)) for i, k in enumerate(infra_columns)]
        lines.extend(["\nINFRASTRUCTURE: physical counts (not usage); amounts are priced subtotals unless complete",
                      " | ".join(k.ljust(w) for k, w in zip(infra_columns, sizes))])
        lines.extend(" | ".join(v.ljust(w) for v, w in zip(row, sizes)) for row in infra)
    lines.extend("\nITEM: " + json.dumps(row, default=encode, sort_keys=True)
                 for row in rows if row["row_type"] in ("item", "exclusion", "resource", "type_rollup"))
    lines.extend(f"\n{row['section']}: {row['detail']}" for row in rows if row["row_type"] == "context")
    return "\n".join(lines) + "\n"


def write_private(path, content):
    path = Path(path)
    require(not path.is_symlink(), f"Refusing symlink output: {path}")
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, temporary = tempfile.mkstemp(prefix=".cost-report-", dir=path.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="") as stream:
            stream.write(content)
        require(not path.is_symlink(), f"Refusing symlink output: {path}")
        os.replace(temporary, path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)


NO_DIRECT = {
    "google_compute_network", "google_compute_subnetwork", "google_compute_router",
    "google_compute_firewall", "google_project", "google_project_service", "google_service_account",
    "google_service_account_key", "google_project_iam_member", "google_storage_bucket_iam_member",
    "google_service_account_iam_member", "google_iap_tunnel_instance_iam_member",
}


def terraform_inventory(document, source, retrieved_at):
    """Project only cost-relevant fields; never copy state/output/credential contents."""
    obj(document, "Terraform show JSON")
    require(str(document.get("format_version", "")).split(".")[0] == "1", "unsupported Terraform JSON format")
    planned = "planned_values" in document
    values = document.get("planned_values") if planned else document.get("values")
    require(isinstance(values, dict) and isinstance(values.get("root_module"), dict),
            "Terraform show JSON must include planned_values or state values")
    require(not document.get("errored", False), "Terraform plan is errored")
    if planned:
        for change in array(document.get("resource_changes", []), "Terraform resource_changes"):
            actions = obj(obj(change, "Terraform resource change").get("change"), "Terraform change").get("actions")
            require(actions not in (["delete", "create"], ["create", "delete"]),
                    "replacement plans require explicit inventory for transient overlapping resources")
    resources = []
    root_outputs = obj(values.get("outputs", {}), "Terraform outputs")
    root_project = obj(root_outputs.get("project_id", {}), "Terraform project output").get("value")

    def walk(module):
        obj(module, "Terraform module")
        for raw in array(module.get("resources", []), "Terraform resources"):
            obj(raw, "Terraform resource")
            if raw.get("mode") != "managed":
                continue
            address = text(raw.get("address"), "Terraform resource.address")
            kind = text(raw.get("type"), "Terraform resource.type")
            if not kind.startswith("google_"):
                require(kind in ("local_file", "local_sensitive_file", "terraform_data", "null_resource"),
                        "unsupported non-GCP managed resource in Terraform inventory")
                continue
            val = obj(raw.get("values"), "Terraform resource.values")
            project = text(val.get("project") or root_project,
                           "Terraform project is unknown; provide explicit inventory")
            name = text(val.get("name") or val.get("account_id") or val.get("service") or address, "Terraform resource name")
            region = val.get("region")
            if not region and val.get("zone"):
                region = text(val["zone"], "Terraform zone").rsplit("-", 1)[0]
            if kind == "google_storage_bucket":
                region = text(val.get("location"), "bucket.location").lower()
            if kind in ("google_compute_instance", "google_compute_router_nat",
                        "google_compute_router", "google_compute_subnetwork"):
                text(region, "Terraform regional resource location is unknown; provide explicit inventory")
            region = text(region or "global", "Terraform region")
            region = region.rsplit("/", 1)[-1]
            identity = f"gcp/{project}/{region}/{kind}/{name}"
            components = []

            def add(name, quantity=1, unit="resource", **details):
                components.append({"id": name, "quantity": quantity, "unit": unit, "details": details})

            if kind == "google_compute_instance":
                for component in ("compute_cpu", "compute_memory"):
                    add(component, unit="instance", machine_type=val.get("machine_type"),
                        note="Bind CPU/RAM SKUs and shape multipliers explicitly; no machine-shape inference.")
                disks = array(val.get("boot_disk") or [], "Terraform boot_disk")
                params = array(obj(disks[0], "boot_disk").get("initialize_params", []), "initialize_params") if disks else []
                params = obj(params[0], "initialize_params") if params else {}
                add("boot_disk", params.get("size"), "GiBy", disk_type=params.get("type"))
                interfaces = val.get("network_interface")
                if interfaces is None:
                    add("external_ip", None)
                elif any(obj(n, "network_interface").get("access_config")
                         for n in array(interfaces, "network_interface")):
                    add("external_ip")
                add("egress")
                if val.get("attached_disk"):
                    add("attached_disks", None, note="Supply explicit inventory; boot disk alone is insufficient.")
            elif kind == "google_compute_router_nat":
                for component in ("gateway", "processed_data", "external_ip", "logging"):
                    add(component, note="Includes all NAT workloads, not only the bastion.")
            elif kind == "google_storage_bucket":
                for component in ("stored_data", "operations", "retrieval", "egress"):
                    add(component, note="Include retained/noncurrent versions and storage policy.")
            elif kind == "google_dns_managed_zone":
                add("managed_zone")
                add("queries")
            elif kind == "google_compute_subnetwork":
                add("network_data")
                if val.get("log_config"):
                    add("flow_logs")
            elif kind not in NO_DIRECT:
                add("unclassified", None, note="Unsupported resource type; supply authenticated explicit inventory.")
            resource = {"id": identity, "project_id": project, "region": region, "kind": kind,
                        "terraform_address": address, "count": 1, "components": components,
                        "provenance": {"source": source, "retrieved_at": retrieved_at,
                                       "terraform_address": address}}
            if kind == "google_compute_instance":
                role = "bastion" if re.search(r"\.bastion(?:\[|$)", address) else None
                resource["specs"] = {
                    "role": role, "machine_type": val.get("machine_type"), "vcpu": None, "ram_gib": None,
                    "disk_type": params.get("type"), "disk_gib": params.get("size"),
                    "disk_iops": params.get("provisioned_iops"),
                    "disk_throughput_mibps": params.get("provisioned_throughput"),
                }
            if not components:
                resource["exclusion"] = "No direct recurring SKU modeled; ancillary usage and downstream services excluded."
            resources.append(resource)
        for child in array(module.get("child_modules", []), "Terraform child_modules"):
            walk(child)

    walk(values["root_module"])
    inventory = {"schema_version": 1, "source": source, "retrieved_at": retrieved_at,
                 "basis": "planned" if planned else "deployed", "resources": sorted(resources, key=lambda r: r["id"])}
    validate_inventory(inventory)
    return inventory


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, _request, _fp, _code, _message, _headers, _new_url):
        raise InputError("GCP catalog redirects are refused; bearer tokens are never forwarded")


def catalog_open(request, timeout):
    return build_opener(NoRedirect).open(request, timeout=timeout)


def fetch_catalog(service, currency, allow_live, token, opener=catalog_open):
    """Explicit read-only catalog API; no ADC, gcloud, or credential discovery."""
    require(allow_live, "catalog fetch requires --allow-live")
    require(re.fullmatch(r"services/[A-Za-z0-9-]+", service) is not None, "service must be services/SERVICE_ID")
    require(re.fullmatch(r"[A-Z]{3}", currency) is not None, "currency must be a three-letter uppercase code")
    require(bool(token) and "\n" not in token and "\r" not in token, "explicit bearer token environment variable is required")
    endpoint = f"https://cloudbilling.googleapis.com/v1/{service}/skus"
    skus, seen_tokens = [], set()
    page_token = ""
    while True:
        query = {"currencyCode": currency, "pageSize": 5000}
        if page_token:
            query["pageToken"] = page_token
        request = Request(endpoint + "?" + urlencode(query), headers={"Authorization": f"Bearer {token}"})
        try:
            with opener(request, timeout=60) as response:
                payload = json.load(response, parse_float=Decimal, object_pairs_hook=unique_keys,
                                    parse_constant=invalid_constant)
        except HTTPError as exc:
            code = exc.code
            exc.close()
            raise InputError(f"GCP catalog HTTP {code}; check permission/quota/service (no fallback prices)") from None
        except (URLError, OSError, json.JSONDecodeError) as exc:
            raise InputError("GCP catalog transport or JSON response error (no fallback prices)") from exc
        obj(payload, "catalog response")
        require("error" not in payload, "GCP catalog returned provider error")
        skus.extend(array(payload.get("skus"), "catalog.skus"))
        page_token = payload.get("nextPageToken", "")
        require(isinstance(page_token, str), "invalid catalog page token")
        if not page_token:
            break
        require(page_token not in seen_tokens, "GCP catalog pagination loop")
        seen_tokens.add(page_token)
    return {"schema_version": 1, "source": endpoint + "?currencyCode=" + currency,
            "retrieved_at": timestamp(datetime.now(timezone.utc)), "skus": skus}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    inventory_parser = sub.add_parser("inventory", help="Sanitize existing terraform show -json plan/state (offline)")
    inventory_parser.add_argument("--terraform-json", required=True)
    inventory_parser.add_argument("--retrieved-at", required=True, help="Actual plan/state capture timestamp, RFC3339")
    inventory_parser.add_argument("--source", required=True, help="Plan/state identifier (no credentials)")
    inventory_parser.add_argument("--output", required=True)
    report_parser = sub.add_parser("report", help="Write reconciled TXT/JSON/CSV; no cloud access")
    report_parser.add_argument("--inventory", required=True)
    report_parser.add_argument("--config", required=True)
    report_parser.add_argument("--catalog")
    report_parser.add_argument("--billing")
    report_parser.add_argument("--output-prefix", required=True)
    catalog_parser = sub.add_parser("fetch-catalog", help="Opt-in read-only catalog GET; explicit token only")
    catalog_parser.add_argument("--service", required=True)
    catalog_parser.add_argument("--currency", required=True)
    catalog_parser.add_argument("--allow-live", action="store_true")
    catalog_parser.add_argument("--token-env", default="GCP_BILLING_ACCESS_TOKEN")
    catalog_parser.add_argument("--output", required=True)
    args = parser.parse_args(argv)
    try:
        if args.command == "inventory":
            stamp(args.retrieved_at, "retrieved-at")
            result = terraform_inventory(load(args.terraform_json), args.source, args.retrieved_at)
            require(Path(args.output).resolve() != Path(args.terraform_json).resolve(), "output would overwrite Terraform input")
            write_private(args.output, dumps(result))
        elif args.command == "fetch-catalog":
            require(args.allow_live, "catalog fetch requires --allow-live")
            result = fetch_catalog(args.service, args.currency, True, os.environ.get(args.token_env))
            write_private(args.output, dumps(result))
        else:
            inputs = [Path(p).resolve() for p in (args.inventory, args.config, args.catalog, args.billing) if p]
            require(len(inputs) == len(set(inputs)), "each input must be a distinct file")
            outputs = [Path(args.output_prefix + "." + suffix) for suffix in ("json", "csv", "txt")]
            require(all(p.resolve() not in inputs for p in outputs), "output would overwrite input")
            require(all(not p.is_symlink() for p in outputs), "Refusing symlink report output")
            report = build_report(load(args.inventory), load(args.catalog) if args.catalog else None,
                                  load(args.billing) if args.billing else None, load(args.config))
            rows = report_rows(report)
            for path, content in zip(outputs, (dumps(report), render_csv(rows), render_txt(rows))):
                write_private(path, content)
        return 0
    except (InputError, OSError) as exc:
        print(f"Cost report error: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
