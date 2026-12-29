#!/usr/bin/env bash
# Score card step (repo-scorecard-1 3.1): run the vendored agrippa-scorecard
# CLI on the checkout, write the job summary, and POST the card when a service
# url and a key are set. It never fails the job: every problem is a warning
# annotation and the script exits 0.
#
# env: SC_KIND SC_REPO SC_BRANCH SC_SHA [SC_SERVICE_URL SC_KEY SC_OUT_DIR
#      SC_CLI SC_TIMEOUT]; GITHUB_OUTPUT and GITHUB_STEP_SUMMARY when set.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLI="${SC_CLI:-$HERE/agrippa-scorecard.cjs}"
OUT_DIR="${SC_OUT_DIR:-${RUNNER_TEMP:-${TMPDIR:-/tmp}}/scorecard}"
FILE="$OUT_DIR/scorecard.json"
TIMEOUT="${SC_TIMEOUT:-20}"
BASE="${SC_SERVICE_URL:-}"; BASE="${BASE%/}"

out() { [ -z "${GITHUB_OUTPUT:-}" ] || echo "$1=$2" >> "$GITHUB_OUTPUT"; }
summary() { [ -z "${GITHUB_STEP_SUMMARY:-}" ] || printf '%s\n' "$1" >> "$GITHUB_STEP_SUMMARY"; }
warn() { echo "::warning title=score card::$1"; }

out outcome failed; out post skipped; out file ""
mkdir -p "$OUT_DIR"; rm -f "$FILE"

summary "## Score card: ${SC_REPO:-repository} @ ${SC_BRANCH:-?} (${SC_SHA:0:7})"

if [ -z "${SC_KIND:-}" ]; then
  warn "kind is empty; no score card"; summary "No score card: the kind (service, app or library) was not set."; exit 0
fi
if [ ! -f "$CLI" ]; then
  warn "CLI not found: $CLI"; summary "No score card: the scorecard CLI is missing."; exit 0
fi

log="$OUT_DIR/cli.log"
node "$CLI" --dir . --kind "$SC_KIND" --repo "${SC_REPO:-}" --branch "${SC_BRANCH:-}" --sha "${SC_SHA:-}" --out "$FILE" > "$log" 2>&1
code=$?
if [ "$code" != 0 ]; then
  warn "agrippa-scorecard exited $code; no score card"
  tail -20 "$log"
  summary "No score card: the scorecard CLI failed (exit $code)."
  rm -f "$FILE"; exit 0
fi
cat "$log"
if [ ! -s "$FILE" ] || ! jq -e . "$FILE" > /dev/null 2>&1; then
  warn "agrippa-scorecard wrote no valid scorecard.json"
  summary "No score card: the scorecard CLI wrote no valid file."
  rm -f "$FILE"; exit 0
fi
out outcome scored; out file "$FILE"

overall="$(jq -r '(.overall.score? // .overall.value? // .overall?) | select(type == "number")' "$FILE" 2>/dev/null)"
[ -z "$overall" ] || summary "Overall score: **$overall** (kind: $SC_KIND)"$'\n'
summary '```'; summary "$(cat "$log")"; summary '```'

# --- deliver --------------------------------------------------------------
if [ -z "$BASE" ] || [ -z "${SC_KEY:-}" ]; then
  echo "::notice title=score card::uploaded as an artifact only (no CI_SERVICE_URL or no key)"
  summary $'\n'"Uploaded as the artifact \`scorecard-${SC_SHA:-}\` only: no CI_SERVICE_URL or no ci:write key is set."
  exit 0
fi

health="$(curl -s -o /dev/null -w '%{http_code}' --max-time "$TIMEOUT" "$BASE/health" 2>/dev/null || true)"
[ "$health" != 000 ] || health=""
if [ "$health" != 200 ]; then
  warn "service not reachable (health answered ${health:-no response}); the score card is in the artifact only"
  summary $'\n'"The service did not answer /health (${health:-no response}); uploaded as an artifact only."
  exit 0
fi

status="$(curl -s -o "$OUT_DIR/response.json" -w '%{http_code}' --max-time "$TIMEOUT" -X POST "$BASE/v1/scorecards" \
  -H 'content-type: application/json' -H "authorization: Bearer $SC_KEY" --data-binary "@$FILE" 2>/dev/null || true)"
case "$status" in
  201) out post posted; summary $'\n'"Posted to the CI service (201, new)." ;;
  200) out post unchanged; summary $'\n'"Posted to the CI service (200, already recorded)." ;;
  *)
    out post failed
    warn "the service answered ${status:-no response} to POST /v1/scorecards; the score card is in the artifact only"
    head -c 500 "$OUT_DIR/response.json" 2>/dev/null; echo
    summary $'\n'"The CI service refused the post (${status:-no response}); the artifact still holds the score card."
    ;;
esac
exit 0
