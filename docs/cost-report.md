# Offline GCP cost report

`scripts/cost_report.py` reads existing files only; it does not call Terraform or Google APIs, apply infrastructure, or change Terraform state. It writes JSON, CSV and text reports containing managed Google resource inventory, independently supplied usage/SKU estimates, and optional observed project billing. This is separate from Terraform's `modeled_costs` output. Terraform show JSON and billing exports can contain secrets or sensitive business data; restrict their permissions, avoid committing them, and protect the output and configuration as well.

## Generate a report

Use the JSON output of `terraform show -json <saved-plan>` for the intended post-plan inventory, or `terraform show -json` for current state. Only complete Terraform show JSON format 1.x is accepted. An existing directory for output is required. For example:

```sh
umask 077
mkdir -p generated
terraform show -json saved.tfplan > generated/inventory.json
python3 scripts/cost_report.py \
  --inventory generated/inventory.json \
  --config generated/cost-config.json \
  --prices generated/catalog.json \
  --billing generated/billing.json \
  --output generated/cost-report
```

Omit `--prices` or `--billing` if unavailable; estimates or actuals without evidence are unavailable, not zero. Rerunning replaces the three report files atomically per file; an output may not overwrite an input. Inspect the JSON for complete provenance and input hashes. No report file contains arbitrary Terraform resource values. CSV cells that could be interpreted as spreadsheet formulas are prefixed with an apostrophe; JSON retains the original values.

## Assumptions and pricing

Create `cost-config.json` with the following shape. Replace every placeholder with independently checked values; these are not real prices or usage. Each binding identifies one inventory address and dimension, an exact public SKU, its full category as returned by the API, its usage unit, the region, snapshot time and a quantity **in that exact SKU usage unit**. `as_of` must equal the catalog envelope's `collected_at`. Explain how the quantity was derived; the script neither infers utilization nor converts billing base units.

```json
{
  "schema_version": 1,
  "project_id": "PROJECT_ID",
  "currency": "USD",
  "period": {"start": "2025-01-01T00:00:00Z", "end": "2025-02-01T00:00:00Z"},
  "bindings": {
    "module.network.google_compute_instance.bastion[0]": {
      "cpu": {
        "sku": "services/SERVICE_ID/skus/SKU_ID",
        "category": {"serviceDisplayName": "EXACT", "resourceFamily": "EXACT", "resourceGroup": "EXACT", "usageType": "EXACT"},
        "region": "us-central1",
        "unit": "EXACT_USAGE_UNIT",
        "quantity": "OPERATOR_SUPPLIED_NUMBER",
        "as_of": "2025-02-03T00:00:00Z",
        "assumption": "Describe measured or projected usage and the SKU applicability"
      }
    }
  },
  "billing_resource_ids": {
    "module.network.google_compute_instance.bastion[0]": ["EXACT_BILLING_RESOURCE_GLOBAL_NAME"]
  }
}
```

Supported dimension names are:

| Terraform type | Binding dimensions |
|---|---|
| `google_compute_instance` | `cpu`, `memory`, `boot_disk`, `public_ipv4` |
| `google_compute_address` | `unused_ipv4` |
| `google_filestore_instance` | `capacity` |
| `google_compute_router_nat` | `nat`, `data_processed` |
| `google_storage_bucket` | `storage`, `class_a_operations`, `class_b_operations` |
| `google_dns_managed_zone` | `zone`, `queries` |

These are labels for operator-supplied amounts, not automatic SKU classification. A binding can still be wrong even if its category, currency, region and unit match the recorded API response: independently verify machine family, disk or Filestore tier, network tier, usage, aggregation, and SKU applicability. An attached reserved IP belongs in the VM's `public_ipv4` binding, not as another address charge. An `unused_ipv4` binding requires deployed state with known empty address `users` and cannot be combined with any VM `public_ipv4` binding. A plan or unknown attachment state is not treated as unused; state may also be stale and needs independent verification.

Record complete pages from the [Cloud Billing Catalog `services.skus.list` API](https://cloud.google.com/billing/docs/reference/rest/v1/services.skus/list). Use a latest-price request with only `currencyCode` (and `pageToken` for later pages), not a historical query or additional filters. The envelope records the request, every raw response, and collection time; `pageToken` is absent or empty on the first page, and is the previous response's `nextPageToken` on subsequent pages. Include every page until the response's `nextPageToken` is empty. Repeat for each service, with unique parents.

```json
{
  "schema_version": 1,
  "source": "cloud-billing-catalog",
  "currency": "USD",
  "collected_at": "2025-02-03T00:00:00Z",
  "services": [
    {
      "parent": "services/SERVICE_ID",
      "request": {"currencyCode": "USD"},
      "pages": [
        {"response": {"skus": ["REPLACE_WITH_RAW_SKU_OBJECTS"], "nextPageToken": "NEXT_TOKEN"}},
        {"pageToken": "NEXT_TOKEN", "response": {"skus": ["REPLACE_WITH_RAW_SKU_OBJECTS"]}}
      ]
    }
  ]
}
```

The placeholders above illustrate structure, not valid catalog data. Timestamps must be RFC 3339 with at most nine fractional digits; higher precision is rejected, not truncated. The API's latest prices may already be up to 12 hours old. Rates are a public snapshot projected unchanged for the selected period, not historical rates, negotiated prices, or a guarantee of future prices. Only a single flat tier beginning at zero is calculated; multi-tier or missing rates remain unknown. Unknown dimensions are emitted even when other dimensions are priced. Other managed Google resources appear in inventory but are not automatically priced.

## Billing and reconciliation

An optional `billing.json` wraps raw rows from the [detailed BigQuery billing export](https://cloud.google.com/billing/docs/how-to/export-data-bigquery-tables/detailed-usage). Use an unfiltered query of all rows for the stated project, billing account and exclusive-end usage interval, including rows overlapping either boundary; a row crossing a boundary is rejected rather than prorated. Do not filter by resource, SKU, cost type or currency. Set `complete` to `true` only after confirming the query and export include all available rows for that scope and interval. The script validates row project, account, currency and period; it cannot independently verify query provenance or export completeness.

For example, after substituting the detailed export table or a normalized view, run this query with typed `@project_id`, `@billing_account_id`, `@start` and `@end` parameters, and place the complete result array in `rows`. Ensure query result pagination is fully consumed. Google recommends a view to insulate queries from export schema changes.

```sql
SELECT billing_account_id, STRUCT(project.id AS id) AS project, currency,
       FORMAT_TIMESTAMP('%Y-%m-%dT%H:%M:%E6SZ', usage_start_time, 'UTC') AS usage_start_time,
       FORMAT_TIMESTAMP('%Y-%m-%dT%H:%M:%E6SZ', usage_end_time, 'UTC') AS usage_end_time,
       cost_type, cost, credits, resource
FROM `PROJECT.DATASET.DETAILED_BILLING_EXPORT`
WHERE project.id = @project_id AND billing_account_id = @billing_account_id
  AND usage_start_time < @end AND usage_end_time > @start
```

```json
{
  "schema_version": 1,
  "source": "bigquery-billing-export",
  "project_id": "PROJECT_ID",
  "billing_account_id": "BILLING_ACCOUNT_ID",
  "currency": "USD",
  "period": {"start": "2025-01-01T00:00:00Z", "end": "2025-02-01T00:00:00Z"},
  "collected_at": "2025-02-03T00:00:00Z",
  "complete": true,
  "rows": [{
    "project": {"id": "PROJECT_ID"},
    "billing_account_id": "BILLING_ACCOUNT_ID",
    "currency": "USD",
    "usage_start_time": "2025-01-01T00:00:00Z",
    "usage_end_time": "2025-01-01T01:00:00Z",
    "cost_type": "regular",
    "cost": "REPLACE_WITH_EXPORTED_COST",
    "credits": [{"amount": "REPLACE_WITH_EXPORTED_CREDIT"}],
    "resource": {"global_name": "EXACT_BILLING_RESOURCE_GLOBAL_NAME"}
  }]
}
```

Each row must include `credits`, even if it is an empty array. Encode timestamps as RFC 3339 with timezone and at most nine fractional digits; do not silently truncate higher-precision times. Match resource-level billing only through exact, unique `billing_resource_ids` supplied in the config. Rows without a matching resource stay in `unmatched`; totals include gross costs and credits for all returned cost types. Empty exports are unavailable rather than a zero bill. Resource-level detail is service-dependent and may be absent, and mapping an ID to Terraform is an operator assertion. The project-scoped subtotal can include unrelated workloads and omit account-level charges; it is not an invoice. Exports can be delayed, backfilled or revised. No estimate-to-actual variance is claimed because estimated and billed scopes may differ.

## Known gaps

No network calls, automatic SKU discovery/classification, historical prices, tier aggregation, automatic consumption, complete cost total, invoice reconciliation or automatic resource-ID discovery are provided. NAT VM/address tiers, data transfer, storage and DNS costs are priced only when an operator supplies applicable **flat** SKU and usage bindings; logs, egress, licenses and other service charges are not individually modeled. Taxes, adjustments, discounts and committed-use effects appear only to the extent present in the supplied export. These limitations differ from AWS's estimator and Azure's offline reporter and prevent a claim of full cost parity.
