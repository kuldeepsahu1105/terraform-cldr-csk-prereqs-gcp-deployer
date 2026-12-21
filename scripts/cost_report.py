#!/usr/bin/env python3
"""Produce an offline, incomplete GCP cost report from saved evidence."""

import argparse
import csv
from datetime import datetime, timezone
from decimal import Decimal, InvalidOperation, getcontext
import hashlib
import io
import json
import os
from pathlib import Path
import re
import sys
import tempfile

getcontext().prec = 200


class ReportError(ValueError):
    pass


def require(condition, message):
    if not condition:
        raise ReportError(message)


def number(value, label, signed=False):
    require(value is not None and not isinstance(value, bool), f"{label}: number required")
    try:
        result = Decimal(str(value))
    except InvalidOperation as error:
        raise ReportError(f"{label}: invalid number") from error
    require(result.is_finite() and (signed or result >= 0), f"{label}: invalid number")
    require(len(result.as_tuple().digits) <= 36 and -30 <= result.as_tuple().exponent <= 30,
            f"{label}: unsupported numeric precision")
    return result


def timestamp(value):
    require(isinstance(value, str), "timestamp must be a string")
    match = re.fullmatch(r"(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(?:\.(\d{1,9}))?(Z|[+-]\d{2}:\d{2})", value)
    require(match is not None, "timestamp must be RFC 3339 with at most nanosecond precision")
    try:
        result = datetime.fromisoformat(match[1] + match[3].replace("Z", "+00:00"))
    except ValueError as error:
        raise ReportError(f"invalid timestamp: {value}") from error
    require(result.tzinfo is not None, "timestamp must have a timezone")
    return result.astimezone(timezone.utc), int((match[2] or "").ljust(9, "0"))


def now():
    current = datetime.now(timezone.utc)
    return current.replace(microsecond=0), current.microsecond * 1000


def period(value):
    require(isinstance(value, dict) and set(value) == {"start", "end"}, "period requires start and end")
    start, end = timestamp(value["start"]), timestamp(value["end"])
    require(start < end, "period end must follow start")
    return start, end


def text(value, label):
    require(isinstance(value, str) and value.strip(), f"{label}: nonempty string required")
    return value


def read(path):
    data = Path(path).read_bytes()

    def unique(pairs):
        result = {}
        for key, value in pairs:
            require(key not in result, f"duplicate JSON key: {key}")
            result[key] = value
        return result

    def invalid_constant(value):
        raise ReportError(f"invalid JSON number: {value}")

    return (json.loads(data, parse_float=Decimal, object_pairs_hook=unique, parse_constant=invalid_constant),
            hashlib.sha256(data).hexdigest())


DIMENSIONS = {
    "google_compute_instance": ("cpu", "memory", "boot_disk", "public_ipv4"),
    "google_compute_address": ("unused_ipv4",),
    "google_filestore_instance": ("capacity",),
    "google_compute_router_nat": ("nat", "data_processed"),
    "google_storage_bucket": ("storage", "class_a_operations", "class_b_operations"),
    "google_dns_managed_zone": ("zone", "queries"),
}


def resources(document):
    require(isinstance(document, dict) and isinstance(document.get("format_version"), str)
            and re.fullmatch(r"1\.\d+", document["format_version"]), "Terraform show JSON 1.x required")
    require(not document.get("errored") and document.get("complete") is not False
            and not document.get("deferred_changes"), "incomplete or errored Terraform plan")
    planned = "planned_values" in document
    values = document.get("planned_values" if planned else "values")
    require(isinstance(values, dict), "Terraform values missing")
    root = values.get("root_module")
    require(isinstance(root, dict), "Terraform root_module missing")
    result, addresses = [], set()

    def walk(module):
        require(isinstance(module, dict), "invalid Terraform module")
        module_resources = module.get("resources", [])
        children = module.get("child_modules", [])
        require(isinstance(module_resources, list) and isinstance(children, list), "invalid Terraform module contents")
        for item in module_resources:
            require(isinstance(item, dict), "invalid Terraform resource")
            if item.get("mode") != "managed" or not item.get("type", "").startswith("google_"):
                continue
            require(item.get("provider_name") in ("registry.terraform.io/hashicorp/google",
                                                   "registry.terraform.io/hashicorp/google-beta"),
                    "unverified Google provider")
            address, kind, values = item.get("address"), item.get("type"), item.get("values")
            text(address, "resource address")
            require(address not in addresses and isinstance(values, dict), "invalid or duplicate resource")
            addresses.add(address)
            # Do not export arbitrary Terraform values: they may contain credentials.
            result.append({"address": address, "type": kind, "values": values})
        for child in children:
            walk(child)

    walk(root)
    require(result, "no managed Google resources in inventory")
    return result, "planned" if planned else "deployed"


def catalog(document, currency):
    if document is None:
        return {}, None
    require(isinstance(document, dict) and document.get("schema_version") == 1
            and document.get("source") == "cloud-billing-catalog", "unsupported price catalog envelope")
    collected = timestamp(document.get("collected_at"))
    require(collected <= now(), "catalog collection is in the future")
    require(document.get("currency") == currency, "catalog currency mismatch")
    services = document.get("services")
    require(isinstance(services, list), "catalog services must be a list")
    result, parents = {}, set()
    for service in services:
        require(isinstance(service, dict), "invalid catalog service")
        parent = text(service.get("parent"), "catalog parent")
        require(re.fullmatch(r"services/[A-Za-z0-9-]+", parent) and parent not in parents,
                "invalid or duplicate catalog service")
        parents.add(parent)
        require(service.get("request") == {"currencyCode": currency},
                "catalog requires an unfiltered latest-price request in the report currency")
        pages = service.get("pages")
        require(isinstance(pages, list) and pages, "catalog pages required")
        expected, seen_tokens = "", set()
        for index, page in enumerate(pages):
            require(isinstance(page, dict) and (page.get("pageToken") or "") == expected,
                    "catalog page token mismatch")
            require(expected not in seen_tokens, "repeated catalog page token")
            seen_tokens.add(expected)
            response = page.get("response")
            require(isinstance(response, dict) and isinstance(response.get("skus"), list), "invalid catalog response")
            for sku in response["skus"]:
                require(isinstance(sku, dict), "invalid catalog SKU")
                name = sku.get("name")
                require(isinstance(name, str) and name == f"{parent}/skus/{sku.get('skuId')}"
                        and name not in result, "invalid or duplicate catalog SKU")
                result[name] = sku
            expected = response.get("nextPageToken") or ""
            require(isinstance(expected, str) and (index == len(pages) - 1 or expected),
                    "unexpected final catalog page")
        require(not expected, "catalog pagination is incomplete")
    return result, collected


def price(binding, skus, currency, collected):
    sku_name = text(binding.get("sku"), "SKU")
    unit = text(binding.get("unit"), "usage unit")
    region = text(binding.get("region"), "SKU region")
    as_of = timestamp(binding.get("as_of"))
    require(as_of <= now(), "price snapshot time is in the future")
    if collected is not None:
        require(as_of == collected, "price as_of must match catalog collection time")
    sku = skus.get(sku_name)
    if sku is None:
        return None, "SKU not found in the supplied catalog."
    require(sku.get("serviceProviderName") == "Google", f"{sku_name}: not a Google SKU")
    category = sku.get("category")
    require(isinstance(category, dict) and category == binding.get("category"),
            f"{sku_name}: SKU category does not match the operator binding")
    regions = sku.get("serviceRegions")
    geo = sku.get("geoTaxonomy")
    global_sku = isinstance(geo, dict) and geo.get("type") == "GLOBAL" and geo.get("regions", []) == []
    require((isinstance(regions, list) and region in regions) or global_sku,
            f"{sku_name}: region not in serviceRegions and SKU is not global")
    infos = sku.get("pricingInfo")
    require(isinstance(infos, list) and all(isinstance(info, dict) for info in infos),
            f"{sku_name}: pricingInfo missing")
    candidates = [(timestamp(info.get("effectiveTime")), info) for info in infos]
    candidates = [(date, info) for date, info in candidates if date <= as_of]
    if not candidates:
        return None, "No price effective at the declared snapshot time."
    latest = max(date for date, _ in candidates)
    matches = [info for date, info in candidates if date == latest]
    require(len(matches) == 1, f"{sku_name}: ambiguous pricing timeline")
    info = matches[0]
    expression = info.get("pricingExpression")
    require(isinstance(expression, dict) and expression.get("usageUnit") == unit,
            f"{sku_name}: usage unit mismatch")
    tiers = expression.get("tieredRates")
    require(isinstance(tiers, list) and tiers and all(isinstance(tier, dict) for tier in tiers),
            f"{sku_name}: missing price tiers")
    if len(tiers) != 1 or number(tiers[0].get("startUsageAmount", 0), "tier start") != 0:
        return None, "Tiered pricing requires aggregation/usage evidence and is not modeled."
    money = tiers[0].get("unitPrice")
    require(isinstance(money, dict) and money.get("currencyCode") == currency, f"{sku_name}: currency mismatch")
    units = number(money.get("units", "0"), "price units")
    nanos = number(money.get("nanos", 0), "price nanos")
    require(units == units.to_integral_value() and nanos == nanos.to_integral_value() and nanos < 1000000000,
            f"{sku_name}: invalid Money")
    rate = units + nanos / Decimal(1000000000)
    return {"sku": sku_name, "description": text(sku.get("description"), "SKU description"),
            "category": category, "region": region, "unit": unit, "rate": str(rate),
            "effective_time": info["effectiveTime"], "as_of": binding["as_of"]}, None


def actuals(document, config, addresses):
    if document is None:
        return {"status": "unavailable", "reason": "No billing export supplied.", "subtotal": None}
    require(isinstance(document, dict) and document.get("schema_version") == 1
            and document.get("source") == "bigquery-billing-export", "unsupported billing envelope")
    start, end = period(document.get("period"))
    require((start, end) == period(config.get("period")), "billing and estimate periods differ")
    collected = timestamp(document.get("collected_at"))
    require(end <= collected <= now(), "invalid billing collection time")
    project = text(config.get("project_id"), "project ID")
    account = text(document.get("billing_account_id"), "billing account ID")
    require(document.get("project_id") == project and document.get("currency") == config["currency"],
            "billing scope or currency mismatch")
    require(document.get("complete") is True, "billing export must declare an unfiltered complete query")
    mappings = config.get("billing_resource_ids", {})
    require(isinstance(mappings, dict), "billing_resource_ids must be an object")
    reverse = {}
    for address, ids in mappings.items():
        require(address in addresses and isinstance(ids, list) and ids, "invalid billing resource mapping")
        for identity in ids:
            text(identity, "billing resource ID")
            require(identity not in reverse, "duplicate billing resource ID mapping")
            reverse[identity] = address
    rows = document.get("rows")
    require(isinstance(rows, list), "billing rows must be a list")
    if not rows:
        return {"status": "unavailable", "reason": "No billing rows returned; not assumed zero.", "subtotal": None}
    matched, unmatched, gross, credits = {}, Decimal(0), Decimal(0), Decimal(0)
    for row in rows:
        require(isinstance(row, dict) and isinstance(row.get("project"), dict)
                and row["project"].get("id") == project and row.get("billing_account_id") == account
                and row.get("currency") == config["currency"], "billing row scope or currency mismatch")
        row_start, row_end = timestamp(row.get("usage_start_time")), timestamp(row.get("usage_end_time"))
        require(start <= row_start < row_end <= end, "billing row outside or crossing the requested period")
        text(row.get("cost_type"), "billing cost_type")
        cost = number(row.get("cost"), "billing cost", signed=True)
        row_credits = row.get("credits")
        require(isinstance(row_credits, list), "billing credits must be present as a list")
        require(all(isinstance(credit, dict) for credit in row_credits), "invalid billing credit")
        credit = sum((number(c.get("amount"), "billing credit", signed=True) for c in row_credits), Decimal(0))
        gross, credits = gross + cost, credits + credit
        resource = row.get("resource") or {}
        require(isinstance(resource, dict), "invalid billing resource")
        global_name = resource.get("global_name")
        require(global_name is None or isinstance(global_name, str), "invalid billing resource ID")
        address = reverse.get(global_name)
        if address:
            matched[address] = matched.get(address, Decimal(0)) + cost + credit
        else:
            unmatched += cost + credit
    return {"status": "observed", "scope": {"project_id": project, "billing_account_id": account},
            "period": document["period"], "collected_at": document["collected_at"],
            "currency": config["currency"], "gross": str(gross), "credits": str(credits),
            "subtotal": str(gross + credits), "matched": {key: str(value) for key, value in matched.items()},
            "unmatched": str(unmatched),
            "reason": "Project-scoped export, not a finalized invoice; resource mappings are operator assertions."}


def generate(inventory, prices, config, billing, hashes):
    require(isinstance(config, dict) and config.get("schema_version") == 1, "unsupported config version")
    text(config.get("project_id"), "project ID")
    currency = config.get("currency")
    require(isinstance(currency, str) and re.fullmatch(r"[A-Z]{3}", currency), "invalid currency")
    period(config.get("period"))
    items, inventory_kind = resources(inventory)
    skus, collected = catalog(prices, currency)
    bindings = config.get("bindings", {})
    require(isinstance(bindings, dict), "bindings must be an object")
    by_address = {item["address"]: item for item in items}
    require(set(bindings) <= set(by_address), "binding references a resource not in inventory")
    require(not (any(isinstance(value, dict) and "unused_ipv4" in value for value in bindings.values())
                 and any(isinstance(value, dict) and "public_ipv4" in value for value in bindings.values())),
            "cannot combine unused-address and VM public-IPv4 bindings without double-counting proof")
    lines = []
    for item in items:
        address, kind = item["address"], item["type"]
        configured = bindings.get(address, {})
        require(isinstance(configured, dict) and set(configured) <= set(DIMENSIONS.get(kind, ())),
                f"{address}: unknown dimensions")
        for dimension in DIMENSIONS.get(kind, ()):
            binding = configured.get(dimension)
            line = {"address": address, "dimension": dimension, "amount": None, "quantity": None,
                    "unit": None, "price": None, "assumption": None,
                    "reason": "No operator-supplied usage and SKU binding."}
            if binding is not None:
                require(isinstance(binding, dict), f"{address}: invalid binding")
                if dimension == "unused_ipv4":
                    require(inventory_kind == "deployed" and item["values"].get("users") == [],
                            f"{address}: unused IPv4 requires deployed state with known empty users; "
                            "attached addresses belong to VM")
                quantity = number(binding.get("quantity"), "usage quantity")
                assumption = text(binding.get("assumption"), "usage assumption")
                unit = text(binding.get("unit"), "usage unit")
                selected, reason = price(binding, skus, currency, collected)
                line.update(quantity=str(quantity), unit=unit, assumption=assumption, price=selected, reason=reason)
                if selected:
                    line["amount"] = str(quantity * Decimal(selected["rate"]))
            lines.append(line)
    priced = [Decimal(line["amount"]) for line in lines if line["amount"] is not None]
    return {"schema_version": 1,
            "metadata": {"generated_at": datetime.now(timezone.utc).isoformat(), "inventory_kind": inventory_kind,
                         "project_id": config["project_id"], "period": config["period"], "currency": currency,
                         "input_sha256": hashes},
            "resources": [{"address": item["address"], "type": item["type"]} for item in items],
            "estimates": {"lines": lines, "priced_subtotal": str(sum(priced, Decimal(0))) if priced else None,
                          "complete_total": None},
            "actuals": actuals(billing, config, by_address),
            "warnings": ["Priced subtotal is incomplete and is not a quote or total; omitted costs are unknown.",
                         "SKU selection, resource association, units, region and usage are operator assertions.",
                         "Rates are public snapshots, not negotiated prices; they may change during the period.",
                         "Billing exports may be delayed or revised; unmatched charges are not assumed zero.",
                         "No estimate-to-actual variance is computed because inventory and billing scopes may differ."]}


def render(report):
    json_text = json.dumps(report, indent=2, ensure_ascii=True) + "\n"
    text_lines = ["GCP cost report (incomplete)", "", f"Inventory: {report['metadata']['inventory_kind']}",
                  f"Project (declared): {report['metadata']['project_id']}",
                  f"Period: {json.dumps(report['metadata']['period'])}", ""]
    rows = []
    for item in report["resources"]:
        rows.append({"section": "inventory", "address": item["address"], "type": item["type"]})
        text_lines.append(f"Resource: {item['address']} ({item['type']})")
    for line in report["estimates"]["lines"]:
        rows.append({"section": "estimate", **{key: line[key] for key in
                     ("address", "dimension", "quantity", "unit", "amount", "assumption", "reason")},
                     "currency": report["metadata"]["currency"],
                     "detail": json.dumps(line["price"]) if line["price"] else None})
        text_lines.append(f"{line['address']} {line['dimension']}: "
                          f"{line['amount'] if line['amount'] is not None else 'unknown'} "
                          f"{report['metadata']['currency']}"
                          + (f" - {line['reason']}" if line["reason"] else ""))
    actual = report["actuals"]
    text_lines.extend(["", f"Incomplete priced subtotal: {report['estimates']['priced_subtotal'] or 'unknown'}",
                       f"Actuals: {actual['status']}; {actual.get('subtotal') or 'unknown'}",
                       actual["reason"], "", *report["warnings"], "Full provenance is in the JSON report."])
    rows.append({"section": "actual", "amount": actual.get("subtotal"), "currency": actual.get("currency"),
                 "detail": json.dumps(actual)})
    output = io.StringIO(newline="")
    writer = csv.DictWriter(output, fieldnames=["section", "address", "type", "dimension", "quantity", "unit",
                                               "amount", "currency", "assumption", "reason", "detail"])
    writer.writeheader()
    def safe_csv(value):
        if isinstance(value, str) and value.lstrip().startswith(("=", "+", "-", "@")):
            return "'" + value
        if isinstance(value, str) and value.startswith(("\t", "\r", "\n")):
            return "'" + value
        return value

    writer.writerows({key: safe_csv(value) for key, value in row.items()} for row in rows)
    return {".json": json_text, ".csv": output.getvalue(), ".txt": "\n".join(text_lines) + "\n"}


def write_reports(base, rendered, inputs):
    paths = [Path(str(base) + suffix) for suffix in rendered]
    require(not any(path.resolve() in inputs for path in paths), "output would overwrite an input")
    for path, content in zip(paths, rendered.values()):
        fd, temporary = tempfile.mkstemp(prefix=".cost-report-", dir=path.parent)
        try:
            with os.fdopen(fd, "w", encoding="utf-8", newline="") as output:
                output.write(content)
            os.replace(temporary, path)
        finally:
            if os.path.exists(temporary):
                os.unlink(temporary)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--inventory", required=True, help="Terraform show -json plan or state")
    parser.add_argument("--config", required=True, help="Operator assumptions and SKU bindings JSON")
    parser.add_argument("--prices", help="Recorded Cloud Billing Catalog JSON envelope")
    parser.add_argument("--billing", help="Recorded BigQuery billing export JSON envelope")
    parser.add_argument("--output", required=True, help="Output base path (adds .json, .csv and .txt)")
    args = parser.parse_args()
    documents, hashes, paths = {}, {}, set()
    for name in ("inventory", "config", "prices", "billing"):
        path = getattr(args, name)
        if path:
            paths.add(Path(path).resolve())
            documents[name], hashes[name] = read(path)
        else:
            documents[name] = None
    write_reports(args.output, render(generate(**documents, hashes=hashes)), paths)


if __name__ == "__main__":
    try:
        os.umask(0o077)
        main()
    except (OSError, ValueError, KeyError, TypeError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        sys.exit(1)
