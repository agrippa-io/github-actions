#!/usr/bin/env bash
# Let the release workflow of each @agrippa-io library publish to npm with no
# approval: registers agrippa-io/<repo> + release.yml as a trusted publisher of
# @agrippa-io/<repo> (direct publish and staging), then sets the repo variable
# NPM_TRUSTED_PUBLISHING=true so npm-publish-latest uses it. A package that
# another repo or workflow file publishes (deploy-kit, the sdk-node-* packages)
# is listed in trusted-publishers.txt, or named as <package>=<repo>[:<file>].
#
#   npm/scripts/setup-trusted-publishing.sh node-events node-http ...
#   npm/scripts/setup-trusted-publishing.sh deploy-kit sdk-node-service-ai   # looked up in trusted-publishers.txt
#   npm/scripts/setup-trusted-publishing.sh pkg=repo:file.yml                # another repo or workflow file
#   DRY_RUN=1 npm/scripts/setup-trusted-publishing.sh node-events
#
# Run it yourself, signed in with `npm login`: npm asks for 2FA on the first
# package; pick "skip 2FA for the next 5 minutes" there to cover the rest.
# npm drops a new trusted publisher that has no successful publish within two
# days, so name only the libraries about to be released.
set -euo pipefail

SCOPE='@agrippa-io'
ORG='agrippa-io'
WORKFLOW='release.yml'
NPM=(npx --yes npm@^11.15.0)

# shellcheck source=npm/scripts/trusted-publishing-lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/trusted-publishing-lib.sh"

[ $# -gt 0 ] || { echo "usage: $0 <library | package=repo[:workflow file]>..." >&2; exit 2; }
for spec in "$@"; do
  tp_resolve "$spec" || { echo "bad argument: $spec (want <package> or <package>=<repo>[:<workflow file>])" >&2; exit 2; }
done
"${NPM[@]}" whoami >/dev/null || { echo "Sign in first: npm login" >&2; exit 1; }

failed=()
for spec in "$@"; do
  tp_resolve "$spec"
  lib="$TP_PKG"
  echo "== $SCOPE/$lib  ($ORG/$TP_REPO, $TP_WORKFLOW)"
  args=(trust github "$SCOPE/$lib" --repo "$ORG/$TP_REPO" --file "$TP_WORKFLOW" --allow-publish --allow-stage-publish --yes)
  if [ -n "${DRY_RUN:-}" ]; then
    "${NPM[@]}" "${args[@]}" --dry-run || failed+=("$lib")
    continue
  fi
  out="$(mktemp)"
  if "${NPM[@]}" "${args[@]}" 2>&1 | tee "$out"; then ok=1; else ok=0; fi
  # npm answers 409 when the publisher is already registered: that is set up.
  if [ "$ok" = 0 ] && grep -qiE '409|already exists|conflict' "$out"; then
    echo "already registered: treating $lib as set up"; ok=1
  fi
  rm -f "$out"
  if [ "$ok" = 1 ]; then
    gh variable set NPM_TRUSTED_PUBLISHING --repo "$ORG/$TP_REPO" --body true || failed+=("$lib")
  else
    failed+=("$lib")
  fi
  sleep 2
done

[ ${#failed[@]} -eq 0 ] || { echo "Not set up: ${failed[*]}" >&2; exit 1; }
