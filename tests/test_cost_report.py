import copy
import csv
from datetime import datetime, timezone
from decimal import Decimal, localcontext
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from urllib.error import HTTPError, URLError


ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("cost_report", ROOT / "scripts/cost_report.py")
cost = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(cost)
NOW = datetime(2026, 2, 3, tzinfo=timezone.utc)


class ReportTests(unittest.TestCase):
    def setUp(self):
        self.inv, self.catalog, self.billing, self.config = (
            cost.load(ROOT / "examples/cost" / f"{name}.json")
            for name in ("inventory", "catalog", "billing", "config")
        )

    def report(self):
        return cost.build_report(self.inv, self.catalog, self.billing, self.config, now=NOW)

    def price(self):
        return self.catalog["skus"][0]["pricingInfo"][0]["pricingExpression"]

    def error(self, pattern):
        return self.assertRaisesRegex(cost.InputError, pattern)

    def test_decimal_arithmetic_and_partial_coverage(self):
        report = self.report()
        self.assertEqual(report["estimates"]["priced_subtotal"], Decimal("6"))
        self.assertIsNone(report["estimates"]["complete_total"])
        self.assertEqual(report["estimates"]["status"], "partial")
        self.assertEqual(report["coverage"]["priced_meters"], 2)
        self.assertEqual(report["coverage"]["unavailable_meters"], 2)
        self.assertEqual(report["coverage"]["priced_meter_percent"], Decimal(50))
        self.assertEqual(report["actuals"]["gross_cost"], Decimal("4.85"))
        self.assertEqual(report["actuals"]["credits"], Decimal("-1.10"))
        self.assertEqual(report["actuals"]["net_cost"], Decimal("3.75"))
        self.assertEqual(report["actuals"]["complete_total"], Decimal("3.75"))
        self.assertEqual(report["actuals"]["rows"][0]["project_id"], "example-project")

    def test_complete_total_is_only_declared_meter_scope(self):
        self.inv["resources"][0]["components"] = self.inv["resources"][0]["components"][:2]
        self.assertEqual(self.report()["estimates"]["complete_total"], Decimal(6))

    def test_node_breakdown_uses_evidenced_specs(self):
        report = self.report()
        row = report["estimates"]["resource_breakdown"][0]
        self.assertEqual(row["node_role"], "bastion")
        self.assertEqual(row["node_type"], "synthetic-2-vcpu")
        self.assertEqual(row["count"], Decimal(1))
        self.assertEqual(row["vcpu_per_node"], Decimal(2))
        self.assertEqual(row["vcpu_total"], Decimal(2))
        self.assertIsNone(row["ram_gib_per_node"])
        self.assertIsNone(row["disk_iops_per_node"])
        self.assertIsNone(row["disk_throughput_mibps_per_node"])
        self.assertEqual(row["disk_gib_per_node"], Decimal(20))
        self.assertEqual(row["per_node_priced_subtotal"], Decimal(6))
        self.assertIsNone(row["per_node_complete_total"])
        self.assertEqual(row["estimate_calendar_month"], "2026-01")
        cpu = next(m for m in row["meters"] if m["component"] == "compute_cpu")
        self.assertEqual(cpu["unit_price"], Decimal("0.1"))
        self.assertEqual(cpu["per_node_usage_quantity"], Decimal(20))
        self.assertEqual(cpu["per_node_amount"], Decimal(2))

    def test_physical_counts_are_not_cpu_hours(self):
        report = self.report()
        row = report["estimates"]["type_rollups"][0]
        self.assertEqual(row["count"], Decimal(1))
        self.assertNotEqual(row["count"], report["estimates"]["rows"][0]["quantity"])

    def test_homogeneous_type_rollups_and_node_counts(self):
        other = copy.deepcopy(self.inv["resources"][0])
        other["id"] += "-two"
        self.inv["resources"].append(other)
        for original in list(self.config["meters"]):
            meter = copy.deepcopy(original)
            meter.update(id=meter["id"] + "-two", resource_id=other["id"])
            self.config["meters"].append(meter)
        report = self.report()
        groups = report["estimates"]["type_rollups"]
        self.assertEqual(len(groups), 1)
        self.assertEqual(groups[0]["count"], Decimal(2))
        self.assertEqual(groups[0]["vcpu_total"], Decimal(4))
        self.assertEqual(groups[0]["priced_subtotal"], Decimal(12))
        self.assertEqual(groups[0]["per_node_priced_subtotal"], Decimal(6))
        self.assertEqual(len(report["estimates"]["resource_breakdown"]), 2)

    def test_different_node_types_not_grouped(self):
        other = copy.deepcopy(self.inv["resources"][0])
        other["id"] += "-two"
        other["specs"]["machine_type"] = "different-type"
        self.inv["resources"].append(other)
        for original in list(self.config["meters"]):
            meter = copy.deepcopy(original)
            meter.update(id=meter["id"] + "-two", resource_id=other["id"])
            self.config["meters"].append(meter)
        report = self.report()
        groups = report["estimates"]["type_rollups"]
        self.assertEqual(len(groups), 2)
        self.assertEqual(sum(g["priced_subtotal"] for g in groups), report["estimates"]["priced_subtotal"])

    def test_grouped_inventory_count_per_node_arithmetic(self):
        resource = self.inv["resources"][0]
        resource["count"] = "3"
        resource["components"][0]["quantity"] = "3"
        resource["components"][1]["quantity"] = "60"
        report = self.report()
        group = report["estimates"]["type_rollups"][0]
        self.assertEqual(group["count"], Decimal(3))
        self.assertEqual(group["vcpu_total"], Decimal(6))
        self.assertEqual(group["priced_subtotal"], Decimal(18))
        self.assertEqual(group["per_node_priced_subtotal"], Decimal(6))

    def test_physical_counts_must_be_positive_integers(self):
        for value in ("0", "0.5", "-1", None):
            with self.subTest(value=value):
                self.inv["resources"][0]["count"] = value
                with self.error("count"):
                    self.report()

    def test_node_component_count_mismatch_rejected(self):
        self.inv["resources"][0]["count"] = "3"
        with self.error("physical resource.count"):
            self.report()

    def test_no_machine_shape_or_disk_iops_guess(self):
        self.inv["resources"][0]["specs"] = {"machine_type": "e2-standard-4"}
        row = self.report()["estimates"]["resource_breakdown"][0]
        self.assertIsNone(row["vcpu_per_node"])
        self.assertIsNone(row["ram_gib_per_node"])
        self.assertIsNone(row["disk_iops_per_node"])

    def test_csv_type_rollup_and_meter_totals_reconcile(self):
        report = self.report()
        rows = list(csv.DictReader(io.StringIO(cost.render_csv(cost.report_rows(report)))))
        groups = [r for r in rows if r["row_type"] == "type_rollup"]
        self.assertEqual(sum(Decimal(r["amount"]) for r in groups), report["estimates"]["priced_subtotal"])
        self.assertEqual(sum(Decimal(r["count"]) for r in groups), Decimal(1))
        self.assertEqual(groups[0]["node_type"], "synthetic-2-vcpu")
        self.assertEqual(groups[0]["disk_iops_per_node"], "UNAVAILABLE")
        self.assertIn("INFRASTRUCTURE", cost.render_txt(cost.report_rows(report)))

    def test_known_zero_not_unknown_zero(self):
        self.config["meters"][0]["units_per_quantity"] = "0"
        self.assertEqual(self.report()["estimates"]["priced_subtotal"], Decimal(4))

    def test_quantity_and_hours_are_both_applied(self):
        self.inv["resources"][0]["components"][0]["quantity"] = "3"
        self.inv["resources"][0]["count"] = "3"
        self.config["estimate_hours"] = "20"
        self.assertEqual(self.report()["estimates"]["priced_subtotal"], Decimal(16))

    def test_display_quantity_does_not_scale_price(self):
        self.price()["displayQuantity"] = 1000000
        self.assertEqual(self.report()["estimates"]["priced_subtotal"], Decimal(6))

    def test_base_seconds_converted_to_hours(self):
        self.config["meters"][0].update(input_unit="s", units_per_quantity="7200", time_basis="period")
        self.assertEqual(self.report()["estimates"]["priced_subtotal"], Decimal("4.2"))

    def test_recurring_unit_conversion_rollups_reconcile_exactly(self):
        self.config["meters"][0].update(input_unit="s", units_per_quantity="1", time_basis="period")
        other = copy.deepcopy(self.inv["resources"][0])
        other["id"] += "-two"
        other["specs"]["vcpu"] = 2
        other["specs"]["disk_gib"] = "20.000"
        self.inv["resources"].append(other)
        for original in list(self.config["meters"]):
            meter = copy.deepcopy(original)
            meter.update(id=meter["id"] + "-two", resource_id=other["id"])
            self.config["meters"].append(meter)
        report = self.report()
        with localcontext() as context:
            context.prec = 200
            self.assertEqual(sum(r["priced_subtotal"] for r in report["estimates"]["resource_breakdown"]),
                             report["estimates"]["priced_subtotal"])
            self.assertEqual(sum(r["priced_subtotal"] for r in report["estimates"]["type_rollups"]),
                             report["estimates"]["priced_subtotal"])
        self.assertEqual(len(report["estimates"]["type_rollups"]), 1)

    def test_submicrosecond_timestamps_are_not_truncated(self):
        self.catalog["skus"][0]["pricingInfo"][0]["effectiveTime"] = "2026-01-01T00:00:00.000000001Z"
        with self.error("refusing truncation"):
            self.report()

    def test_base_bytes_seconds_disk_conversion(self):
        self.config["meters"][1].update(input_unit="By.s", units_per_quantity="2879658438242304")
        self.assertEqual(self.report()["estimates"]["priced_subtotal"], Decimal(6))

    def test_decimal_gigabytes_are_not_gibibytes(self):
        self.config["meters"][1]["input_unit"] = "GB.mo"
        with self.error("unit does not match"):
            self.report()

    def test_invalid_unit_factor(self):
        for value in ("0", "-1", "NaN"):
            with self.subTest(value=value):
                self.price()["baseUnitConversionFactor"] = value
                with self.error("decimal|positive"):
                    self.report()

    def test_currency_mismatch_not_converted(self):
        self.price()["tieredRates"][0]["unitPrice"]["currencyCode"] = "EUR"
        with self.error("currency"):
            self.report()

    def test_region_mismatch_is_error(self):
        self.catalog["skus"][0]["serviceRegions"] = ["europe-west1"]
        with self.error("region"):
            self.report()

    def test_global_sku_supported(self):
        self.catalog["skus"][0]["serviceRegions"] = ["global"]
        self.assertEqual(self.report()["estimates"]["priced_subtotal"], Decimal(6))

    def test_missing_sku_is_unavailable_not_zero(self):
        self.catalog["skus"] = []
        report = self.report()
        self.assertIsNone(report["estimates"]["priced_subtotal"])
        self.assertIsNone(report["estimates"]["complete_total"])
        self.assertEqual(report["coverage"]["priced_meters"], 0)

    def test_no_catalog_and_no_billing(self):
        self.catalog = self.billing = None
        report = self.report()
        self.assertEqual(report["estimates"]["status"], "unavailable")
        self.assertIsNone(report["actuals"]["net_cost"])

    def test_unknown_quantity_is_unavailable(self):
        self.inv["resources"][0]["components"][0]["quantity"] = None
        report = self.report()
        self.assertEqual(report["estimates"]["priced_subtotal"], Decimal(4))
        self.assertIn("unknown", report["estimates"]["rows"][-1]["reason"].lower()
                      + " ".join(r.get("reason", "") for r in report["estimates"]["rows"]))

    def test_price_at_selects_effective_version(self):
        version = copy.deepcopy(self.catalog["skus"][0]["pricingInfo"][0])
        version["effectiveTime"] = "2026-01-20T00:00:00Z"
        version["pricingExpression"]["tieredRates"][0]["unitPrice"]["nanos"] = 300000000
        self.catalog["skus"][0]["pricingInfo"].append(version)
        self.assertEqual(self.report()["estimates"]["priced_subtotal"], Decimal(10))
        self.config["price_at"] = "2026-01-15T00:00:00Z"
        self.assertEqual(self.report()["estimates"]["priced_subtotal"], Decimal(6))

    def test_no_price_effective_at_date(self):
        self.config["price_at"] = "2025-01-01T00:00:00Z"
        with self.error("no price effective"):
            self.report()

    def test_catalog_cannot_claim_future_retrieval(self):
        self.catalog["retrieved_at"] = "2027-01-01T00:00:00Z"
        with self.error("future"):
            self.report()

    def test_price_at_not_after_retrieval(self):
        self.catalog["retrieved_at"] = "2026-01-01T00:00:00Z"
        with self.error("retrieval"):
            self.report()

    def test_duplicate_inventory_rejected(self):
        self.inv["resources"].append(copy.deepcopy(self.inv["resources"][0]))
        with self.error("duplicate resource"):
            self.report()

    def test_duplicate_components_rejected(self):
        self.inv["resources"][0]["components"].append(copy.deepcopy(self.inv["resources"][0]["components"][0]))
        with self.error("duplicate component"):
            self.report()

    def test_duplicate_catalog_and_versions_rejected(self):
        self.catalog["skus"].append(copy.deepcopy(self.catalog["skus"][0]))
        with self.error("duplicate SKU"):
            self.report()
        self.catalog["skus"].pop()
        versions = self.catalog["skus"][0]["pricingInfo"]
        versions.append(copy.deepcopy(versions[0]))
        with self.error("duplicate pricing"):
            self.report()

    def test_incomplete_catalog_page_rejected(self):
        self.catalog["nextPageToken"] = "more"
        with self.error("incomplete page"):
            self.report()

    def test_duplicate_meters_and_sku_bindings_rejected(self):
        other = copy.deepcopy(self.config["meters"][0])
        self.config["meters"].append(other)
        with self.error("duplicate meter"):
            self.report()
        other["id"] = "different"
        with self.error("duplicate SKU binding"):
            self.report()

    def test_unknown_binding_rejected(self):
        self.config["meters"][0]["resource_id"] = "absent"
        with self.error("unknown resource"):
            self.report()

    def test_bad_decimal_inputs(self):
        for value in ("", "NaN", "Infinity", "-1", "1e99", True, {}, "abc"):
            with self.subTest(value=value):
                self.config["estimate_hours"] = value
                with self.error("decimal"):
                    self.report()

    def test_bad_money_inputs(self):
        money = self.price()["tieredRates"][0]["unitPrice"]
        for key, value in (("units", "0.1"), ("nanos", "1000000000"), ("nanos", "-1")):
            with self.subTest(key=key, value=value):
                old = money[key]
                money[key] = value
                with self.error("units/nanos|range"):
                    self.report()
                money[key] = old

    def tier_setup(self):
        self.inv["resources"][0]["components"] = self.inv["resources"][0]["components"][:1]
        self.config["meters"] = self.config["meters"][:1]
        self.config["estimate_hours"] = "1"
        self.config["estimate_calendar_month"] = "2026-01"
        self.config["meters"][0].update(units_per_quantity="8",
                                       tier_scope={"level": "PROJECT", "id": "example-project", "complete": True})
        other = copy.deepcopy(self.inv["resources"][0])
        other["id"] += "-two"
        self.inv["resources"].append(other)
        other_meter = copy.deepcopy(self.config["meters"][0])
        other_meter.update(id="second", resource_id=other["id"])
        self.config["meters"].append(other_meter)
        version = self.catalog["skus"][0]["pricingInfo"][0]
        version["aggregationInfo"] = {"aggregationLevel": "PROJECT", "aggregationInterval": "MONTHLY", "aggregationCount": 1}
        version["pricingExpression"]["tieredRates"] = [
            {"startUsageAmount": "0", "unitPrice": {"currencyCode": "USD", "units": "0"}},
            {"startUsageAmount": "10", "unitPrice": {"currencyCode": "USD", "units": "2"}}
        ]

    def test_tiers_aggregate_shared_resources_once(self):
        self.tier_setup()
        report = self.report()
        self.assertEqual(report["estimates"]["complete_total"], Decimal(12))
        self.assertEqual(len(report["estimates"]["rows"]), 1)
        self.assertEqual(report["estimates"]["rows"][0]["quantity"], Decimal(16))
        group = report["estimates"]["type_rollups"][0]
        self.assertEqual(group["count"], Decimal(2))
        self.assertEqual(group["complete_total"], Decimal(12))
        self.assertIsNone(group["per_node_priced_subtotal"])
        self.assertTrue(all(r["unallocated_pool_ids"] for r in report["estimates"]["resource_breakdown"]))

    def test_cross_type_tiers_separate_shared_pool_reconciles(self):
        self.tier_setup()
        self.inv["resources"][1]["specs"]["machine_type"] = "different-type"
        report = self.report()
        groups = report["estimates"]["type_rollups"]
        self.assertEqual(len(groups), 3)
        self.assertEqual(sum((g["priced_subtotal"] or Decimal(0) for g in groups)), Decimal(12))
        shared = next(g for g in groups if g["allocation"] == "shared_tier_pool_not_allocated")
        self.assertIsNone(shared["count"])
        self.assertEqual(shared["priced_subtotal"], Decimal(12))
        self.assertTrue(all(g["complete_total"] is None for g in groups if g is not shared))

    def test_implicit_initial_free_tier(self):
        self.tier_setup()
        self.price()["tieredRates"].pop(0)
        self.assertEqual(self.report()["estimates"]["complete_total"], Decimal(12))

    def test_tier_boundary_exact(self):
        self.tier_setup()
        self.config["meters"][1]["units_per_quantity"] = "2"
        self.assertEqual(self.report()["estimates"]["complete_total"], Decimal(0))

    def test_account_tier_aggregation(self):
        self.tier_setup()
        self.catalog["skus"][0]["pricingInfo"][0]["aggregationInfo"]["aggregationLevel"] = "ACCOUNT"
        for meter in self.config["meters"]:
            meter["tier_scope"].update(level="ACCOUNT", id="billing-account-one")
        self.assertEqual(self.report()["estimates"]["complete_total"], Decimal(12))

    def test_tiers_require_full_scope(self):
        self.tier_setup()
        self.config["meters"][0]["tier_scope"]["complete"] = False
        with self.error("complete aggregation"):
            self.report()

    def test_unsupported_daily_tier_error(self):
        self.tier_setup()
        self.catalog["skus"][0]["pricingInfo"][0]["aggregationInfo"]["aggregationInterval"] = "DAILY"
        with self.error("monthly"):
            self.report()

    def test_unknown_quantity_in_tier_scope_error(self):
        self.tier_setup()
        self.inv["resources"][1]["components"][0]["quantity"] = None
        with self.error("unknown inventory"):
            self.report()

    def test_tier_month_required(self):
        self.tier_setup()
        del self.config["estimate_calendar_month"]
        with self.error("calendar_month"):
            self.report()

    def test_unordered_tiers_rejected(self):
        self.tier_setup()
        self.price()["tieredRates"].reverse()
        with self.error("ascending"):
            self.report()

    def test_duplicate_billing_rows_rejected(self):
        self.billing["rows"].append(copy.deepcopy(self.billing["rows"][0]))
        with self.error("duplicate rows"):
            self.report()

    def test_reexported_billing_charge_rejected(self):
        other = copy.deepcopy(self.billing["rows"][0])
        other["export_time"] = "2026-02-01T00:00:00Z"
        other["cost"] = "5.100"
        self.billing["rows"].append(other)
        with self.error("duplicate charge identities"):
            self.report()

    def test_overlapping_detailed_billing_rows_rejected(self):
        self.billing["rows"][0]["resource"] = {"global_name": "//compute.googleapis.com/projects/example/vm"}
        other = copy.deepcopy(self.billing["rows"][0])
        other.update(cost="6.00", usage_start_time="2026-01-10T00:30:00Z",
                     usage_end_time="2026-01-10T01:30:00Z")
        self.billing["rows"].append(other)
        with self.error("overlapping resource"):
            self.report()

    def test_adjacent_detailed_billing_intervals_are_not_overlap(self):
        self.billing["rows"][0]["resource"] = {"global_name": "//compute.googleapis.com/projects/example/vm"}
        other = copy.deepcopy(self.billing["rows"][0])
        other.update(usage_start_time="2026-01-10T01:00:00Z", usage_end_time="2026-01-10T02:00:00Z")
        self.billing["rows"].append(other)
        self.assertEqual(self.report()["actuals"]["net_cost"], Decimal("7.75"))

    def test_zero_billed_rows_are_measured_zero(self):
        self.billing["rows"] = self.billing["rows"][:1]
        self.billing["rows"][0].update(cost="0", credits=[])
        result = self.report()["actuals"]
        self.assertEqual(result["status"], "available")
        self.assertEqual(result["net_cost"], Decimal(0))

    def test_missing_credits_not_silently_zero(self):
        del self.billing["rows"][0]["credits"]
        with self.error("credits"):
            self.report()

    def test_missing_billing_cost_not_silently_zero(self):
        del self.billing["rows"][0]["cost"]
        with self.error("billing.cost"):
            self.report()

    def test_billing_currency_not_mixed(self):
        self.billing["rows"][0]["currency"] = "EUR"
        with self.error("billing currency"):
            self.report()

    def test_positive_and_negative_credits_are_signed(self):
        self.billing["rows"][0]["credits"].append({"amount": "0.05", "type": "ADJUSTMENT"})
        self.assertEqual(self.report()["actuals"]["net_cost"], Decimal("3.80"))

    def test_empty_actuals_are_unavailable(self):
        self.billing["rows"] = []
        report = self.report()
        self.assertEqual(report["actuals"]["status"], "unavailable")
        self.assertIsNone(report["actuals"]["net_cost"])

    def test_partial_billing_has_observed_subtotal_not_complete_total(self):
        self.billing["complete"] = False
        result = self.report()["actuals"]
        self.assertEqual(result["status"], "partial")
        self.assertEqual(result["net_cost"], Decimal("3.75"))
        self.assertIsNone(result["complete_total"])

    def test_billing_scope_filters_project_and_labels(self):
        other = copy.deepcopy(self.billing["rows"][0])
        other["project"]["id"] = "different-project"
        self.billing["rows"].append(other)
        other = copy.deepcopy(other)
        other["project"]["id"] = "example-project"
        other["labels"][0]["value"] = "different-deployment"
        self.billing["rows"].append(other)
        self.assertEqual(self.report()["actuals"]["net_cost"], Decimal("3.75"))

    def test_billing_export_must_cover_project_and_labels(self):
        self.billing["scope"]["project_ids"] = ["other"]
        with self.error("projects"):
            self.report()
        self.billing["scope"]["project_ids"] = ["example-project"]
        self.billing["scope"]["labels"] = {"other": "narrower"}
        with self.error("narrower"):
            self.report()

    def test_billing_coverage_cannot_be_assumed(self):
        self.billing["coverage_period"]["end"] = "2026-01-31T00:00:00Z"
        with self.error("requested period"):
            self.report()

    def test_billing_boundary_not_prorated(self):
        self.billing["rows"][0]["usage_start_time"] = "2025-12-31T23:00:00Z"
        with self.error("straddles"):
            self.report()

    def test_half_open_period_excludes_boundary_rows(self):
        other = copy.deepcopy(self.billing["rows"][0])
        other.update(usage_start_time="2026-02-01T00:00:00Z", usage_end_time="2026-02-01T01:00:00Z")
        self.billing["rows"].append(other)
        self.assertEqual(self.report()["actuals"]["net_cost"], Decimal("3.75"))

    def test_exact_period_timezone_equivalence(self):
        self.config["actual_period"]["start"] = "2026-01-01T01:00:00+01:00"
        self.assertEqual(self.report()["actuals"]["net_cost"], Decimal("3.75"))

    def test_invalid_periods_and_timezones(self):
        for start in ("2026-02-01T00:00:00Z", "2026-03-01T00:00:00Z", "2026-01-01", "invalid"):
            with self.subTest(start=start):
                self.config["actual_period"]["start"] = start
                with self.error("start|RFC3339|timezone"):
                    self.report()

    def test_actual_export_freshness_reported(self):
        actual = self.report()["actuals"]
        self.assertEqual(actual["latest_export_time"], "2026-02-01T00:00:00Z")
        self.assertEqual(actual["retrieved_at"], "2026-02-02T00:00:00Z")
        self.assertIn("usage-period", actual["metric"])

    def test_billing_export_after_retrieval_rejected(self):
        self.billing["rows"][0]["export_time"] = "2026-02-04T00:00:00Z"
        with self.error("after snapshot"):
            self.report()

    def test_duplicate_label_keys_rejected(self):
        self.billing["rows"][0]["labels"].append({"key": "deployment", "value": "duplicate"})
        with self.error("duplicate label"):
            self.report()

    def test_malformed_provider_records_fail_explicitly(self):
        for index, bad in enumerate((None, [], "not-a-SKU")):
            with self.subTest(index=index):
                self.catalog["skus"] = [bad]
                with self.error("expected object"):
                    self.report()

    def test_resource_identity_requires_provider_project_region(self):
        self.inv["resources"][0]["id"] = "arbitrary-resource"
        with self.error("gcp/PROJECT"):
            self.report()

    def test_billing_missing_account_or_invoice_fails(self):
        original = self.billing["rows"][0].pop("billing_account_id")
        with self.error("billing_account_id"):
            self.report()
        self.billing["rows"][0]["billing_account_id"] = original
        self.billing["rows"][0]["invoice"]["month"] = "2026-01"
        with self.error("YYYYMM"):
            self.report()

    def test_exclusions_prevent_complete_total(self):
        self.inv["resources"][0]["components"] = self.inv["resources"][0]["components"][:2]
        other = copy.deepcopy(self.inv["resources"][0])
        other.update(id=other["id"] + "-shared", components=[], exclusion="Shared networking outside allocation")
        self.inv["resources"].append(other)
        report = self.report()
        self.assertIsNone(report["estimates"]["complete_total"])
        self.assertEqual(len(report["coverage"]["exclusions"]), 1)

    def test_json_csv_txt_reconcile(self):
        report = self.report()
        decoded = json.loads(cost.dumps(report))
        self.assertEqual(set(decoded), {"schema_version", "metadata", "resources", "estimates", "actuals", "coverage", "warnings"})
        self.assertEqual(decoded["estimates"]["priced_subtotal"], "6.0")
        self.assertIsNone(decoded["estimates"]["complete_total"])
        rows = cost.report_rows(report)
        parsed = list(csv.DictReader(io.StringIO(cost.render_csv(rows))))
        estimate_sum = sum((Decimal(r["amount"]) for r in parsed
                            if r["section"] == "ESTIMATE" and r["row_type"] == "item" and r["status"] == "priced"), Decimal(0))
        net_sum = sum((Decimal(r["net_cost"]) for r in parsed
                      if r["section"] == "BILLED" and r["row_type"] == "item"), Decimal(0))
        self.assertEqual(estimate_sum, Decimal(decoded["estimates"]["priced_subtotal"]))
        self.assertEqual(net_sum, Decimal(decoded["actuals"]["net_cost"]))
        output = cost.render_txt(rows)
        self.assertIn("priced_subtotal", output)
        self.assertIn("UNAVAILABLE", output)
        self.assertIn("3.75", output)
        self.assertIn("2026-01-01T00:00:00Z", output)
        self.assertIn("source", output)

    def test_rows_deterministic_under_input_order(self):
        first = self.report()
        self.inv["resources"].reverse()
        self.billing["rows"].reverse()
        self.catalog["skus"].reverse()
        second = self.report()
        self.assertNotEqual(first["metadata"].pop("input_sha256"), second["metadata"].pop("input_sha256"))
        self.assertEqual(cost.dumps(first), cost.dumps(second))

    def test_schema_malformed_provider_objects(self):
        self.catalog["skus"][0]["pricingInfo"][0]["pricingExpression"] = []
        with self.error("expected object"):
            self.report()

    def test_inventory_basis_required(self):
        self.inv["basis"] = "current-live"
        with self.error("basis"):
            self.report()

    def test_empty_inventory_is_not_zero_total(self):
        self.inv["resources"] = []
        self.config["meters"] = []
        report = self.report()
        self.assertIsNone(report["estimates"]["priced_subtotal"])
        self.assertIsNone(report["coverage"]["priced_meter_percent"])


class AdapterTests(unittest.TestCase):
    def terraform_document(self):
        return {
            "format_version": "1.0",
            "planned_values": {
                "outputs": {"project_id": {"value": "test-project"}},
                "root_module": {
                    "child_modules": [{
                        "resources": [
                            {"address": "module.network.google_compute_instance.bastion[0]", "mode": "managed",
                             "type": "google_compute_instance", "values": {
                                 "project": "test-project", "name": "test-bastion", "zone": "us-central1-b",
                                 "machine_type": "e2-small",
                                 "boot_disk": [{"initialize_params": [{"size": 20, "type": "pd-balanced"}]}],
                                 "network_interface": [{}], "metadata": {"secret": "MUST_NOT_COPY"},
                             }},
                            {"address": "module.identity.google_service_account_key.this[0]", "mode": "managed",
                             "type": "google_service_account_key", "values": {"private_key": "MUST_NOT_COPY"}},
                            {"address": "data.google_compute_network.existing", "mode": "data",
                             "type": "google_compute_network", "values": {"name": "shared"}},
                            {"address": "local_sensitive_file.credential_bundle[0]", "mode": "managed",
                             "type": "local_sensitive_file", "values": {"content": "MUST_NOT_COPY"}},
                        ]
                    }]
                }
            }
        }

    def test_terraform_sanitized_actual_quantities_and_location(self):
        result = cost.terraform_inventory(self.terraform_document(), "plan sha", "2026-02-02T00:00:00Z")
        self.assertEqual(result["basis"], "planned")
        self.assertEqual(len(result["resources"]), 2)
        self.assertNotIn("MUST_NOT_COPY", cost.dumps(result))
        vm = next(r for r in result["resources"] if r["kind"] == "google_compute_instance")
        self.assertEqual(vm["region"], "us-central1")
        disk = next(c for c in vm["components"] if c["id"] == "boot_disk")
        self.assertEqual(disk["quantity"], 20)
        self.assertNotIn("external_ip", [c["id"] for c in vm["components"]])
        self.assertIn("compute_memory", [c["id"] for c in vm["components"]])

    def test_deployed_state_adapter(self):
        document = self.terraform_document()
        document["values"] = document.pop("planned_values")
        self.assertEqual(cost.terraform_inventory(document, "state", "2026-02-02T00:00:00Z")["basis"], "deployed")

    def test_unknown_disk_quantity_stays_unknown(self):
        document = self.terraform_document()
        vm = document["planned_values"]["root_module"]["child_modules"][0]["resources"][0]
        vm["values"]["boot_disk"] = []
        result = cost.terraform_inventory(document, "plan", "2026-02-02T00:00:00Z")
        vm_result = next(r for r in result["resources"] if r["kind"] == "google_compute_instance")
        self.assertIsNone(next(c for c in vm_result["components"] if c["id"] == "boot_disk")["quantity"])

    def test_replacement_plan_rejected(self):
        document = self.terraform_document()
        document["resource_changes"] = [{"change": {"actions": ["create", "delete"]}}]
        with self.assertRaisesRegex(cost.InputError, "replacement"):
            cost.terraform_inventory(document, "plan", "2026-02-02T00:00:00Z")

    def test_terraform_unknown_project_rejected(self):
        document = self.terraform_document()
        document["planned_values"]["outputs"] = {}
        with self.assertRaisesRegex(cost.InputError, "project is unknown"):
            cost.terraform_inventory(document, "plan", "2026-02-02T00:00:00Z")

    def test_unknown_resource_and_multiregional_nat_not_dropped(self):
        document = self.terraform_document()
        resources = document["planned_values"]["root_module"]["child_modules"][0]["resources"]
        for region in ("us-central1", "europe-west1"):
            resources.append({"address": "nat-" + region, "mode": "managed", "type": "google_compute_router_nat",
                              "values": {"project": "host-project", "name": "nat", "region": region}})
        resources.append({"address": "custom", "mode": "managed", "type": "google_unknown_service",
                          "values": {"project": "test-project", "name": "custom"}})
        result = cost.terraform_inventory(document, "plan", "2026-02-02T00:00:00Z")
        nats = [r for r in result["resources"] if r["kind"] == "google_compute_router_nat"]
        self.assertEqual(len(nats), 2)
        self.assertTrue(all(r["project_id"] == "host-project" and len(r["components"]) == 4 for r in nats))
        unknown = next(r for r in result["resources"] if r["kind"] == "google_unknown_service")
        self.assertIsNone(unknown["components"][0]["quantity"])

    def test_inventory_bucket_dns_subnet_and_public_ip_components(self):
        document = self.terraform_document()
        resources = document["planned_values"]["root_module"]["child_modules"][0]["resources"]
        resources[0]["values"]["network_interface"] = [{"access_config": [{"nat_ip": None}]}]
        resources.extend([
            {"address": "bucket", "mode": "managed", "type": "google_storage_bucket",
             "values": {"project": "test-project", "name": "test-bucket", "location": "US-CENTRAL1"}},
            {"address": "dns", "mode": "managed", "type": "google_dns_managed_zone",
             "values": {"project": "test-project", "name": "test-zone"}},
            {"address": "subnet", "mode": "managed", "type": "google_compute_subnetwork",
             "values": {"project": "host-project", "name": "subnet", "region": "europe-west1", "log_config": [{}]}},
        ])
        result = cost.terraform_inventory(document, "fixture", "2026-02-02T00:00:00Z")
        by_kind = {r["kind"]: r for r in result["resources"]}
        bucket = by_kind["google_storage_bucket"]
        self.assertEqual(bucket["region"], "us-central1")
        self.assertEqual({c["id"] for c in bucket["components"]}, {"stored_data", "operations", "retrieval", "egress"})
        self.assertEqual({c["id"] for c in by_kind["google_dns_managed_zone"]["components"]}, {"managed_zone", "queries"})
        self.assertIn("flow_logs", {c["id"] for c in by_kind["google_compute_subnetwork"]["components"]})
        self.assertIn("external_ip", {c["id"] for c in by_kind["google_compute_instance"]["components"]})

    def test_network_quantities_rates_separate_from_physical_counts(self):
        inventory = {
            "schema_version": 1, "basis": "deployed", "source": "synthetic inventory",
            "retrieved_at": "2026-02-02T00:00:00Z",
            "resources": [{"id": "gcp/example-project/us-central1/google_compute_router_nat/nat",
                           "project_id": "example-project", "region": "us-central1",
                           "kind": "google_compute_router_nat", "count": 1,
                           "components": [{"id": "gateway", "quantity": "1", "unit": "gateway"}]}],
        }
        config = cost.load(ROOT / "examples/cost/config.json")
        config["meters"] = [{"id": "nat-vm-hours", "resource_id": inventory["resources"][0]["id"],
                             "component": "gateway", "sku": "services/SYNTHETIC/skus/CPU",
                             "input_unit": "h", "units_per_quantity": "3", "time_basis": "hour",
                             "assumption": "Synthetic only: 3 active VM endpoints per gateway, 10 hours"}]
        result = cost.build_report(inventory, cost.load(ROOT / "examples/cost/catalog.json"), None, config, now=NOW)
        self.assertEqual(result["estimates"]["type_rollups"][0]["count"], Decimal(1))
        pool = result["estimates"]["rows"][0]
        self.assertEqual(pool["quantity"], Decimal(30))
        self.assertEqual(pool["amount"], Decimal(3))
        self.assertEqual(pool["pricing"]["tiers"][0][1], Decimal("0.1"))

    def test_fetch_requires_opt_in_and_explicit_token(self):
        for allow, token in ((False, "token"), (True, None)):
            with self.assertRaises(cost.InputError):
                cost.fetch_catalog("services/TEST", "USD", allow, token,
                                   opener=lambda *_a, **_k: self.fail("must not call network"))

    def test_catalog_readonly_pagination_mocked(self):
        seen = []

        def opener(request, timeout):
            seen.append(request)
            self.assertEqual(timeout, 60)
            return io.StringIO(json.dumps({"skus": [{"name": str(len(seen))}],
                                          **({"nextPageToken": "page-two"} if len(seen) == 1 else {})}))

        result = cost.fetch_catalog("services/TEST", "USD", True, "explicit-test-token", opener)
        self.assertEqual(len(result["skus"]), 2)
        self.assertEqual(seen[0].get_method(), "GET")
        self.assertIn("currencyCode=USD", seen[0].full_url)
        self.assertIn("pageToken=page-two", seen[1].full_url)
        self.assertNotIn("explicit-test-token", cost.dumps(result))

    def test_catalog_provider_error_payload(self):
        with self.assertRaisesRegex(cost.InputError, "provider error"):
            cost.fetch_catalog("services/TEST", "USD", True, "token",
                               lambda *_a, **_k: io.StringIO('{"error":{"code":403}}'))

    def test_catalog_pagination_loop_rejected(self):
        with self.assertRaisesRegex(cost.InputError, "pagination loop"):
            cost.fetch_catalog("services/TEST", "USD", True, "token",
                               lambda *_a, **_k: io.StringIO('{"skus":[],"nextPageToken":"same"}'))

    def test_catalog_redirect_refused(self):
        with self.assertRaisesRegex(cost.InputError, "redirects"):
            cost.NoRedirect().redirect_request(None, None, 302, "", {}, "https://not-google.invalid")

    def test_provider_errors_not_hidden(self):
        def denied(*_a, **_k):
            raise HTTPError("https://unused", 403, "denied", {}, None)

        with self.assertRaisesRegex(cost.InputError, "HTTP 403"):
            cost.fetch_catalog("services/TEST", "USD", True, "test-token", denied)

        def offline(*_a, **_k):
            raise URLError("offline")

        with self.assertRaisesRegex(cost.InputError, "transport"):
            cost.fetch_catalog("services/TEST", "USD", True, "test-token", offline)

    def test_duplicate_json_keys_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "bad.json"
            path.write_text('{"schema_version":1,"schema_version":2}')
            with self.assertRaisesRegex(cost.InputError, "duplicate"):
                cost.load(path)

    def test_json_nonfinite_numbers_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "bad.json"
            path.write_text('{"quantity":NaN}')
            with self.assertRaisesRegex(cost.InputError, "nonfinite"):
                cost.load(path)

    def test_existing_make_targets_have_no_cost_dependency(self):
        result = subprocess.run(["make", "-n", "init", "fmt", "fmt-check", "validate", "test",
                                 "safety", "plan", "docs", "clean"], capture_output=True, text=True, cwd=ROOT)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("cost_report", result.stdout)
        self.assertNotIn("cost-inputs", result.stdout)
        self.assertIn("terraform test", result.stdout)
        self.assertIn("terraform plan", result.stdout)

    def test_inventory_cli_is_offline_and_sanitized(self):
        with tempfile.TemporaryDirectory() as directory:
            source, output = Path(directory) / "terraform.json", Path(directory) / "inventory.json"
            source.write_text(json.dumps(self.terraform_document()))
            result = subprocess.run(
                [sys.executable, str(ROOT / "scripts/cost_report.py"), "inventory",
                 "--terraform-json", str(source), "--output", str(output), "--source", "fixture-plan",
                 "--retrieved-at", "2026-02-02T00:00:00Z"], capture_output=True, text=True, cwd=ROOT)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertNotIn("MUST_NOT_COPY", output.read_text())
            self.assertEqual(output.stat().st_mode & 0o777, 0o600)

    def test_malformed_terraform_nested_fields(self):
        document = self.terraform_document()
        document["planned_values"]["root_module"]["child_modules"][0]["resources"][0]["values"]["boot_disk"] = [None]
        with self.assertRaisesRegex(cost.InputError, "expected object"):
            cost.terraform_inventory(document, "plan", "2026-02-02T00:00:00Z")

    def test_unknown_regional_location_is_not_global(self):
        document = self.terraform_document()
        document["planned_values"]["root_module"]["child_modules"][0]["resources"][0]["values"]["zone"] = None
        with self.assertRaisesRegex(cost.InputError, "location is unknown"):
            cost.terraform_inventory(document, "plan", "2026-02-02T00:00:00Z")

    def test_real_cli_private_artifacts_and_errors(self):
        with tempfile.TemporaryDirectory() as directory:
            prefix = Path(directory) / "report"
            command = [sys.executable, str(ROOT / "scripts/cost_report.py"), "report",
                       "--inventory", str(ROOT / "examples/cost/inventory.json"),
                       "--config", str(ROOT / "examples/cost/config.json"),
                       "--catalog", str(ROOT / "examples/cost/catalog.json"),
                       "--billing", str(ROOT / "examples/cost/billing.json"), "--output-prefix", str(prefix)]
            result = subprocess.run(command, capture_output=True, text=True, cwd=ROOT)
            self.assertEqual(result.returncode, 0, result.stderr)
            for suffix in ("json", "csv", "txt"):
                self.assertEqual((Path(str(prefix) + "." + suffix).stat().st_mode & 0o777), 0o600)
            report = cost.load(str(prefix) + ".json")
            self.assertEqual(report["actuals"]["net_cost"], "3.75")
            bad_path = Path(directory) / "bad.json"
            bad_path.write_text("{invalid")
            command[command.index("--inventory") + 1] = str(bad_path)
            result = subprocess.run(command, capture_output=True, text=True, cwd=ROOT)
            self.assertEqual(result.returncode, 2)
            self.assertIn("Cost report error", result.stderr)
            self.assertNotIn("Traceback", result.stderr)

    def test_symlink_output_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory) / "target"
            target.write_text("preserve")
            link = Path(directory) / "link"
            link.symlink_to(target)
            with self.assertRaisesRegex(cost.InputError, "symlink"):
                cost.write_private(link, "replace")
            self.assertEqual(target.read_text(), "preserve")


if __name__ == "__main__":
    unittest.main()
