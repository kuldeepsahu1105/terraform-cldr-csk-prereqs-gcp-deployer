#!/usr/bin/env bash
# make man [TOPIC=name|all] — man-style reader for docs/MANUAL.md.
set -euo pipefail

manual="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/docs/MANUAL.md"
topic="${1:-}"
topics="$(sed -n 's/^## //p' "${manual}")"

render() {
  awk -v want="$1" -v bold="$2" -v reset="$3" '
    /^## / { name = substr($0, 4); on = (want == "all" || name == want)
             if (on) printf "\n%s%s%s\n", bold, toupper(name), reset
             next }
    !on { next }
    /^[A-Z][A-Z ()]+$/ || /^[A-Z][A-Z ]+ \(.*\)$/ { printf "%s%s%s\n", bold, $0, reset; next }
    { print }
  ' "${manual}"
}

bold="" reset=""
if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
  bold=$'\033[1m' reset=$'\033[0m'
fi

if [[ -z "${topic}" ]]; then
  printf '%sUSAGE%s\n    make man TOPIC=<topic>   one topic\n    make man TOPIC=all       whole manual\n\n%sTOPICS%s\n' \
    "${bold}" "${reset}" "${bold}" "${reset}"
  printf '%s\n' "${topics}" | sed 's/^/    /'
elif [[ "${topic}" != "all" ]] && ! grep -qxF -- "${topic}" <<<"${topics}"; then
  printf 'Unknown topic: %s\nTopics: %s all\n' "${topic}" "$(tr '\n' ' ' <<<"${topics}")" >&2
  exit 1
elif [[ "${topic}" == "all" && -t 1 ]] && command -v less >/dev/null 2>&1; then
  render all "${bold}" "${reset}" | less -FRX
else
  render "${topic}" "${bold}" "${reset}"
fi
