#!/usr/bin/env bash
# Run: test/npm/check-trusted-publishing.test.sh
set -u
here="$(cd "$(dirname "$0")" && pwd)"
script="$here/../../npm/scripts/check-trusted-publishing.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/gh" <<'X'
#!/usr/bin/env bash
# gh variable get NPM_TRUSTED_PUBLISHING --repo agrippa-io/<lib>
case "$5" in agrippa-io/ok|agrippa-io/nopub) echo true;; *) exit 1;; esac
X
cat >"$tmp/npm" <<'X'
#!/usr/bin/env bash
# npm trust list @agrippa-io/<lib>
case "$3" in @agrippa-io/ok|@agrippa-io/novar) echo "github agrippa-io/x release.yml";; @agrippa-io/otp) echo "npm error code EOTP" >&2; exit 1;; *) :;; esac
X
chmod +x "$tmp/gh" "$tmp/npm"
export GH_CMD="$tmp/gh" NPM_CMD="$tmp/npm"
fail=0
check() { [ "$2" = "$3" ] || { echo "FAIL $1: expected '$2' got '$3'"; fail=1; }; }

"$script" ok >/dev/null 2>&1; check "ready exit" 0 $?
out="$("$script" ok novar nopub 2>&1)"; check "not ready exit" 1 $?
case "$out" in *"Not ready: novar nopub"*) ;; *) echo "FAIL names: $out"; fail=1;; esac
out="$("$script" ok otp 2>&1)"; check "unchecked exit" 1 $?
case "$out" in *"Could not check"*otp*) ;; *) echo "FAIL unchecked: $out"; fail=1;; esac
case "$out" in *"Not ready"*) echo "FAIL otp must not be 'Not ready': $out"; fail=1;; esac
WORKSPACE="$tmp" "$script" >/dev/null 2>&1; check "no libs exit" 2 $?
[ $fail -eq 0 ] && echo "ok"
exit $fail
