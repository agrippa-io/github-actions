#!/usr/bin/env bash
# Rebuild (or check) the vendored agrippa-runbook CLI bundle (runbooks-0 2.7).
#
# The lint rules and the publish payload live in node-service-runbooks
# (src/lib/runbookLint, src/cli/agrippaRunbook), shared with the service so the
# action and the server cannot drift. The action ships them as one esbuild
# bundle, agrippa-runbook.cjs, built from a pinned commit: no npm publish, no
# install at run time. CLI_SOURCE records where it came from.
#
#   build-cli.sh <commit> [repo-dir]   build from <commit> and update CLI_SOURCE
#   build-cli.sh --check [repo-dir]    rebuild CLI_SOURCE's commit, fail if the
#                                      vendored bundle differs
#   build-cli.sh --verify              offline (CI): the bundle's sha256 and
#                                      banner match CLI_SOURCE
#
# repo-dir: a local clone of agrippa-io/node-service-runbooks (default: a
# fresh clone with gh). A worktree of the commit is made inside a temp dir and
# installed with `npm ci` (needs access to the @agrippa-io scope).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_FILE="$HERE/CLI_SOURCE"
BUNDLE="$HERE/agrippa-runbook.cjs"
REPO=agrippa-io/node-service-runbooks
ESBUILD=esbuild@0.24.2

die() { echo "build-cli: $*" >&2; exit 1; }
field() { sed -n "s/^$1=//p" "$SOURCE_FILE"; }

if [ "${1:-}" = --verify ]; then
  [ -f "$SOURCE_FILE" ] && [ -f "$BUNDLE" ] || die "CLI_SOURCE or agrippa-runbook.cjs is missing"
  [ "$(shasum -a 256 "$BUNDLE" | cut -d' ' -f1)" = "$(field sha256)" ] \
    || die "agrippa-runbook.cjs does not match CLI_SOURCE's sha256: rebuild it with build-cli.sh <commit>, never edit it"
  sed -n 2p "$BUNDLE" | grep -qF "bundled from $(field repo)@$(field commit) " \
    || die "agrippa-runbook.cjs banner does not name $(field repo)@$(field commit)"
  echo "build-cli: agrippa-runbook.cjs matches CLI_SOURCE ($(field repo)@$(field commit))"
  exit 0
fi

CHECK=false
if [ "${1:-}" = --check ]; then
  CHECK=true
  [ -f "$SOURCE_FILE" ] || die "no CLI_SOURCE to check"
  COMMIT="$(field commit)"
  shift
else
  COMMIT="${1:-}"
  [ -n "$COMMIT" ] || die "usage: build-cli.sh <commit> [repo-dir] | --check [repo-dir]"
  shift
fi
REPO_DIR="${1:-}"

TMP="$(mktemp -d)"
cleanup() {
  if [ -n "$REPO_DIR" ] && [ -d "$TMP/src" ]; then git -C "$REPO_DIR" worktree remove --force "$TMP/src" > /dev/null 2>&1 || true; fi
  rm -rf "$TMP"
}
trap cleanup EXIT

if [ -z "$REPO_DIR" ]; then
  gh repo clone "$REPO" "$TMP/clone" -- --quiet
  REPO_DIR="$TMP/clone"
fi
git -C "$REPO_DIR" fetch --quiet origin
FULL="$(git -C "$REPO_DIR" rev-parse --verify "$COMMIT^{commit}")" || die "unknown commit $COMMIT"
git -C "$REPO_DIR" worktree add --quiet --detach "$TMP/src" "$FULL"

(
  cd "$TMP/src"
  npm ci --no-audit --no-fund --ignore-scripts > "$TMP/npm.log" 2>&1 || { cat "$TMP/npm.log" >&2; exit 1; }
  npx --yes "$ESBUILD" src/cli/agrippaRunbook/bin.ts --bundle --platform=node --target=node20 \
    --legal-comments=none --log-level=warning \
    "--banner:js=// agrippa-runbook, bundled from $REPO@$FULL by build-cli.sh. Do not edit; rebuild." \
    --outfile="$TMP/agrippa-runbook.cjs"
)

SHA256="$(shasum -a 256 "$TMP/agrippa-runbook.cjs" | cut -d' ' -f1)"

if [ "$CHECK" = true ]; then
  [ "$SHA256" = "$(field sha256)" ] || die "rebuilt bundle sha256 $SHA256 does not match CLI_SOURCE $(field sha256)"
  cmp -s "$TMP/agrippa-runbook.cjs" "$BUNDLE" || die "agrippa-runbook.cjs differs from a rebuild of $FULL"
  echo "build-cli: agrippa-runbook.cjs is a fresh build of $REPO@$FULL"
  exit 0
fi

cp "$TMP/agrippa-runbook.cjs" "$BUNDLE"
cat > "$SOURCE_FILE" <<EOF
repo=$REPO
commit=$FULL
esbuild=$ESBUILD
sha256=$SHA256
EOF
echo "build-cli: agrippa-runbook.cjs built from $REPO@$FULL (sha256 $SHA256)"
