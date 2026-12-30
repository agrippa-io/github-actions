#!/usr/bin/env bash
# Preflight for a release: for each @agrippa-io library, report whether the repo
# variable NPM_TRUSTED_PUBLISHING is true and whether npm has a trusted publisher
# for its release workflow (release.yml of its own repo unless
# trusted-publishers.txt or the argument says otherwise). Exits 1 and names the libraries that are not ready (fix them
# with setup-trusted-publishing.sh), 2 on bad usage.
#
#   npm/scripts/check-trusted-publishing.sh node-events node-http
#   npm/scripts/check-trusted-publishing.sh deploy-kit        # looked up in trusted-publishers.txt
#   npm/scripts/check-trusted-publishing.sh pkg=repo:file.yml # a package another repo or workflow publishes
#   npm/scripts/check-trusted-publishing.sh        # every packages/* library of the workspace,
#                                                  # then every line of trusted-publishers.txt
#
# Read-only. Needs `gh` and npm >= 11.15 signed in (`npm login`). `npm trust
# list` asks for 2FA (EOTP) when nobody is there to answer, and refuses a token
# that skips 2FA outright (E403 "You may not perform that action with these
# credentials"). The latest version then stands in as proof: npm records who published it, and a version from npm's
# GitHub Actions OIDC user can only come from a trusted publisher ("proven").
# Without that proof, or when the check cannot be answered for another reason (no
# network, not signed in), it shows as "unchecked", not "missing", and is named
# apart: run `npm trust list` yourself with a one-time password, or sign in
# with a token that skips 2FA. Unchecked counts as not ready (exit 1).
# Overrides for tests: NPM_CMD, GH_CMD (words), WORKSPACE (default: three dirs up
# from github-actions/npm/scripts), TRUSTED_PUBLISHERS_FILE.
set -uo pipefail

SCOPE='@agrippa-io'
ORG='agrippa-io'
WORKFLOW='release.yml'
VAR='NPM_TRUSTED_PUBLISHING'
OIDC_USER='npm-oidc-no-reply@github.com'
read -r -a NPM <<<"${NPM_CMD:-npx --yes npm@^11.15.0}"
read -r -a GH <<<"${GH_CMD:-gh}"
WORKSPACE="${WORKSPACE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}"
# shellcheck source=npm/scripts/trusted-publishing-lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/trusted-publishing-lib.sh"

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
  while IFS= read -r line; do [ -n "$line" ] && libs+=("${line%%=*}"); done < <(tp_map_lines)
fi
[ ${#libs[@]} -gt 0 ] || { echo "no libraries to check" >&2; exit 2; }

not_ready=()
unchecked=()
printf '%-28s %-10s %s\n' LIBRARY VARIABLE PUBLISHER
for spec in "${libs[@]}"; do
  tp_resolve "$spec" || { echo "bad argument: $spec (want <package> or <package>=<repo>[:<workflow file>])" >&2; exit 2; }
  lib="$TP_PKG"
  val="$("${GH[@]}" variable get "$VAR" --repo "$ORG/$TP_REPO" 2>/dev/null || true)"
  [ "$val" = "true" ] && var=set || var=missing
  out="$("${NPM[@]}" trust list "$SCOPE/$lib" 2>&1)"; rc=$?
  if [ $rc -eq 0 ] && printf '%s' "$out" | grep -q "$TP_REPO" && printf '%s' "$out" | grep -qF "$TP_WORKFLOW"; then pub=registered
  elif [ $rc -eq 0 ]; then pub=missing
  elif printf '%s' "$out" | grep -qiE 'EOTP|one-time pass|otp|E403.*may not perform that action|may not perform that action with these credentials'; then
    if "${NPM[@]}" view "$SCOPE/$lib@latest" _npmUser 2>/dev/null | grep -qF "<$OIDC_USER>"; then pub=proven; else pub=unchecked; fi
  elif printf '%s' "$out" | grep -qiE 'E404|not found'; then pub=missing
  else pub=unchecked; fi
  printf '%-28s %-10s %s\n' "$lib" "$var" "$pub"
  if [ "$pub" = unchecked ]; then unchecked+=("$lib")
  elif [ "$var" != set ] || { [ "$pub" != registered ] && [ "$pub" != proven ]; }; then not_ready+=("$lib"); fi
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
