#!/usr/bin/env bash
# Tests for publish.sh (runbooks-0 2.7) with the vendored agrippa-runbook CLI
# against a local stub Run Book API (node + python3 + jq + curl).
# shellcheck disable=SC2015 # `check && pass || fail`: pass only echoes, never fails
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/../publish.sh"
WORK="$(mktemp -d)"
PORT="${PORT:-18747}"
LOG="$WORK/requests.log"
: > "$LOG"
python3 "$HERE/stub_server.py" "$PORT" "$LOG" &
STUB=$!
trap 'kill $STUB 2>/dev/null; wait $STUB 2>/dev/null; rm -rf "$WORK"' EXIT
for _ in $(seq 1 50); do curl -s "http://127.0.0.1:$PORT" > /dev/null 2>&1 && break; sleep 0.1; done

cp -R "$HERE/fixtures/clean" "$WORK/repo"
cp -R "$HERE/fixtures/broken" "$WORK/broken"
cd "$WORK/repo" || exit 1
API="http://127.0.0.1:$PORT/runbooks/v1/"

fails=0
pass() { echo "ok   - $1"; }
fail() { echo "FAIL - $1"; sed 's/^/    | /' "$WORK/stdout" "$WORK/stderr"; fails=$((fails + 1)); }
run() { : > "$WORK/out"; env -i PATH="$PATH" HOME="$HOME" GITHUB_OUTPUT="$WORK/out" "$@" "$SCRIPT" > "$WORK/stdout" 2> "$WORK/stderr"; }
output() { grep "^$1=" "$WORK/out" | tail -1 | cut -d= -f2-; }
requests() { wc -l < "$LOG" | tr -d ' '; }
last() { tail -1 "$LOG" | jq -r "$1"; }
PUSH=(RUNBOOK_EVENT=push RUNBOOK_REF_NAME=develop RUNBOOK_GIT_SHA=abcdef0123456789)

# --- lint ---------------------------------------------------------------
n=$(requests)
run RUNBOOK_EVENT=pull_request RUNBOOKS_API_URL="$API" RUNBOOKS_TOKEN=good-token \
  && [ "$(output outcome)" = linted ] && [ "$(output errors)" = 0 ] && [ "$(output warnings)" = 1 ] \
  && grep -qF '::warning file=runbook.yaml,title=procedure-unused::procedures.1.id: procedure "spare" is not used' "$WORK/stdout" \
  && [ "$(requests)" = "$n" ] \
  && pass "pull request (auto): lint only, warning annotated, nothing sent" || fail "pull request lint"

if run RUNBOOK_PATH="$WORK/broken" "${PUSH[@]}" RUNBOOKS_API_URL="$API" RUNBOOKS_TOKEN=good-token; then fail "lint errors should fail"; else
  grep -qF "::error file=$WORK/broken/docs/triage.md,line=3,title=link-resolves::link \"missing.md\" does not resolve" "$WORK/stdout" \
    && grep -qF "::error file=$WORK/broken/runbook.yaml,title=procedure-file-exists::procedures.1.path: procedure file" "$WORK/stdout" \
    && grep -qF "::error file=$WORK/broken/docs/triage.md,line=9,title=procedure-format::check step: Unrecognized key(s) in object: 'post'" "$WORK/stdout" \
    && grep -qF "::warning file=$WORK/broken/runbook.yaml,title=procedure-reviewed::procedures.0.path: procedure \"triage\" is opened by an alert but has no lastReviewed date" "$WORK/stdout" \
    && grep -q "3 lint error(s), 3 warning(s)" "$WORK/stderr" && [ "$(output errors)" = 3 ] && [ "$(output outcome)" = "" ] \
    && [ "$(requests)" = "$n" ] \
    && pass "lint errors: file/line annotations, step fails, nothing published" || fail "lint error annotations"
fi

mkdir -p "$WORK/mono/services/demo" && cp -R "$WORK/broken" "$WORK/mono/services/demo/ops"
if (cd "$WORK/mono/services/demo" && run RUNBOOK_PATH=ops/runbook.yaml RUNBOOK_ANNOTATION_ROOT=services/demo/); then fail "subdir lint should fail"; else
  grep -qF '::error file=services/demo/ops/docs/triage.md,line=3,title=link-resolves::' "$WORK/stdout" \
    && grep -qF '::error file=services/demo/ops/runbook.yaml,title=procedure-file-exists::' "$WORK/stdout" \
    && pass "manifest file path + working directory: annotation paths are repo-relative" || fail "annotation root"
fi

run RUNBOOK_MODE=lint "${PUSH[@]}" RUNBOOKS_API_URL="$API" RUNBOOKS_TOKEN=good-token && [ "$(output outcome)" = linted ] && [ "$(requests)" = "$n" ] \
  && pass "mode lint on a push to develop: lint only" || fail "mode lint"

run RUNBOOK_EVENT=push RUNBOOK_REF_NAME=feature/x RUNBOOKS_API_URL="$API" RUNBOOKS_TOKEN=good-token && [ "$(output outcome)" = linted ] \
  && pass "push to another branch (auto): lint only" || fail "feature push"

# --- publish ------------------------------------------------------------
run "${PUSH[@]}" RUNBOOKS_API_URL="$API" RUNBOOKS_TOKEN=good-token \
  && [ "$(output outcome)" = created ] && [ "$(output status)" = 201 ] && [ "$(output version)" = 1.2.3+abcdef0 ] \
  && [ "$(last .path)" = /runbooks/v1/sources/node-demo/versions/1.2.3%2Babcdef0 ] \
  && [ "$(last .auth)" = "Bearer good-token" ] \
  && [ "$(last '.keys | join(",")')" = "bundle,gitSha,inventory,manifest,runbookSpaceKey" ] \
  && [ "$(last '.body.inventory | [.runtime.version, (.datastores | map(.kind + ":" + .client.name) | join(" "))] | join(",")')" = ">=22,postgres:pg" ] \
  && [ "$(last '.body | [.runbookSpaceKey, .gitSha] | join(",")')" = "platform,abcdef0123456789" ] \
  && [ "$(last .manifestKey)" = node-demo ] \
  && [ "$(last '.bundle | join(",")')" = "docs/runbooks/down.md,docs/runbooks/spare.md,grafana/provisioning/alerting/alerts.yaml" ] \
  && grep -qF "published node-demo@1.2.3+abcdef0 (2 procedure file(s), 1 alert rule file(s))" "$WORK/stdout" \
  && pass "push to develop (auto): lint, then PUT <version>+<sha>, manifest + every procedure" || fail "develop publish"

run "${PUSH[@]}" RUNBOOK_REF_NAME=main RUNBOOKS_API_URL="$API" RUNBOOKS_TOKEN=good-token && [ "$(output outcome)" = unchanged ] && [ "$(output status)" = 200 ] \
  && pass "push to main, same content again: 200 unchanged succeeds" || fail "re-publish"

echo "Changed." >> docs/runbooks/spare.md
if run "${PUSH[@]}" RUNBOOKS_API_URL="$API" RUNBOOKS_TOKEN=good-token; then fail "409 should fail"; else
  grep -q "bump the version" "$WORK/stderr" && [ "$(output status)" = 409 ] && pass "changed content, same version: 409 fails with a hint" || fail "409 message"
fi

run RUNBOOK_MODE=publish RUNBOOK_EVENT=pull_request RUNBOOK_VERSION=2.0.0 RUNBOOK_GIT_SHA=not-a-sha \
  RUNBOOK_SPACE_ID=11111111-1111-1111-1111-111111111111 RUNBOOKS_API_URL="$API" \
  RUNBOOKS_TOKEN_URL="http://127.0.0.1:$PORT/token" RUNBOOKS_CLIENT_ID=ci RUNBOOKS_CLIENT_SECRET=s \
  && [ "$(last .auth)" = "Bearer fetched-token" ] && [ "$(last .path)" = /runbooks/v1/sources/node-demo/versions/2.0.0 ] \
  && [ "$(last '.keys | join(",")')" = "bundle,inventory,manifest,runbookSpaceId" ] \
  && grep -q '::add-mask::fetched-token' "$WORK/stdout" \
  && pass "mode publish: client-credentials token (masked), explicit version, space id, no bad sha" || fail "client credentials"

if run "${PUSH[@]}" RUNBOOK_VERSION=2.0.1 RUNBOOKS_API_URL="$API" RUNBOOKS_TOKEN_URL="http://127.0.0.1:$PORT/nope" RUNBOOKS_CLIENT_ID=ci RUNBOOKS_CLIENT_SECRET=s; then fail "bad token url should fail"; else
  grep -q "could not fetch a token" "$WORK/stderr" && pass "token endpoint refuses: clear error" || fail "token url message"
fi

if run "${PUSH[@]}" RUNBOOK_VERSION=3.0.0 RUNBOOKS_API_URL="$API" RUNBOOKS_TOKEN=bad; then fail "401 should fail"; else
  grep -q "answered 401" "$WORK/stderr" && pass "401 fails" || fail "401 message"
fi

# --- skipped: no URL or no credentials (the runbooks-publish client is a user gate) ---
n=$(requests)
run "${PUSH[@]}" RUNBOOKS_TOKEN=good-token && [ "$(output outcome)" = skipped ] \
  && grep -q '::notice::publish-runbook: not published: no api-url. Lint passed; node-demo@1.2.3+abcdef0' "$WORK/stdout" \
  && [ "$(requests)" = "$n" ] && pass "no api-url: notice, skipped, succeeds" || fail "skip without url"
run "${PUSH[@]}" RUNBOOKS_API_URL="$API" RUNBOOKS_TOKEN_URL="http://127.0.0.1:$PORT/token" RUNBOOKS_CLIENT_ID=ci \
  && [ "$(output outcome)" = skipped ] && grep -q 'not published: no runbooks:publish credentials (token, or token-url + client-id + client-secret)\. Lint passed' "$WORK/stdout" \
  && [ "$(requests)" = "$n" ] && pass "no client secret: notice, skipped, succeeds" || fail "skip without credentials"

run "${PUSH[@]}" RUNBOOK_DRY_RUN=true RUNBOOKS_API_URL="$API" RUNBOOKS_TOKEN=good-token && [ "$(output outcome)" = dry-run ] \
  && grep -qx "publish-runbook (dry run): PUT http://127.0.0.1:$PORT/runbooks/v1/sources/node-demo/versions/1.2.3%2Babcdef0" "$WORK/stdout" \
  && grep -q '"docs/runbooks/down.md": "<' "$WORK/stdout" && [ "$(requests)" = "$n" ] \
  && pass "dry run: prints the request, sends nothing" || fail "dry run"
run "${PUSH[@]}" RUNBOOK_DRY_RUN=true && grep -qxF "publish-runbook (dry run): PUT <api-url>/sources/node-demo/versions/1.2.3+abcdef0" "$WORK/stdout" \
  && pass "dry run without an api-url" || fail "dry run without url"

# Technology inventory (runbooks-0 5.1): summarized in a dry run; a file that
# does not parse is a warning annotation and the publish goes on.
printf -- '- not a mapping\n' > deploy.yaml
run "${PUSH[@]}" RUNBOOK_DRY_RUN=true && [ "$(output outcome)" = dry-run ] \
  && grep -qF '::warning title=technology inventory::deploy.yaml: expected a YAML mapping' "$WORK/stdout" \
  && grep -q '"datastores": \[' "$WORK/stdout" && grep -q '"postgres"' "$WORK/stdout" \
  && pass "inventory: dry run summarizes it; an unreadable deploy.yaml is a warning annotation" || fail "inventory warning"
rm -f deploy.yaml

# Declared dependency graph (runbooks-0 6.1): deploy.yaml's name and
# dependencies go out as `deploy`; an entry that is not a slug is a warning.
printf 'name: demo\ndependencies:\n  services: [auth, Bad_Name]\n  datastores: [postgres]\n' > deploy.yaml
run "${PUSH[@]}" RUNBOOK_VERSION=4.0.0 RUNBOOKS_API_URL="$API" RUNBOOKS_TOKEN=good-token && [ "$(output outcome)" = created ] \
  && [ "$(last '.keys | join(",")')" = "bundle,deploy,gitSha,inventory,manifest,runbookSpaceKey" ] \
  && [ "$(last '.body.deploy | [.name, (.services | join(" ")), (.datastores | join(" "))] | join(",")')" = "demo,auth,postgres" ] \
  && grep -qF '::warning title=dependency graph::deploy.yaml: dependencies.services "Bad_Name" is not a slug; left out of the dependency graph' "$WORK/stdout" \
  && ! grep -q 'title=technology inventory::deploy.yaml: dependencies' "$WORK/stdout" \
  && pass "deploy: sent with the body; a non-slug entry is a dependency graph warning" || fail "deploy"
rm -f deploy.yaml

# Failure policies (runbooks-0 6.4): sent with the manifest; a behaviour
# without its settings is a lint error, a critical edge without one a warning.
cp -R "$WORK/repo" "$WORK/policy"
cat >> "$WORK/policy/runbook.yaml" <<'YAML'
dependsOn:
  - { target: docs, kind: service, criticality: optional, failurePolicy: { behaviour: circuit-breaker, userImpact: No docs., breaker: { failureThreshold: 5, resetTimeoutMs: 30000 } } }
  - { target: auth, kind: service, criticality: critical, failureMode: Logins fail. }
YAML
(cd "$WORK/policy" && run "${PUSH[@]}" RUNBOOK_VERSION=6.0.0 RUNBOOKS_API_URL="$API" RUNBOOKS_TOKEN=good-token) && [ "$(output outcome)" = created ] \
  && [ "$(last '.dependsOn[0].failurePolicy.breaker | [.failureThreshold, .resetTimeoutMs] | join(",")')" = "5,30000" ] \
  && grep -qF 'title=critical-dependency-has-failure-policy::dependsOn.1.failurePolicy: critical dependency "auth" has no failurePolicy' "$WORK/stdout" \
  && pass "failure policy: sent with the manifest; a critical edge without one is a warning" || fail "failure policy"
sed -i.bak 's/, breaker: { failureThreshold: 5, resetTimeoutMs: 30000 }//' "$WORK/policy/runbook.yaml"
if (cd "$WORK/policy" && run "${PUSH[@]}" RUNBOOKS_API_URL="$API" RUNBOOKS_TOKEN=good-token); then fail "incomplete failure policy should fail"; else
  grep -qF 'title=failure-policy-complete::dependsOn.0.failurePolicy.breaker: dependency "docs" has behaviour "circuit-breaker" but no breaker' "$WORK/stdout" \
    && pass "failure policy: circuit-breaker without breaker settings fails" || fail "incomplete failure policy"
fi

# --- cross-service workflow steps (runbooks-0 7.1) ------------------------
cp -R "$WORK/repo" "$WORK/flow"
cat >> "$WORK/flow/runbook.yaml" <<'YAML'
workflows:
  - id: sign-up
    name: Sign up
    steps:
      - id: request
        name: Request the email
        type: produce
        service: auth
        topic: email.send-requested
        success: { signal: On the topic. }
        failurePolicy: { behaviour: queue-and-retry, userImpact: Late. }
        recovery: { procedure: outbox-relay-backlog, source: platform-technology }
      - id: send
        name: Send the email
        type: consume
        service: emailer
        topic: email.send-requested
        success: { signal: Sent. }
        failurePolicy: { behaviour: retry, userImpact: No email., retry: { attempts: 5 } }
        recovery: { procedure: kafka-consumer-lag, source: platform-technology }
YAML
(cd "$WORK/flow" && run "${PUSH[@]}" RUNBOOK_VERSION=7.0.0 RUNBOOKS_API_URL="$API" RUNBOOKS_TOKEN=good-token) && [ "$(output outcome)" = created ] \
  && [ "$(last '.workflows[0].steps[1] | [.type, .topic, .recovery.source] | join(",")')" = "consume,email.send-requested,platform-technology" ] \
  && pass "workflow: flow steps sent with the manifest" || fail "workflow flow steps"
sed -i.bak 's/, retry: { attempts: 5 }//' "$WORK/flow/runbook.yaml"
if (cd "$WORK/flow" && run "${PUSH[@]}" RUNBOOKS_API_URL="$API" RUNBOOKS_TOKEN=good-token); then fail "incomplete flow step should fail"; else
  grep -qF 'title=failure-policy-complete::workflows.0.steps.1.failurePolicy.retry: step "send" of workflow "sign-up" has behaviour "retry" but no retry' "$WORK/stdout" \
    && pass "workflow: a step's retry policy without retry settings fails" || fail "incomplete flow step"
fi

# --- a workflow's topics (runbooks-0 7.2) ---------------------------------
sed -i.bak 's/behaviour: retry/behaviour: queue-and-retry/; s/type: produce/type: consume/' "$WORK/flow/runbook.yaml"
if (cd "$WORK/flow" && run "${PUSH[@]}" RUNBOOKS_API_URL="$API" RUNBOOKS_TOKEN=good-token); then fail "a topic nobody produces should fail"; else
  grep -qF 'title=workflow-topic-produced::workflows.0.steps.1.topic: step "send" of workflow "sign-up" consumes "email.send-requested", which nobody produces' "$WORK/stdout" \
    && pass "workflow: a topic nobody produces fails" || fail "workflow topic without a producer"
fi

# --- server answers -------------------------------------------------------
cp -R "$WORK/repo" "$WORK/drift" && echo "SERVER_DRIFT" >> "$WORK/drift/docs/runbooks/down.md"
(cd "$WORK/drift" && run "${PUSH[@]}" RUNBOOK_VERSION=5.0.0 RUNBOOKS_API_URL="$API" RUNBOOKS_TOKEN=good-token) && [ "$(output outcome)" = created ] \
  && grep -qF '::warning file=deploy.yaml,title=dependency-unseen::service "authz" is declared but was not seen' "$WORK/stdout" \
  && grep -qF '::warning file=runbook.yaml,title=dependency-undeclared::dependsOn: service "rates" was seen but is not declared' "$WORK/stdout" \
  && [ "$(grep -c 'title=procedure-unused' "$WORK/stdout")" = 1 ] && [ "$(output warnings)" = 3 ] \
  && pass "201 with warnings: dependency drift annotated, the lint's own not repeated" || fail "server warnings"
cp -R "$WORK/repo" "$WORK/lint422" && echo "SERVER_LINT" >> "$WORK/lint422/docs/runbooks/down.md"
if (cd "$WORK/lint422" && run "${PUSH[@]}" RUNBOOKS_API_URL="$API" RUNBOOKS_TOKEN=good-token); then fail "422 should fail"; else
  grep -qF '::error file=docs/runbooks/down.md,line=3,title=link-resolves::link "x.md" does not resolve' "$WORK/stdout" \
    && grep -q "refused (422)" "$WORK/stderr" && pass "422: server lint issues annotated, step fails" || fail "422 issues"
fi
cp -R "$WORK/repo" "$WORK/plain422" && echo "SERVER_PLAIN" >> "$WORK/plain422/docs/runbooks/down.md"
if (cd "$WORK/plain422" && run "${PUSH[@]}" RUNBOOKS_API_URL="$API" RUNBOOKS_TOKEN=good-token); then fail "plain 422 should fail"; else
  grep -q unprocessable "$WORK/stderr" && pass "422 without issues: body printed" || fail "plain 422"
fi
cp -R "$WORK/repo" "$WORK/boom" && sed -i.bak 's/^key: node-demo/key: boom/' "$WORK/boom/runbook.yaml"
# The alert rules carry their source key (runbooks-0 4.3): re-key them too.
sed -i.bak 's/node-demo/boom/g' "$WORK/boom/grafana/provisioning/alerting/alerts.yaml"
if (cd "$WORK/boom" && run "${PUSH[@]}" RUNBOOKS_API_URL="$API" RUNBOOKS_TOKEN=good-token); then fail "500 should fail"; else
  grep -q "answered 500" "$WORK/stderr" && pass "5xx fails" || fail "5xx message"
fi

# --- input errors -----------------------------------------------------------
if run RUNBOOK_MODE=sometimes; then fail "bad mode should fail"; else grep -q "mode must be auto, lint or publish" "$WORK/stderr" && pass "bad mode" || fail "bad mode message"; fi
if run RUNBOOK_PATH=nowhere; then fail "missing manifest should fail"; else grep -q "manifest not found: nowhere$" "$WORK/stderr" && pass "missing manifest" || fail "missing manifest message"; fi
if run RUNBOOK_CLI=/nope/cli.cjs; then fail "missing CLI should fail"; else grep -q "CLI not found" "$WORK/stderr" && pass "missing CLI" || fail "missing CLI message"; fi
if run "${PUSH[@]}" RUNBOOK_VERSION='bad version' RUNBOOKS_TOKEN=good-token; then fail "bad version should fail"; else grep -q "version label is not valid" "$WORK/stderr" && pass "invalid version label" || fail "bad version message"; fi
mkdir -p "$WORK/nopkg" && cp -R "$WORK/repo/runbook.yaml" "$WORK/repo/docs" "$WORK/repo/grafana" "$WORK/nopkg/"
if (cd "$WORK/nopkg" && run "${PUSH[@]}" RUNBOOKS_TOKEN=good-token); then fail "no version should fail"; else grep -q "version is required" "$WORK/stderr" && pass "no package.json and no version" || fail "no version message"; fi
(cd "$WORK/nopkg" && run "${PUSH[@]}" RUNBOOK_GIT_SHA='' RUNBOOK_VERSION=9.9.9 RUNBOOK_DRY_RUN=true) && [ "$(output version)" = 9.9.9 ] \
  && pass "explicit version without a sha" || fail "explicit version"

# A CLI that crashes (exit 2), or lints clean but cannot build the payload:
# shell scripts, run by a `node` on PATH that hands them to bash.
cat > "$WORK/crash.cjs" <<'SH'
echo "agrippa-runbook: boom" >&2; exit 2
SH
cat > "$WORK/nopayload.cjs" <<'SH'
if [ "$1" = lint ]; then echo '{"ok":true,"errors":0,"warnings":0,"issues":[]}'; exit 0; fi
echo "agrippa-runbook payload: procedure file docs/x.md not found" >&2; exit 1
SH
mkdir -p "$WORK/bin" && printf '#!/usr/bin/env bash\nexec bash "$@"\n' > "$WORK/bin/node" && chmod +x "$WORK/bin/node"
if PATH="$WORK/bin:$PATH" run RUNBOOK_CLI="$WORK/crash.cjs"; then fail "CLI crash should fail"; else
  grep -q "agrippa-runbook: boom" "$WORK/stderr" && grep -q "lint failed (exit 2)" "$WORK/stderr" && pass "CLI exit 2: stderr shown, step fails" || fail "CLI crash message"
fi
if PATH="$WORK/bin:$PATH" run RUNBOOK_CLI="$WORK/nopayload.cjs" "${PUSH[@]}" RUNBOOKS_TOKEN=good-token; then fail "payload failure should fail"; else
  grep -q "docs/x.md not found" "$WORK/stderr" && grep -q "could not build the publish body" "$WORK/stderr" && pass "payload failure: stderr shown, step fails" || fail "payload message"
fi

echo
if [ "$fails" -gt 0 ]; then echo "$fails failure(s)"; exit 1; fi
echo "all publish-runbook tests passed"
