#!/usr/bin/env bash
# Preflight for a release: for each @agrippa-io library, report whether the repo
# variable NPM_TRUSTED_PUBLISHING is true and whether npm has a trusted publisher
# for release.yml. Exits 1 and names the libraries that are not ready (fix them
# with setup-trusted-publishing.sh), 2 on bad usage.
#
#   npm/scripts/check-trusted-publishing.sh node-events node-http
#   npm/scripts/check-trusted-publishing.sh        # every packages/* library of the workspace
#
# Read-only. Needs `gh` and npm >= 11.15 signed in (`npm login`). A check that
# cannot be answered (no network, not signed in) counts as not ready.
# Overrides for tests: NPM_CMD, GH_CMD (words), WORKSPACE (default: three dirs up
# from github-actions/npm/scripts).
set -uo pipefail

SCOPE='@agrippa-io'
ORG='agrippa-io'
WORKFLOW='release.yml'
VAR='NPM_TRUSTED_PUBLISHING'
read -r -a NPM <<<"${NPM_CMD:-npx --yes npm@^11.15.0}"
read -r -a GH <<<"${GH_CMD:-gh}"
WORKSPACE="${WORKSPACE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}"

libs=("$@")
if [ ${#libs[@]} -eq 0 ]; then
  for pj in "$WORKSPACE"/packages/*/package.json; do
    [ -f "$pj" ] || continue
    d="$(dirname "$pj")"
    grep -q "\"name\": *\"$SCOPE/" "$pj" || continue
    grep -q '"private": *true' "$pj" && continue
    [ -f "$d/.github/workflows/$WORKFLOW" ] || continue
    libs+=("$(basename "$d")")
  done
fi
[ ${#libs[@]} -gt 0 ] || { echo "no libraries to check" >&2; exit 2; }

not_ready=()
printf '%-28s %-10s %s\n' LIBRARY VARIABLE PUBLISHER
for lib in "${libs[@]}"; do
  val="$("${GH[@]}" variable get "$VAR" --repo "$ORG/$lib" 2>/dev/null || true)"
  [ "$val" = "true" ] && var=set || var=missing
  if "${NPM[@]}" trust list "$SCOPE/$lib" 2>/dev/null | grep -q "$WORKFLOW"; then pub=registered; else pub=missing; fi
  printf '%-28s %-10s %s\n' "$lib" "$var" "$pub"
  if [ "$var" != set ] || [ "$pub" != registered ]; then not_ready+=("$lib"); fi
done

if [ ${#not_ready[@]} -gt 0 ]; then
  echo "Not ready: ${not_ready[*]}" >&2
  echo "Fix: npm/scripts/setup-trusted-publishing.sh ${not_ready[*]}" >&2
  exit 1
fi
echo "All ${#libs[@]} ready"
