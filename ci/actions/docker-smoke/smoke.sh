#!/usr/bin/env sh
# Smoke-tests a production React/nginx image the way the agrippa-web chart runs it:
# non-root, read-only root filesystem with a tmpfs at /tmp, all capabilities dropped,
# no privilege escalation, listening on $PORT. Checks the probe, the SPA shell and
# fallback, caching headers, a missing asset and a mounted /config.json.
#
#   smoke.sh <image> <port>
#
# Environment (all optional):
#   SMOKE_CONFIG_JSON   body of the mounted /config.json (default {"apiBaseUrl":"http://api.example.test"})
#   SMOKE_FEDERATION    Module Federation expose name (e.g. ./RunbookApp); turns on the remote checks
#   SMOKE_USER          uid:gid to run as (default 101:101)
#   SMOKE_ROOT          directory the image serves from (default /usr/share/nginx/html)
set -eu

IMAGE="${1:?usage: smoke.sh <image> <port>}"
PORT="${2:?usage: smoke.sh <image> <port>}"
CONFIG_JSON='{"apiBaseUrl":"http://api.example.test"}'
[ -z "${SMOKE_CONFIG_JSON:-}" ] || CONFIG_JSON="$SMOKE_CONFIG_JSON"
FEDERATION="${SMOKE_FEDERATION:-}"
RUN_USER="${SMOKE_USER:-101:101}"
WEB_ROOT="${SMOKE_ROOT:-/usr/share/nginx/html}"
NAME="smoke-$$"
CONFIG_DIR="$(mktemp -d)"
printf '%s\n' "$CONFIG_JSON" > "$CONFIG_DIR/config.json"
chmod 644 "$CONFIG_DIR/config.json"

cleanup() {
  status=$?
  [ "$status" -eq 0 ] || docker logs "$NAME" 2>&1 | tail -40
  docker rm -f "$NAME" >/dev/null 2>&1 || true
  rm -rf "$CONFIG_DIR"
  exit "$status"
}
trap cleanup EXIT

docker run -d --name "$NAME" \
  --user "$RUN_USER" --read-only \
  --tmpfs "/tmp:uid=${RUN_USER%%:*},gid=${RUN_USER##*:},mode=0755" \
  --cap-drop ALL --security-opt no-new-privileges \
  -e PORT="$PORT" -p "127.0.0.1::$PORT" \
  -v "$CONFIG_DIR/config.json:$WEB_ROOT/config.json:ro" \
  "$IMAGE" >/dev/null

HOST_PORT="$(docker port "$NAME" "$PORT/tcp" | head -n1 | sed 's/.*://')"
BASE="http://127.0.0.1:$HOST_PORT"

i=0
until curl -sf "$BASE/healthz" >/dev/null; do
  i=$((i + 1))
  [ "$i" -lt 30 ] || { echo "FAIL: /healthz never answered"; exit 1; }
  sleep 1
done

fail() { echo "FAIL: $1"; exit 1; }
header() { curl -sI "$BASE$1" | tr -d '\r' | grep -i "^$2:" | head -n1 | cut -d' ' -f2-; }
status() { curl -s -o /dev/null -w '%{http_code}' "$BASE$1"; }

[ "$(curl -sf "$BASE/healthz")" = "ok" ] || fail "/healthz body"
curl -sf "$BASE/" | grep -q '<div id="root">' || fail "/ is not the SPA shell"
curl -sf "$BASE/some/deep/route" | grep -q '<div id="root">' || fail "deep link does not fall back to index.html"
[ "$(header / cache-control)" = "no-cache" ] || fail "index.html must be revalidated"
[ "$(header / x-content-type-options)" = "nosniff" ] || fail "security headers missing"
ASSET="$(curl -sf "$BASE/" | grep -o '/assets/[^"]*\.js' | head -n1)"
[ -n "$ASSET" ] || fail "no hashed asset referenced from index.html"
[ "$(status "$ASSET")" = "200" ] || fail "$ASSET not served"
header "$ASSET" cache-control | grep -q immutable || fail "hashed assets must be immutable"
[ "$(status /assets/missing.js)" = "404" ] || fail "a missing asset must 404, not return index.html"
if [ -n "$FEDERATION" ]; then
  header "$ASSET" access-control-allow-origin | grep -q '\*' || fail "hashed assets must allow cross-origin loads (federation)"
  [ "$(status /remoteEntry.js)" = "200" ] || fail "/remoteEntry.js not served"
  header /remoteEntry.js content-type | grep -q javascript || fail "/remoteEntry.js must be served as JavaScript"
  [ "$(header /remoteEntry.js cache-control)" = "no-cache" ] || fail "/remoteEntry.js must be revalidated"
  header /remoteEntry.js access-control-allow-origin | grep -q '\*' || fail "/remoteEntry.js must allow cross-origin loads"
  curl -sf "$BASE/mf-manifest.json" | grep -q "\"$FEDERATION\"" || fail "mf-manifest.json does not expose $FEDERATION"
fi
[ "$(curl -sf "$BASE/config.json")" = "$CONFIG_JSON" ] || fail "/config.json not served"
[ "$(header /config.json cache-control)" = "no-store" ] || fail "/config.json must not be cached"
[ -z "$(header / server | grep '[0-9]')" ] || fail "server version leaked"

echo "ok: $IMAGE on :$PORT (read-only, uid ${RUN_USER%%:*}, no capabilities)"
