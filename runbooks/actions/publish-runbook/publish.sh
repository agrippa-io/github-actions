#!/usr/bin/env bash
# publish-runbook: lint a repo's runbook.yaml and, on merge, publish it to
# node-service-runbooks (runbooks-0 2.7, D2: repo-authored, pushed from CI).
#
# Reads its inputs from the environment (the composite action maps them):
#   RUNBOOK_PATH        directory holding runbook.yaml, or the file (default .)
#   RUNBOOK_MODE        auto (default): lint on pull requests and other events,
#                       lint + publish on a push to develop / main;
#                       lint: lint only; publish: lint + publish
#   RUNBOOKS_API_URL    base URL of the Run Book API, e.g. https://api.<env>/runbooks/v1
#   RUNBOOKS_TOKEN      a client-credentials token with the runbooks:publish scope, or
#   RUNBOOKS_TOKEN_URL + RUNBOOKS_CLIENT_ID + RUNBOOKS_CLIENT_SECRET to fetch one
#   RUNBOOK_VERSION     version label (default <package.json version>+<short sha>)
#   RUNBOOK_SPACE_KEY   run book space for the first publish (default platform)
#   RUNBOOK_SPACE_ID    run book space id (instead of the key)
#   RUNBOOK_GIT_SHA     commit (default GITHUB_SHA)
#   RUNBOOK_EVENT       event name (default GITHUB_EVENT_NAME)
#   RUNBOOK_REF_NAME    branch (default GITHUB_REF_NAME)
#   RUNBOOK_DRY_RUN     true → lint, build the request, print it, send nothing
#   RUNBOOK_CLI         the agrippa-runbook CLI (default: the vendored bundle)
#   RUNBOOK_ANNOTATION_ROOT  prefix for annotation file paths: the working
#                       directory relative to the repo root (default .)
# Publishing with no API URL or no credentials is skipped with a notice and
# succeeds: the publishing OIDC client is set up per environment.
# Writes outcome, version, status, errors, warnings to $GITHUB_OUTPUT when set.
set -euo pipefail

die() { echo "::error::publish-runbook: $*" >&2; exit 1; }
out() { if [ -n "${GITHUB_OUTPUT:-}" ]; then echo "$1=$2" >> "$GITHUB_OUTPUT"; fi; }

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLI="${RUNBOOK_CLI:-$HERE/agrippa-runbook.cjs}"
TARGET="${RUNBOOK_PATH:-.}"
MODE="${RUNBOOK_MODE:-auto}"
EVENT="${RUNBOOK_EVENT:-${GITHUB_EVENT_NAME:-}}"
REF="${RUNBOOK_REF_NAME:-${GITHUB_REF_NAME:-}}"
SHA="${RUNBOOK_GIT_SHA:-${GITHUB_SHA:-}}"

command -v node > /dev/null || die "node is required (set the node-version input, or set up Node before this step)"
[ -f "$CLI" ] || die "agrippa-runbook CLI not found: $CLI"

if [ -d "$TARGET" ]; then MANIFEST="${TARGET%/}/runbook.yaml"; else MANIFEST="$TARGET"; fi
[ -f "$MANIFEST" ] || die "run book manifest not found: $MANIFEST"
ROOT="$(dirname "$MANIFEST")"

case "$MODE" in
  auto)
    if [ "$EVENT" = push ] && { [ "$REF" = develop ] || [ "$REF" = main ]; }; then PUBLISH=true; else PUBLISH=false; fi ;;
  lint) PUBLISH=false ;;
  publish) PUBLISH=true ;;
  *) die "mode must be auto, lint or publish, not $MODE" ;;
esac

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Annotations for issues in the shape of `agrippa-runbook lint --format json`
# (also the 422 details of the publish API): a procedure file and line when
# the finding is there, else runbook.yaml with the path into the manifest.
annotate() {
  local prefix="${RUNBOOK_ANNOTATION_ROOT:-.}"
  prefix="${prefix%/}"
  jq -r --arg root "$ROOT" --arg manifest "$MANIFEST" --arg prefix "$prefix" '
    def at: if $prefix == "." or $prefix == "" then . else "\($prefix)/\(.)" end;
    def esc: gsub("%"; "%25") | gsub("\r"; "%0D") | gsub("\n"; "%0A");
    def where: if (.path | length) == 0 then "(root)" else (.path | map(tostring) | join(".")) end;
    .[] | (if .severity == "warning" then "warning" else "error" end) as $level
    | ((if .file then (if $root == "." then .file else "\($root)/\(.file)" end) else $manifest end) | ltrimstr("./") | at) as $file
    | "::\($level) file=\($file)\(if .line then ",line=\(.line)" else "" end),title=\(.rule // "runbook")::\((if .file then "" else where + ": " end) + .message | esc)"' "$1"
}

# 1. Lint, always: the same rules the service applies on publish.
set +e
node "$CLI" lint "$MANIFEST" --format json > "$TMP/lint.json" 2> "$TMP/lint.err"
LINT_EXIT=$?
set -e
if [ "$LINT_EXIT" -gt 1 ] || ! jq -e '.issues | type == "array"' "$TMP/lint.json" > /dev/null 2>&1; then
  cat "$TMP/lint.err" >&2
  die "agrippa-runbook lint failed (exit $LINT_EXIT)"
fi
ERRORS="$(jq '.errors' "$TMP/lint.json")"
WARNINGS="$(jq '.warnings' "$TMP/lint.json")"
out errors "$ERRORS"
out warnings "$WARNINGS"
jq '.issues' "$TMP/lint.json" > "$TMP/issues.json"
annotate "$TMP/issues.json"
if [ "$LINT_EXIT" -ne 0 ]; then
  die "$MANIFEST: $ERRORS lint error(s), $WARNINGS warning(s)"
fi
echo "publish-runbook: $MANIFEST: lint passed ($WARNINGS warning(s))"

if [ "$PUBLISH" = false ]; then
  out outcome linted
  exit 0
fi

# 2. Publish. Version: explicit, else <package.json version>+<short sha>, so
# every commit gets its own immutable label (the API answers 409 when a label
# is reused for different content).
VERSION="${RUNBOOK_VERSION:-}"
if [ -z "$VERSION" ]; then
  BASE=""
  if [ -f package.json ]; then BASE="$(jq -r '.version // empty' package.json)"; fi
  [ -n "$BASE" ] || die "version is required (no package.json version to default to)"
  VERSION="$BASE"
  if [ -n "$SHA" ]; then VERSION="$BASE+${SHA:0:7}"; fi
fi
[[ "$VERSION" =~ ^[0-9A-Za-z][0-9A-Za-z.+_-]{0,127}$ ]] || die "version label is not valid: $VERSION"
out version "$VERSION"

node "$CLI" payload "$MANIFEST" > "$TMP/payload.json" 2> "$TMP/payload.err" || { cat "$TMP/payload.err" >&2; die "could not build the publish body"; }
# Inventory files that did not parse (runbooks-0 5.1), and deploy.yaml entries
# the dependency graph cannot use (6.1): a warning, the publish goes on.
sed -n '/left out of the dependency graph$/!s/^agrippa-runbook payload: warning: \(.*\)$/::warning title=technology inventory::\1/p' "$TMP/payload.err"
sed -n 's/^agrippa-runbook payload: warning: \(.*left out of the dependency graph\)$/::warning title=dependency graph::\1/p' "$TMP/payload.err"
KEY="$(jq -r '.manifest.key' "$TMP/payload.json")"

BODY="$TMP/body.json"
jq --arg spaceKey "${RUNBOOK_SPACE_KEY:-platform}" --arg spaceId "${RUNBOOK_SPACE_ID:-}" --arg sha "$SHA" '
  { manifest, bundle }
  + (if .inventory then { inventory } else {} end)
  + (if .deploy then { deploy } else {} end)
  + (if $spaceId != "" then { runbookSpaceId: $spaceId } else { runbookSpaceKey: $spaceKey } end)
  + (if ($sha | test("^[0-9a-f]{7,40}$")) then { gitSha: $sha } else {} end)' "$TMP/payload.json" > "$BODY"
# Procedure markdown, and (runbooks-0 4.1) the Grafana alerting YAML the CLI adds.
FILES="$(jq '[.bundle | keys[] | select(endswith(".md"))] | length' "$BODY") procedure file(s)"
RULE_FILES="$(jq '[.bundle | keys[] | select(test("\\.ya?ml$"))] | length' "$BODY")"
[ "$RULE_FILES" -gt 0 ] && FILES="$FILES, $RULE_FILES alert rule file(s)"

API="${RUNBOOKS_API_URL:-}"
URL="${API%/}/sources/$(jq -rn --arg v "$KEY" '$v | @uri')/versions/$(jq -rn --arg v "$VERSION" '$v | @uri')"

if [ "${RUNBOOK_DRY_RUN:-false}" = true ]; then
  if [ -n "$API" ]; then SHOWN="$URL"; else SHOWN="<api-url>/sources/$KEY/versions/$VERSION"; fi
  echo "publish-runbook (dry run): PUT $SHOWN"
  jq '.manifest = "<\(.manifest | tostring | length) bytes>" | .bundle |= with_entries(.value = "<\(.value | length) bytes>")
    | if .inventory then .inventory |= { runtime: .runtime.version, libraries: (.libraries | length), datastores: [.datastores[].kind], brokers: [.brokers[].kind], images: [.images[].ref] } else . end' "$BODY"
  out outcome dry-run
  exit 0
fi

TOKEN="${RUNBOOKS_TOKEN:-}"
HAS_CLIENT=false
if [ -n "${RUNBOOKS_TOKEN_URL:-}" ] && [ -n "${RUNBOOKS_CLIENT_ID:-}" ] && [ -n "${RUNBOOKS_CLIENT_SECRET:-}" ]; then HAS_CLIENT=true; fi
if [ -z "$API" ] || { [ -z "$TOKEN" ] && [ "$HAS_CLIENT" = false ]; }; then
  if [ -z "$API" ]; then MISSING="no api-url"; else MISSING="no runbooks:publish credentials (token, or token-url + client-id + client-secret)"; fi
  echo "::notice::publish-runbook: not published: $MISSING. Lint passed; $KEY@$VERSION ($FILES) publishes once they are configured."
  out outcome skipped
  exit 0
fi

if [ -z "$TOKEN" ]; then
  TOKEN="$(curl -sS --fail-with-body -X POST "$RUNBOOKS_TOKEN_URL" \
    -u "$RUNBOOKS_CLIENT_ID:$RUNBOOKS_CLIENT_SECRET" \
    -d grant_type=client_credentials -d scope=runbooks:publish | jq -r '.access_token // empty')" \
    || die "could not fetch a token from token-url"
  [ -n "$TOKEN" ] || die "token-url returned no access_token"
fi
echo "::add-mask::$TOKEN"

RESP="$TMP/response.json"
STATUS="$(curl -sS -o "$RESP" -w '%{http_code}' -X PUT "$URL" \
  -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  --data-binary "@$BODY")" || die "request to $URL failed"
out status "$STATUS"

# Warnings only the service can raise (runbooks-0 6.3: dependency drift against
# live traces); the ones this run's own lint already annotated are left out.
server_warnings() {
  jq --slurpfile linted "$TMP/issues.json" '
    def id: [.rule, .path, .message, .file];
    ($linted[0] | map(id)) as $seen | [.warnings // [] | .[] | select(id as $i | $seen | index([$i]) | not)]' "$RESP" > "$TMP/server-warnings.json" 2> /dev/null || return 0
  annotate "$TMP/server-warnings.json"
  out warnings "$((WARNINGS + $(jq length "$TMP/server-warnings.json")))"
}

case "$STATUS" in
  201) echo "publish-runbook: published $KEY@$VERSION ($FILES)"; out outcome created; server_warnings ;;
  200) echo "publish-runbook: $KEY@$VERSION already published with the same content (no-op)"; out outcome unchanged; server_warnings ;;
  409) cat "$RESP" >&2; echo >&2; die "$KEY@$VERSION was refused (409): the version is already published with different content, or the source belongs to another space or kind; bump the version" ;;
  422)
    if jq -e '.details.issues | type == "array"' "$RESP" > /dev/null 2>&1; then
      jq '.details.issues' "$RESP" > "$TMP/issues.json"
      annotate "$TMP/issues.json"
    else
      cat "$RESP" >&2; echo >&2
    fi
    die "$KEY@$VERSION was refused (422): the run book does not lint on the server (see the annotations)" ;;
  *) cat "$RESP" >&2; echo >&2; die "PUT $URL answered $STATUS" ;;
esac
