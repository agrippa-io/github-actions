#!/usr/bin/env bash
# Refresh (or check) the vendored agrippa-scorecard CLI bundle (repo-scorecard-1 3.1).
#
# The audit lives in @agrippa-io/repo-audit; the package ships its CLI as one
# bundled file with no runtime dependencies (dist/agrippa-scorecard.cjs, 1.3).
# The action vendors that file so a run needs no npm install and no registry
# access. CLI_SOURCE records the package version it came from.
#
#   build-cli.sh <version>   fetch @agrippa-io/repo-audit@<version> and update the bundle and CLI_SOURCE
#   build-cli.sh --latest    the same for the newest published version
#   build-cli.sh --check     online: fail when the bundle is not the published CLI_SOURCE version,
#                            or when a newer version has been published (the bundle is stale)
#   build-cli.sh --verify    offline (CI): the bundle's sha256 and banner match CLI_SOURCE
#
# Fetching needs read access to the @agrippa-io scope (npm login or NODE_AUTH_TOKEN).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOURCE_FILE="$HERE/CLI_SOURCE"
BUNDLE="$HERE/agrippa-scorecard.cjs"
PACKAGE=@agrippa-io/repo-audit
IN_PACKAGE=package/dist/agrippa-scorecard.cjs

die() { echo "build-cli: $*" >&2; exit 1; }
field() { sed -n "s/^$1=//p" "$SOURCE_FILE"; }
sha() { shasum -a 256 "$1" | cut -d' ' -f1; }

if [ "${1:-}" = --verify ]; then
  [ -f "$SOURCE_FILE" ] && [ -f "$BUNDLE" ] || die "CLI_SOURCE or agrippa-scorecard.cjs is missing"
  [ "$(sha "$BUNDLE")" = "$(field sha256)" ] \
    || die "agrippa-scorecard.cjs does not match CLI_SOURCE's sha256: refresh it with build-cli.sh <version>, never edit it"
  head -3 "$BUNDLE" | grep -qF "$(field package)@$(field version)" \
    || die "agrippa-scorecard.cjs banner does not name $(field package)@$(field version)"
  echo "build-cli: agrippa-scorecard.cjs matches CLI_SOURCE ($(field package)@$(field version))"
  exit 0
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fetch() { # <version> -> $TMP/<version>.cjs
  local version="$1"
  ( cd "$TMP" && npm pack "$PACKAGE@$version" --silent --ignore-scripts > pack.out 2> pack.err ) \
    || { cat "$TMP/pack.err" >&2; die "could not fetch $PACKAGE@$version"; }
  tar -xzf "$TMP/$(tail -1 "$TMP/pack.out")" -C "$TMP" "$IN_PACKAGE" || die "$PACKAGE@$version has no dist/agrippa-scorecard.cjs"
  mv "$TMP/$IN_PACKAGE" "$TMP/$version.cjs"
}
latest() { npm view "$PACKAGE" version 2> "$TMP/view.err" || { cat "$TMP/view.err" >&2; die "could not read the latest $PACKAGE version"; }; }

if [ "${1:-}" = --check ]; then
  [ -f "$SOURCE_FILE" ] || die "no CLI_SOURCE to check"
  have="$(field version)"
  fetch "$have"
  cmp -s "$TMP/$have.cjs" "$BUNDLE" || die "agrippa-scorecard.cjs differs from $PACKAGE@$have"
  new="$(latest)"
  [ "$new" = "$have" ] || die "agrippa-scorecard.cjs is stale: $PACKAGE@$new is published, the bundle is $have. Run build-cli.sh --latest"
  echo "build-cli: agrippa-scorecard.cjs is $PACKAGE@$have, the latest"
  exit 0
fi

VERSION="${1:-}"
[ -n "$VERSION" ] || die "usage: build-cli.sh <version> | --latest | --check | --verify"
[ "$VERSION" != --latest ] || VERSION="$(latest)"
fetch "$VERSION"
cp "$TMP/$VERSION.cjs" "$BUNDLE"
head -3 "$BUNDLE" | grep -qF "$PACKAGE@$VERSION" \
  || die "the bundle's first lines do not name $PACKAGE@$VERSION: the package's build must put that banner on the bundle"
cat > "$SOURCE_FILE" <<EOF
package=$PACKAGE
version=$VERSION
sha256=$(sha "$BUNDLE")
EOF
echo "build-cli: agrippa-scorecard.cjs refreshed from $PACKAGE@$VERSION"
