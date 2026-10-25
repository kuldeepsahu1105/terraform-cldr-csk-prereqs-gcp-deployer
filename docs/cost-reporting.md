# Opt-in GCP infrastructure cost reports

`scripts/cost_report.py` (Python 3.11+, standard library only) writes tabular
TXT, CSV, and versioned JSON. It does not run Terraform, discover credentials,
query billing, provision resources, or run during apply/destroy. Existing
`generated/<prefix>-cost-assumptions.md`, Terraform outputs, and Make targets
are unchanged. The new reports are a separate, explicit post-processing step.

**ESTIMATE** means supplied inventory quantities multiplied by operator usage
assumptions and prices from an identified Google Cloud Catalog API snapshot.
It does not mean live prices, a quote, a prediction of the invoice, or actual
consumption. **BILLED** means observed `cost` plus signed `credits[].amount`
from a single standard/detailed BigQuery billing export snapshot. It does not
mean payment received or an invoice total. Never add these two sections.

## Offline demonstration

From the repository root:

```bash
make test-cost
make cost-example
cat generated/example-cost-report.txt
```

`examples/cost/{inventory,config,catalog,billing}.json` are **synthetic test
fixtures, NOT recorded GCP prices or billing**. They deliberately produce a
USD 6.0 priced estimate subtotal, an unavailable complete estimate total
(memory/egress are missing), and a separate USD 3.75 billed net cost. The
known-meter coverage is 2/4, or 50%, not 50% of expected spend. Never use their
SKU IDs, rates, quantities, or dates for a real environment.

## Exact local input and output paths

The default operator directory `cost-inputs/` and output directory `generated/`
are gitignored. Protect them as billing/inventory information can be sensitive.
Do not put credentials, tokens, or service-account keys in any cost input.

| Path | Origin / editing boundary |
|---|---|
| `terraform.tfvars` | Existing infrastructure configuration. Edit only for an intentional infrastructure change, not to adjust report assumptions. |
| `cost-inputs/terraform-show.json` | Existing approved plan/state exported with `terraform show -json`. May contain secrets. Never commit or publish. |
| `cost-inputs/inventory.json` | Sanitized `cost-inventory` output, or normalized authenticated inventory export. Review against original provider inventory. |
| `cost-inputs/config.json` | Operator-edited period, scope, usage assumptions, and exact SKU bindings. |
| `cost-inputs/catalog.json` | Provider Catalog API snapshot envelope; retain raw `skus` objects, effective times, regions, units, tiers, and currencies. Do not invent/edit rates. |
| `cost-inputs/billing.json` | Provider billing export snapshot envelope; retain raw nested billing rows, including credits. Not joined/unnested costs. |
| `generated/<prefix>-cost-report.{txt,json,csv}` | New report artifacts. Never hand-edit them; regenerate with identical inputs. |

```bash
mkdir -p cost-inputs
chmod 700 cost-inputs
# Use a previously approved, locally saved plan. This show command is local;
# do NOT run plan/apply/refresh or pull remote state just to generate a report.
umask 077
terraform show -json EXISTING_APPROVED_PLAN.tfplan > cost-inputs/terraform-show.json
make cost-inventory TF_COST_SOURCE='approved-plan identifier or SHA256' \
  TF_COST_CAPTURED_AT='2026-10-25T12:00:00Z'
cp -i examples/cost/config.json cost-inputs/config.json
chmod 600 cost-inputs/config.json
vi cost-inputs/inventory.json
vi cost-inputs/config.json
```

Replace the example capture timestamp with the **actual capture time**.
For an already captured Terraform state JSON, use it directly as
`TF_COST_JSON=cost-inputs/terraform-show.json`; the adapter detects `values`
(deployed) versus `planned_values` (planned). `terraform show -json` can reveal
sensitive values even when Terraform normally marks them sensitive. The adapter
projects only cost-related fields; it never copies outputs, metadata, keys,
local file content, or arbitrary state attributes into the report. Protect and
remove the original capture under your retention policy.

In `vi`, press `i` to edit, then `Esc`, `:wq`, Enter to save; `Esc`, `:q!`,
Enter discards edits. Do not edit existing Terraform-managed generated files.

### Input checklist before a real report

- [ ] Replace **every** synthetic project, resource ID, source, SKU, timestamp,
  label, and assumption in `cost-inputs/config.json`; remove obsolete meter
  entries. Do not copy demonstration prices into a production catalog.
- [ ] Verify `schema_version=1`, inventory `basis=planned` or `deployed`,
  `source`, and `retrieved_at`. Resource IDs must start with
  `gcp/PROJECT/REGION/`; use the stable provider resource identifier after that.
  Shared resources occur **once**, with their owning project and actual region.
- [ ] Review all components in `cost-inputs/inventory.json`. The Terraform
  adapter counts each VM, regional NAT, bucket, and DNS zone independently;
  boot disk capacity comes from the plan/state (20 GiB for this module).
  Unknown quantities remain `null`. A normalized provider inventory must use
  the same envelope/resource/component structure as the fixture, with the
  authenticated export source/time and actual quantities, not example sizing.
- [ ] Check machine type against an authorized, previously exported Compute
  Engine machine-type record. CPU and RAM have **separate** component bindings;
  `units_per_quantity` explicitly supplies vCPU/GiB per inventoried instance.
  The reporter does not guess machine shapes, bundled/shared-core pricing,
  licensing, Spot/CUD/SUD treatment, or whether CPU alone covers a whole VM.
- [ ] Review physical `count` independently of billable usage. A Terraform
  instance/NAT/zone record has count 1. A normalized homogeneous node group can
  have a larger positive integer count, with component quantities representing
  **group totals**, not per-node quantities. Instance-unit CPU/RAM component
  quantities must equal that count.
- [ ] Populate `resource.specs` only from evidence: `role`, `machine_type`,
  `vcpu`, `ram_gib`, `disk_type`, `disk_gib`, `disk_iops`, and
  `disk_throughput_mibps` are **per-node** specifications. Add source/time or
  machine-type record provenance alongside them. Unknown specifications stay
  null; a machine-type name is not evidence of CPU/RAM, and disk capacity alone
  does not establish IOPS/throughput. The Terraform adapter preserves known
  type/capacity, identifies this module's bastion role, and leaves CPU/RAM and
  unavailable performance parameters null.
- [ ] Set `currency` (one uppercase ISO code), `price_at` (not after snapshot
  retrieval), and explicit decimal-string `estimate_hours`; VM uptime is not
  automatically disk lifetime. Disk monthly capacity must use its own period
  fraction, not VM running hours. Month duration is not assumed to be 730 hours.
- [ ] For every expected component, provide one or more unique `meters` with
  `id`, `resource_id`, `component`, exact full `sku` name, `input_unit`,
  `units_per_quantity`, `time_basis=hour|period`, and a specific `assumption`.
  Unknown usage is an unbound meter, **not a zero**. Explicit zero usage is
  allowed only when it is a justified known-zero assumption.
- [ ] Match SKU region, service/resource family, consumption model, units,
  currency, and effective time using the original provider export. Exact SKU
  binding is an operator responsibility; descriptions are not fuzzy-matched.
- [ ] Include all NAT workloads and automatic external IPs, network data,
  flow/NAT logs, provisioned disk time, versioned/retained storage bytes,
  operations/retrieval/egress, DNS queries, and shared costs. Do not delete
  unknown components just to obtain a complete total.
- [ ] For tiered prices, supply `estimate_calendar_month=YYYY-MM` and
  `tier_scope={"level":"PROJECT"|"ACCOUNT","id":"...","complete":true}` on each
  meter. This attests that **all usage in that SKU's entire provider scope and
  calendar month** is represented, including resources outside this deployer.
  Without that evidence do not claim a tier-complete estimate.
- [ ] Set independent `actual_period.start/end` (RFC3339, inclusive/exclusive)
  and `actual_scope.project_ids/labels`. Check that labels really exist on the
  billing rows. This is project/label attribution, not Terraform attribution.
- [ ] Verify billing export coverage, extraction source/table/query/snapshot,
  `retrieved_at`, and `complete` attestation. `complete=true` means complete
  **for this exported snapshot**, not that Google has finalized all charges.

## Provider pricing semantics and acquisition

The catalog file is an envelope around real `services.skus.list` responses:

```json
{
  "schema_version": 1,
  "source": "Catalog API endpoint, currency and extraction request identifier",
  "retrieved_at": "2026-10-25T12:00:00Z",
  "skus": []
}
```

Collect all pages and retain SKU `name`, `serviceRegions`, and `pricingInfo`
unchanged in `skus`. An empty list means no available prices; a nonempty
`nextPageToken`, duplicate SKU, or ambiguous effective version is an error.
Combine disjoint service SKU pages in a single snapshot only when their
retrieval provenance/currency are known; never concatenate overlapping pages.

To wrap an existing authenticated export offline, use
`vi cost-inputs/catalog.json` to set only the envelope metadata and paste the
original `skus` array, then `chmod 600 cost-inputs/catalog.json`. Do not edit
the provider's rates, units, regions, currency, or effective timestamps.

The reporter selects the newest `effectiveTime <= price_at`, not an arbitrary
first version. Catalog prices are not account-negotiated prices. It computes
`Money.units + Money.nanos / 1e9`. Input usage may use the exact `usageUnit`
or `baseUnit`; base usage is divided by `baseUnitConversionFactor`. It does not
equate decimal GB with GiB, or seconds with hours without the provider factor.
`displayQuantity` is **display-only**, not a price denominator.

For each binding:

```text
input usage = inventory component quantity * units_per_quantity
              * estimate_hours (only if time_basis is "hour")
pricing usage = input usage / baseUnitConversionFactor (only for baseUnit input)
```

Tier thresholds are in `usageUnit`, not base units. An omitted initial zero
tier is implicit free usage. All matching meters are pooled once per full SKU,
aggregation scope, currency, and price version before progressive tiers are
applied. Costs appear as **pool rows listing contributing resources/meters**;
there is no arbitrary per-resource allocation of free tiers. Only single-month
PROJECT/ACCOUNT aggregation is supported. Daily/multi-interval/unknown
aggregation, unknown quantities in a tier scope, conflicting account scopes,
malformed prices, region/unit/currency mismatches are errors. More complicated
NAT caps, capacity reservations, region-pair egress, and account contracts
require operator-reviewed explicit usage/SKU modeling or must remain unavailable.

An optional, **explicitly live**, read-only catalog adapter is available:

```bash
# Optional operator action ONLY: obtain a short-lived token through your approved
# mechanism and place it in GCP_BILLING_ACCESS_TOKEN without echoing/logging it.
# Replace SERVICE_ID with the verified provider service ID. No ADC discovery.
python3 scripts/cost_report.py fetch-catalog --allow-live \
  --service services/SERVICE_ID --currency USD \
  --token-env GCP_BILLING_ACCESS_TOKEN --output cost-inputs/catalog.json
unset GCP_BILLING_ACCESS_TOKEN
```

This uses paginated HTTPS GETs only to the fixed Cloud Billing Catalog API,
refuses redirects, and fails explicitly on permission/quota/transport/provider
errors. It does not call account/list-projects APIs. No live call is made by
`report`, `inventory`, tests, Terraform, or Make defaults. Inventory/billing
live adapters are intentionally absent: inventory spans multiple services and
BigQuery reads can incur query charges. Use approved authenticated exports.

Provider references, checked against the public REST schema:
[Catalog API](https://cloud.google.com/billing/docs/reference/rest/v1/services.skus/list),
[pricing expressions and tiers](https://cloud.google.com/billing/docs/reference/rest/v1/services.skus#PricingExpression),
[public discovery schema](https://cloudbilling.googleapis.com/$discovery/rest?version=v1).

## Billed costs: one raw export snapshot, not an estimate

`cost-inputs/billing.json` wraps the JSON array produced by an authorized
BigQuery standard/detailed billing export extraction:

```json
{
  "schema_version": 1,
  "source": "project.dataset.gcp_billing_export_v1_ACCOUNT; query/snapshot identifier",
  "retrieved_at": "2026-10-25T12:00:00Z",
  "coverage_period": {"start": "2026-10-01T00:00:00Z", "end": "2026-10-25T00:00:00Z"},
  "scope": {"project_ids": ["REPLACE_PROJECT"], "labels": {}},
  "complete": false,
  "rows": []
}
```

Replace `rows` with **raw provider rows**, not SQL-aggregated costs or an
unnested credits/labels join. Required row fields are `billing_account_id`,
`project.id`, `sku.id`, `usage_start_time`, `usage_end_time`, `export_time`,
`labels` (array, even if empty), `cost`, `currency`, `credits` (array, even if
empty), `cost_type`, and `invoice.month`. Retain `usage` and detailed
`resource.name/global_name` when available. Preserve negative adjustments and
all signed credit amounts. Missing cost/credits is an error, not zero.

An operator-reviewed extraction can select the original row as a struct
without UNNEST/JOIN. The **example SQL below is not executed by this tooling**;
running BigQuery queries is an authenticated operator action and can incur
charges. Use your approved export/snapshot workflow, protected output handling,
and maximum-bytes-billed limits:

```sql
SELECT t.*
FROM `REPLACE_PROJECT.REPLACE_DATASET.REPLACE_BILLING_TABLE` AS t
WHERE t.project.id IN ('REPLACE_PROJECT')
  AND t.usage_start_time < TIMESTAMP('2026-10-25T00:00:00Z')
  AND t.usage_end_time > TIMESTAMP('2026-10-01T00:00:00Z')
```

Extract to an approved JSON array and wrap it offline; there is no automatic
query, gcloud/bq invocation, token retrieval, or account inspection. Envelope
coverage/scope/complete fields are operator attestations, not conclusions
inferred from the first/last rows. Export scope can be broader than requested,
but not narrower. The reporter filters exact project IDs and label key/value
pairs, then selects rows fully contained in `[start,end)`. A row straddling a
requested boundary is rejected instead of prorating cost or silently dropping
it. Use export-aligned boundaries or a more precise upstream extraction.

Gross cost, credits, and net are separate decimals. Invoice month and
`cost_type` survive in rows; late adjustments are included by **usage period**
even if their invoice month differs. Tax/adjustment/rounding rows with matching
scope are included, but unlabelled account-wide taxes may be outside a labelled
scope. There is no estimate/actual or cross-currency sum.

Use `vi cost-inputs/billing.json` to set the envelope metadata/attestations
and paste the original exported row array, then
`chmod 600 cost-inputs/billing.json`. Never edit charges/credits or set
`complete=true` merely because the extraction command succeeded.

Only **one snapshot** is accepted: never concatenate queries, overlapping
period exports, old/new snapshots, account totals with project totals, or
resource totals with raw rows. Exact duplicates and duplicate charge identities
despite changed export times are errors. Detailed regular resource/SKU usage
interval overlaps are rejected. Standard export has no reliable unique charge
or resource ID: ambiguous duplicate-looking legitimate rows may also be
rejected; distinct overlapping project/SKU rows may be legitimate different
resources. The reporter cannot prove completeness or detect every upstream
overlap in standard data. Preserve one authoritative extraction and its
provenance; do not remove duplicate-looking charges automatically. If the
snapshot is ambiguous, leave actuals unavailable rather than fabricate a total.

`complete=false` gives an observed partial net subtotal but no complete total.
No export, no matching rows, or unavailable billing remains `null` /
`UNAVAILABLE`; an empty result is never treated as measured zero. Actual zero
cost/credit rows are supported. Export retrieval and latest selected
`export_time` are reported; late-arriving data, credits, and re-ratings can
change the next snapshot. This is not an invoice-finalization check.

See [standard export semantics and limitations](https://cloud.google.com/billing/docs/how-to/export-data-bigquery-tables/standard-usage).

## Generate and interpret real reports

```bash
make cost-report COST_CATALOG=cost-inputs/catalog.json \
  COST_BILLING=cost-inputs/billing.json \
  COST_OUTPUT_PREFIX=generated/MY_PREFIX-cost-report
# Without billing, BILLED stays unavailable; without catalog, prices stay unavailable:
make cost-report COST_OUTPUT_PREFIX=generated/MY_PREFIX-cost-report
```

The CLI equivalent is `python3 scripts/cost_report.py report --inventory
cost-inputs/inventory.json --config cost-inputs/config.json --catalog
cost-inputs/catalog.json --billing cost-inputs/billing.json --output-prefix
generated/MY_PREFIX-cost-report`.

All formats reconcile from one in-memory result. JSON `schema_version=1` has
`metadata/resources/estimates/actuals/coverage/warnings`; money, calculated
quantities, and percentages are decimal strings, unknown values are `null`.
Metadata includes capture sources/times, normalized-input SHA256 fingerprints,
hours, price date, currency, and inventory basis. Original integer inventory
quantities may remain integers. Calculation uses Python Decimal, not binary
floats: nonterminating unit conversions/per-node divisions use 60 significant
digits; accumulation uses 200-digit working precision so converted meter costs
and rollups reconcile without intermediate currency-cent or presentation
rounding. There is no FX conversion.

CSV uses `section` and `row_type` to distinguish `item`, `priced_subtotal`,
`subtotal`, `complete_total`, `exclusion`, and `context`. **Sum item rows only**,
not items plus summary rows. `detail` and context rows retain scope, freshness,
units/tiers, resource inputs/assumptions, and exclusions. Unknown numeric cells
are `UNAVAILABLE`, never blank zero. Text cells with spreadsheet formula
prefixes are apostrophe-escaped; numeric negative credits remain numbers.
TXT provides the same numeric table plus item/context detail.

`estimates.resource_breakdown` and `estimates.type_rollups` provide physical
inventory and scenario-month breakdowns, also rendered as `INFRASTRUCTURE`
CSV rows and a separate TXT table: role/type/count, evidenced vCPU/RAM per
node and totals, disk type/GiB/IOPS/throughput, runtime hours, scenario month,
per-node priced subtotal, group priced subtotal, and unavailable/complete
totals. Group keys include project, region, resource kind, role, type, and
all recorded per-node specifications; unlike types or disk sizes are not
collapsed. Missing metadata is displayed as `UNAVAILABLE`, not inferred.
For NAT/IP/LB/network resources, physical counts and kind remain separate from
SKU usage quantities and unit prices in the meter table. Their assumptions,
units, and rates are retained in item details; unsupported LB inventory from
Terraform stays explicitly unclassified until an authorized normalized export
supplies it.

For linear SKUs, resource-level meter details contain the unit price, usage,
per-node usage, and per-node/period cost. A month's costs use the configured
month **and explicit uptime/usage**; without a month they are a scenario-period
estimate, not falsely labelled monthly. Shared progressive tiers have no
invented per-node rate/allocation: their cost is assigned once to the matching
homogeneous type group, or to a separate `shared_tier_pool_not_allocated`
rollup when types differ. Resource/per-node amounts for those pools remain
null. Sum **type-rollup priced subtotals including shared pools** to reconcile
to the global priced subtotal. Physical counts sum only `type_group` rows,
not the shared pool rows whose counts are null. Resource, type-rollup, and
meter rows are different views of the same costs and must not be added together.

`estimates.priced_subtotal` sums only priced pools; `complete_total` is null
unless all declared meters are priced and no explicit exclusions exist.
Even a complete modeled total is **not all possible GCP spend**. Network,
IAM, API enablement, and similar resources are explicitly excluded as lacking
a direct recurring SKU; usage costs remain separate required components.
Reused resources read only as Terraform data are outside the managed inventory.
Downstream CSK/CCF/AWC workloads, negotiated discounts, taxes, shared-resource
allocation, and unlisted services are outside estimate coverage.

Malformed inputs/provider responses exit nonzero with `Cost report error`.
No report is written for calculation/validation errors; previous reports may
still exist and must not be mistaken for a new run. Files are individually
atomically replaced with mode `0600`; the three-file set is not a filesystem
transaction, so a disk/write failure requires regeneration of all three.
Input overwrite and symlink report outputs are refused.

The offline suite covers provider units/base conversion/display quantities,
progressive/implicit-free/shared tiers, Decimal arithmetic, formats,
missing/invalid prices and quantities, duplicates, billing periods/credits/
currencies/scope/freshness, CLI failures/permissions, mocked live pagination
and errors, and sanitized Terraform inventory. `make test` remains the existing
mocked Terraform suite and does not depend on cost inputs.
