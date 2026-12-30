#!/usr/bin/env bash
# Tests for run.sh and build-cli.sh (repo-scorecard-1 3.1) against a fake
# agrippa-scorecard CLI, a local stub CI service and a fake npm
# (node + python3 + jq + curl + tar).
# shellcheck disable=SC2016,SC2015 # SC2016: a backtick in a grep pattern. SC2015: `check && pass || fail`: pass only echoes, never fails
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ACTION="$HERE/.."
SCRIPT="$ACTION/run.sh"
WORK="$(mktemp -d)"
PORT="${PORT:-18749}"
LOG="$WORK/requests.log"
: > "$LOG"
python3 "$HERE/stub_server.py" "$PORT" "$LOG" &
STUB=$!
trap 'kill $STUB 2>/dev/null; wait $STUB 2>/dev/null; rm -rf "$WORK"' EXIT
for _ in $(seq 1 50); do curl -s "http://127.0.0.1:$PORT/ok/health" > /dev/null 2>&1 && break; sleep 0.1; done

mkdir -p "$WORK/repo" && cd "$WORK/repo" || exit 1
BASEURL="http://127.0.0.1:$PORT"

fails=0
pass() { echo "ok   - $1"; }
fail() { echo "FAIL - $1"; sed 's/^/    | /' "$WORK/stdout" "$WORK/stderr"; fails=$((fails + 1)); }
run() {
  : > "$WORK/out"; : > "$WORK/summary"; rm -rf "$WORK/o"
  env -i PATH="$PATH" HOME="$HOME" GITHUB_OUTPUT="$WORK/out" GITHUB_STEP_SUMMARY="$WORK/summary" SC_OUT_DIR="$WORK/o" \
    SC_CLI="$HERE/fake-cli.cjs" SC_KIND=service SC_REPO=agrippa-io/node-demo SC_BRANCH=develop SC_SHA=abcdef0123456789 \
    "$@" "$SCRIPT" > "$WORK/stdout" 2> "$WORK/stderr"
}
output() { grep "^$1=" "$WORK/out" | tail -1 | cut -d= -f2-; }
requests() { wc -l < "$LOG" | tr -d ' '; }
last() { tail -1 "$LOG" | jq -r "$1"; }

# --- artifact only ------------------------------------------------------
n=$(requests)
run; rc=$?
[ "$rc" = 0 ] && [ "$(output outcome)" = scored ] && [ "$(output post)" = skipped ] \
  && [ "$(output file)" = "$WORK/o/scorecard.json" ] \
  && [ "$(jq -r '[.repo, .branch, .sha, .kind, .dir] | join(",")' "$WORK/o/scorecard.json")" = "agrippa-io/node-demo,develop,abcdef0123456789,service,." ] \
  && grep -qF '## Score card: agrippa-io/node-demo @ develop (abcdef0)' "$WORK/summary" \
  && grep -qF 'Overall score: **72** (kind: service)' "$WORK/summary" \
  && grep -qF 'Score card for agrippa-io/node-demo: overall 72' "$WORK/summary" \
  && grep -qF 'artifact `scorecard-abcdef0123456789` only' "$WORK/summary" \
  && grep -qF '::notice title=score card::uploaded as an artifact only' "$WORK/stdout" \
  && [ "$(requests)" = "$n" ] \
  && pass "no service url or key: scorecard.json written, summary says artifact only, nothing sent" || fail "artifact only"

run SC_SERVICE_URL="$BASEURL/ok" ; [ "$(output post)" = skipped ] && [ "$(requests)" = "$n" ] \
  && pass "a url without a key: artifact only" || fail "url without key"
run SC_KEY=k ; [ "$(output post)" = skipped ] && [ "$(requests)" = "$n" ] \
  && pass "a key without a url: artifact only" || fail "key without url"

# --- post ---------------------------------------------------------------
run SC_SERVICE_URL="$BASEURL/ok/" SC_KEY=good-key; rc=$?
[ "$rc" = 0 ] && [ "$(output post)" = posted ] && [ "$(requests)" = $((n + 2)) ] \
  && [ "$(last '[.method, .path, .auth, .body.sha, .body.overall.score] | join(" ")')" = "POST /ok/v1/scorecards Bearer good-key abcdef0123456789 72" ] \
  && [ "$(tail -2 "$LOG" | head -1 | jq -r '.method + " " + .path')" = "GET /ok/health" ] \
  && grep -qF 'Posted to the CI service (201, new).' "$WORK/summary" \
  && pass "health probe, then POST with the bearer key: 201 posted" || fail "post"

run SC_SERVICE_URL="$BASEURL/ok" SC_KEY=good-key; [ "$(output post)" = unchanged ] && grep -qF '(200, already recorded)' "$WORK/summary" \
  && pass "same commit again: 200 unchanged" || fail "repost"

n=$(requests)
run SC_SERVICE_URL="$BASEURL/sick" SC_KEY=good-key; rc=$?
[ "$rc" = 0 ] && [ "$(output post)" = skipped ] && [ "$(output outcome)" = scored ] && [ "$(requests)" = $((n + 1)) ] \
  && grep -qF '::warning title=score card::service not reachable (health answered 503)' "$WORK/stdout" \
  && pass "health 503: warning, no POST, job succeeds" || fail "sick service"

run SC_SERVICE_URL="http://127.0.0.1:1" SC_KEY=good-key SC_TIMEOUT=2; rc=$?
[ "$rc" = 0 ] && [ "$(output post)" = skipped ] && grep -qF 'health answered no response' "$WORK/stdout" \
  && pass "service down: warning, job succeeds" || fail "service down"

n=$(requests)
run SC_SERVICE_URL="$BASEURL/refuse" SC_KEY=good-key; rc=$?
[ "$rc" = 0 ] && [ "$(output post)" = failed ] && [ "$(requests)" = $((n + 2)) ] \
  && grep -qF '::warning title=score card::the service answered 422 to POST /v1/scorecards' "$WORK/stdout" \
  && [ -s "$WORK/o/scorecard.json" ] \
  && pass "POST refused (422): warning, the file is kept for the artifact, job succeeds" || fail "refused"

# --- never fails the job --------------------------------------------------
run FAKE_MODE=crash; rc=$?
[ "$rc" = 0 ] && [ "$(output outcome)" = failed ] && [ "$(output file)" = "" ] && [ ! -e "$WORK/o/scorecard.json" ] \
  && grep -qF '::warning title=score card::agrippa-scorecard exited 2; no score card' "$WORK/stdout" \
  && grep -qF 'agrippa-scorecard: boom' "$WORK/stdout" && grep -qF 'No score card: the scorecard CLI failed (exit 2)' "$WORK/summary" \
  && pass "CLI crash: warning, no file, exit 0" || fail "crash"

run FAKE_MODE=garbage; rc=$?
[ "$rc" = 0 ] && [ "$(output file)" = "" ] && grep -qF 'wrote no valid scorecard.json' "$WORK/stdout" \
  && pass "invalid JSON: warning, no file, exit 0" || fail "garbage"
run FAKE_MODE=empty; rc=$?
[ "$rc" = 0 ] && [ "$(output file)" = "" ] && pass "no file written: exit 0" || fail "empty"

run SC_KIND=; rc=$?
[ "$rc" = 0 ] && [ "$(output outcome)" = failed ] && grep -qF 'kind is empty' "$WORK/stdout" && pass "no kind: warning, exit 0" || fail "no kind"
run SC_CLI=/nope/cli.cjs; rc=$?
[ "$rc" = 0 ] && grep -qF 'CLI not found: /nope/cli.cjs' "$WORK/stdout" && pass "missing CLI: warning, exit 0" || fail "missing CLI"

# The vendored placeholder bundle exits 2: the action warns and goes on.
run SC_CLI="$ACTION/agrippa-scorecard.cjs"; rc=$?
if grep -q 'placeholder bundle' "$ACTION/agrippa-scorecard.cjs" ; then
  [ "$rc" = 0 ] && [ "$(output outcome)" = failed ] && grep -qF 'placeholder bundle' "$WORK/stdout" \
    && pass "the placeholder bundle: warning, exit 0" || fail "placeholder bundle"
fi

# --- build-cli.sh: the bundle is verified and refreshed -------------------
"$ACTION/build-cli.sh" --verify > "$WORK/stdout" 2> "$WORK/stderr" \
  && grep -qF 'matches CLI_SOURCE' "$WORK/stdout" && pass "the vendored bundle matches CLI_SOURCE" || fail "verify"

B="$WORK/b"; mkdir -p "$B/fakebin" "$B/pkg/package/dist"
cp "$ACTION/build-cli.sh" "$ACTION/CLI_SOURCE" "$ACTION/agrippa-scorecard.cjs" "$B/"
printf '// agrippa-scorecard, @agrippa-io/repo-audit@1.0.0\nprocess.exit(0)\n' > "$B/pkg/package/dist/agrippa-scorecard.cjs"
( cd "$B/pkg" && tar -czf "$B/repo-audit-1.0.0.tgz" package )
cat > "$B/fakebin/npm" <<'SH'
#!/usr/bin/env bash
case "$1" in
  pack) echo "repo-audit-${2##*@}.tgz"; cp "$FAKE_TGZ" "./repo-audit-${2##*@}.tgz" ;;
  view) echo "$FAKE_LATEST" ;;
esac
SH
chmod +x "$B/fakebin/npm"
bb() { PATH="$B/fakebin:$PATH" FAKE_TGZ="$B/repo-audit-1.0.0.tgz" FAKE_LATEST="${FAKE_LATEST:-1.0.0}" "$B/build-cli.sh" "$@" > "$WORK/stdout" 2> "$WORK/stderr"; }

bb 1.0.0 && "$B/build-cli.sh" --verify > /dev/null 2>&1 && [ "$(sed -n 's/^version=//p' "$B/CLI_SOURCE")" = 1.0.0 ] \
  && cmp -s "$B/agrippa-scorecard.cjs" "$B/pkg/package/dist/agrippa-scorecard.cjs" \
  && pass "build-cli <version>: bundle and CLI_SOURCE refreshed from the package, verify passes" || fail "refresh"

bb --check && pass "--check: the bundle is the latest published version" || fail "check fresh"

FAKE_LATEST=1.1.0 bb --check; rc=$?
[ "$rc" != 0 ] && grep -qF 'is stale: @agrippa-io/repo-audit@1.1.0 is published' "$WORK/stderr" \
  && pass "--check: a newer published version fails as stale" || fail "check stale"

echo "// edited" >> "$B/agrippa-scorecard.cjs"
"$B/build-cli.sh" --verify > /dev/null 2> "$WORK/stderr"; rc=$?
[ "$rc" != 0 ] && grep -qF 'does not match CLI_SOURCE' "$WORK/stderr" && bb --check; rc2=$?
[ "$rc" != 0 ] && [ "$rc2" != 0 ] && pass "a hand-edited bundle fails --verify and --check" || fail "edited bundle"

echo
if [ "$fails" -gt 0 ]; then echo "$fails failure(s)"; exit 1; fi
echo "all scorecard action tests passed"
