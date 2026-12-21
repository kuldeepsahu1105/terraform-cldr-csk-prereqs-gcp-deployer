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
  --machine-types generated/machine-types.json \
  --machine-prices generated/machine-prices.json \
  --billing generated/billing.json \
  --output generated/cost-report
```

Alternatively use `make cost-report PREFIX=example INVENTORY=generated/inventory.json COST_CONFIG=generated/cost-config.json PRICES=generated/catalog.json MACHINE_TYPES=generated/machine-types.json MACHINE_PRICES=generated/machine-prices.json BILLING=generated/billing.json`. The default output base is `generated/<prefix>-cost-report-v1`; set `COST_REPORT_OUTPUT` to override it. Use `make test-cost-report` for focused offline tests.

Omit `--prices`, `--machine-types`, `--machine-prices` or `--billing` if unavailable; estimates or actuals without evidence are unavailable, not zero. Rerunning replaces the three report files atomically per file; an output may not overwrite an input. On failure existing files may be stale; consume reports only after a successful exit. Inspect the JSON for provenance and input hashes. Inventory exports only selected resource IDs, types, locations and relevant machine, disk or storage attributes, not arbitrary Terraform values. Coverage counts lines rather than spend; unmodeled resources do not become free. Group rollups repeat leaf amounts and must not be added to them. CSV cells that could be interpreted as spreadsheet formulas are prefixed with an apostrophe; JSON retains the original values.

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
| `google_compute_instance` | `cpu`, `memory`, `boot_disk`, `public_ipv4`, `instance` |
| `google_compute_address` | `unused_ipv4` |
| `google_filestore_instance` | `capacity` |
| `google_compute_router_nat` | `nat`, `data_processed`, `nat_public_ipv4` |
| `google_storage_bucket` | `storage`, `class_a_operations`, `class_b_operations` |
| `google_dns_managed_zone` | `zone`, `queries` |

These are labels for operator-supplied amounts, not automatic SKU classification. A binding can still be wrong even if its category, currency, region and unit match the recorded API response: independently verify machine family, disk or Filestore tier, network tier, usage, aggregation, and SKU applicability. An attached reserved IP belongs in the VM's `public_ipv4` binding, not as another address charge. An `unused_ipv4` binding requires deployed state with known empty address `users` and cannot be combined with any VM `public_ipv4` binding. A plan or unknown attachment state is not treated as unused; state may also be stale and needs independent verification.

As an alternative to an explicit `quantity`, specify `"quantity_from": "inventory_capacity"` for a VM `boot_disk` or Filestore `capacity` binding. For a `GiBy.h` SKU, known provisioned GiB is multiplied by period hours; for a `GiBy.mo` SKU, also set top-level `"monthly_hours": "730"` or another independently chosen positive conversion assumption, and the result is divided by that value. Both assume unchanged capacity throughout the period. A standalone compute disk in the inventory makes the boot-disk quantity unknown to avoid duplicate ownership; unknown capacity is not replaced with a default. For a VM `public_ipv4` binding to an hourly `h` SKU, `"quantity_from": "continuous_public_ipv4"` uses period hours only if exactly one access configuration is known. Each binding still requires an `assumption` describing the continuous-period assumption and independent SKU verification. Neither method establishes actual utilization or resource creation/deletion times.

For Cloud DNS, a `zone` binding to an applicable hourly `h` SKU may use `"quantity_from": "continuous_dns_zone"`, assuming that zone exists continuously for the estimate period. Both period boundaries must align to an hour. [DNS pricing](https://cloud.google.com/dns/pricing) aggregates zones and queries across the billing account and rounds partial zone hours; the existing first-tier scope proof still applies. Query counts and routing-policy query usage must be independently supplied.

### E2 shared-core bastion price table

The [Google general-purpose price table](https://cloud.google.com/products/compute/pricing/general-purpose#e2_shared-core_machine_types) publishes a USD on-demand hourly machine price, including CPU and memory, for `e2-micro`, `e2-small`, and this module's default `e2-medium`. To use it offline, manually record the exact selected region and price in a separate `--machine-prices` JSON file. It is an operator transcription of the public table, **not an API response or authenticated SKU**; the reporter cannot validate its authenticity, applicability or whether the price changed during the estimate period. Do not copy fixture rates. It is a projected subtotal, not a quote or billed amount.

```json
{
  "schema_version": 1,
  "source": "google-compute-price-table",
  "url": "https://cloud.google.com/products/compute/pricing/general-purpose",
  "currency": "USD",
  "collected_at": "2025-02-03T00:00:00Z",
  "records": [
    {"machine_type": "e2-medium", "region": "us-central1", "unit": "h",
     "model": "on_demand", "rate": "REPLACE_WITH_VERIFIED_HOURLY_USD"}
  ]
}
```

In the bindings, specify `"instance": {"price_source": "e2_shared_core_table", "unit": "h", "region": "us-central1", "as_of": "2025-02-03T00:00:00Z", "assumption": "Standard on-demand VM runs throughout the period"}`. Use the actual snapshot time and zone region. The machine name and region must match known inventory; spot or reservation-bound scheduling is unsupported. Unknown scheduling is an operator assumption, not evidence that the actual VM is on-demand. Quantity is elapsed hours, assuming the VM ran continuously. Rates are projected from the snapshot, including for historical periods. CPU and memory bindings for the same VM are forbidden alongside this bundled price. OS licenses, disks, IPs, spot pricing, discounts and committed-use effects are separate or unmodeled. The `instance` price has no Catalog SKU; non-USD currencies and other machine types remain unknown by this route.

### Public NAT

Google's [Public NAT pricing](https://cloud.google.com/nat/pricing) documents gateway-uptime, data-processing and external-address SKU IDs. As a limited alternative to specifying `sku` and `category`, use `"sku_match": "public_nat"` for a `google_compute_router_nat` dimension `nat`, `data_processed` or `nat_public_ipv4`. This selects only the corresponding documented SKU ID from the recorded complete Catalog response, and requires a known `PUBLIC` NAT type, matching known inventory region, the documented unit (`h` for uptime and IPs; `GiBy` for data), and all normal price, time and currency checks. These units are assumptions checked against the supplied response; a different or unavailable SKU/unit is not substituted.

For uptime, `"quantity_from": "nat_vm_hours"` and an integer `"nat_vm_count"` multiply period hours by the **operator-asserted constant number of VMs with NAT assignments**, not the number of VMs in Terraform. Counts of 32 or more remain unknown: Google's documented cap and its published table do not give consistent arithmetic at the boundary. For IPs, `"quantity_from": "nat_ip_hours"` uses the count of uniquely assigned `MANUAL_ONLY` regional IPs only if the addresses, project, region, empty drain list and empty NAT rules are known, and no other inventory gateway can have ambiguous or duplicate ownership. The operator must verify that the same assignments and eligibility persist through the estimate period. Rule-based, draining and automatic allocations are unknown; this repository uses `AUTO_ONLY`, whose [address count changes dynamically](https://cloud.google.com/nat/docs/ports-and-addresses). No `unused_ipv4` address binding may be combined with any NAT IP binding. Data processing requires an explicit GiB quantity. Egress and logging are additional, unmodeled charges.

Example fragment, using synthetic usage and the correct Terraform address from the inventory:

```json
"module.network.google_compute_router_nat.this[\"us-central1\"]": {
  "nat": {
    "sku_match": "public_nat", "unit": "h", "region": "us-central1",
    "quantity_from": "nat_vm_hours", "nat_vm_count": 2,
    "as_of": "2025-02-03T00:00:00Z",
    "assumption": "Two assigned VMs continuously throughout this estimate period"
  }
}
```

### Optional machine-type evidence

An optional `--machine-types` file contains recorded [Compute Engine `machineTypes.get`](https://cloud.google.com/compute/docs/reference/rest/v1/machineTypes/get) responses; the caller must have `compute.machineTypes.get` and an appropriate read scope. It is not fetched by this script. For each inventory VM, a response is matched only when the request's exact project, zone and machine type match the known Terraform values and the response's identity and self-link match that request. The JSON inventory then reports `machine_type_evidence` with guest vCPUs, the API's `memoryMb` value, its shared-core flag (or null if omitted), and collection time. An absent or mismatched inventory identity yields null. The response and request remain operator-supplied assertions, not authenticated evidence.

The envelope below illustrates the shape only; replace the entire response with an actual recorded response. Do not treat hardware fields as billable quantities or prices: in particular, Google's [shared-core machine types](https://cloud.google.com/compute/docs/machine-types#sharedcore) can burst and their guest vCPU count does not establish a CPU SKU or charge. CPU/RAM estimates still require an independently verified SKU and quantity.

```json
{
  "schema_version": 1,
  "source": "compute-machine-types",
  "collected_at": "2025-02-03T00:00:00Z",
  "records": [{
    "request": {"project": "PROJECT_ID", "zone": "us-central1-a", "machineType": "e2-medium"},
    "response": {
      "kind": "compute#machineType", "name": "e2-medium",
      "zone": "us-central1-a",
      "selfLink": "https://www.googleapis.com/compute/v1/projects/PROJECT_ID/zones/us-central1-a/machineTypes/e2-medium",
      "guestCpus": 2, "memoryMb": 4096, "isSharedCpu": true
    }
  }]
}
```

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
| Inventory-derived quantities | EC2, disks, NAT, IPv4; variable usage is explicit | VM, disk, gateway, IPv4; variable usage is explicit | E2 shared-core VM hours, DNS zone hours, boot-disk and Filestore capacity, one VM public IPv4, and restricted manual NAT IP hours under documented assumptions; NAT VM count is explicit |
| SKU applicability | Exact supported product/attribute/unit bindings | Exact supported service/product/meter/unit bindings | The documented Public NAT SKU subset can be matched; other applicability to the particular machine, tier or resource must be verified by the operator |
| Tiered prices | Restricted first-tier Route 53 case | Restricted first-tier cases with declared scope | Restricted first-tier cases with declared complete upper-bound scope; no multi-tier allocation |
| Historical evidence | Effective-date checks on recorded prices | Effective-date checks on recorded prices | Recorded Catalog historical requests within one Pacific month, with full interval coverage and no observed change |
| Billing scope | Recorded Cost Explorer subtotal; not resource attribution | Recorded resource-group subtotal; not resource attribution | Project export, optional operator-asserted exact resource-ID matches plus unmatched charges |

AWS additionally emits detailed grouped rollups and more automatic hardware/network characteristics; GCP provides simpler groups and selected inventory details, optionally including recorded machine-type hardware attributes. Azure supports some tier-specific DNS/storage and its own Bastion gateway dimensions; GCP covers its own VM/Filestore/NAT/storage/DNS dimensions via bindings, not Azure service equivalence. The E2 shared-core price table does not identify individual Catalog SKUs, and GCP does not verify other machine-series-to-CPU/RAM SKU applicability or derive billable VM CPU/RAM quantities. Hardware metadata alone does not establish these billing rules; authoritative SKU mappings and usage evidence are still required. Google Catalog calls without authorization returned HTTP 403 during development, so Catalog paths have not been verified against a live authenticated response.

No network calls, general automatic SKU discovery/classification, complete cost total, invoice reconciliation or automatic billing-resource-ID discovery are provided. Outside the documented Public NAT SKU subset, data transfer, storage and DNS costs require applicable operator-supplied SKU/usage bindings; logs, egress, licenses and other service charges are not individually modeled. Taxes, adjustments, discounts and committed-use effects appear only to the extent present in the supplied export. The listed differences prevent a claim of full cost parity.
