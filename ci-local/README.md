# ci-local

Run a repo's CI gates on your machine and post the `ci-ok` commit status, so GitHub Actions
does not have to (epic `ci-cost-1`). Needs `git`, `gh` (authenticated) and the repo's gates: a `ci:local` npm script, or a `ci-local.sh` at the repo root.

Each run has a number, its epic step and its gate progress, shown on the step's page in the Epic Tracker and in the dev portal. Setting up this machine (`~/.ci-local/env`, the `ci.reporter` key) and troubleshooting: `docs/runbooks/ci-runs.md` in agrippa-stack.

```bash
ci-local run          # fetch, refuse when behind base, run the gates in a clean worktree of HEAD
ci-local post <sha>   # post commit status `ci-ok` (waits up to 60 s for the SHA to reach the remote)
ci-local push [args]  # run, then `git push [args]`, then post
ci-local stop         # stop the run in THIS checkout (pid file in its own git dir); others are untouched
```

- **Base** is `origin/HEAD`'s branch (else `develop`, else `main`); override with `CI_LOCAL_BASE`.
- **Behind base** (`origin/<base>` not an ancestor of HEAD): refuses; rebase and run again. With `CI_LOCAL_REBASE=1` the branch is rebased onto `origin/<base>` instead, at the start and again after the wait for a slot, and the run goes on with the new HEAD. Only a clean rebase: a conflict is aborted (the branch is left as it was), and a detached HEAD or uncommitted changes are not rebased; each is refused as before. Push a rebased branch with `ci-local push --force-with-lease`. The Epic Tracker's runner sets it for the rebases it makes.
- **Docs-only** (every file changed against the base is `.md`): the checks are skipped (D10) and the attestation says so.
- **Secret scan**: before the gates, `gitleaks git` scans the commits HEAD adds over the base (what the cloud `gitleaks` job scans on a PR), using the repo's `.gitleaks.toml` and `.gitleaksignore`. Needs `gitleaks` on PATH; `CI_LOCAL_SKIP_GITLEAKS=1` skips it. Docs-only runs skip it too.
- **Queue**: at most `CI_LOCAL_PARALLEL` runs (default 3, `0` = no limit) install and run gates at the same time on one machine; the others wait, oldest first, and print how many are ahead. Waiting can take a while, so start `ci-local` in the background when your shell has a time limit. After the wait the base is checked again, and a run that fell behind is refused (or rebased, with `CI_LOCAL_REBASE=1`). Docs-only runs don't queue. Tickets live in `~/.ci-local/queue` (`CI_LOCAL_QUEUE_DIR`); one that nobody has touched for 2 minutes belongs to a dead run and is dropped. `ci-local stop` also ends a waiting run.
- **Test counts**: while a queued run works, its gates' output is piped through `test-progress.mjs`, which passes every byte on and keeps `<ticket>.tests.json` beside the ticket: `passed`, `failed`, `skipped`, their `total`, and `expected`, the total of the repo's last passing run on this machine (kept in `~/.ci-local/test-totals`, `CI_LOCAL_TOTALS_DIR`). The Epic Tracker's runner reads the file and the Queue page shows "318 / 480 tests, 311 passed, 2 failed". It reads vitest, jest, playwright (list reporter) and `node --test` output; anything else counts nothing. The gates' stderr joins their stdout, and their output is no longer a terminal. The counter can't fail a run, and the exit status is the gates' own. `CI_LOCAL_TEST_COUNTS=0` turns it off.
- **Install**: the worktree runs `yarn install --frozen-lockfile` or `npm ci` first; `CI_LOCAL_SKIP_INSTALL=1` skips it.
- **Attestation**: `.git/ci-local/<sha>.json` (sha, base, result `passed`/`skipped-docs-only`, times, host). `post` refuses without one.
- **Workflow gate check** (fu-17): when the repo has `.github/workflows`, `check-gates.mjs` runs before the gates and fails the run for any job that can run on a pull request (`on:` has `pull_request`, `pull_request_target` or `workflow_call`) with no `CI_MODE` in its `if:`. A job is also fine when it `uses:` a local reusable workflow whose jobs are all gated, an `agrippa-io/github-actions` reusable workflow (a job that only calls `service-ci.yml`, `app-ci.yml` or `library-ci.yml` is enough; inside this repo the callee itself must be gated, a callee elsewhere is checked in its own repo), or `needs:` a gated job (without `always()`). A job that must run in every mode (release flows) carries `# ci-gate: exempt <reason>` on its key line, or the file's first 30 lines for the whole file. `CI_LOCAL_SKIP_GATE_CHECK=1` skips it.
- **Workflow `.md` lint** (repo-scorecard-1 fu-13): after the gate check, `workflow-md-lint.mjs` checks that every workflow that runs on `pull_request`, `pull_request_target` or a push to branches carries `paths-ignore: ['**/*.md']` (or its own `paths`; a tags-only push is fine), so a change that touches only `.md` files starts no runner. The one exception is `scorecard.yml` (the score card caller): it may run only on push to main, master or develop and on `workflow_dispatch`, and must not filter paths. It reads the `on:` block itself, so it needs no install. Enforced by default (repo-scorecard-1 fu-16): the problems fail the run. `CI_LOCAL_MD_LINT=warn` only warns, `CI_LOCAL_MD_LINT=skip` skips it.
- **Gates** (ci-run-tracking-1 3.1): the run is a list of gates, run in order; the first failure ends it with that gate's exit code and names it (`ci-local: gate lint failed (1)`). `split-gates.mjs` makes the list: package.json `ciLocal.gates` when set (an array of commands, or of `{ "name", "run" }`), else the top-level `&&` parts of the `ci:local` script, else the whole script as one gate named `ci:local`. A part is named by the `npm run <name>` or `npm --prefix <dir> run <name>` it calls, else, for `npx`, `npm exec` and `pnpm exec|dlx`, by the tool it runs (`npx eslint .` is `eslint`), else by its first word; a second part with one name is `name#2`. A top-level `||`, `;`, pipe, `&`, subshell, backtick, `$(` or newline means the script is not split. A part runs with `node_modules/.bin` first on PATH, as under `npm run`. The `ci-local.sh` fallback is one gate.
- Env: `CI_LOCAL_CONTEXT` (default `ci-ok`), `CI_LOCAL_WAIT` (seconds, default 60).

## Drift warning and PR comment (ui-scaffold-1 2.2)

When the repo has an `agrippa-ui.config.json` and `agrippa-ui` installed (`node_modules/.bin`), `run` ends with `agrippa-ui drift --strict`
in the clean worktree. It is a **warning only** (D4): drift or an error in the check prints a warning and never fails the run or the push.
The report is kept in `.git/ci-local/<sha>.drift.txt` (+ `.drift.rc`: `0` none, `2` drift). After `post`, ci-local comments the report on the
branch's open PR (`gh pr comment`), and later runs update that one comment (marker `<!-- agrippa-ui-drift -->`); it says "no drift" once fixed
and posts nothing if there never was drift. `ci-local drift-comment <sha>` re-posts it. `CI_LOCAL_SKIP_DRIFT=1` skips the check. Best effort: no PR or `gh` failure is reported and ignored.

## Upload to node-service-ci (local-ci-1 2.3)

After the gates run (passed or failed), `ci-local run` posts a `ci-report/v1` to `$CI_SERVICE_URL/v1/runs`:
repo, sha, commit, `host`, `startedAt`/`finishedAt` (the duration), status, the suites from
`reports/{vitest,jest,playwright}.json` and `coverage/coverage-summary.json` in the worktree
(node-devkit's Vitest preset writes them), job `ci-local`, source `local`.

- Set `CI_SERVICE_URL` (e.g. `http://localhost:4470`) and `CI_SERVICE_KEY` (a `sak_` key with `ci:write`) or `CI_SERVICE_KEY_FILE`. Unset URL: no upload.
- `CI_REPORT_SUITE` (`unit`, `integration`, `e2e`, `load` or `other`) is sent as the run's `suite`; unset or invalid, the service derives it from the job name.
- **Machine defaults:** `CI_SERVICE_URL`, `CI_SERVICE_KEY`, `CI_SERVICE_KEY_FILE` and `CI_SERVICE_TIMEOUT_MS` are also read from `~/.ci-local/env` (`CI_LOCAL_ENV_FILE`), `KEY=VALUE` lines, read as data and never run. A variable already set in the environment wins. `deploy/scripts/epic-runner.sh` reads the same file and passes them on to the runner.
- **Best effort:** no key, no `node`, service down, HTTP error or a 10 s timeout (`CI_SERVICE_TIMEOUT_MS`) is printed and ignored; it never fails `run` or the push. Re-posting is safe (idempotent on repo, sha, source, job, attempt).
- A `reports/ui-run.json` in the worktree (a UI test run) is posted too, with its media from `reports/ui-media/` through presigned URLs; see `ci/actions/ci-report/README.md`.
- Docs-only runs have no checks and are not uploaded.

## Which step a run is for (ci-run-tracking-1 3.2)

`resolve-steps.mjs` (`node resolve-steps.mjs <repo> <branch>` prints a JSON array of `{ epic, item }`) answers in this order:

1. `CI_LOCAL_STEPS=epic:item,epic:item`, a batch (D2).
2. `CI_LOCAL_EPIC` + `CI_LOCAL_ITEM` (the runner and step sessions set them).
3. The tracker: `GET $EPIC_TRACKER_URL/v1/steps?repo=&branch=` with `EPIC_SESSION_TOKEN`, else `EPIC_TRACKER_API_KEY[_FILE]` swapped at `EPIC_AUTH_URL`. An `epic login` keychain credential is not read.

No credential, no URL, no answer, two steps or an error: no step, the run goes on, and nothing fails.

## Reporting the start and each gate (ci-run-tracking-1 3.3)

With `CI_SERVICE_URL` and a key set, `run-report.mjs` tells node-service-ci how the run goes, so the run shows up while it runs:

- **Start:** before the run waits for a slot, `POST /v1/runs` with a `ci-report/v2`: state `queued`, the resolved steps, every gate `pending`. The returned `id` (and `number`) are kept in `.git/ci-local/run.json` (`CI_LOCAL_RUN_FILE`).
- **Each gate:** `PATCH /v1/runs/:id/gates` with `running` when it starts, then `passed` or `failed` with its start and duration. The first patch moves the run from `queued` to `running`. Gates after a failed one are left `pending` here; the final report (3.4) settles them.
- **End:** the final report is a `ci-report/v2` posted to `/v1/runs` with the same `startedAt` (so it completes the started run): `state` `passed` or `failed`, the steps and every gate with its last state. A gate that never ran is `skipped` after a failure. `ci-local stop` (or ^C) ends the run `cancelled`, the service's name for a stopped run: its unfinished gates are `cancelled` too, and no attestation is written. Without a started run (the start was not posted) the v1 report goes as before.
- **Budget:** every post (start, gate, final) has its own 10 s (`CI_SERVICE_TIMEOUT_MS`); a failure is printed and ignored.
- Best effort, like the upload: nothing is posted without the URL and a key, and an error, refusal or slow answer (`CI_SERVICE_TIMEOUT_MS`) is printed and ignored.

## The run's number and page (ci-run-tracking-1 3.5)

When the service answers with a number, `ci-local` prints `ci-local: run 4127 for merge-graph-1 6.7: <url>` at the start and again before the end (the steps part is left out when none was resolved). The URL is `$CI_PORTAL_URL/projects/<repo>/ci/runs/<number>`; with `CI_PORTAL_URL` unset only the number is printed. The attestation gets `runNumber` and `runUrl` (when the portal URL is set). No service, no key or no number: nothing is printed or written.

Tests: `bash ci-local/ci-local.test.sh`, `node --test ci-local/upload.test.mjs ci-local/resolve-steps.test.mjs ci-local/split-gates.test.mjs ci-local/run-report.test.mjs`.

## Side by side with the unsplit script (ci-run-tracking-1 3.6)

`ci-local/side-by-side.sh <repo-dir> [runs]` checks that the split run fails like `npm run ci:local`. It splits the repo's real script, builds a scratch repo with a stub per gate (same names, same `&&` structure), fails one gate per run with its own exit code (and one run passes), and runs both the unsplit script and the real `ci-local run`. Both must agree on pass or fail, the failing gate and its exit code. Checked 2026-12-31, 10 runs each, all identical: agrippa-stack (9 gates), node-service-gateway (6) and react-dev-portal (11). The real gates (Docker, Playwright) are not run: the runner is what is compared.

## Repos without a `ci:local` script

When `package.json` is missing or has no `ci:local` script, `ci-local run` runs `bash ci-local.sh` from the
repo root instead (it fails when neither exists). Write that script to mirror the repo's `ci.yml` gates,
one command per job, stopping at the first failure (`set -euo pipefail`). Tools a job needs (helm, kind,
shellcheck) are the developer's own; the script names the missing one and exits.

## Stopping a run

Use `ci-local stop` from the checkout that started the run. It reads `<git-dir>/ci-local/running.pid` (one per worktree),
ends that process and its descendants (gates, npm, test workers) and the run reports `interrupted` instead of
`gates failed`, posts the run as `cancelled` (when `CI_SERVICE_URL` is set) and writes no attestation. Never `pkill -f ci-local` or `pkill -f ci:local`: it ends every
other session's run on the machine too, deletes their clean copies mid-test and makes their pushes fail.
