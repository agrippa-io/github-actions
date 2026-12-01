#!/usr/bin/env bash
# check-runbook-urls (runbooks-0 4.3): `agrippa-runbook annotate --check` over
# CHECK_PATHS, one ::error annotation per problem, exit 1 when any rule lacks
# its generated runbook_url. Fix locally with `agrippa-runbook annotate`.
#
#   CHECK_PATHS            space-separated dirs / YAML files (default .)
#   CHECK_SOURCE           source key (default: runbook.yaml's key)
#   CHECK_ANNOTATION_ROOT  prefix for annotation paths (the working directory)
#   AGRIPPA_RUNBOOK        the CLI (default: the vendored bundle next door)
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLI="${AGRIPPA_RUNBOOK:-$HERE/../publish-runbook/agrippa-runbook.cjs}"
ROOT="${CHECK_ANNOTATION_ROOT:-.}"
ROOT="${ROOT%/}"

read -r -a TARGETS <<< "${CHECK_PATHS:-.}"
ARGS=(annotate --check)
if [ -n "${CHECK_SOURCE:-}" ]; then ARGS+=(--source "$CHECK_SOURCE"); fi
ARGS+=("${TARGETS[@]}")

set +e
OUT="$(node "$CLI" "${ARGS[@]}")"
CODE=$?
set -e

PROBLEMS=0
while IFS= read -r line; do
  # file:line  error  message  [alert-has-runbook-url]
  if [[ "$line" =~ ^([^[:space:]]+):([0-9]+)\ \ error\ \ (.*)\ \ \[alert-has-runbook-url\]$ ]]; then
    PROBLEMS=$((PROBLEMS + 1))
    file="${BASH_REMATCH[1]}"
    [ "$ROOT" = . ] || file="$ROOT/$file"
    echo "::error file=$file,line=${BASH_REMATCH[2]},title=alert-has-runbook-url::${BASH_REMATCH[3]}"
  else
    echo "$line"
  fi
done <<< "$OUT"

if [ -n "${GITHUB_OUTPUT:-}" ]; then echo "problems=$PROBLEMS" >> "$GITHUB_OUTPUT"; fi
if [ "$CODE" -ne 0 ]; then
  echo "check-runbook-urls: run \`agrippa-runbook annotate${CHECK_SOURCE:+ --source $CHECK_SOURCE}\` and commit the result" >&2
fi
exit "$CODE"
