import copy
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("cost_report", ROOT / "scripts/cost_report.py")
cost = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(cost)

PERIOD = {"start": "2025-01-01T00:00:00Z", "end": "2025-02-01T00:00:00Z"}
SNAPSHOT = "2025-02-03T00:00:00Z"
SKU = "services/ABCD/skus/1234"
CATEGORY = {"serviceDisplayName": "Compute Engine", "resourceFamily": "Compute",
            "resourceGroup": "CPU", "usageType": "OnDemand"}
VM = "module.network.google_compute_instance.bastion[0]"
IP = "module.network.google_compute_address.bastion[0]"


def resource(address, kind, values=None):
    return {"address": address, "mode": "managed", "type": kind,
            "provider_name": "registry.terraform.io/hashicorp/google", "values": values or {}}


def inventory():
    return {"format_version": "1.2", "planned_values": {"root_module": {
        "resources": [resource("google_project.this", "google_project")],
        "child_modules": [{"resources": [resource(VM, "google_compute_instance"),
                                          resource(IP, "google_compute_address", {"users": ["vm"]}),
                                          resource("module.storage.google_storage_bucket.this", "google_storage_bucket")]}]}}}


def config():
    return {"schema_version": 1, "project_id": "project-a", "currency": "USD", "period": PERIOD,
            "bindings": {VM: {"cpu": {"sku": SKU, "unit": "h", "quantity": "10",
                                       "region": "us-central1", "category": CATEGORY, "as_of": SNAPSHOT,
                                       "assumption": "Ten CPU hours, operator supplied"}}}}


def catalog():
    sku = {"name": SKU, "skuId": "1234", "description": "CPU hour", "category": CATEGORY,
           "serviceProviderName": "Google", "serviceRegions": ["us-central1"],
           "pricingInfo": [{"effectiveTime": "2025-02-02T18:00:00Z",
                            "pricingExpression": {"usageUnit": "h", "displayQuantity": 1000,
                                                  "tieredRates": [{"startUsageAmount": 0,
                                                                   "unitPrice": {"currencyCode": "USD",
                                                                                 "nanos": 125000000}}]}}]}
    return {"schema_version": 1, "source": "cloud-billing-catalog", "currency": "USD",
            "collected_at": SNAPSHOT, "services": [{"parent": "services/ABCD",
            "request": {"currencyCode": "USD"}, "pages": [{"response": {"skus": [sku]}}]}]}


def billing():
    def row(amount, credit, identity):
        return {"project": {"id": "project-a"}, "billing_account_id": "account-a", "currency": "USD",
                "usage_start_time": "2025-01-02T00:00:00Z", "usage_end_time": "2025-01-02T01:00:00Z",
                "cost_type": "regular", "cost": amount, "credits": [{"amount": credit}],
                "resource": {"global_name": identity}}
    return {"schema_version": 1, "source": "bigquery-billing-export", "project_id": "project-a",
            "billing_account_id": "account-a", "currency": "USD", "period": PERIOD, "complete": True,
            "collected_at": SNAPSHOT, "rows": [row("3.10", "-0.40", "//compute/instance"),
                                                row("2.00", "0", "//other")]}


def report(inv=None, prices=None, cfg=None, billed=None):
    return cost.generate(inv or inventory(), prices, cfg or config(), billed, {})


class CostReportTests(unittest.TestCase):
    def test_inventory_and_flat_price_are_separate_from_unknowns(self):
        result = report(prices=catalog())
        self.assertEqual(len(result["resources"]), 4)
        line = next(line for line in result["estimates"]["lines"] if line["dimension"] == "cpu")
        self.assertEqual(line["amount"], "1.250")
        self.assertEqual(result["estimates"]["priced_subtotal"], "1.250")
        self.assertEqual(result["coverage"]["priced_lines"], 1)
        self.assertGreater(result["coverage"]["unknown_lines"], 0)
        priced_group = next(group for group in result["estimates"]["groups"] if group["sku"] == SKU)
        self.assertEqual(priced_group["resource_count"], 1)
        self.assertEqual(priced_group["priced_subtotal"], "1.250")
        self.assertIsNone(result["estimates"]["complete_total"])
        self.assertIsNone(next(line for line in result["estimates"]["lines"] if line["dimension"] == "memory")["amount"])
        self.assertEqual(result["actuals"]["status"], "unavailable")

    def test_state_inventory_and_unknown_price(self):
        inv = inventory()
        inv["values"] = inv.pop("planned_values")
        result = report(inv=inv)
        self.assertEqual(result["metadata"]["inventory_kind"], "deployed")
        self.assertIsNone(result["estimates"]["priced_subtotal"])
        self.assertIn("not found", result["estimates"]["lines"][0]["reason"])

    def test_tiered_price_is_unavailable_not_zero(self):
        prices = catalog()
        tiers = prices["services"][0]["pages"][0]["response"]["skus"][0]["pricingInfo"][0]["pricingExpression"]["tieredRates"]
        tiers.append({"startUsageAmount": 20, "unitPrice": {"currencyCode": "USD", "nanos": 300000000}})
        result = report(prices=prices)
        self.assertIsNone(result["estimates"]["priced_subtotal"])
        self.assertIn("Tier aggregation", result["estimates"]["lines"][0]["reason"])

    def test_first_tier_requires_complete_scope_evidence(self):
        prices = catalog()
        info = prices["services"][0]["pages"][0]["response"]["skus"][0]["pricingInfo"][0]
        info["pricingExpression"]["tieredRates"].append(
            {"startUsageAmount": 20, "unitPrice": {"currencyCode": "USD", "nanos": 300000000}})
        info["aggregationInfo"] = {"aggregationLevel": "ACCOUNT", "aggregationInterval": "MONTHLY",
                                   "aggregationCount": 1}
        cfg = config()
        line = report(prices=prices, cfg=cfg)["estimates"]["lines"][0]
        self.assertIsNone(line["amount"])
        self.assertIn("Tier-scope", line["reason"])
        binding = cfg["bindings"][VM]["cpu"]
        binding["tier_scope_usage"] = "20"
        binding["tier_scope_period"] = PERIOD
        self.assertIsNone(report(prices=prices, cfg=cfg)["estimates"]["lines"][0]["amount"])
        binding["tier_scope_complete"] = True
        line = report(prices=prices, cfg=cfg)["estimates"]["lines"][0]
        self.assertEqual(line["amount"], "1.250")
        self.assertEqual(line["price"]["first_tier_limit"], "20")
        binding["tier_scope_usage"] = "21"
        self.assertIsNone(report(prices=prices, cfg=cfg)["estimates"]["lines"][0]["amount"])
        binding["tier_scope_period"] = {"start": "2025-01-02T00:00:00Z", "end": PERIOD["end"]}
        with self.assertRaises(cost.ReportError):
            report(prices=prices, cfg=cfg)

    def test_tier_scope_checks_combined_and_consistent_resource_usage(self):
        prices, inv, cfg = catalog(), inventory(), config()
        info = prices["services"][0]["pages"][0]["response"]["skus"][0]["pricingInfo"][0]
        info["pricingExpression"]["tieredRates"].append(
            {"startUsageAmount": 100, "unitPrice": {"currencyCode": "USD", "nanos": 300000000}})
        info["aggregationInfo"] = {"aggregationLevel": "PROJECT", "aggregationInterval": "MONTHLY",
                                   "aggregationCount": 1}
        vm2 = "module.network.google_compute_instance.other[0]"
        inv["planned_values"]["root_module"]["child_modules"][0]["resources"].append(
            resource(vm2, "google_compute_instance"))
        first = cfg["bindings"][VM]["cpu"]
        first.update(tier_scope_usage="15", tier_scope_period=PERIOD, tier_scope_complete=True)
        cfg["bindings"][vm2] = {"cpu": copy.deepcopy(first)}
        with self.assertRaises(cost.ReportError):
            report(inv=inv, prices=prices, cfg=cfg)
        cfg["bindings"][vm2]["cpu"]["tier_scope_usage"] = "25"
        with self.assertRaises(cost.ReportError):
            report(inv=inv, prices=prices, cfg=cfg)
        first["tier_scope_usage"] = "25"
        self.assertEqual(report(inv=inv, prices=prices, cfg=cfg)["estimates"]["priced_subtotal"], "2.500")

    def test_inventory_capacity_and_public_ip_hours(self):
        inv, cfg, prices = inventory(), config(), catalog()
        vm = inv["planned_values"]["root_module"]["child_modules"][0]["resources"][0]
        vm["values"] = {"boot_disk": [{"initialize_params": [{"size": 20}]}],
                        "network_interface": [{"access_config": [{}]}]}
        cfg["monthly_hours"] = "744"
        binding = cfg["bindings"][VM].pop("cpu")
        binding.pop("quantity")
        binding.update(quantity_from="inventory_capacity", unit="GiBy.mo",
                       assumption="20 GiB continuously provisioned for the period")
        cfg["bindings"][VM]["boot_disk"] = binding
        prices["services"][0]["pages"][0]["response"]["skus"][0]["pricingInfo"][0]["pricingExpression"]["usageUnit"] = "GiBy.mo"
        line = next(line for line in report(inv=inv, prices=prices, cfg=cfg)["estimates"]["lines"]
                    if line["dimension"] == "boot_disk")
        self.assertEqual(line["quantity"], "20")
        self.assertEqual(line["amount"], "2.500")
        vm["values"]["boot_disk"][0]["initialize_params"][0]["size"] = None
        line = next(line for line in report(inv=inv, prices=prices, cfg=cfg)["estimates"]["lines"]
                    if line["dimension"] == "boot_disk")
        self.assertIsNone(line["amount"])
        self.assertIn("unknown", line["reason"])
        binding.update(quantity_from="continuous_public_ipv4", unit="h",
                       assumption="Public IPv4 configured continuously for the period")
        cfg["bindings"][VM] = {"public_ipv4": binding}
        prices["services"][0]["pages"][0]["response"]["skus"][0]["pricingInfo"][0]["pricingExpression"]["usageUnit"] = "h"
        line = next(line for line in report(inv=inv, prices=prices, cfg=cfg)["estimates"]["lines"]
                    if line["dimension"] == "public_ipv4")
        self.assertEqual(line["quantity"], "744")
        vm["values"]["network_interface"][0]["access_config"] = []
        self.assertIsNone(next(line for line in report(inv=inv, prices=prices, cfg=cfg)["estimates"]["lines"]
                               if line["dimension"] == "public_ipv4")["amount"])

    def test_inventory_filestore_and_ambiguous_boot_disk(self):
        inv, cfg, prices = inventory(), config(), catalog()
        resources = inv["planned_values"]["root_module"]["child_modules"][0]["resources"]
        share = "module.filestore.google_filestore_instance.this[0]"
        resources.append(resource(share, "google_filestore_instance", {"file_shares": [{"capacity_gb": 1024}]}))
        binding = cfg["bindings"][VM].pop("cpu")
        binding.pop("quantity")
        binding.update(quantity_from="inventory_capacity", unit="GiBy.mo")
        cfg["bindings"][share] = {"capacity": binding}
        cfg["monthly_hours"] = "744"
        prices["services"][0]["pages"][0]["response"]["skus"][0]["pricingInfo"][0]["pricingExpression"]["usageUnit"] = "GiBy.mo"
        line = next(line for line in report(inv=inv, prices=prices, cfg=cfg)["estimates"]["lines"]
                    if line["address"] == share)
        self.assertEqual(line["quantity"], "1024")
        cfg["bindings"][VM] = {"boot_disk": copy.deepcopy(binding)}
        resources.append(resource("google_compute_disk.example", "google_compute_disk"))
        line = next(line for line in report(inv=inv, prices=prices, cfg=cfg)["estimates"]["lines"]
                    if line["dimension"] == "boot_disk")
        self.assertIsNone(line["amount"])
        self.assertIn("uniqueness", line["reason"])

    def test_rejects_mismatched_unit_region_category_and_time(self):
        for field, value in (("unit", "GiBy"), ("region", "europe-west1"),
                             ("category", {}), ("as_of", "2025-02-02T00:00:00Z")):
            with self.subTest(field=field):
                cfg = config()
                cfg["bindings"][VM]["cpu"][field] = value
                with self.assertRaises(cost.ReportError):
                    report(prices=catalog(), cfg=cfg)

    def test_incomplete_pagination_and_non_latest_queries_are_rejected(self):
        for mutate in ("next", "history"):
            prices = catalog()
            if mutate == "next":
                prices["services"][0]["pages"][0]["response"]["nextPageToken"] = "page2"
            else:
                prices["services"][0]["request"]["startTime"] = "2025-01-01T00:00:00Z"
            with self.subTest(mutate=mutate), self.assertRaises(cost.ReportError):
                report(prices=prices)

    def test_historical_catalog_checks_coverage_and_rate_changes(self):
        prices, cfg = catalog(), config()
        start, end = "2025-01-01T08:00:00Z", "2025-01-31T08:00:00Z"
        cfg["period"] = {"start": start, "end": end}
        service = prices["services"][0]
        service["request"] = {"currencyCode": "USD", "startTime": start, "endTime": end}
        info = service["pages"][0]["response"]["skus"][0]["pricingInfo"]
        info[0]["effectiveTime"] = start
        line = report(prices=prices, cfg=cfg)["estimates"]["lines"][0]
        self.assertEqual(line["amount"], "1.250")
        self.assertEqual(line["price"]["coverage"], "historical")
        changed = copy.deepcopy(info[0])
        changed["effectiveTime"] = "2025-01-15T08:00:00Z"
        info.append(changed)
        line = report(prices=prices, cfg=cfg)["estimates"]["lines"][0]
        self.assertIsNone(line["amount"])
        self.assertIn("price changes", line["reason"])
        info.pop()
        info[0]["effectiveTime"] = "2025-01-02T08:00:00Z"
        line = report(prices=prices, cfg=cfg)["estimates"]["lines"][0]
        self.assertIsNone(line["amount"])
        info[0]["effectiveTime"] = start
        cfg["period"]["start"] = "2025-01-01T07:00:00Z"
        with self.assertRaises(cost.ReportError):
            report(prices=prices, cfg=cfg)
        cfg["period"]["start"] = start
        service["request"]["endTime"] = "2025-02-01T08:00:00.000000001Z"
        with self.assertRaises(cost.ReportError):
            report(prices=prices, cfg=cfg)

    def test_address_cannot_be_charged_again_when_attached(self):
        cfg = config()
        cfg["bindings"][IP] = {"unused_ipv4": copy.deepcopy(cfg["bindings"][VM]["cpu"])}
        with self.assertRaises(cost.ReportError):
            report(prices=catalog(), cfg=cfg)
        del cfg["bindings"][VM]
        with self.assertRaises(cost.ReportError):
            report(prices=catalog(), cfg=cfg)

    def test_known_unused_address_can_be_modeled_separately(self):
        cfg, inv = config(), inventory()
        cfg["bindings"] = {IP: {"unused_ipv4": cfg["bindings"][VM]["cpu"]}}
        inv["planned_values"]["root_module"]["child_modules"][0]["resources"][1]["values"]["users"] = []
        with self.assertRaises(cost.ReportError):
            report(inv=inv, prices=catalog(), cfg=cfg)
        inv["values"] = inv.pop("planned_values")
        result = report(inv=inv, prices=catalog(), cfg=cfg)
        line = next(line for line in result["estimates"]["lines"] if line["dimension"] == "unused_ipv4")
        self.assertEqual(line["amount"], "1.250")

    def test_resource_values_are_not_exported_and_csv_formulas_are_escaped(self):
        inv, cfg = inventory(), config()
        inv["planned_values"]["root_module"]["resources"][0]["values"]["private_key"] = "SECRET"
        cfg["bindings"][VM]["cpu"]["assumption"] = "=1+1"
        outputs = cost.render(report(inv=inv, prices=catalog(), cfg=cfg))
        self.assertTrue(all("SECRET" not in output for output in outputs.values()))
        self.assertIn("'=1+1", outputs[".csv"])
        self.assertIn("estimate_group", outputs[".csv"])
        self.assertIn("estimate_subtotal", outputs[".csv"])
        self.assertIn("=1+1", outputs[".json"])

    def test_rejects_bad_provider_partial_plan_and_imprecise_times(self):
        inv = inventory()
        inv["planned_values"]["root_module"]["resources"][0]["provider_name"] = "example.invalid/provider"
        with self.assertRaises(cost.ReportError):
            report(inv=inv)
        inv = inventory()
        inv["complete"] = False
        with self.assertRaises(cost.ReportError):
            report(inv=inv)
        cfg = config()
        cfg["period"] = {"start": "2025-01-01T00:00:00.1234567891Z", "end": PERIOD["end"]}
        with self.assertRaises(cost.ReportError):
            report(cfg=cfg)

    def test_duplicate_known_resource_ids_are_rejected(self):
        inv = inventory()
        resources = inv["planned_values"]["root_module"]["child_modules"][0]["resources"]
        resources[0]["values"]["id"] = "same-instance"
        resources.append(resource("google_compute_instance.duplicate", "google_compute_instance", {"id": "same-instance"}))
        with self.assertRaises(cost.ReportError):
            report(inv=inv)

    def test_nanosecond_timestamp_comparison_is_exact(self):
        self.assertLess(cost.timestamp("2025-01-01T00:00:00.123456788Z"),
                        cost.timestamp("2025-01-01T00:00:00.123456789Z"))
        self.assertEqual(cost.timestamp("2025-01-01T01:00:00.1+01:00"),
                         cost.timestamp("2025-01-01T00:00:00.100000000Z"))

    def test_billing_reconciliation_retains_unmatched_and_credits(self):
        cfg = config()
        cfg["billing_resource_ids"] = {VM: ["//compute/instance"]}
        actual = report(prices=catalog(), cfg=cfg, billed=billing())["actuals"]
        self.assertEqual(actual["gross"], "5.10")
        self.assertEqual(actual["credits"], "-0.40")
        self.assertEqual(actual["subtotal"], "4.70")
        self.assertEqual(actual["matched"], {VM: "2.70"})
        self.assertEqual(actual["unmatched"], "2.00")

    def test_invalid_or_empty_billing_does_not_create_zero(self):
        empty = billing()
        empty["rows"] = []
        self.assertIsNone(report(billed=empty)["actuals"]["subtotal"])
        for change in ("project", "period", "credits", "complete", "mapping"):
            bad, cfg = billing(), config()
            if change == "project":
                bad["rows"][0]["project"]["id"] = "other"
            elif change == "period":
                bad["rows"][0]["usage_end_time"] = "2025-02-02T00:00:00Z"
            elif change == "credits":
                del bad["rows"][0]["credits"]
            elif change == "complete":
                bad["complete"] = False
            else:
                cfg["billing_resource_ids"] = {VM: ["//same"], IP: ["//same"]}
            with self.subTest(change=change), self.assertRaises(cost.ReportError):
                report(cfg=cfg, billed=bad)

    def test_explicit_unavailable_and_independent_actual_scope(self):
        unavailable = {"schema_version": 1, "source": "bigquery-billing-export", "collected_at": SNAPSHOT,
                       "status": "unavailable", "reason": "Billing access denied"}
        self.assertIsNone(report(billed=unavailable)["actuals"]["subtotal"])
        observed = billing()
        observed["period"] = {"start": "2025-01-02T00:00:00Z", "end": "2025-01-03T00:00:00Z"}
        observed["currency"] = "EUR"
        for row in observed["rows"]:
            row["currency"] = "EUR"
        actual = report(billed=observed)["actuals"]
        self.assertEqual(actual["currency"], "EUR")
        self.assertEqual(actual["period"], observed["period"])
        observed["rows"][0]["currency"] = "USD"
        with self.assertRaises(cost.ReportError):
            report(billed=observed)

    def test_cli_writes_all_formats_reruns_and_preserves_input(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name, value in (("inventory", inventory()), ("config", config()), ("prices", catalog())):
                (root / f"{name}.json").write_text(json.dumps(value), encoding="utf-8")
            cmd = [sys.executable, str(ROOT / "scripts/cost_report.py"), "--inventory", str(root / "inventory.json"),
                   "--config", str(root / "config.json"), "--prices", str(root / "prices.json"),
                   "--output", str(root / "report")]
            for _ in range(2):
                subprocess.run(cmd, check=True, capture_output=True, text=True)
                self.assertEqual(json.loads((root / "report.json").read_text())["estimates"]["priced_subtotal"], "1.250")
                self.assertIn("inventory", (root / "report.csv").read_text())
                self.assertIn("incomplete", (root / "report.txt").read_text())
            original = (root / "inventory.json").read_bytes()
            cmd[-1] = str(root / "inventory")
            self.assertNotEqual(subprocess.run(cmd, capture_output=True).returncode, 0)
            self.assertEqual((root / "inventory.json").read_bytes(), original)

    @unittest.skipUnless(shutil.which("make"), "make is required for the Makefile integration test")
    def test_make_cost_report(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name, value in (("inventory", inventory()), ("config", config()), ("prices", catalog())):
                (root / f"{name}.json").write_text(json.dumps(value), encoding="utf-8")
            env = dict(os.environ, PREFIX="example", INVENTORY=str(root / "inventory.json"),
                       COST_CONFIG=str(root / "config.json"), PRICES=str(root / "prices.json"), BILLING="",
                       COST_REPORT_OUTPUT=str(root / "report"))
            subprocess.run(["make", "cost-report"], cwd=ROOT, env=env, check=True, capture_output=True, text=True)
            self.assertEqual(json.loads((root / "report.json").read_text())["estimates"]["priced_subtotal"], "1.250")
            env["PREFIX"] = "../bad"
            self.assertNotEqual(subprocess.run(["make", "cost-report"], cwd=ROOT, env=env,
                                               capture_output=True).returncode, 0)

    @unittest.skipUnless(shutil.which("terraform"), "Terraform is required for the show JSON integration test")
    def test_inventory_accepts_real_terraform_show_json(self):
        state = {"version": 4, "terraform_version": "1.9.8", "serial": 1,
                 "lineage": "ed908c82-19e9-4ebe-9204-a0134774cdf3", "outputs": {},
                 "resources": [{"mode": "managed", "type": "google_compute_address", "name": "example",
                                "provider": 'provider["registry.terraform.io/hashicorp/google"]',
                                "instances": [{"schema_version": 0, "attributes": {
                                    "id": "projects/example/regions/us-central1/addresses/example",
                                    "name": "example", "project": "example", "region": "us-central1"}}]}]}
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "state.json"
            path.write_text(json.dumps(state), encoding="utf-8")
            output = subprocess.run(["terraform", "show", "-json", str(path)], cwd=ROOT, check=True,
                                    capture_output=True, text=True)
            items, kind = cost.resources(json.loads(output.stdout))
        self.assertEqual(kind, "deployed")
        self.assertEqual([(item["address"], item["type"]) for item in items],
                         [("google_compute_address.example", "google_compute_address")])


if __name__ == "__main__":
    unittest.main()
