#!/usr/bin/env bash
set -euo pipefail

PROJECT_ID=""
BASE_DOMAIN=""
PREFIX="ccf"
TARGET=""
PUBLIC_ZONE=""
PRIVATE_ZONE=""
TTL="300"
APPLY="false"
CUSTOM_RECORDS="false"
RECORDS=(
  app
  api
  hub
  grafana
  prometheus
  eks-proxy
  tekton
  agent
  storybook
)

log() { printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Usage: sync-records.sh --project PROJECT --base-domain DOMAIN --target FQDN [options]

Synchronize CCF CNAME records in matching public and private Cloud DNS zones.
The default action is a dry run; pass --apply only after reviewing the plan.

Required:
  --project PROJECT       GCP project containing the Cloud DNS zones
  --base-domain DOMAIN    Exact DNS name of both zones
  --target FQDN            Load-balancer DNS target for each CNAME

Options:
  --prefix LABEL          Deployment label (default: ccf)
  --public-zone NAME      Explicit public managed-zone name
  --private-zone NAME     Explicit private managed-zone name
  --record LABEL          Add a record label; first use replaces the default list
  --ttl SECONDS           TTL for created/updated records (default: 300)
  --dry-run               Preview without writing (default)
  --apply                 Apply reviewed changes
  -h, --help              Show this help

Requires gcloud CLI and jq. Existing records of another type are never deleted.
EOF
}

need_value() {
  [[ $# -ge 2 && -n "$2" ]] || die "$1 requires a value."
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --project)
      need_value "$1" "${2:-}"
      PROJECT_ID="$2"
      shift 2
      ;;
    --base-domain)
      need_value "$1" "${2:-}"
      BASE_DOMAIN="$2"
      shift 2
      ;;
    --target)
      need_value "$1" "${2:-}"
      TARGET="$2"
      shift 2
      ;;
    --prefix)
      need_value "$1" "${2:-}"
      PREFIX="$2"
      shift 2
      ;;
    --public-zone)
      need_value "$1" "${2:-}"
      PUBLIC_ZONE="$2"
      shift 2
      ;;
    --private-zone)
      need_value "$1" "${2:-}"
      PRIVATE_ZONE="$2"
      shift 2
      ;;
    --record)
      need_value "$1" "${2:-}"
      if [[ "$CUSTOM_RECORDS" == "false" ]]; then
        RECORDS=()
        CUSTOM_RECORDS="true"
      fi
      RECORDS+=("$2")
      shift 2
      ;;
    --ttl)
      need_value "$1" "${2:-}"
      TTL="$2"
      shift 2
      ;;
    --dry-run)
      APPLY="false"
      shift
      ;;
    --apply)
      APPLY="true"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "Unknown option: $1 (try --help)"
      ;;
  esac
done

[[ -n "$PROJECT_ID" ]] || die "--project is required."
[[ -n "$BASE_DOMAIN" ]] || die "--base-domain is required."
[[ -n "$TARGET" ]] || die "--target is required."
[[ "$PREFIX" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] || die "prefix must be a lowercase DNS label."
[[ "$TTL" =~ ^[0-9]+$ ]] && (( TTL > 0 )) || die "ttl must be a positive whole number."

BASE_DOMAIN="${BASE_DOMAIN%.}"
TARGET="${TARGET%.}"
[[ "$BASE_DOMAIN" =~ ^([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?\.)+[A-Za-z]{2,}$ ]] || die "base-domain must be a valid DNS name."
[[ "$TARGET" =~ ^([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?\.)+[A-Za-z]{2,}$ ]] || die "target must be a fully qualified DNS name, not an IP address."
(( ${#BASE_DOMAIN} <= 253 && ${#TARGET} <= 253 )) || die "base-domain and target must not exceed 253 characters."
(( ${#RECORDS[@]} > 0 )) || die "At least one --record label is required."

for label in "${RECORDS[@]}"; do
  [[ "$label" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] || die "record labels must be lowercase DNS labels: $label"
  (( ${#label} <= 63 )) || die "record labels must not exceed 63 characters: $label"
done

command -v gcloud >/dev/null 2>&1 || die "'gcloud' is required but not installed."
command -v jq >/dev/null 2>&1 || die "'jq' is required but not installed."

BASE_DOMAIN=$(printf '%s' "$BASE_DOMAIN" | tr '[:upper:]' '[:lower:]')
TARGET=$(printf '%s' "$TARGET" | tr '[:upper:]' '[:lower:]')
CLUSTER_DOMAIN="${PREFIX}.${BASE_DOMAIN}"
FQDNS=()
for label in "${RECORDS[@]}"; do
  fqdn="${label}.${CLUSTER_DOMAIN}"
  (( ${#fqdn} <= 253 )) || die "record name exceeds 253 characters: $fqdn"
  [[ "$TARGET" != "$fqdn" ]] || die "target cannot point a record back to itself: $fqdn"
  for existing_fqdn in "${FQDNS[@]}"; do
    [[ "$existing_fqdn" != "$fqdn" ]] || die "duplicate record label: $label"
  done
  FQDNS+=("$fqdn")
done

lookup_zone() {
  local visibility="$1"
  local configured_zone="$2"
  local zones matches count zone

  if [[ -n "$configured_zone" ]]; then
    zones=$(gcloud dns managed-zones describe "$configured_zone" \
      --project="$PROJECT_ID" --format=json) || die "Could not read managed zone $configured_zone."
    [[ "$(jq -r '.dnsName // empty' <<<"$zones")" == "${BASE_DOMAIN}." ]] \
      || die "Managed zone $configured_zone does not exactly match ${BASE_DOMAIN}."
    [[ "$(jq -r '.visibility // empty' <<<"$zones")" == "$visibility" ]] \
      || die "Managed zone $configured_zone is not $visibility."
    printf '%s' "$configured_zone"
    return
  fi

  zones=$(gcloud dns managed-zones list --project="$PROJECT_ID" --format=json) \
    || die "Could not list Cloud DNS zones in project $PROJECT_ID."
  matches=$(jq -c --arg domain "${BASE_DOMAIN}." --arg visibility "$visibility" \
    '[.[] | select(.dnsName == $domain and .visibility == $visibility) | .name]' <<<"$zones")
  count=$(jq 'length' <<<"$matches")
  [[ "$count" -eq 1 ]] || die "Expected one $visibility zone for ${BASE_DOMAIN}; found $count. Pass --${visibility}-zone explicitly."
  zone=$(jq -r '.[0]' <<<"$matches")
  printf '%s' "$zone"
}

PUBLIC_ZONE=$(lookup_zone public "$PUBLIC_ZONE")
PRIVATE_ZONE=$(lookup_zone private "$PRIVATE_ZONE")
[[ "$PUBLIC_ZONE" != "$PRIVATE_ZONE" ]] || die "Public and private zones must be distinct managed zones."

ACTIVE_ZONE=""
abort_active_transaction() {
  if [[ -n "$ACTIVE_ZONE" ]]; then
    gcloud dns record-sets transaction abort \
      --project="$PROJECT_ID" --zone="$ACTIVE_ZONE" >/dev/null 2>&1 \
      || printf 'WARNING: could not abort pending Cloud DNS transaction for %s.\n' "$ACTIVE_ZONE" >&2
  fi
}
trap abort_active_transaction EXIT

load_zone_records() {
  local zone="$1"
  ZONE_RECORDS=$(gcloud dns record-sets list \
    --project="$PROJECT_ID" --zone="$zone" --format=json) \
    || die "Could not list records for managed zone $zone."
}

inspect_record() {
  local zone_label="$1"
  local fqdn="$2"
  local records count type current_target
  records=$(jq -c --arg name "${fqdn}." '[.[] | select(.name == $name)]' <<<"$ZONE_RECORDS")
  count=$(jq 'length' <<<"$records")

  if [[ "$count" -eq 0 ]]; then
    log "  [CREATE] ($zone_label) ${fqdn} CNAME -> ${TARGET} (TTL ${TTL})"
    return 1
  fi

  [[ "$count" -eq 1 ]] || die "Found multiple record sets for ${fqdn} in $zone_label zone."
  type=$(jq -r '.[0].type // empty' <<<"$records")
  [[ "$type" == "CNAME" ]] || die "Refusing to replace ${fqdn} $type record in $zone_label zone; remove or migrate it explicitly."
  [[ "$(jq '.[0].rrdatas | length' <<<"$records")" -eq 1 ]] || die "Expected exactly one CNAME target for ${fqdn} in $zone_label zone."

  current_target=$(jq -r '.[0].rrdatas[0] | sub("\\.$"; "") | ascii_downcase' <<<"$records")
  if [[ "$current_target" == "$TARGET" ]]; then
    log "  [SKIP]   ($zone_label) ${fqdn} already CNAME -> ${TARGET}"
    return 0
  fi

  log "  [UPDATE] ($zone_label) ${fqdn} CNAME=${current_target} -> ${TARGET}"
  return 2
}

preflight_zone() {
  local zone="$1"
  local label="$2"
  local fqdn result
  load_zone_records "$zone"
  for fqdn in "${FQDNS[@]}"; do
    if inspect_record "$label" "$fqdn"; then
      result=0
    else
      result=$?
    fi
    if [[ "$result" -eq 1 || "$result" -eq 2 ]]; then
      ((CHANGE_COUNT += 1))
    fi
  done
}

apply_zone() {
  local zone="$1"
  local label="$2"
  local fqdn records count type old_ttl old_target result started="false"

  load_zone_records "$zone"
  for fqdn in "${FQDNS[@]}"; do
    if inspect_record "$label" "$fqdn"; then
      result=0
    else
      result=$?
    fi
    [[ "$result" -eq 0 ]] && continue

    if [[ "$started" == "false" ]]; then
      gcloud dns record-sets transaction start --project="$PROJECT_ID" --zone="$zone" \
        || die "Could not start Cloud DNS transaction for $zone."
      ACTIVE_ZONE="$zone"
      started="true"
    fi

    records=$(jq -c --arg name "${fqdn}." '[.[] | select(.name == $name)]' <<<"$ZONE_RECORDS")
    count=$(jq 'length' <<<"$records")
    if [[ "$count" -eq 1 ]]; then
      type=$(jq -r '.[0].type' <<<"$records")
      [[ "$type" == "CNAME" ]] || die "Refusing to replace ${fqdn} $type record in $label zone."
      old_ttl=$(jq -r '.[0].ttl' <<<"$records")
      old_target=$(jq -r '.[0].rrdatas[0]' <<<"$records")
      gcloud dns record-sets transaction remove "$old_target" \
        --name="${fqdn}." --type=CNAME --ttl="$old_ttl" \
        --project="$PROJECT_ID" --zone="$zone" \
        || die "Could not stage removal of the existing CNAME for ${fqdn}."
    fi
    gcloud dns record-sets transaction add "${TARGET}." \
      --name="${fqdn}." --type=CNAME --ttl="$TTL" \
      --project="$PROJECT_ID" --zone="$zone" \
      || die "Could not stage the CNAME for ${fqdn}."
  done

  if [[ "$started" == "true" ]]; then
    gcloud dns record-sets transaction execute --project="$PROJECT_ID" --zone="$zone" \
      || die "Cloud DNS transaction failed for $zone."
    ACTIVE_ZONE=""
    log "Changes submitted for $label zone $zone."
  fi
}

CHANGE_COUNT=0
log "Preflighting private zone $PRIVATE_ZONE..."
preflight_zone "$PRIVATE_ZONE" private
log "Preflighting public zone $PUBLIC_ZONE..."
preflight_zone "$PUBLIC_ZONE" public

if [[ "$APPLY" != "true" ]]; then
  log "Dry run complete: $CHANGE_COUNT record change(s) planned; no changes submitted."
  exit 0
fi

log "Applying private zone changes..."
apply_zone "$PRIVATE_ZONE" private
log "Applying public zone changes..."
apply_zone "$PUBLIC_ZONE" public
log "DNS sync complete."
