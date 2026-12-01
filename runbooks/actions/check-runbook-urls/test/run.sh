#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2016  # `a && pass || fail` is the reporting idiom; backticks are literal text
# Tests for check.sh (runbooks-0 4.3) against the fixtures, with the vendored CLI.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK="$HERE/../check.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
FAILED=0
pass() { echo "ok - $1"; }
fail() { echo "not ok - $1"; FAILED=1; }
run() { (cd "$HERE/fixtures" && env GITHUB_OUTPUT="$WORK/out" "$@" "$CHECK") > "$WORK/stdout" 2> "$WORK/stderr"; }

: > "$WORK/out"
if run CHECK_PATHS=annotated CHECK_SOURCE=node-demo; then
  grep -qF 'runbook_url: 1 rules in 1 file, no problems' "$WORK/stdout" && grep -qx 'problems=0' "$WORK/out" \
    && pass "annotated rules pass" || fail "annotated output"
else fail "annotated rules should pass"; fi

: > "$WORK/out"
if run CHECK_PATHS=stale CHECK_SOURCE=node-demo CHECK_ANNOTATION_ROOT=ops/; then fail "stale rules should fail"; else
  grep -qF '::error file=ops/stale/grafana/provisioning/alerting/alerts.yaml,line=8,title=alert-has-runbook-url::rule "availability-drop": label runbook_source is missing' "$WORK/stdout" \
    && grep -qF 'title=alert-has-runbook-url::rule "availability-drop": runbook_url is "https://github.com/' "$WORK/stdout" \
    && grep -qx 'problems=3' "$WORK/out" \
    && grep -qF 'run `agrippa-runbook annotate --source node-demo`' "$WORK/stderr" \
    && pass "stale rules: one annotation per problem, step fails" || { cat "$WORK/stdout" "$WORK/stderr"; fail "stale annotations"; }
fi

: > "$WORK/out"
if run CHECK_PATHS=annotated CHECK_SOURCE=other-service; then fail "a foreign source key should fail"; else
  grep -qx 'problems=2' "$WORK/out" && pass "rules annotated for another source fail" || fail "foreign source"
fi

if run CHECK_PATHS=annotated; then fail "no runbook.yaml and no source should fail"; else
  grep -qF 'pass --source <key>' "$WORK/stderr" && pass "no source key: usage error" || fail "no source message"
fi

exit "$FAILED"
