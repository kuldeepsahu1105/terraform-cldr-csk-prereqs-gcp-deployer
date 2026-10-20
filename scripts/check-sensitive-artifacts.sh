#!/usr/bin/env bash
set -euo pipefail

tracked_bundle="$(git ls-files '*-gcp-credentials.json')"
if [[ -n "${tracked_bundle}" ]]; then
  printf 'ERROR: sensitive GCP credential bundle is tracked: %s\n' "${tracked_bundle}" >&2
  exit 1
fi

if git grep -n --fixed-string -- '-----BEGIN PRIVATE KEY-----' -- . \
  ':(exclude)scripts/check-sensitive-artifacts.sh'; then
  printf 'ERROR: private key material appears in a tracked file.\n' >&2
  exit 1
fi

printf 'Sensitive artifact check passed.\n'
