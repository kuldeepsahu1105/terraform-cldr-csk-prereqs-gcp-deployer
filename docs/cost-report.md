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

Alternatively use `make cost-report PREFIX=example INVENTORY=generated/inventory.json COST_CONFIG=generated/cost-config.json PRICES=generated/catalog.json BILLING=generated/billing.json`. The default output base is `generated/<prefix>-cost-report-v1`; set `COST_REPORT_OUTPUT` to override it. Use `make test-cost-report` for focused offline tests.

Omit `--prices` or `--billing` if unavailable; estimates or actuals without evidence are unavailable, not zero. Rerunning replaces the three report files atomically per file; an output may not overwrite an input. On failure existing files may be stale; consume reports only after a successful exit. Inspect the JSON for provenance and input hashes. Inventory exports only selected resource IDs, types, locations and relevant machine, disk or storage attributes, not arbitrary Terraform values. Coverage counts lines rather than spend; unmodeled resources do not become free. Group rollups repeat leaf amounts and must not be added to them. CSV cells that could be interpreted as spreadsheet formulas are prefixed with an apostrophe; JSON retains the original values.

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

As an alternative to an explicit `quantity`, specify `"quantity_from": "inventory_capacity"` for a VM `boot_disk` or Filestore `capacity` binding to a `GiBy.mo` SKU, and set top-level `"monthly_hours": "730"` or another independently chosen positive conversion assumption. Known provisioned GiB is multiplied by period hours and divided by `monthly_hours`, assuming unchanged capacity throughout the period. A standalone compute disk in the inventory makes the boot-disk quantity unknown to avoid duplicate ownership; unknown capacity is not replaced with a default. For a VM `public_ipv4` binding to an hourly `h` SKU, `"quantity_from": "continuous_public_ipv4"` uses period hours only if exactly one access configuration is known. Each binding still requires an `assumption` describing the continuous-period assumption and independent SKU verification. Neither method establishes actual utilization or resource creation/deletion times.

Record complete pages from the [Cloud Billing Catalog `services.skus.list` API](https://cloud.google.com/billing/docs/reference/rest/v1/services.skus/list). Use either a latest-price request with `currencyCode`, or a historical request with exactly `currencyCode`, `startTime` and `endTime` (plus `pageToken` for later pages); do not filter SKUs. The envelope records the request, every raw response, and collection time; `pageToken` is absent or empty on the first page, and is the previous response's `nextPageToken` on subsequent pages. Include every page until the response's `nextPageToken` is empty. Repeat for each service, with unique parents.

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

The placeholders above illustrate structure, not valid catalog data. Timestamps must be RFC 3339 with at most nine fractional digits; higher precision is rejected, not truncated. The API's latest prices may already be up to 12 hours old and are projected unchanged for the estimate period. A historical request must cover the estimate period, end no later than collection and stay within one America/Los_Angeles calendar month, as required by the API; this requires the system time-zone database. A price effective at the estimate start must be present; a missing initial rate or any observed price change within the estimate period leaves the line unknown. Recorded responses and request provenance are operator assertions; rates are not negotiated prices or a guarantee of future prices.

For a multi-tier SKU, first-tier pricing is optional. The returned price must include `aggregationInfo` with `ACCOUNT` or `PROJECT` level and `DAILY` or `MONTHLY` interval and a positive `aggregationCount`. Each relevant binding must also supply `tier_scope_usage` (an upper bound in the SKU's usage unit), `tier_scope_period` (`start` and exclusive `end`), and `"tier_scope_complete": true`. The operator must establish that the scope includes **all** projects/resources at the API's aggregation level, all usage outside this inventory, and every full provider aggregation interval intersecting the estimate period. It must cover the estimate period. Known quantities across bindings to the SKU must not exceed the declared upper bound, and declarations for the SKU must agree. Only if the bound is at or below the next tier's start is the first rate applied; absent, ambiguous, or higher-tier evidence stays unknown. The tool cannot independently verify scope completeness, billing interval boundaries or catalog authenticity.

For example, after independently verifying the scope, add these fields to the binding, substituting the actual provider intervals and total upper bound:

```json
"tier_scope_usage": "OPERATOR_SUPPLIED_UPPER_BOUND",
"tier_scope_period": {"start": "2024-12-01T08:00:00Z", "end": "2025-02-01T08:00:00Z"},
"tier_scope_complete": true
```

Unknown dimensions are emitted even when other dimensions are priced. Other managed Google resources appear in inventory but are not automatically priced.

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

Billing period and currency can differ from the estimate's; each billing row must use the declared billing currency. Actuals and estimates remain separate. If collection failed, omit the file or provide an explicit envelope such as `{"schema_version":1,"source":"bigquery-billing-export","collected_at":"2025-02-03T00:00:00Z","status":"unavailable","reason":"Billing access denied"}`.

## Baseline comparison and known gaps

The comparison uses AWS prerequisites `0c46cbf3dc156a94674f7ea9859dfaa28297e360` and Azure prerequisites `032e55f05be5f5ce46f6b68473b619e4160cef83`.

| Capability | AWS baseline | Azure baseline | GCP report |
|---|---|---|---|
| Saved inventory, recorded public prices, JSON/CSV/TXT, incomplete subtotal, separate billed data | Supported | Supported | Supported |
| Live price/API collection, finalized invoice, complete deployment cost | Not provided by offline report | Not provided | Not provided |
| Inventory-derived quantities | EC2, disks, NAT, IPv4; variable usage is explicit | VM, disk, gateway, IPv4; variable usage is explicit | Boot-disk and Filestore capacity plus one VM public IPv4 when known; VM CPU/RAM, NAT and other usage need explicit quantities |
| SKU applicability | Exact supported product/attribute/unit bindings | Exact supported service/product/meter/unit bindings | Region, category, unit and SKU are checked against the response, but applicability to the particular machine, tier or resource must be verified by the operator |
| Tiered prices | Restricted first-tier Route 53 case | Restricted first-tier cases with declared scope | Restricted first-tier cases with declared complete upper-bound scope; no multi-tier allocation |
| Historical evidence | Effective-date checks on recorded prices | Effective-date checks on recorded prices | Recorded Catalog historical requests within one Pacific month, with full interval coverage and no observed change |
| Billing scope | Recorded Cost Explorer subtotal; not resource attribution | Recorded resource-group subtotal; not resource attribution | Project export, optional operator-asserted exact resource-ID matches plus unmatched charges |

AWS additionally emits detailed grouped rollups and more automatic hardware/network characteristics; GCP provides simpler groups and selected inventory details. Azure supports some tier-specific DNS/storage and its own Bastion gateway dimensions; GCP covers its own VM/Filestore/NAT/storage/DNS dimensions via explicit SKU bindings, not Azure service equivalence. GCP does not yet verify predefined machine-series-to-CPU/RAM SKUs or derive NAT gateway/VM-hour pricing and provider-specific zone/query units. That requires authoritative machine-type, network and SKU/tier mappings plus usage evidence; guessing from generic Catalog categories would risk a false estimate.

No network calls, automatic SKU discovery/classification, complete cost total, invoice reconciliation or automatic billing-resource-ID discovery are provided. NAT VM/address tiers, data transfer, storage and DNS costs are priced only with applicable operator-supplied SKU/usage bindings; logs, egress, licenses and other service charges are not individually modeled. Taxes, adjustments, discounts and committed-use effects appear only to the extent present in the supplied export. The listed differences prevent a claim of full cost parity.
