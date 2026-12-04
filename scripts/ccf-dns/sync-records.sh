#!/usr/bin/env bash
set -euo pipefail

PROJECT_ID=""
BASE_DOMAIN=""
PREFIX="ccf"
TARGET=""
RECORD_TYPE="CNAME"
VISIBILITY="both"
ALLOW_UPDATE="false"
PUBLIC_ZONE=""
PRIVATE_ZONE=""
TTL="300"
APPLY="false"
CUSTOM_RECORDS="false"
INVENTORY=""
EXPLICIT_FQDNS=()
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
Usage: sync-records.sh --project PROJECT --base-domain ZONE --target VALUE [options]

Synchronize records in matching public and/or private Cloud DNS zones.
The default action is a dry run; pass --apply only after reviewing the plan.

Required:
  --project PROJECT       GCP project containing the Cloud DNS zones
  --base-domain DOMAIN    Exact DNS name of each selected zone (for Terraform:
                          <deployment-prefix>.<dns_base_domain>)
  --target VALUE          Observed target: DNS name for CNAME or IPv4 for A

Options:
  --prefix LABEL          CCF cluster label within the zone (default: ccf)
  --visibility MODE       public, private, or both (default: both)
  --type TYPE             CNAME or A (default: CNAME)
  --public-zone NAME      Explicit public managed-zone name
  --private-zone NAME     Explicit private managed-zone name
  --record LABEL          Add a record label; first use replaces the default list
  --fqdn NAME             Add an exact name within the zone; replaces defaults
  --inventory NAME        ccf, awc-core, or awc-data-services; cannot combine
                          with --record or --fqdn
  --allow-update          Allow replacing existing same-type records on apply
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
    --type)
      need_value "$1" "${2:-}"
      RECORD_TYPE="$2"
      shift 2
      ;;
    --visibility)
      need_value "$1" "${2:-}"
      VISIBILITY="$2"
      shift 2
      ;;
    --allow-update)
      ALLOW_UPDATE="true"
      shift
      ;;
    --inventory)
      need_value "$1" "${2:-}"
      INVENTORY="$2"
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
    --fqdn)
      need_value "$1" "${2:-}"
      if [[ "$CUSTOM_RECORDS" == "false" ]]; then
        RECORDS=()
        CUSTOM_RECORDS="true"
      fi
      EXPLICIT_FQDNS+=("$2")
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
[[ "$RECORD_TYPE" == "A" || "$RECORD_TYPE" == "CNAME" ]] || die "--type must be A or CNAME."
[[ "$VISIBILITY" == "both" || "$VISIBILITY" == "public" || "$VISIBILITY" == "private" ]] || die "--visibility must be public, private, or both."
[[ "$VISIBILITY" != "public" || -z "$PRIVATE_ZONE" ]] || die "--private-zone cannot be used with --visibility public."
[[ "$VISIBILITY" != "private" || -z "$PUBLIC_ZONE" ]] || die "--public-zone cannot be used with --visibility private."
[[ -z "$INVENTORY" || "$CUSTOM_RECORDS" == "false" ]] || die "--inventory cannot be combined with --record or --fqdn."
case "$INVENTORY" in
  ""|ccf) ;;
  awc-core) RECORDS=(console knox registry) ;;
  awc-data-services) RECORDS=() ;;
  *) die "--inventory must be ccf, awc-core, or awc-data-services." ;;
esac
[[ "$PREFIX" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] || die "prefix must be a lowercase DNS label."
(( ${#PREFIX} <= 63 )) || die "prefix must not exceed 63 characters."
[[ "$TTL" =~ ^[1-9][0-9]*$ ]] && (( ${#TTL} <= 10 )) && (( TTL <= 2147483647 )) || die "ttl must be a positive whole number no greater than 2147483647."

BASE_DOMAIN="${BASE_DOMAIN%.}"
TARGET="${TARGET%.}"
[[ "$BASE_DOMAIN" =~ ^([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?\.)+[A-Za-z]{2,}$ ]] || die "base-domain must be a valid DNS name."
if [[ "$RECORD_TYPE" == "CNAME" ]]; then
  [[ "$TARGET" =~ ^([A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?\.)+[A-Za-z]{2,}$ ]] || die "CNAME target must be a fully qualified DNS name, not an IP address."
else
  [[ "$TARGET" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "A target must be an IPv4 address."
  IFS=. read -r -a octets <<<"$TARGET"
  for octet in "${octets[@]}"; do
    [[ ${#octet} -le 3 && ( "$octet" == "0" || "$octet" != 0* ) ]] && (( 10#$octet <= 255 )) || die "A target must be a valid IPv4 address."
  done
fi
(( ${#BASE_DOMAIN} <= 253 && ${#TARGET} <= 253 )) || die "base-domain and target must not exceed 253 characters."
for dns_name in "$BASE_DOMAIN" "$TARGET"; do
  IFS=. read -r -a dns_labels <<<"$dns_name"
  for dns_label in "${dns_labels[@]}"; do
    (( ${#dns_label} <= 63 )) || die "DNS labels must not exceed 63 characters: $dns_name"
  done
done
(( ${#RECORDS[@]} + ${#EXPLICIT_FQDNS[@]} > 0 )) || [[ "$INVENTORY" == "awc-data-services" ]] || die "At least one record name is required."

if (( ${#RECORDS[@]} > 0 )); then
  for label in "${RECORDS[@]}"; do
    [[ "$label" =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] || die "record labels must be lowercase DNS labels: $label"
    (( ${#label} <= 63 )) || die "record labels must not exceed 63 characters: $label"
  done
fi

command -v gcloud >/dev/null 2>&1 || die "'gcloud' is required but not installed."
command -v jq >/dev/null 2>&1 || die "'jq' is required but not installed."

BASE_DOMAIN=$(printf '%s' "$BASE_DOMAIN" | tr '[:upper:]' '[:lower:]')
TARGET=$(printf '%s' "$TARGET" | tr '[:upper:]' '[:lower:]')
CLUSTER_DOMAIN="${PREFIX}.${BASE_DOMAIN}"
FQDNS=()
if [[ "$INVENTORY" == "awc-data-services" ]]; then
  for service in cai cde cdf; do
    [[ "$service" != "cdf" ]] || FQDNS+=("cdf.console-${PREFIX}-cdf.apps.${PREFIX}-cdf-cluster.${BASE_DOMAIN}")
    FQDNS+=(
      "console-${PREFIX}-${service}.apps.${PREFIX}-${service}-cluster.${BASE_DOMAIN}"
      "knox.${PREFIX}-${service}-cluster.${BASE_DOMAIN}"
      "vault-${PREFIX}-${service}.apps.${PREFIX}-${service}-cluster.${BASE_DOMAIN}"
    )
  done
  for service in cdv cdx; do
    FQDNS+=("${PREFIX}-${service}.${PREFIX}-${service}-cluster.${BASE_DOMAIN}" "knox.${PREFIX}-${service}-cluster.${BASE_DOMAIN}")
  done
  FQDNS+=(
    "${PREFIX}-cle-admin.${PREFIX}-cle-cluster.${BASE_DOMAIN}"
    "${PREFIX}-cle.${PREFIX}-cle-cluster.${BASE_DOMAIN}"
    "knox.${PREFIX}-cle-cluster.${BASE_DOMAIN}"
    "${PREFIX}-cos-s3.${PREFIX}-cos.${BASE_DOMAIN}"
    "knox.${PREFIX}-cos.${BASE_DOMAIN}"
    "${PREFIX}-csa-ssb-sse.${PREFIX}-csa-cluster.${BASE_DOMAIN}"
    "knox.${PREFIX}-csa-cluster.${BASE_DOMAIN}"
    "${PREFIX}-csm-kafka-0-broker.${PREFIX}-csm-cluster.${BASE_DOMAIN}"
    "${PREFIX}-csm-kafka-1-broker.${PREFIX}-csm-cluster.${BASE_DOMAIN}"
    "${PREFIX}-csm-kafka-2-broker.${PREFIX}-csm-cluster.${BASE_DOMAIN}"
    "${PREFIX}-csm-kafka.${PREFIX}-csm-cluster.${BASE_DOMAIN}"
    "${PREFIX}-csm-surveyor.${PREFIX}-csm-cluster.${BASE_DOMAIN}"
    "knox.${PREFIX}-csm-cluster.${BASE_DOMAIN}"
    "${PREFIX}-cwo-airflow-api-server.${PREFIX}-cwo-cluster.${BASE_DOMAIN}"
    "knox.${PREFIX}-cwo-cluster.${BASE_DOMAIN}"
  )
fi
if (( ${#RECORDS[@]} > 0 )); then
  for label in "${RECORDS[@]}"; do
    FQDNS+=("${label}.${CLUSTER_DOMAIN}")
  done
fi
if (( ${#EXPLICIT_FQDNS[@]} > 0 )); then
  for fqdn in "${EXPLICIT_FQDNS[@]}"; do
    fqdn=$(printf '%s' "${fqdn%.}" | tr '[:upper:]' '[:lower:]')
    FQDNS+=("$fqdn")
  done
fi
checked_fqdns=()
for fqdn in "${FQDNS[@]}"; do
  [[ "$fqdn" =~ ^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z0-9]([a-z0-9-]*[a-z0-9])?$ ]] || die "invalid record name: $fqdn"
  [[ "$fqdn" == *".${BASE_DOMAIN}" ]] || die "record must be strictly within ${BASE_DOMAIN}: $fqdn"
  (( ${#fqdn} <= 253 )) || die "record name exceeds 253 characters: $fqdn"
  [[ "$RECORD_TYPE" != "CNAME" || "$TARGET" != "$fqdn" ]] || die "target cannot point a record back to itself: $fqdn"
  IFS=. read -r -a dns_labels <<<"$fqdn"
  for dns_label in "${dns_labels[@]}"; do
    (( ${#dns_label} <= 63 )) || die "record label exceeds 63 characters: $fqdn"
  done
  if (( ${#checked_fqdns[@]} > 0 )); then
    for existing_fqdn in "${checked_fqdns[@]}"; do
      [[ "$existing_fqdn" != "$fqdn" ]] || die "duplicate record name: $fqdn"
    done
  fi
  checked_fqdns+=("$fqdn")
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

if [[ "$VISIBILITY" != "private" ]]; then
  PUBLIC_ZONE=$(lookup_zone public "$PUBLIC_ZONE")
fi
if [[ "$VISIBILITY" != "public" ]]; then
  PRIVATE_ZONE=$(lookup_zone private "$PRIVATE_ZONE")
fi
[[ "$VISIBILITY" != "both" || "$PUBLIC_ZONE" != "$PRIVATE_ZONE" ]] || die "Public and private zones must be distinct managed zones."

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
  local records all_records count type current_target current_ttl
  all_records=$(jq -c --arg name "${fqdn}." '[.[] | select((.name | ascii_downcase) == $name)]' <<<"$ZONE_RECORDS")
  if [[ "$RECORD_TYPE" == "CNAME" ]]; then
    records="$all_records"
  else
    [[ "$(jq '[.[] | select(.type == "CNAME")] | length' <<<"$all_records")" -eq 0 ]] \
      || die "Refusing to replace ${fqdn} CNAME record in $zone_label zone; remove or migrate it explicitly."
    records=$(jq -c --arg type "$RECORD_TYPE" '[.[] | select(.type == $type)]' <<<"$all_records")
  fi
  count=$(jq 'length' <<<"$records")

  if [[ "$count" -eq 0 ]]; then
    log "  [CREATE] ($zone_label) ${fqdn} ${RECORD_TYPE} -> ${TARGET} (TTL ${TTL})"
    return 1
  fi

  [[ "$count" -eq 1 ]] || die "Found multiple record sets for ${fqdn} in $zone_label zone."
  type=$(jq -r '.[0].type // empty' <<<"$records")
  [[ "$type" == "$RECORD_TYPE" ]] || die "Refusing to replace ${fqdn} $type record in $zone_label zone; remove or migrate it explicitly."
  [[ "$(jq '.[0].rrdatas | length' <<<"$records")" -eq 1 ]] || die "Expected exactly one ${RECORD_TYPE} target for ${fqdn} in $zone_label zone."

  current_target=$(jq -r '.[0].rrdatas[0] | sub("\\.$"; "") | ascii_downcase' <<<"$records")
  current_ttl=$(jq -r '.[0].ttl' <<<"$records")
  if [[ "$current_target" == "$TARGET" && "$current_ttl" == "$TTL" ]]; then
    log "  [SKIP]   ($zone_label) ${fqdn} already ${RECORD_TYPE} -> ${TARGET} (TTL ${TTL})"
    return 0
  fi

  log "  [UPDATE] ($zone_label) ${fqdn} ${RECORD_TYPE}=${current_target} (TTL ${current_ttl}) -> ${TARGET} (TTL ${TTL})"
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
    if [[ "$result" -eq 2 ]]; then
      ((UPDATE_COUNT += 1))
    fi
  done
}

apply_zone() {
  local zone="$1"
  local label="$2"
  local fqdn records count type old_ttl old_target result target_data started="false"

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

    records=$(jq -c --arg name "${fqdn}." --arg type "$RECORD_TYPE" \
      '[.[] | select((.name | ascii_downcase) == $name and .type == $type)]' <<<"$ZONE_RECORDS")
    count=$(jq 'length' <<<"$records")
    if [[ "$count" -eq 1 ]]; then
      type=$(jq -r '.[0].type' <<<"$records")
      [[ "$type" == "$RECORD_TYPE" ]] || die "Refusing to replace ${fqdn} $type record in $label zone."
      [[ "$ALLOW_UPDATE" == "true" ]] || die "Refusing to update existing ${fqdn}; pass --allow-update after reviewing ownership."
      old_ttl=$(jq -r '.[0].ttl' <<<"$records")
      old_target=$(jq -r '.[0].rrdatas[0]' <<<"$records")
      gcloud dns record-sets transaction remove "$old_target" \
        --name="${fqdn}." --type="$RECORD_TYPE" --ttl="$old_ttl" \
        --project="$PROJECT_ID" --zone="$zone" \
        || die "Could not stage removal of the existing ${RECORD_TYPE} for ${fqdn}."
    fi
    target_data="$TARGET"
    [[ "$RECORD_TYPE" != "CNAME" ]] || target_data="${TARGET}."
    gcloud dns record-sets transaction add "$target_data" \
      --name="${fqdn}." --type="$RECORD_TYPE" --ttl="$TTL" \
      --project="$PROJECT_ID" --zone="$zone" \
      || die "Could not stage the ${RECORD_TYPE} for ${fqdn}."
  done

  if [[ "$started" == "true" ]]; then
    gcloud dns record-sets transaction execute --project="$PROJECT_ID" --zone="$zone" \
      || die "Cloud DNS transaction failed for $zone."
    ACTIVE_ZONE=""
    log "Changes submitted for $label zone $zone."
  fi
}

CHANGE_COUNT=0
UPDATE_COUNT=0
if [[ "$VISIBILITY" != "public" ]]; then
  log "Preflighting private zone $PRIVATE_ZONE..."
  preflight_zone "$PRIVATE_ZONE" private
fi
if [[ "$VISIBILITY" != "private" ]]; then
  log "Preflighting public zone $PUBLIC_ZONE..."
  preflight_zone "$PUBLIC_ZONE" public
fi

if [[ "$APPLY" != "true" ]]; then
  log "Dry run complete: $CHANGE_COUNT record change(s) planned; no changes submitted."
  exit 0
fi

[[ "$UPDATE_COUNT" -eq 0 || "$ALLOW_UPDATE" == "true" ]] || die "Existing same-type records require --allow-update after reviewing ownership."
if [[ "$VISIBILITY" != "public" ]]; then
  log "Applying private zone changes..."
  apply_zone "$PRIVATE_ZONE" private
fi
if [[ "$VISIBILITY" != "private" ]]; then
  log "Applying public zone changes..."
  apply_zone "$PUBLIC_ZONE" public
fi
log "DNS sync complete."
