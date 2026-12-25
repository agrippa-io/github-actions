#!/usr/bin/env bash
# Preflight for a release: for each @agrippa-io library, report whether the repo
# variable NPM_TRUSTED_PUBLISHING is true and whether npm has a trusted publisher
# for release.yml. Exits 1 and names the libraries that are not ready (fix them
# with setup-trusted-publishing.sh), 2 on bad usage.
#
#   npm/scripts/check-trusted-publishing.sh node-events node-http
#   npm/scripts/check-trusted-publishing.sh        # every packages/* library of the workspace
#
# Read-only. Needs `gh` and npm >= 11.15 signed in (`npm login`). `npm trust
# list` can ask for 2FA (EOTP); a check that cannot be answered (2FA, no
# network, not signed in) shows as "unchecked", not "missing", and is named
# apart: run `npm trust list` yourself with a one-time password, or sign in
# with a token that skips 2FA. Unchecked counts as not ready (exit 1).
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
unchecked=()
printf '%-28s %-10s %s\n' LIBRARY VARIABLE PUBLISHER
for lib in "${libs[@]}"; do
  val="$("${GH[@]}" variable get "$VAR" --repo "$ORG/$lib" 2>/dev/null || true)"
  [ "$val" = "true" ] && var=set || var=missing
  out="$("${NPM[@]}" trust list "$SCOPE/$lib" 2>&1)"; rc=$?
  if [ $rc -eq 0 ] && printf '%s' "$out" | grep -q "$WORKFLOW"; then pub=registered
  elif [ $rc -eq 0 ]; then pub=missing
  elif printf '%s' "$out" | grep -qiE 'EOTP|one-time pass|otp'; then pub=unchecked
  elif printf '%s' "$out" | grep -qiE 'E404|not found'; then pub=missing
  else pub=unchecked; fi
  printf '%-28s %-10s %s\n' "$lib" "$var" "$pub"
  if [ "$pub" = unchecked ]; then unchecked+=("$lib")
  elif [ "$var" != set ] || [ "$pub" != registered ]; then not_ready+=("$lib"); fi
done

if [ ${#unchecked[@]} -gt 0 ]; then
  echo "Could not check (npm asked for 2FA or failed): ${unchecked[*]}" >&2
fi
if [ ${#not_ready[@]} -gt 0 ]; then
  echo "Not ready: ${not_ready[*]}" >&2
  echo "Fix: npm/scripts/setup-trusted-publishing.sh ${not_ready[*]}" >&2
fi
[ ${#not_ready[@]} -eq 0 ] && [ ${#unchecked[@]} -eq 0 ] || exit 1
echo "All ${#libs[@]} ready"
