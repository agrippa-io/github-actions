#!/usr/bin/env bash
# Tests for ci-local run: behind-base refusal, docs-only skip, full run, attestation.
set -euo pipefail
BIN="$(cd "$(dirname "$0")" && pwd)/ci-local"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export CI_LOCAL_SKIP_INSTALL=1 CI_LOCAL_BASE=main GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t CI_LOCAL_SKIP_GITLEAKS=1
fail() { echo "FAIL: $*"; exit 1; }

git init -q --bare -b main "$T/origin.git"
git clone -q "$T/origin.git" "$T/work" 2>/dev/null
cd "$T/work"; git checkout -q -b main
echo "{\"scripts\":{\"ci:local\":\"echo ran > $T/ran.txt\"}}" > package.json
echo a > a.txt; git add .; git commit -qm init; git push -q origin main

# 1. code change: runs ci:local, writes attestation
git checkout -q -b feat; echo b >> a.txt; git commit -qam code
"$BIN" run >/dev/null
[ -f "$T/ran.txt" ] || fail "ci:local did not run"
sha=$(git rev-parse HEAD)
grep -q '"result":"passed"' ".git/ci-local/$sha.json" || fail "attestation missing"

# 2. docs-only: skipped
rm "$T/ran.txt"; echo x > r.md; git add .; git reset -q; git checkout -q main; git checkout -q -b docs
echo d > d.md; git add .; git commit -qm docs
"$BIN" run >/dev/null
[ ! -f "$T/ran.txt" ] || fail "docs-only should skip"
grep -q skipped-docs-only ".git/ci-local/$(git rev-parse HEAD).json" || fail "docs attestation"

# 3. behind base: refused
git checkout -q main; echo m > m.txt; git add .; git commit -qm m; git push -q origin main
git checkout -q feat
if "$BIN" run >/dev/null 2>&1; then fail "should refuse when behind"; fi

# 4. failing ci:local: no attestation
git rebase -q main
echo '{"scripts":{"ci:local":"exit 1"}}' > package.json; git commit -qam bad
if "$BIN" run >/dev/null 2>&1; then fail "should fail"; fi
[ ! -f ".git/ci-local/$(git rev-parse HEAD).json" ] || fail "no attestation on failure"

# 5. post without attestation refused
if "$BIN" post HEAD >/dev/null 2>&1; then fail "post needs attestation"; fi
# 6. no package.json: falls back to ci-local.sh; neither: fails
git checkout -q main; git checkout -q -b shell
git rm -q package.json; printf 'echo shell > %s/shell.txt\n' "$T" > ci-local.sh; git add .; git commit -qm sh
"$BIN" run >/dev/null
[ -f "$T/shell.txt" ] || fail "ci-local.sh did not run"
git rm -q ci-local.sh; git commit -qm none
if "$BIN" run >/dev/null 2>&1; then fail "no gates should fail"; fi

# 7. package.json without a ci:local script: falls back to ci-local.sh
git reset -q --hard HEAD~1; git rm -q ci-local.sh; echo '{"name":"x"}' > package.json
printf 'echo pkg > %s/pkg.txt\n' "$T" > ci-local.sh; git add .; git commit -qm pkg
"$BIN" run >/dev/null
[ -f "$T/pkg.txt" ] || fail "fallback with package.json lacking ci:local"

# 8. gitleaks: a committed secret fails the run; a clean branch passes (skipped when gitleaks is absent)
if command -v gitleaks >/dev/null 2>&1; then
  git checkout -q main; git checkout -q -b leak
  printf 'token = "%s"\n' "ghp_$(printf 'aB3dE5fG7hJ9kL1mN3pQ5rS7tU9vW1xY3zA5' | head -c 36)" > leak.txt; git add .; git commit -qm leak
  if CI_LOCAL_SKIP_GITLEAKS=0 "$BIN" run >/dev/null 2>&1; then fail "gitleaks should fail on a secret"; fi
  CI_LOCAL_SKIP_GITLEAKS=1 "$BIN" run >/dev/null || fail "skip switch should pass"
  git checkout -q main; git checkout -q -b clean; echo c > c.txt; git add .; git commit -qm clean
  CI_LOCAL_SKIP_GITLEAKS=0 "$BIN" run >/dev/null || fail "gitleaks should pass a clean branch"
fi

# 9. stop: ends this checkout's run, reports interrupted (not gates failed), leaves another checkout's run alone
git checkout -q main; git checkout -q -b stopme; echo s >> a.txt; git commit -qam s
echo "{\"scripts\":{\"ci:local\":\"sleep 30\"}}" > package.json; git commit -qam slow
git worktree add -q "$T/other" -b other main
( cd "$T/other"; echo o >> a.txt; git commit -qam o; echo "{\"scripts\":{\"ci:local\":\"sleep 30\"}}" > package.json; git commit -qam slow2
  "$BIN" run >"$T/other.log" 2>&1 ) & OTHER=$!
"$BIN" run >"$T/stop.log" 2>&1 & RUN=$!
for _ in $(seq 40); do [ -f .git/ci-local/running.pid ] && [ -f "$T/other/.git" ] && sleep 1 && break; sleep 0.25; done
"$BIN" stop >/dev/null
wait $RUN && fail "stopped run should fail"
grep -q "interrupted" "$T/stop.log" || fail "stop should report interrupted"
grep -q "gates failed" "$T/stop.log" && fail "stop must not report gates failed"
kill -0 $OTHER 2>/dev/null || fail "stop ended another checkout's run"
(cd "$T/other" && "$BIN" stop >/dev/null); wait $OTHER || true
"$BIN" stop | grep -q "no run" || fail "stop with no run"
echo "ci-local tests passed"

# 4. run from a hook: git's env (GIT_DIR, GIT_INDEX_FILE) must not reach ci:local
git checkout -q main; git pull -q origin main 2>/dev/null || true; git checkout -q -b hookenv; echo h >> a.txt; git commit -qam hookenv
echo "{\"scripts\":{\"ci:local\":\"env | grep -qE '^GIT_(DIR|INDEX_FILE|WORK_TREE)=' && exit 1 || echo ran > $T/ran.txt\"}}" > package.json; git commit -qam pkg
rm -f "$T/ran.txt"
GIT_DIR="$(pwd)/.git" GIT_INDEX_FILE="$(pwd)/.git/index" "$BIN" run >/dev/null || fail "git hook env leaked into ci:local"
[ -f "$T/ran.txt" ] || fail "ci:local did not run under a hook env"
echo "ok: hook env cleared"

# 9. upload: an unreachable CI_SERVICE_URL must not fail run, and a passing run still attests
git checkout -q main; git checkout -q -b upl; echo u >> a.txt
echo '{"scripts":{"ci:local":"true"}}' > package.json; git add .; git commit -qm upl
CI_SERVICE_URL=http://127.0.0.1:1 CI_SERVICE_KEY=k "$BIN" run >/dev/null 2>&1 || fail "upload failure must not fail run"
[ -f ".git/ci-local/$(git rev-parse HEAD).json" ] || fail "attestation after failed upload"
echo "ci-local upload tests passed"

# 10. workflow gate check: an ungated PR job fails the run; a gated or exempt one passes
git checkout -q main; git checkout -q -b gate; mkdir -p .github/workflows
echo '{"scripts":{"ci:local":"true"}}' > package.json
printf 'on:\n  pull_request:\njobs:\n  lint:\n    runs-on: x\n    steps: []\n' > .github/workflows/a.yml
git add .; git commit -qm ungated
if "$BIN" run >/dev/null 2>&1; then fail "ungated PR job should fail"; fi
# shellcheck disable=SC2016
printf 'on:\n  pull_request:\njobs:\n  lint:\n    if: ${{ vars.CI_MODE != '"'"'local'"'"' }}\n    runs-on: x\n    steps: []\n  more:\n    needs: [lint]\n    runs-on: x\n    steps: []\n  rel: # ci-gate: exempt release\n    runs-on: x\n    steps: []\n' > .github/workflows/a.yml
git commit -qam gated
"$BIN" run >/dev/null || fail "gated jobs should pass"
printf 'on: push\njobs:\n  lint:\n    runs-on: x\n    steps: []\n' > .github/workflows/a.yml
git commit -qam pushonly
"$BIN" run >/dev/null || fail "push-only workflow needs no gate"
echo "ok: gate check"
