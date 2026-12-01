#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SYNC_SCRIPT="$ROOT/scripts/ccf-dns/sync-records.sh"
TEMP_DIR=$(mktemp -d)
GCLOUD_LOG="$TEMP_DIR/gcloud.log"

cleanup() {
  rm -f "$TEMP_DIR/gcloud" "$TEMP_DIR/gcloud.log" "$TEMP_DIR/output"
  rmdir "$TEMP_DIR"
}
trap cleanup EXIT

cat >"$TEMP_DIR/gcloud" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
args="$*"
case "$args" in
  "dns managed-zones list "*)
    printf '[{"name":"public-zone","dnsName":"example.com.","visibility":"public"},{"name":"private-zone","dnsName":"example.com.","visibility":"private"}]\n'
    ;;
  "dns record-sets list "*)
    case "${GCLOUD_STATE:-empty}" in
      conflict)
        printf '[{"name":"app.ccf.example.com.","type":"A","ttl":300,"rrdatas":["192.0.2.1"]}]\n'
        ;;
      same)
        printf '[{"name":"app.ccf.example.com.","type":"CNAME","ttl":300,"rrdatas":["lb.example.net."]}]\n'
        ;;
      old)
        printf '[{"name":"app.ccf.example.com.","type":"CNAME","ttl":120,"rrdatas":["old.example.net."]}]\n'
        ;;
      *)
        printf '[]\n'
        ;;
    esac
    ;;
  *)
    printf '%s\n' "$args" >>"$GCLOUD_LOG"
    ;;
esac
MOCK
chmod +x "$TEMP_DIR/gcloud"
export GCLOUD_LOG

output=$(PATH="$TEMP_DIR:$PATH" "$SYNC_SCRIPT" \
  --project example-project --base-domain EXAMPLE.COM \
  --target LB.EXAMPLE.NET --record app)
grep -q 'Dry run complete: 2 record change(s) planned' <<<"$output"
[[ ! -s "$GCLOUD_LOG" ]]

if GCLOUD_STATE=conflict PATH="$TEMP_DIR:$PATH" "$SYNC_SCRIPT" \
  --project example-project --base-domain example.com \
  --target lb.example.net --record app >"$TEMP_DIR/output" 2>&1; then
  printf 'Expected a conflicting A record to block DNS changes.\n' >&2
  exit 1
fi
grep -q 'Refusing to replace app.ccf.example.com A record' "$TEMP_DIR/output"
[[ ! -s "$GCLOUD_LOG" ]]

output=$(GCLOUD_STATE=same PATH="$TEMP_DIR:$PATH" "$SYNC_SCRIPT" \
  --project example-project --base-domain example.com \
  --target lb.example.net --record app)
grep -q 'Dry run complete: 0 record change(s) planned' <<<"$output"
[[ ! -s "$GCLOUD_LOG" ]]

output=$(GCLOUD_STATE=old PATH="$TEMP_DIR:$PATH" "$SYNC_SCRIPT" \
  --project example-project --base-domain example.com \
  --target lb.example.net --record app)
grep -q 'Dry run complete: 2 record change(s) planned' <<<"$output"
grep -q 'CNAME=old.example.net -> lb.example.net' <<<"$output"

GCLOUD_STATE=old PATH="$TEMP_DIR:$PATH" "$SYNC_SCRIPT" \
  --project example-project --base-domain example.com \
  --target lb.example.net --record app --apply >/dev/null
[[ $(grep -c 'transaction remove' "$GCLOUD_LOG") -eq 2 ]]
[[ $(grep -c 'transaction execute' "$GCLOUD_LOG") -eq 2 ]]

: >"$GCLOUD_LOG"
PATH="$TEMP_DIR:$PATH" "$SYNC_SCRIPT" \
  --project example-project --base-domain example.com \
  --target lb.example.net --record app --apply >/dev/null
[[ $(grep -c 'transaction execute' "$GCLOUD_LOG") -eq 2 ]]
[[ $(grep -c 'transaction add' "$GCLOUD_LOG") -eq 2 ]]

printf 'Cloud DNS sync tests passed.\n'
