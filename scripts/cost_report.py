#!/usr/bin/env python3
"""Produce an offline, incomplete GCP cost report from saved evidence."""

import argparse
import csv
from datetime import datetime, timedelta, timezone
from decimal import Decimal, InvalidOperation, getcontext
import hashlib
import io
import json
import os
from pathlib import Path
import re
import sys
import tempfile
from zoneinfo import ZoneInfo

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
    "google_compute_instance": ("cpu", "memory", "boot_disk", "public_ipv4", "instance"),
    "google_compute_address": ("unused_ipv4",),
    "google_filestore_instance": ("capacity",),
    "google_compute_router_nat": ("nat", "data_processed", "nat_public_ipv4"),
    "google_storage_bucket": ("storage", "class_a_operations", "class_b_operations"),
    "google_dns_managed_zone": ("zone", "queries"),
}

# Google documents these SKU IDs for Public NAT, rather than only describing
# the Catalog category. See https://cloud.google.com/nat/pricing.
PUBLIC_NAT_SKUS = {
    "nat": "32E2-4EFC-EF9F",
    "data_processed": "015F-5732-FFF0",
    "nat_public_ipv4": "8515-9425-D2CE",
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
    result, addresses, identities = [], set(), set()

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
            identity = values.get("id")
            require(identity is None or isinstance(identity, str), f"{address}: invalid resource ID")
            if identity:
                require((kind, identity) not in identities, f"{address}: duplicate resource ID")
                identities.add((kind, identity))
            # Do not export arbitrary Terraform values: they may contain credentials.
            result.append({"address": address, "type": kind, "values": values})
        for child in children:
            walk(child)

    walk(root)
    require(result, "no managed Google resources in inventory")
    return result, "planned" if planned else "deployed"


def machine_types(document):
    if document is None:
        return {}
    require(isinstance(document, dict) and document.get("schema_version") == 1
            and document.get("source") == "compute-machine-types", "unsupported machine-type envelope")
    collected = timestamp(document.get("collected_at"))
    require(collected <= now(), "machine-type collection is in the future")
    records = document.get("records")
    require(isinstance(records, list), "machine-type records must be a list")
    result = {}
    for record in records:
        require(isinstance(record, dict) and isinstance(record.get("request"), dict)
                and isinstance(record.get("response"), dict), "invalid machine-type record")
        request, response = record["request"], record["response"]
        require(set(request) == {"project", "zone", "machineType"}, "invalid machine-type request")
        project = text(request.get("project"), "machine-type project")
        zone = text(request.get("zone"), "machine-type zone")
        name = text(request.get("machineType"), "machine-type name")
        require(all(re.fullmatch(r"[A-Za-z0-9._-]+", value) for value in (project, zone, name)),
                "invalid machine-type identity")
        identity = (project, zone, name)
        require(identity not in result, "duplicate machine-type record")
        expected = f"projects/{project}/zones/{zone}/machineTypes/{name}"
        link = response.get("selfLink")
        require(response.get("kind") == "compute#machineType" and response.get("name") == name
                and isinstance(link, str)
                and link in (f"https://www.googleapis.com/compute/v1/{expected}",
                             f"https://compute.googleapis.com/compute/v1/{expected}"),
                "machine-type response identity mismatch")
        zone_value = response.get("zone")
        require(zone_value in (zone, f"https://www.googleapis.com/compute/v1/projects/{project}/zones/{zone}",
                               f"https://compute.googleapis.com/compute/v1/projects/{project}/zones/{zone}"),
                "machine-type response zone mismatch")
        cpus, memory, shared = response.get("guestCpus"), response.get("memoryMb"), response.get("isSharedCpu")
        require(isinstance(cpus, int) and not isinstance(cpus, bool) and cpus > 0
                and isinstance(memory, int) and not isinstance(memory, bool) and memory > 0
                and (shared is None or isinstance(shared, bool)), "invalid machine-type capacity")
        result[identity] = {"guest_vcpus": cpus, "memory_mb": memory, "shared_cpu": shared,
                            "source": "compute-machine-types", "collected_at": document["collected_at"]}
    return result


def machine_prices(document, currency):
    if document is None:
        return {}, None
    require(isinstance(document, dict) and document.get("schema_version") == 1
            and document.get("source") == "google-compute-price-table",
            "unsupported machine price table envelope")
    collected = timestamp(document.get("collected_at"))
    require(collected <= now() and document.get("currency") == currency and currency == "USD",
            "machine price table must be a non-future USD snapshot")
    require(document.get("url") == "https://cloud.google.com/products/compute/pricing/general-purpose",
            "machine price table source URL mismatch")
    records = document.get("records")
    require(isinstance(records, list), "machine price table records must be a list")
    result = {}
    for record in records:
        require(isinstance(record, dict) and set(record) == {"machine_type", "region", "unit", "model", "rate"},
                "invalid machine price table record")
        machine, region = record["machine_type"], record["region"]
        require(machine in ("e2-micro", "e2-small", "e2-medium")
                and isinstance(region, str) and re.fullmatch(r"[a-z0-9]+(?:-[a-z0-9]+)+", region)
                and record["unit"] == "h" and record["model"] == "on_demand",
                "unsupported machine price table record")
        key = (machine, region)
        require(key not in result, "duplicate machine price table record")
        result[key] = number(record["rate"], "machine price rate")
    return result, document["collected_at"]


def instance_table_price(item, binding, rates, collected):
    require(set(binding) == {"price_source", "unit", "region", "as_of", "assumption"}
            and binding["price_source"] == "e2_shared_core_table" and binding["unit"] == "h",
            "invalid shared-core machine price binding")
    as_of = timestamp(binding["as_of"])
    require(as_of <= now(), "machine price snapshot time is in the future")
    if collected is not None:
        require(as_of == timestamp(collected), "machine price as_of must match collection time")
    values = item["values"]
    machine, zone = values.get("machine_type"), values.get("zone")
    region = binding["region"]
    require(isinstance(region, str) and re.fullmatch(r"[a-z0-9]+(?:-[a-z0-9]+)+", region),
            "invalid machine price region")
    if not isinstance(zone, str) or not re.fullmatch(re.escape(region) + r"-[a-z]", zone):
        return None, "VM zone is unknown or does not match the price region."
    if machine not in ("e2-micro", "e2-small", "e2-medium"):
        return None, "Machine type is unknown or not a supported E2 shared-core type."
    scheduling = values.get("scheduling")
    if scheduling is not None:
        if not isinstance(scheduling, list) or len(scheduling) != 1 or not isinstance(scheduling[0], dict):
            return None, "VM scheduling is unknown."
        schedule = scheduling[0]
        if (schedule.get("preemptible") not in (None, False)
                or schedule.get("provisioning_model") not in (None, "", "STANDARD")):
            return None, "VM scheduling is not standard on-demand."
    rate = rates.get((machine, region))
    if rate is None:
        return None, "Machine price is missing from the recorded table."
    return {"sku": None, "source": "google-compute-price-table", "machine_type": machine,
            "region": region, "unit": "h", "rate": str(rate), "as_of": binding["as_of"],
            "coverage": "latest_snapshot", "model": "on_demand"}, None


def resource_summary(item, machines):
    values, kind = item["values"], item["type"]

    def scalar(value):
        return value if isinstance(value, (str, int)) and not isinstance(value, bool) else None

    summary = {"address": item["address"], "type": kind, "id": scalar(values.get("id")),
               "project": scalar(values.get("project")),
               "location": scalar(values.get("zone") or values.get("region") or values.get("location"))}
    if kind == "google_compute_instance":
        disks = values.get("boot_disk")
        params = (disks[0].get("initialize_params") if isinstance(disks, list) and len(disks) == 1
                  and isinstance(disks[0], dict) else None)
        params = params[0] if isinstance(params, list) and len(params) == 1 and isinstance(params[0], dict) else {}
        summary.update(machine_type=scalar(values.get("machine_type")),
                       boot_disk_size_gib=scalar(params.get("size")), boot_disk_type=scalar(params.get("type")))
        project, zone, machine = values.get("project"), values.get("zone"), values.get("machine_type")
        if all(isinstance(value, str) for value in (project, zone, machine)):
            identity = (project, zone, machine)
            summary["machine_type_evidence"] = machines.get(identity)
        else:
            summary["machine_type_evidence"] = None
    elif kind == "google_filestore_instance":
        shares = values.get("file_shares")
        share = shares[0] if isinstance(shares, list) and len(shares) == 1 and isinstance(shares[0], dict) else {}
        summary.update(tier=scalar(values.get("tier")), capacity_gib=scalar(share.get("capacity_gb")))
    elif kind == "google_compute_address":
        summary.update(address_type=scalar(values.get("address_type")), network_tier=scalar(values.get("network_tier")))
    elif kind == "google_storage_bucket":
        summary.update(storage_class=scalar(values.get("storage_class")))
    return summary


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
        request = service.get("request")
        require(isinstance(request, dict) and request.get("currencyCode") == currency,
                "catalog request currency mismatch")
        require(set(request) in ({"currencyCode"}, {"currencyCode", "startTime", "endTime"}),
                "catalog requires an unfiltered latest or historical request")
        coverage = None
        if "startTime" in request:
            coverage = period({"start": request["startTime"], "end": request["endTime"]})
            require(coverage[1] <= collected, "historical catalog interval ends after collection")
            pacific = ZoneInfo("America/Los_Angeles")
            first = coverage[0][0].astimezone(pacific)
            final_instant = coverage[1][0] if coverage[1][1] else coverage[1][0] - timedelta(microseconds=1)
            last = final_instant.astimezone(pacific)
            require((first.year, first.month) == (last.year, last.month),
                    "historical catalog interval must be within one Pacific calendar month")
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
                result[name] = {"sku": sku, "coverage": coverage}
            expected = response.get("nextPageToken") or ""
            require(isinstance(expected, str) and (index == len(pages) - 1 or expected),
                    "unexpected final catalog page")
        require(not expected, "catalog pagination is incomplete")
    return result, collected


def price(binding, skus, currency, collected, estimate_period):
    sku_name = text(binding.get("sku"), "SKU")
    unit = text(binding.get("unit"), "usage unit")
    region = text(binding.get("region"), "SKU region")
    as_of = timestamp(binding.get("as_of"))
    require(as_of <= now(), "price snapshot time is in the future")
    if collected is not None:
        require(as_of == collected, "price as_of must match catalog collection time")
    entry = skus.get(sku_name)
    if entry is None:
        return None, "SKU not found in the supplied catalog."
    sku, coverage = entry["sku"], entry["coverage"]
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
    selection = as_of
    if coverage is not None:
        require(coverage[0] <= estimate_period[0] and coverage[1] >= estimate_period[1],
                f"{sku_name}: historical request does not cover estimate period")
        require(all(coverage[0] <= date < coverage[1] for date, _ in candidates),
                f"{sku_name}: pricing timeline is outside requested coverage")
        if any(estimate_period[0] < date < estimate_period[1] for date, _ in candidates):
            return None, "Observed price changes during the estimate period."
        selection = estimate_period[0]
    candidates = [(date, info) for date, info in candidates if date <= selection]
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
    starts = [number(tier.get("startUsageAmount", 0), "tier start") for tier in tiers]
    require(starts[0] == 0 and all(a < b for a, b in zip(starts, starts[1:])),
            f"{sku_name}: invalid or unordered price tiers")
    rates = []
    for tier in tiers:
        money = tier.get("unitPrice")
        require(isinstance(money, dict) and money.get("currencyCode") == currency, f"{sku_name}: currency mismatch")
        units = number(money.get("units", "0"), "price units")
        nanos = number(money.get("nanos", 0), "price nanos")
        require(units == units.to_integral_value() and nanos == nanos.to_integral_value() and nanos < 1000000000,
                f"{sku_name}: invalid Money")
        rates.append(units + nanos / Decimal(1000000000))
    rate = rates[0]
    result = {"sku": sku_name, "description": text(sku.get("description"), "SKU description"),
              "category": category, "region": region, "unit": unit, "rate": str(rate),
              "effective_time": info["effectiveTime"], "as_of": binding["as_of"],
              "coverage": "historical" if coverage is not None else "latest_snapshot"}
    if len(tiers) == 1:
        return result, None
    aggregation = info.get("aggregationInfo")
    result["first_tier_limit"] = str(starts[1])
    result["aggregation"] = aggregation
    if not (isinstance(aggregation, dict) and aggregation.get("aggregationLevel") in ("ACCOUNT", "PROJECT")
            and aggregation.get("aggregationInterval") in ("DAILY", "MONTHLY")
            and isinstance(aggregation.get("aggregationCount"), int)
            and not isinstance(aggregation.get("aggregationCount"), bool)
            and aggregation["aggregationCount"] > 0):
        return result, "Tier aggregation scope or interval is unavailable."
    if ("tier_scope_usage" not in binding or "tier_scope_period" not in binding
            or binding.get("tier_scope_complete") is not True):
        return result, "Tier-scope usage and period are required for first-tier pricing."
    scope_usage = number(binding["tier_scope_usage"], "tier-scope usage")
    scope_period = period(binding["tier_scope_period"])
    require(scope_period[0] <= estimate_period[0] and scope_period[1] >= estimate_period[1],
            "tier-scope period must include the estimate period")
    result["tier_scope_usage"] = str(scope_usage)
    result["tier_scope_period"] = binding["tier_scope_period"]
    if scope_usage > starts[1]:
        return result, "Tier-scope usage exceeds the first-tier limit."
    return result, None


def nat_binding(item, dimension, binding, skus):
    require(binding.get("sku_match") == "public_nat" and item["type"] == "google_compute_router_nat"
            and dimension in PUBLIC_NAT_SKUS, "public_nat SKU matching requires a supported Cloud NAT dimension")
    require("sku" not in binding and "category" not in binding, "automatic NAT matching cannot override SKU/category")
    if dimension == "nat":
        require(binding.get("quantity_from") == "nat_vm_hours",
                "Public NAT gateway SKU requires an explicit constant assigned-VM count")
    expected_unit = "GiBy" if dimension == "data_processed" else "h"
    require(binding.get("unit") == expected_unit, f"Public NAT {dimension} requires unit {expected_unit}")
    values = item["values"]
    if values.get("type") != "PUBLIC":
        return None, "Public NAT type is unknown or not PUBLIC."
    actual_region = values.get("region")
    if not isinstance(actual_region, str) or not actual_region:
        return None, "Public NAT region is unknown in inventory."
    require(actual_region == binding.get("region"), "Public NAT region does not match the SKU binding")
    matches = [(name, entry["sku"]) for name, entry in skus.items()
               if entry["sku"].get("skuId") == PUBLIC_NAT_SKUS[dimension]]
    require(len(matches) <= 1, "duplicate documented Public NAT SKU")
    if not matches:
        return None, "Documented Public NAT SKU is missing from the catalog."
    name, sku = matches[0]
    return {**binding, "sku": name, "category": sku.get("category")}, None


def nat_address_ids(addresses):
    if not isinstance(addresses, list):
        return None
    result = []
    for address in addresses:
        if not isinstance(address, str):
            return None
        match = re.fullmatch(
            r"(?:https://(?:www\.googleapis\.com|compute\.googleapis\.com)/compute/v1/)?"
            r"(projects/[A-Za-z0-9._-]+/regions/[A-Za-z0-9._-]+/addresses/[A-Za-z0-9._-]+)", address)
        if not match:
            return None
        result.append(match[1])
    return result


def inventory_quantity(item, dimension, binding, config, items):
    source = binding.get("quantity_from")
    require(source in ("inventory_capacity", "continuous_public_ipv4", "nat_vm_hours", "nat_ip_hours",
                       "continuous_dns_zone"),
            "unsupported quantity_from")
    require("quantity" not in binding, "quantity and quantity_from are mutually exclusive")
    start, end = period(config["period"])
    elapsed = end[0] - start[0]
    nanos = ((elapsed.days * 86400 + elapsed.seconds) * 1000000000 + end[1] - start[1])
    hours = Decimal(nanos) / Decimal(3600000000000)
    values, kind = item["values"], item["type"]
    if source == "continuous_dns_zone":
        require(kind == "google_dns_managed_zone" and dimension == "zone" and binding.get("unit") == "h",
                "continuous_dns_zone requires a managed DNS zone hourly SKU")
        if (hours != hours.to_integral_value() or start[1] or end[1]
                or start[0].minute or start[0].second or end[0].minute or end[0].second):
            return None, "DNS zone hours require hour-aligned period boundaries."
        return hours, None
    if source in ("nat_vm_hours", "nat_ip_hours"):
        expected_dimension = "nat" if source == "nat_vm_hours" else "nat_public_ipv4"
        require(kind == "google_compute_router_nat" and dimension == expected_dimension
                and binding.get("sku_match") == "public_nat" and binding.get("unit") == "h",
                f"{source} requires its documented Public NAT hourly SKU")
        if values.get("type") != "PUBLIC":
            return None, "Public NAT type is unknown or not PUBLIC."
        if source == "nat_vm_hours":
            count = binding.get("nat_vm_count")
            require(isinstance(count, int) and not isinstance(count, bool) and count >= 0,
                    "nat_vm_count must be a nonnegative integer")
            if count >= 32:
                return None, "Public NAT gateway cap requires unsupported capped-price evidence for 32 or more VMs."
            return hours * count, None
        if values.get("nat_ip_allocate_option") != "MANUAL_ONLY":
            return None, "Public NAT IP count is unknown unless MANUAL_ONLY addresses are known."
        if values.get("rules") != []:
            return None, "NAT rules are nonempty or unknown."
        addresses, draining = nat_address_ids(values.get("nat_ips")), nat_address_ids(values.get("drain_nat_ips"))
        if addresses is None or not addresses or draining is None or draining:
            return None, "Manual NAT IP addresses or draining state are unknown."
        project, region = values.get("project"), values.get("region")
        if not (isinstance(project, str) and project and isinstance(region, str) and region):
            return None, "Public NAT project or region is unknown in inventory."
        require(all(address.startswith(f"projects/{project}/regions/{region}/addresses/") for address in addresses),
                "manual NAT IP project or region mismatch")
        require(len(set(addresses)) == len(addresses), "duplicate NAT IP address")
        for other in items:
            if other["address"] == item["address"] or other["type"] != "google_compute_router_nat":
                continue
            other_values = other["values"]
            if other_values.get("rules") != []:
                return None, "Other NAT rule address ownership is unknown."
            allocation = other_values.get("nat_ip_allocate_option")
            if allocation == "MANUAL_ONLY":
                other_ips = nat_address_ids(other_values.get("nat_ips"))
                other_draining = nat_address_ids(other_values.get("drain_nat_ips"))
                if other_ips is None or other_draining is None:
                    return None, "Other manual NAT IP ownership is unknown."
                require(not (set(addresses) & set(other_ips + other_draining)),
                        "manual NAT IP belongs to multiple gateways")
            elif allocation != "AUTO_ONLY":
                return None, "Other NAT IP allocation is unknown."
        return hours * len(addresses), None
    if source == "continuous_public_ipv4":
        require(kind == "google_compute_instance" and dimension == "public_ipv4" and binding.get("unit") == "h",
                "continuous_public_ipv4 requires a VM public IPv4 hourly SKU")
        interfaces = values.get("network_interface")
        if not (isinstance(interfaces, list) and len(interfaces) == 1 and isinstance(interfaces[0], dict)
                and isinstance(interfaces[0].get("access_config"), list)
                and len(interfaces[0]["access_config"]) == 1
                and isinstance(interfaces[0]["access_config"][0], dict)):
            return None, "Exactly one configured public IPv4 access configuration is not known."
        return hours, None
    require(binding.get("unit") in ("GiBy.mo", "GiBy.h"), "inventory_capacity requires GiBy.mo or GiBy.h")
    require((kind, dimension) in (("google_compute_instance", "boot_disk"),
                                  ("google_filestore_instance", "capacity")),
            "inventory_capacity supports only boot disks and Filestore capacity")
    monthly_hours = None
    if binding["unit"] == "GiBy.mo":
        monthly_hours = number(config.get("monthly_hours"), "monthly_hours")
        require(monthly_hours > 0, "monthly_hours must be positive")
    if kind == "google_compute_instance":
        if any(other["type"] == "google_compute_disk" for other in items):
            return None, "Standalone disks in inventory prevent proving boot-disk uniqueness."
        disks = values.get("boot_disk")
        params = (disks[0].get("initialize_params") if isinstance(disks, list) and len(disks) == 1
                  and isinstance(disks[0], dict) else None)
        capacity = (params[0].get("size") if isinstance(params, list) and len(params) == 1
                    and isinstance(params[0], dict) else None)
    else:
        shares = values.get("file_shares")
        capacity = (shares[0].get("capacity_gb") if isinstance(shares, list) and len(shares) == 1
                    and isinstance(shares[0], dict) else None)
    if capacity is None:
        return None, "Provisioned capacity is unknown in inventory."
    capacity = number(capacity, "provisioned capacity")
    require(capacity > 0, "provisioned capacity must be positive")
    return capacity * hours / monthly_hours if monthly_hours is not None else capacity * hours, None


def actuals(document, config, addresses):
    if document is None:
        return {"status": "unavailable", "reason": "No billing export supplied.", "subtotal": None}
    require(isinstance(document, dict) and document.get("schema_version") == 1
            and document.get("source") == "bigquery-billing-export", "unsupported billing envelope")
    collected = timestamp(document.get("collected_at"))
    require(collected <= now(), "billing collection is in the future")
    if document.get("status") == "unavailable":
        return {"status": "unavailable", "reason": text(document.get("reason"), "unavailable reason"),
                "source": document["source"], "collected_at": document["collected_at"], "subtotal": None}
    require(document.get("status") in (None, "observed"), "unsupported billing status")
    start, end = period(document.get("period"))
    require(end <= collected, "billing period ends after collection")
    project = text(config.get("project_id"), "project ID")
    account = text(document.get("billing_account_id"), "billing account ID")
    currency = document.get("currency")
    require(document.get("project_id") == project and isinstance(currency, str)
            and re.fullmatch(r"[A-Z]{3}", currency), "billing project or currency invalid")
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
                and row.get("currency") == currency, "billing row scope or currency mismatch")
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
            "currency": currency, "gross": str(gross), "credits": str(credits),
            "subtotal": str(gross + credits), "matched": {key: str(value) for key, value in matched.items()},
            "unmatched": str(unmatched),
            "reason": "Project-scoped export, not a finalized invoice; resource mappings are operator assertions."}


def generate(inventory, prices, config, billing, hashes, machine_types_document=None, machine_prices_document=None):
    require(isinstance(config, dict) and config.get("schema_version") == 1, "unsupported config version")
    text(config.get("project_id"), "project ID")
    currency = config.get("currency")
    require(isinstance(currency, str) and re.fullmatch(r"[A-Z]{3}", currency), "invalid currency")
    estimate_period = period(config.get("period"))
    items, inventory_kind = resources(inventory)
    machines = machine_types(machine_types_document)
    machine_rates, machine_collected = machine_prices(machine_prices_document, currency)
    skus, collected = catalog(prices, currency)
    bindings = config.get("bindings", {})
    require(isinstance(bindings, dict), "bindings must be an object")
    by_address = {item["address"]: item for item in items}
    require(set(bindings) <= set(by_address), "binding references a resource not in inventory")
    require(not (any(isinstance(value, dict) and "unused_ipv4" in value for value in bindings.values())
                 and any(isinstance(value, dict) and "public_ipv4" in value for value in bindings.values())),
            "cannot combine unused-address and VM public-IPv4 bindings without double-counting proof")
    require(not (any(isinstance(value, dict) and "unused_ipv4" in value for value in bindings.values())
                 and any(isinstance(value, dict) and "nat_public_ipv4" in value for value in bindings.values())),
            "cannot combine unused-address and NAT public-IPv4 bindings without double-counting proof")
    lines = []
    for item in items:
        address, kind = item["address"], item["type"]
        configured = bindings.get(address, {})
        require(isinstance(configured, dict) and set(configured) <= set(DIMENSIONS.get(kind, ())),
                f"{address}: unknown dimensions")
        require(not ("instance" in configured and ("cpu" in configured or "memory" in configured)),
                f"{address}: instance price cannot be combined with CPU or memory prices")
        for dimension in DIMENSIONS.get(kind, ()):
            binding = configured.get(dimension)
            line = {"address": address, "dimension": dimension, "amount": None, "quantity": None,
                    "unit": None, "price": None, "assumption": None,
                    "reason": "No operator-supplied usage and SKU binding."}
            if binding is not None:
                require(isinstance(binding, dict), f"{address}: invalid binding")
                require(set(binding) <= {"sku", "unit", "quantity", "quantity_from", "region", "category",
                                         "as_of", "assumption", "tier_scope_usage", "tier_scope_period",
                                         "tier_scope_complete", "sku_match", "nat_vm_count", "price_source"},
                        f"{address}: unknown binding fields")
                require(dimension == "instance" or "price_source" not in binding,
                        f"{address}: machine price source requires instance dimension")
                if dimension == "unused_ipv4":
                    require(inventory_kind == "deployed" and item["values"].get("users") == [],
                            f"{address}: unused IPv4 requires deployed state with known empty users; "
                            "attached addresses belong to VM")
                assumption = text(binding.get("assumption"), "usage assumption")
                unit = text(binding.get("unit"), "usage unit")
                if dimension == "instance":
                    start, end = estimate_period
                    elapsed = end[0] - start[0]
                    quantity = Decimal((elapsed.days * 86400 + elapsed.seconds) * 1000000000
                                       + end[1] - start[1]) / Decimal(3600000000000)
                    quantity_reason = None
                elif "quantity_from" in binding:
                    quantity, quantity_reason = inventory_quantity(item, dimension, binding, config, items)
                else:
                    quantity = number(binding.get("quantity"), "usage quantity")
                    quantity_reason = None
                resolved, resolve_reason = binding, None
                if dimension == "instance":
                    selected, price_reason = instance_table_price(item, binding, machine_rates, machine_collected)
                elif "sku_match" in binding:
                    resolved, resolve_reason = nat_binding(item, dimension, binding, skus)
                if dimension != "instance":
                    if resolved is None:
                        selected, price_reason = None, resolve_reason
                    else:
                        selected, price_reason = price(resolved, skus, currency, collected, estimate_period)
                        if selected and "sku_match" in binding:
                            selected["match_method"] = "documented_public_nat"
                reason = quantity_reason or price_reason
                line.update(quantity=str(quantity) if quantity is not None else None, unit=unit,
                            assumption=assumption, price=selected, reason=reason)
                if selected and reason is None:
                    line["amount"] = str(quantity * Decimal(selected["rate"]))
            lines.append(line)
    tier_groups = {}
    for line in lines:
        selected = line["price"]
        if selected and "first_tier_limit" in selected:
            tier_groups.setdefault(selected["sku"], []).append(line)
    for sku, group in tier_groups.items():
        declared = {line["price"]["tier_scope_usage"] for line in group if "tier_scope_usage" in line["price"]}
        periods = {period(line["price"]["tier_scope_period"]) for line in group
                   if "tier_scope_period" in line["price"]}
        require(len({Decimal(value) for value in declared}) <= 1 and len(periods) <= 1,
                f"{sku}: inconsistent tier-scope declarations")
        known_usage = sum((Decimal(line["quantity"]) for line in group if line["quantity"] is not None), Decimal(0))
        require(not declared or Decimal(next(iter(declared))) >= known_usage,
                f"{sku}: tier-scope usage is less than combined inventory usage")
    priced = [Decimal(line["amount"]) for line in lines if line["amount"] is not None]
    groups = {}
    for line in lines:
        selected = line["price"]
        key = (by_address[line["address"]]["type"], line["dimension"], line["unit"],
               selected["sku"] if selected else None, selected.get("region") if selected else None,
               selected.get("machine_type") if selected else None)
        groups.setdefault(key, []).append(line)
    rollups = []
    for (kind, dimension, unit, sku, region, machine), group in groups.items():
        amounts = [Decimal(line["amount"]) for line in group if line["amount"] is not None]
        quantities = [Decimal(line["quantity"]) for line in group if line["quantity"] is not None]
        rollups.append({"type": kind, "dimension": dimension, "unit": unit, "sku": sku,
                        "region": region, "machine_type": machine,
                        "resource_count": len(group), "addresses": [line["address"] for line in group],
                        "quantity": str(sum(quantities, Decimal(0))) if len(quantities) == len(group) else None,
                        "priced_subtotal": str(sum(amounts, Decimal(0))) if amounts else None,
                        "complete": len(amounts) == len(group)})
    return {"schema_version": 1,
            "metadata": {"generated_at": datetime.now(timezone.utc).isoformat(), "inventory_kind": inventory_kind,
                         "project_id": config["project_id"], "period": config["period"], "currency": currency,
                         "input_sha256": hashes},
            "resources": [resource_summary(item, machines) for item in items],
            "estimates": {"lines": lines, "priced_subtotal": str(sum(priced, Decimal(0))) if priced else None,
                          "groups": rollups, "complete_total": None},
            "coverage": {"priced_lines": len(priced), "unknown_lines": len(lines) - len(priced)},
            "actuals": actuals(billing, config, by_address),
            "warnings": ["Priced subtotal is incomplete and is not a quote or total; omitted costs are unknown.",
                         "SKU selection, resource association, units, region and usage are operator assertions.",
                         "Machine-type guest capacity is not proof of billable CPU or memory quantities.",
                         "Rates are public snapshots, not negotiated prices; they may change during the period.",
                         "Group subtotals repeat leaf estimates and must not be added to them.",
                         "Billing exports may be delayed or revised; unmatched charges are not assumed zero.",
                         "No estimate-to-actual variance is computed because inventory and billing scopes may differ."]}


def render(report):
    json_text = json.dumps(report, indent=2, ensure_ascii=True) + "\n"
    text_lines = ["GCP cost report (incomplete)", "", f"Inventory: {report['metadata']['inventory_kind']}",
                  f"Project (declared): {report['metadata']['project_id']}",
                  f"Period: {json.dumps(report['metadata']['period'])}", ""]
    rows = []
    for item in report["resources"]:
        rows.append({"section": "inventory", "address": item["address"], "type": item["type"],
                     "detail": json.dumps(item)})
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
    for group in report["estimates"]["groups"]:
        rows.append({"section": "estimate_group", "type": group["type"], "dimension": group["dimension"],
                     "quantity": group["quantity"], "unit": group["unit"],
                     "amount": group["priced_subtotal"], "currency": report["metadata"]["currency"],
                     "detail": json.dumps(group)})
    rows.append({"section": "estimate_subtotal", "amount": report["estimates"]["priced_subtotal"],
                 "currency": report["metadata"]["currency"]})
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
    parser.add_argument("--machine-types", help="Recorded Compute Engine machineTypes.get JSON envelope")
    parser.add_argument("--machine-prices", help="Recorded Compute Engine public machine price table")
    parser.add_argument("--output", required=True, help="Output base path (adds .json, .csv and .txt)")
    args = parser.parse_args()
    documents, hashes, paths = {}, {}, set()
    for name in ("inventory", "config", "prices", "billing", "machine_types", "machine_prices"):
        path = getattr(args, name)
        if path:
            paths.add(Path(path).resolve())
            documents[name], hashes[name] = read(path)
        else:
            documents[name] = None
    documents["machine_types_document"] = documents.pop("machine_types")
    documents["machine_prices_document"] = documents.pop("machine_prices")
    write_reports(args.output, render(generate(**documents, hashes=hashes)), paths)


if __name__ == "__main__":
    try:
        os.umask(0o077)
        main()
    except (OSError, ValueError, KeyError, TypeError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        sys.exit(1)
