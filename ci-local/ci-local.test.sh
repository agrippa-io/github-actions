#!/usr/bin/env bash
# Tests for ci-local run: behind-base refusal, docs-only skip, full run, attestation.
set -euo pipefail
BIN="$(cd "$(dirname "$0")" && pwd)/ci-local"
# the .md lint is enforced by default; the fixtures below are not about it (section 10b is)
export CI_LOCAL_MD_LINT=skip
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export CI_LOCAL_SKIP_INSTALL=1 CI_LOCAL_BASE=main GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t CI_LOCAL_SKIP_GITLEAKS=1
export CI_LOCAL_QUEUE_DIR="$T/queue" # never the real queue of this machine
# never the real ~/.ci-local/env: it names the live CI service, and the fake runs below would post there
export CI_LOCAL_ENV_FILE="$T/empty-env"; : > "$CI_LOCAL_ENV_FILE"
unset CI_SERVICE_URL CI_SERVICE_KEY CI_SERVICE_KEY_FILE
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
export CI_LOCAL_MD_LINT=warn # these workflows test the gate check, not the .md lint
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

# 10b. workflow .md lint: the push-only workflow above has no paths-ignore: a failure by default,
# a warning with CI_LOCAL_MD_LINT=warn, nothing with skip; a paths-ignore workflow passes
unset CI_LOCAL_MD_LINT
git commit -q --allow-empty -m lint1
if env -u CI_LOCAL_MD_LINT "$BIN" run >/dev/null 2>&1; then fail "the .md lint is enforced by default"; fi
git commit -q --allow-empty -m lint2
out=$(CI_LOCAL_MD_LINT=warn "$BIN" run 2>&1) || fail "a .md lint warning must not fail the run"
case "$out" in *"lacks paths-ignore"*) ;; *) fail ".md lint should warn" ;; esac
git commit -q --allow-empty -m lint3
out=$(CI_LOCAL_MD_LINT=skip "$BIN" run 2>&1) || fail "skipped .md lint should pass"
case "$out" in *"lacks paths-ignore"*) fail "skipped .md lint should print nothing" ;; esac
printf "on:\n  push:\n    branches: [main]\n    paths-ignore: ['**/*.md']\njobs:\n  lint:\n    runs-on: x\n    steps: []\n" > .github/workflows/a.yml
git commit -qam mdok
env -u CI_LOCAL_MD_LINT "$BIN" run >/dev/null || fail "a paths-ignore workflow should pass the .md lint"
echo "ok: md lint"

# 11. queue: at most CI_LOCAL_PARALLEL runs work at once, oldest first; dead tickets are dropped;
# a run inside another run's gates does not queue
git checkout -q main; git checkout -q -b queue
cat > "$T/gate.sh" <<'GATE'
#!/usr/bin/env bash
mkdir "$T/active.$$"; find "$T" -maxdepth 1 -name 'active.*' | wc -l >> "$T/seen"
echo "$CI_LOCAL_TEST_NAME" >> "$T/order"; sleep 3; rmdir "$T/active.$$"
GATE
echo "{\"scripts\":{\"ci:local\":\"bash $T/gate.sh\"}}" > package.json; git add .; git commit -qm queue
for i in 1 2 3 4; do git worktree add -q --detach "$T/q$i" HEAD; done
unset CI_LOCAL_IN_SLOT
export T CI_LOCAL_QUEUE_BEAT=1
mkdir -p "$CI_LOCAL_QUEUE_DIR"
touch -t 202001010000 "$CI_LOCAL_QUEUE_DIR/0000000001-0000001.ticket" "$CI_LOCAL_QUEUE_DIR/0000000001-0000002.ticket"
pids=()
for i in 1 2 3 4; do
  ( cd "$T/q$i"; CI_LOCAL_TEST_NAME=$i CI_LOCAL_PARALLEL=2 exec "$BIN" run >"$T/q$i.log" 2>&1 ) & pids+=($!)
  sleep 1.1
done
for p in "${pids[@]}"; do wait "$p" || { cat "$T"/q*.log; fail "queued run failed"; }; done
[ "$(sort -n "$T/seen" | tail -1 | tr -d ' ')" = 2 ] || fail "queue should allow 2 at once, saw: $(tr '\n' ' ' < "$T/seen")"
[ "$(tr -d '\n' < "$T/order")" = 1234 ] || fail "queue order: $(tr '\n' ' ' < "$T/order")"
grep -q "waiting for a free slot (2 at a time" "$T/q4.log" || fail "a waiting run should say so"
[ -z "$(ls -A "$CI_LOCAL_QUEUE_DIR")" ] || fail "tickets left behind: $(ls "$CI_LOCAL_QUEUE_DIR")"

# a live ticket holds the only slot: a nested run passes; `stop` ends a waiting run; a run whose base
# moved while it waited is refused
echo '{"scripts":{"ci:local":"true"}}' > package.json; git commit -qam quick
HELD="$CI_LOCAL_QUEUE_DIR/0000000001-0000001.ticket"
( while :; do touch "$HELD"; sleep 1; done ) & HOLD=$!
sleep 0.5
wait_for_waiting() { for _ in $(seq 40); do grep -q waiting "$1" && return; sleep 0.25; done; fail "run should wait for the held slot"; }
CI_LOCAL_PARALLEL=1 CI_LOCAL_IN_SLOT=1 "$BIN" run >/dev/null || fail "a nested run should not queue"
CI_LOCAL_PARALLEL=1 "$BIN" run >"$T/stopwait.log" 2>&1 & RUN=$!
wait_for_waiting "$T/stopwait.log"; "$BIN" stop >/dev/null
if wait "$RUN"; then fail "a stopped waiting run should fail"; fi
[ "$(ls "$CI_LOCAL_QUEUE_DIR")" = "$(basename "$HELD")" ] || fail "a stopped waiting run left its ticket"
CI_LOCAL_PARALLEL=1 "$BIN" run >"$T/moved.log" 2>&1 & RUN=$!
wait_for_waiting "$T/moved.log"
git worktree add -q --detach "$T/mover" origin/main
( cd "$T/mover"; echo z > z.txt; git add .; git commit -qm z; git push -q origin HEAD:main )
kill "$HOLD"; wait "$HOLD" 2>/dev/null || true; rm -f "$HELD"
if wait "$RUN"; then fail "a base that moved during the wait should refuse the run"; fi
grep -q "behind origin/main" "$T/moved.log" || fail "refusal should name the base"
if CI_LOCAL_PARALLEL=lots "$BIN" run >/dev/null 2>&1; then fail "a bad limit should be refused"; fi
echo "ok: queue"

# 11b. test counts: while a queued run works, <ticket>.tests.json beside its ticket holds what the
# gates' output says; a passing run leaves them as the repo's expected total, a failing gate still
# fails through the pipe, and nothing is left in the queue directory
git checkout -q -b counts origin/main
cat > "$T/tests-gate.sh" <<'EOS'
echo " ✓ src/a.test.ts (9 tests) 5ms"
echo " ❯ src/b.test.ts (3 tests | 1 failed) 3ms"
cp "$CI_LOCAL_QUEUE_DIR"/*.tests.json "$T/tests-seen.json" 2>/dev/null || true
sleep 2; cp "$CI_LOCAL_QUEUE_DIR"/*.tests.json "$T/tests-seen.json"
echo "      Tests  1 failed | 11 passed (12)"
exit "${GATE_RC:-0}"
EOS
echo "{\"scripts\":{\"ci:local\":\"bash $T/tests-gate.sh\"}}" > package.json; git add .; git commit -qm counts
CI_LOCAL_TOTALS_DIR="$T/totals" "$BIN" run >"$T/counts.log" 2>&1 || { cat "$T/counts.log"; fail "a counted run should pass"; }
grep -q "src/a.test.ts (9 tests)" "$T/counts.log" || fail "the gates' output should pass through the counter"
grep -q '"passed":11,"failed":1,"skipped":0,"total":12,"expected":null' "$T/tests-seen.json" || fail "counts while running: $(cat "$T/tests-seen.json")"
[ -z "$(ls -A "$CI_LOCAL_QUEUE_DIR")" ] || fail "counts left in the queue: $(ls "$CI_LOCAL_QUEUE_DIR")"
slug_file="$T/totals/$(git remote get-url origin | sed -e 's/\.git$//' | tr '/' '_').json"
grep -q '"total":12' "$slug_file" || fail "a passing run should save its totals: $(ls "$T/totals" 2>&1)"
rm -rf "$T/totals"; mkdir -p "$T/totals"; echo '{"total":40}' > "$slug_file"
if GATE_RC=3 CI_LOCAL_TOTALS_DIR="$T/totals" "$BIN" run >"$T/counts.log" 2>&1; then fail "a failing gate should fail through the counter"; fi
grep -q "gates failed" "$T/counts.log" || fail "a failing counted run should say the gates failed"
grep -q '"expected":40' "$T/tests-seen.json" || fail "expected should come from the last passing run: $(cat "$T/tests-seen.json")"
grep -q '"total":40' "$slug_file" || fail "a failing run should not replace the totals"
CI_LOCAL_TEST_COUNTS=0 CI_LOCAL_TOTALS_DIR="$T/off" "$BIN" run >/dev/null 2>&1 || fail "CI_LOCAL_TEST_COUNTS=0 should still run the gates"
[ ! -d "$T/off" ] || fail "CI_LOCAL_TEST_COUNTS=0 should save nothing"
echo "ok: test counts"

# 12. CI_LOCAL_REBASE=1: a run whose base moved while it waited for a slot rebases and goes on with
# the new head; a rebase that conflicts is aborted and refused, the branch left as it was; so are a
# dirty checkout and a detached HEAD
git checkout -q -b rebase-wait origin/main
echo '{"scripts":{"ci:local":"true"}}' > package.json; echo w > w.txt; git add .; git commit -qm wait
before=$(git rev-parse HEAD)
( while :; do touch "$HELD"; sleep 1; done ) & HOLD=$!
sleep 0.5
CI_LOCAL_REBASE=1 CI_LOCAL_PARALLEL=1 "$BIN" run >"$T/rebased.log" 2>&1 & RUN=$!
wait_for_waiting "$T/rebased.log"
( cd "$T/mover"; git fetch -q origin; git reset -q --hard origin/main; echo y > y.txt; git add .; git commit -qm y; git push -q origin HEAD:main )
kill "$HOLD"; wait "$HOLD" 2>/dev/null || true; rm -f "$HELD"
wait "$RUN" || { cat "$T/rebased.log"; fail "CI_LOCAL_REBASE: a base that moved during the wait should be rebased onto, not refused"; }
grep -q "rebased onto origin/main" "$T/rebased.log" || fail "a rebase should be said"
after=$(git rev-parse HEAD)
[ "$after" != "$before" ] || fail "HEAD should have moved to the rebased commit"
git merge-base --is-ancestor origin/main HEAD || fail "the rebased head should contain the base"
grep -q '"result":"passed"' ".git/ci-local/$after.json" || fail "the attestation should be for the rebased head"
[ ! -f ".git/ci-local/$before.json" ] || fail "no attestation for the head from before the rebase"

# the repo's gates do not see ci-local's own CI_LOCAL_REBASE (fu-53)
git checkout -q -b rebase-env origin/main
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "[${CI_LOCAL_REBASE:-}]" > "%s/rebase-env.txt"\n' "$T" > gate.sh; chmod +x gate.sh
echo '{"scripts":{"ci:local":"./gate.sh"}}' > package.json; git add .; git commit -qm env
CI_LOCAL_REBASE=1 "$BIN" run >"$T/env.log" 2>&1 || { cat "$T/env.log"; fail "rebase-env run failed"; }
[ "$(cat "$T/rebase-env.txt")" = "[]" ] || fail "the gates should not see CI_LOCAL_REBASE: $(cat "$T/rebase-env.txt")"
git checkout -q rebase-wait

git checkout -q -b rebase-conflict origin/main
echo mine > y.txt; git add .; git commit -qm mine
( cd "$T/mover"; echo theirs > y.txt; git commit -qam theirs; git push -q origin HEAD:main )
before=$(git rev-parse HEAD)
if CI_LOCAL_REBASE=1 "$BIN" run >"$T/conflict.log" 2>&1; then fail "a rebase that conflicts should refuse the run"; fi
grep -q "behind origin/main and does not rebase cleanly" "$T/conflict.log" || fail "a conflict should be named: $(cat "$T/conflict.log")"
[ "$(git rev-parse HEAD)" = "$before" ] || fail "a conflicting rebase should leave the branch as it was"
[ -z "$(git status --porcelain)" ] || fail "a conflicting rebase should be aborted"
[ ! -d "$(git rev-parse --git-path rebase-merge)" ] || fail "no rebase should be left under way"

git checkout -q -b rebase-dirty origin/main~1
echo d > dirty.txt; git add .; git commit -qm dirty; echo more >> dirty.txt
if CI_LOCAL_REBASE=1 "$BIN" run >"$T/dirty.log" 2>&1; then fail "a dirty checkout should not be rebased"; fi
grep -q "uncommitted changes" "$T/dirty.log" || fail "a dirty checkout should be named"
git checkout -q -- dirty.txt; git checkout -q --detach
if CI_LOCAL_REBASE=1 "$BIN" run >"$T/detached.log" 2>&1; then fail "a detached HEAD should not be rebased"; fi
grep -q "is detached" "$T/detached.log" || fail "a detached HEAD should be named"
git checkout -q rebase-dirty
CI_LOCAL_REBASE=1 "$BIN" run >"$T/start.log" 2>&1 || { cat "$T/start.log"; fail "CI_LOCAL_REBASE: a branch behind at the start should be rebased"; }
git merge-base --is-ancestor origin/main HEAD || fail "the branch should contain the base after the run"
echo "ok: CI_LOCAL_REBASE"

# A large diff is not docs-only: its file list is bigger than a pipe buffer, so a pipe into
# `grep -q` (which exits at the first match) ends the writer with SIGPIPE and, under pipefail,
# used to read as "every file is .md".
git checkout -q -b large-diff origin/main
echo "{\"scripts\":{\"ci:local\":\"echo ran > $T/large.txt\"}}" > package.json
mkdir big; for i in $(seq 1 4000); do : > "big/a-long-file-name-to-fill-the-pipe-buffer-$i.txt"; done
git add .; git commit -qm large
"$BIN" run >"$T/large.log" 2>&1 || { cat "$T/large.log"; fail "a large diff should run the gates"; }
[ -f "$T/large.txt" ] || fail "a large diff with code files should not be skipped as docs-only"
grep -q '"result":"passed"' ".git/ci-local/$(git rev-parse HEAD).json" || fail "a large diff should be attested as passed"
echo "ok: large diff is not docs-only"

# Drift (ui-scaffold-1 2.2): a warning only, reported to the PR as one updated comment.
git checkout -q -b drift origin/main
echo '{"scripts":{"ci:local":"true"}}' > package.json
echo '{"panels":{}}' > agrippa-ui.config.json
mkdir -p node_modules/.bin
printf '#!/bin/sh\necho "panel rate-card: form is missing: currency"\nexit 2\n' > node_modules/.bin/agrippa-ui; chmod +x node_modules/.bin/agrippa-ui
git add -f .; git commit -qm drift
"$BIN" run >"$T/drift.log" 2>&1 || { cat "$T/drift.log"; fail "drift must not fail the run"; }
grep -q "WARNING drift" "$T/drift.log" || fail "drift should be warned about"
sha=$(git rev-parse HEAD)
[ "$(cat ".git/ci-local/$sha.drift.rc")" = 2 ] || fail "drift status not kept"
grep -q "missing: currency" ".git/ci-local/$sha.drift.txt" || fail "drift report not kept"
CI_LOCAL_SKIP_DRIFT=1 "$BIN" run >"$T/nodrift.log" 2>&1 || fail "skip run"
! grep -q "WARNING drift" "$T/nodrift.log" || fail "CI_LOCAL_SKIP_DRIFT should skip"

# the comment: a fake gh records what ci-local posts
mkdir -p "$T/bin"
cat > "$T/bin/gh" <<'GH'
#!/bin/sh
echo "$*" >> "$GH_LOG"
case "$1 $2" in
  "pr list") echo 7 ;;
  "pr comment") ;;
  "api repos/o/r/issues/7/comments") [ -z "$GH_EXISTING" ] || echo 99 ;;
esac
GH
chmod +x "$T/bin/gh"
git remote set-url origin git@github.com:o/r.git
export GH_LOG="$T/gh.log"; : > "$GH_LOG"
(PATH="$T/bin:$PATH" "$BIN" drift-comment "$sha") >"$T/cd.log" 2>&1 || true
grep -q "^pr comment 7 --repo o/r" "$GH_LOG" || fail "a new drift comment should be posted: $(cat "$GH_LOG") $(cat "$T/cd.log")"
: > "$GH_LOG"
(GH_EXISTING=1 PATH="$T/bin:$PATH" "$BIN" drift-comment "$sha") >"$T/cd.log" 2>&1 || true
grep -q "^api -X PATCH repos/o/r/issues/comments/99" "$GH_LOG" || fail "the earlier comment should be updated: $(cat "$GH_LOG")"
echo "ok: drift warning and PR comment"

# 12. split gates (ci-run-tracking-1 3.1): parts run in order, the first failure stops with its exit code,
# ciLocal.gates overrides, a script with || stays one gate
git remote set-url origin "$T/origin.git"; git fetch -q origin; git checkout -q main; git reset -q --hard origin/main; git checkout -q -b split
LOG="$T/split.log"; : > "$LOG"
echo "{\"scripts\":{\"ci:local\":\"echo one >> $LOG && echo two >> $LOG && echo three >> $LOG\"}}" > package.json
git commit -qam split
"$BIN" run >"$T/split.out" 2>&1 || fail "run: $(cat "$T/split.out")"
[ "$(tr '\n' ' ' < "$LOG")" = "one two three " ] || fail "split gates out of order: $(cat "$LOG")"
grep -q "ci-local: gate echo" "$T/split.out" || fail "gate name not printed"
: > "$LOG"
echo "{\"scripts\":{\"ci:local\":\"echo one >> $LOG && exit 7 && echo three >> $LOG\"}}" > package.json
git commit -qam failing
rc=0; "$BIN" run >"$T/split.out" 2>&1 || rc=$?
[ "$rc" != 0 ] || fail "failing gate should fail the run"
[ "$(cat "$LOG")" = "one" ] || fail "gates after the failing one ran"
grep -q "gate exit failed (7)" "$T/split.out" || fail "failing gate not named: $(cat "$T/split.out")"
: > "$LOG"
echo "{\"scripts\":{\"ci:local\":\"false\"},\"ciLocal\":{\"gates\":[\"echo a >> $LOG\",{\"name\":\"b\",\"run\":\"echo b >> $LOG\"}]}}" > package.json
git commit -qam override
"$BIN" run >"$T/split.out" 2>&1 || fail "run: $(cat "$T/split.out")"
[ "$(tr '\n' ' ' < "$LOG")" = "a b " ] || fail "ciLocal.gates did not override: $(cat "$LOG")"
: > "$LOG"
echo "{\"scripts\":{\"ci:local\":\"echo x >> $LOG || true; echo y >> $LOG\"}}" > package.json
git commit -qam unsplit
"$BIN" run >"$T/split.out" 2>&1 || fail "run: $(cat "$T/split.out")"
grep -q "ci-local: gate ci:local" "$T/split.out" || fail "unsplit script should be one gate"
echo "ok: split gates"

# 3.3: the run is posted as queued with its steps and pending gates, then each gate's start and result
cat > "$T/srv.mjs" <<'EOS'
import { createServer } from 'node:http'
import { appendFileSync } from 'node:fs'
createServer((req, res) => {
  let b = ''
  req.on('data', (c) => { b += c })
  req.on('end', () => {
    appendFileSync(process.argv[2], `${req.method} ${req.url} ${b}\n`)
    res.setHeader('content-type', 'application/json'); res.statusCode = 201
    res.end(JSON.stringify({ id: 'run-1', number: 5, created: true }))
  })
}).listen(0, '127.0.0.1', function () { console.log(this.address().port) })
EOS
node "$T/srv.mjs" "$T/posts.log" > "$T/port.txt" &
SRV=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -s "$T/port.txt" ] && break; sleep 0.3; done
echo '{"scripts":{"ci:local":"echo one && echo two"}}' > package.json
git commit -qam report
CI_SERVICE_URL="http://127.0.0.1:$(cat "$T/port.txt")" CI_SERVICE_KEY=k CI_LOCAL_EPIC=ep CI_LOCAL_ITEM=3.3 "$BIN" run >"$T/report.out" 2>&1 || { kill "$SRV"; fail "run: $(cat "$T/report.out")"; }
grep -q '^POST /v1/runs .*"schema":"ci-report/v2".*"state":"passed".*"gates":\[{"name":"echo","state":"passed".*{"name":"echo#2","state":"passed"' "$T/posts.log" || fail "final v2 report not posted: $(cat "$T/posts.log")"
grep -q '^POST /v1/runs .*"state":"queued".*"steps":\[{"epic":"ep","item":"3.3"}\].*"gates":\[{"name":"echo","state":"pending"}' "$T/posts.log" || fail "queued start not posted: $(cat "$T/posts.log")"
grep -q '^PATCH /v1/runs/run-1/gates {"name":"echo","state":"running"' "$T/posts.log" || fail "gate start not posted"
grep -q '^PATCH /v1/runs/run-1/gates {"name":"echo","state":"passed"' "$T/posts.log" || fail "first gate's result not posted: $(cat "$T/posts.log")"
grep -q '^PATCH /v1/runs/run-1/gates {"name":"echo#2","state":"passed"' "$T/posts.log" || fail "second gate's result not posted: $(cat "$T/posts.log")"
# 3.4: a stopped run posts cancelled, its unfinished gate cancelled too
echo '{"scripts":{"ci:local":"sleep 30"}}' > package.json
git commit -qam slowreport
: > "$T/posts.log"
CI_SERVICE_URL="http://127.0.0.1:$(cat "$T/port.txt")" CI_SERVICE_KEY=k "$BIN" run >"$T/stop2.out" 2>&1 & RUN2=$!
for _ in $(seq 40); do grep -q '"state":"running"' "$T/posts.log" && break; sleep 0.25; done
"$BIN" stop >/dev/null
wait $RUN2 && fail "stopped run should fail"
grep -q '^POST /v1/runs .*"schema":"ci-report/v2".*"state":"cancelled".*"gates":\[{"name":"ci:local","state":"cancelled"' "$T/posts.log" || fail "stopped run not posted as cancelled: $(cat "$T/posts.log")"
kill "$SRV" 2>/dev/null || true
echo "ok: run and gate reports"

# 7.3: CI_SERVICE_URL and CI_SERVICE_KEY_FILE come from ~/.ci-local/env (CI_LOCAL_ENV_FILE); the environment wins
printf '# c\nCI_SERVICE_URL=http://127.0.0.1:1\nexport CI_SERVICE_KEY_FILE="/k/key"\nOTHER=x\n' > "$T/envfile"
echo "{\"scripts\":{\"ci:local\":\"echo \\\"\$CI_SERVICE_URL|\$CI_SERVICE_KEY_FILE|\${OTHER:-}\\\" > $T/envseen.txt\"}}" > package.json
git commit -qam envfile
env -u CI_SERVICE_URL -u CI_SERVICE_KEY_FILE CI_LOCAL_ENV_FILE="$T/envfile" "$BIN" run >/dev/null 2>&1 || true
grep -q '^http://127.0.0.1:1|/k/key|$' "$T/envseen.txt" || fail "env file not read: $(cat "$T/envseen.txt" 2>&1)"
env -u CI_SERVICE_KEY_FILE CI_SERVICE_URL=http://set:2 CI_LOCAL_ENV_FILE="$T/envfile" "$BIN" run >/dev/null 2>&1 || true
grep -q '^http://set:2|' "$T/envseen.txt" || fail "set variable should win: $(cat "$T/envseen.txt")"
echo "ok: env file"
