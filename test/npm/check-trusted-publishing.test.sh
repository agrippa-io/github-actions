#!/usr/bin/env bash
# Run: test/npm/check-trusted-publishing.test.sh
set -u
here="$(cd "$(dirname "$0")" && pwd)"
script="$here/../../npm/scripts/check-trusted-publishing.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/gh" <<'X'
#!/usr/bin/env bash
# gh variable get NPM_TRUSTED_PUBLISHING --repo agrippa-io/<lib>
case "$5" in agrippa-io/ok|agrippa-io/nopub|agrippa-io/otp|agrippa-io/oidc|agrippa-io/offline|agrippa-io/forbidden|agrippa-io/oidcforbidden) echo true;; *) exit 1;; esac
X
cat >"$tmp/npm" <<'X'
#!/usr/bin/env bash
# npm trust list @agrippa-io/<lib>, npm view @agrippa-io/<lib>@latest _npmUser
if [ "$1" = view ]; then
  case "$2" in @agrippa-io/oidc@latest|@agrippa-io/oidcnovar@latest|@agrippa-io/offline@latest|@agrippa-io/oidcforbidden@latest) echo "GitHub Actions <npm-oidc-no-reply@github.com>";; *) echo "someone <someone@example.com>";; esac
  exit 0
fi
case "$3" in @agrippa-io/ok) echo "github agrippa-io/ok release.yml";; @agrippa-io/novar) echo "github agrippa-io/novar release.yml";;
  @agrippa-io/kit|@agrippa-io/listed) echo "github agrippa-io/ok other.yml";; @agrippa-io/otp|@agrippa-io/oidc|@agrippa-io/oidcnovar) echo "npm error code EOTP" >&2; exit 1;;
  @agrippa-io/forbidden|@agrippa-io/oidcforbidden) echo "npm error code E403" >&2; echo 'npm error 403 403 Forbidden - {"success":false,"error":"You may not perform that action with these credentials."}' >&2; exit 1;;
  @agrippa-io/offline) echo "npm error code ENOTFOUND" >&2; exit 1;; *) :;; esac
X
chmod +x "$tmp/gh" "$tmp/npm"
echo 'listed=ok:other.yml' >"$tmp/map"
export GH_CMD="$tmp/gh" NPM_CMD="$tmp/npm" TRUSTED_PUBLISHERS_FILE="$tmp/map"
fail=0
check() { [ "$2" = "$3" ] || { echo "FAIL $1: expected '$2' got '$3'"; fail=1; }; }

"$script" ok >/dev/null 2>&1; check "ready exit" 0 $?
out="$("$script" ok novar nopub 2>&1)"; check "not ready exit" 1 $?
case "$out" in *"Not ready: novar nopub"*) ;; *) echo "FAIL names: $out"; fail=1;; esac
out="$("$script" ok otp 2>&1)"; check "unchecked exit" 1 $?
case "$out" in *"Could not check"*otp*) ;; *) echo "FAIL unchecked: $out"; fail=1;; esac
case "$out" in *"Not ready"*) echo "FAIL otp must not be 'Not ready': $out"; fail=1;; esac
out="$("$script" oidc 2>&1)"; check "2FA asked, latest published by OIDC exit" 0 $?
case "$out" in *proven*) ;; *) echo "FAIL proven: $out"; fail=1;; esac
out="$("$script" oidcnovar 2>&1)"; check "proven without the variable exit" 1 $?
case "$out" in *"Not ready: oidcnovar"*) ;; *) echo "FAIL proven without the variable: $out"; fail=1;; esac
out="$("$script" oidcforbidden 2>&1)"; check "token refused (E403), latest published by OIDC exit" 0 $?
case "$out" in *proven*) ;; *) echo "FAIL proven after E403: $out"; fail=1;; esac
out="$("$script" forbidden 2>&1)"; check "token refused (E403), no OIDC proof exit" 1 $?
case "$out" in *"Could not check"*forbidden*) ;; *) echo "FAIL E403 without proof: $out"; fail=1;; esac
out="$("$script" offline 2>&1)"; check "other failure stays unchecked exit" 1 $?
case "$out" in *"Could not check"*offline*) ;; *) echo "FAIL offline: $out"; fail=1;; esac
"$script" kit=ok:other.yml >/dev/null 2>&1; check "other repo and file exit" 0 $?
"$script" listed >/dev/null 2>&1; check "name from the map exit" 0 $?
out="$("$script" kit=ok 2>&1)"; check "wrong workflow file exit" 1 $?
case "$out" in *"Not ready: kit"*) ;; *) echo "FAIL wrong file: $out"; fail=1;; esac
out="$("$script" kit=nopub:other.yml 2>&1)"; check "wrong repo exit" 1 $?
out="$(WORKSPACE="$tmp" "$script" 2>&1)"; check "map only exit" 0 $?
case "$out" in *listed*) ;; *) echo "FAIL map lines not checked: $out"; fail=1;; esac
"$script" '=x' >/dev/null 2>&1; check "bad argument exit" 2 $?
WORKSPACE="$tmp" TRUSTED_PUBLISHERS_FILE=/dev/null "$script" >/dev/null 2>&1; check "no libs exit" 2 $?
[ $fail -eq 0 ] && echo "ok"
exit $fail
