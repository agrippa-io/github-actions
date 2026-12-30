# `agrippa-io/github-actions`

Reusable GitHub Actions and reusable workflows for the Agrippa workspace.
Consumed by sibling repos (apps, packages) under the same org.

## Layout

```
github-actions/
├── npm/              # Composite actions for npm/yarn-published projects
│   ├── actions/
│   │   ├── setup-yarn-project/
│   │   ├── bump-package-json/
│   │   ├── compute-prerelease-version/
│   │   ├── playwright-cached-chromium/
│   │   └── create-release-and-tag/
│   └── README.md     # Action-by-action reference + usage examples
├── aws/              # (Reserved) AWS/ECR/IAM-related actions and jobs
├── docs/             # Docs platform actions (publish-docs, sdk-contract-stack, sdk-release-plan)
├── cost/             # Cost Planner actions (cost-inventory) — see cost/README.md
├── ui/               # UI actions (publish-guides: check, compile and draft guides to the UI catalog)
├── runbooks/         # Run Book actions (publish-runbook, check-runbook-urls) — see runbooks/README.md
├── security/         # Secret scanning (gitleaks) — see security/README.md
├── images/           # Container image workflow docs (image-build.yml)
├── test/fixtures/    # Fixtures for the self-test workflows
└── .github/
    └── workflows/    # Internal CI for this repo + reusable workflows for consumers
```

Domain-grouped at the top level (`npm/`, `aws/`) so the search-by-concept
case stays cheap. Within each group, the `actions/` subdirectory holds
composite actions; reusable workflows (when added) live at
`.github/workflows/` because GitHub requires that path.

## docker-smoke

`ci/actions/docker-smoke`: parameterized smoke test for the React/nginx production images (replaces the `scripts/docker-smoke.sh` each React repo copied). Inputs and examples: [ci/actions/docker-smoke/README.md](ci/actions/docker-smoke/README.md).

## manifest-check

Reusable workflow `.github/workflows/manifest-check.yml`: runs
`deploy-kit check` (from the published `@agrippa-io/deploy-kit`) on the
caller's `deploy.yaml`. It prints one line per problem (file, field path, rule),
annotates each, and needs no secrets. Add the job to the caller's `ci-ok`:

```yaml
manifest-check:
  uses: agrippa-io/github-actions/.github/workflows/manifest-check.yml@v1
  # with: { manifest: deploy.yaml, values: deploy/values-e2e.yaml, kit-version: latest }
ci-ok:
  needs: [lint, test, manifest-check]
```

Inputs: `manifest` (default `deploy.yaml`, or a directory), `values` (optional
overlay), `kit-version` (default `latest`), `node-version` (default `22`).

## CI_MODE gate

The reusable `npm-lint`, `npm-test`, `npm-build`, `gitleaks`, `publish-docs`
and `cost-inventory` workflows read the `CI_MODE` variable (org variable, repo
variable overrides). When it is `local`, their job is skipped on pull requests
and pushes to other branches, because the local runner (`ci-local`) posts
`ci-ok`. Pushes to `main` and `release/**`, tags, `workflow_dispatch` and
`schedule` always run. Any other value (or unset) runs as before. The caller
keeps its own `ci-ok` gate; see `epics/ci-cost-1`.

## Triggers: no duplicate push run (ci-cost-1 4.3)

A caller's `ci.yml` runs the gate on `pull_request` only. A push to `develop`
repeats what the PR just ran, so it gets no run: the nightly sweep covers
`develop` and the local runner (`ci-local`) covers a push in the meantime.
Keep `push` for `main` and `release/**` (the release path re-validates there).

```yaml
on:
  pull_request:
    branches: [develop, main, 'release/**']
  push:
    branches: [main, 'release/**']   # not develop
```

The side-effect workflows are **not** an exception under `CI_MODE=local`:
`publish-docs`, the runbook publish and `cost-inventory` read the `CI_MODE` gate
too (see above), so with `CI_MODE=local` they are skipped on a push to `develop`
and run only on `main`, `release/**`, tags, `workflow_dispatch` and `schedule`.
Under `lean` and `cloud` they run on push to `develop` and `main`, because they
publish what landed. They are light, so they run on `vars.RUNNER_SMALL`
(falling back to `vars.RUNNER`, then `ubuntu-latest`). The one workflow that
runs on every push to `develop` whatever the mode is `scorecard.yml`, below.

## Score card (repo-scorecard-1)

`scorecard.yml` scores a repository's checkout (17 checks, no install) and
posts the score card. It has no `CI_MODE` gate and no `needs`, so it runs under
`CI_MODE=local` on a push to `develop` too, and it never fails the job. A caller
keeps one small workflow, `.github/workflows/scorecard.yml`:

```yaml
name: scorecard
on:
  push:
    branches: [main, master, develop]
  workflow_dispatch:
jobs:
  scorecard:
    uses: agrippa-io/github-actions/.github/workflows/scorecard.yml@v1
    with:
      kind: service        # service | app | library
    secrets: inherit
```

It runs on `vars.RUNNER` (else `ubuntu-latest`), one run per ref at a time, and
runs for a merge that changes only `.md` files (the score moves then). Each run
writes the job summary and uploads the artifact `scorecard-<sha>` (7 days). When
the variable `CI_SERVICE_URL` and the secret `CI_SERVICE_KEY` (a `ci:write` key)
are set and `/health` answers, it also POSTs the card to `node-service-ci`;
without them the card is the artifact only. The composite action is
`scorecard/actions/scorecard@v1` for a repo that wants only the scoring step.

## verify.yml (one-job CI gate)

`verify.yml` is the cheap replacement for the per-gate `npm-lint` / `npm-test` /
`npm-build` / `gitleaks` jobs (ci-cost-1 D7). One job checks out, sets up Node
and installs once, then runs lint → typecheck → pre-build check → test
(coverage) → build → extra tests → gitleaks. Each step is a `package.json` script name (`lint-script`,
`typecheck-script`, `test-script` = `test:coverage`, `build-script`); an empty
name skips it, `gitleaks: false` skips the scan. `with-playwright`,
`with-postgres` and `working-directory` behave as in `npm-test`.

`pre-build-script` (e.g. `contract:check`, before the tests and build) and
`extra-test-script` (e.g. `e2e`, or a non-coverage `test`, after the build) fold
a repo's custom gate jobs into the one job (ci-cost-1 fu-13). Both default to
empty (skipped) and are also skipped, with a log line, when the package defines
no such script, so a repo can name `contract:check` or `e2e` unconditionally.

`with-ui-tests: true` (ui-test-runs-1 8.4) runs the UI test stage after the
build with the `ui/actions/run-ui-tests` action and uploads the `ui-run/v1`
report and media as the artifact `ui-run-<run id>`; this is how a `lean` repo's
one `verify` job includes the UI tests. `ui-tests-stage` overrides the stage.

`with-docker: true` adds a second job, `verify-docker`, in parallel: it runs
`docker-script` (default `test:int`) and `smoke-script` (default none) on a
runner with Docker. It honours the same `CI_MODE` gate.

It does not define `ci-ok` (a reusable-workflow check is named
`<job> / <job>`, the ruleset needs the bare `ci-ok`), so the caller keeps a
one-job aggregate that needs only `verify` (add `verify` and nothing else):

```yaml
jobs:
  verify:
    uses: agrippa-io/github-actions/.github/workflows/verify.yml@v1
    with: { npm-scope: '@agrippa-io', with-docker: true }
    secrets: { npm-token: '${{ secrets.NPM_TOKEN }}' }
  ci-ok:
    name: ci-ok
    if: always()
    needs: [verify]
    runs-on: ${{ vars.RUNNER || 'ubuntu-latest' }}
    steps:
      - run: '[ "${{ needs.verify.result }}" = "success" ] || { [ "${{ needs.verify.result }}" = "skipped" ] && [ "${{ github.event.pull_request.draft }}" = "true" ]; }'
```

**Random re-check** (ci-cost-1 5.2, `recheck.yml`): on a push to the default branch, a
`draw` job finds the merged PR and, only when its `ci-ok` is a local commit status,
draws against `rate`; if picked it runs `verify.yml` on that SHA (`force: true` beats
`CI_MODE=local`). It is **off while `vars.CI_RECHECK_RATE` is unset**: the caller's
`if: ${{ vars.CI_RECHECK_RATE != '' }}` skips the job, so no runner starts, the draw
included. Setting it (e.g. `0.1`) switches it on; that is step 5.5's job. Callers need
the `v1` tag moved first. Header of `recheck.yml` has the caller snippet; the draw
logic is `ci/recheck/recheck.mjs`, tested by `ci/recheck/recheck.test.mjs`.
A red re-check also runs `report` (5.3): it dispatches agrippa-stack's `ci-red.yml` (Slack, tracker
follow-up, repo to `CI_MODE=lean`) using the optional `sweep-token` secret; that stays off until
`vars.CI_RED_ACTIONS` is `on`. Callers need the `v1` tag moved to get the new input.

**Test history** (local-ci-1): the last step of `verify` is the `ci-report`
action, run with `if: always()` when `vars.CI_SERVICE_URL` is set. It posts the
JSON reports in `reports/` and `coverage/coverage-summary.json` to
`node-service-ci`, authenticated by the optional `ci-service-key` secret, and
skips silently when the service does not answer. Set `test-report-args` so the
test script writes a report, e.g.
`--reporter=default --reporter=json --outputFile.json=reports/vitest.json`.

**Draft PRs are skipped** (ci-cost-1 4.2): both jobs carry
`if: !github.event.pull_request.draft`, so a draft costs nothing. The caller
must add `ready_for_review` to its trigger so marking the PR ready starts the
run, and `ci-ok` accepts `skipped` only on a draft:

```yaml
on:
  pull_request:
    types: [opened, synchronize, reopened, ready_for_review]
```

When `with-docker` is true, `needs` and the check must also cover the
`verify` job's inner jobs: both run inside the one `verify` call, so
`needs.verify.result` already reflects both.

## service-ci.yml, image-ci.yml, recheck-ci.yml (project-templates-1 4.1)

The whole body of a service's `ci.yml`, `image.yml` and `recheck.yml`, so a CI
change is one PR here instead of one per repo. The caller keeps its triggers
(with `paths-ignore: ['**/*.md']`, so a `.md`-only change starts no runner) and
calls the workflow at `@v1`; each file's header carries the full caller.

- **`service-ci.yml`**: lint, typecheck, coverage (`with-postgres`), build,
  gitleaks, runbook URLs, docs-version guard, manifest check, then `gate`, then
  publish-docs, publish-runbook and cost-inventory. Inputs: `name` (required),
  `npm-scope`, `with-postgres`, `with-docker` + `docker-script` (a `verify-docker` job for Testcontainers/compose suites, part of the gate; a caller adds its own extra jobs such as an e2e stack beside `ci` and lists them in its `ci-ok`), `test-command`, `lint-paths`,
  `docs-build-command`, `docs-version-guard`, `runbook-urls`. `CI_MODE`,
  `RUNNER` and `RUNNER_SMALL` are read inside. A job of a reusable workflow is
  named `<caller job> / <job>` and the ruleset needs the bare `ci-ok`, so the
  caller keeps a one-job `ci-ok` that reads `needs.ci.outputs.ok` and names
  itself `ci-cloud-skipped` in `local` mode on a pull request.
- **`image-ci.yml`**: `image-build.yml` with the workload conventions. Inputs:
  `name` (required), `migrations-dir`, `context`, `dockerfile`, `push-branch`.
  The caller grants `packages: write` and `id-token: write`.
- **`recheck-ci.yml`**: `recheck.yml` that reads `vars.CI_RECHECK_RATE` itself.
  Inputs: `with-postgres`, `gitleaks`, `npm-scope`.

## scorecard.yml (repo-scorecard-1)

Reusable workflow that scores the caller's checkout with the bundled `@agrippa-io/repo-audit` CLI and posts the score card: the artifact `scorecard-<sha>` always, and `POST /v1/scorecards` to `node-service-ci` where `vars.CI_SERVICE_URL` and the `CI_SERVICE_KEY` secret are set. Each repo calls it from its own small `.github/workflows/scorecard.yml` (push to `main`, `master`, `develop`, plus `workflow_dispatch`) with `kind: service | app | library`:

```yaml
jobs:
  scorecard:
    uses: agrippa-io/github-actions/.github/workflows/scorecard.yml@v1
    with:
      kind: service
    secrets: inherit
```

**It is the one workflow that runs on `.md`-only merges** (decision D7): nine of the 17 checks read documentation, so a docs-only merge is when the score moves. The caller therefore has no `paths-ignore`, and `manifest-check` accepts that for this workflow only. It has no `CI_MODE` gate and no `needs`, never fails a merge, does a shallow checkout and no install (about one billed minute). The action is in `scorecard/actions/scorecard` (README there: inputs, the bundle and `build-cli.sh`). Operating it: `docs/runbooks/scorecards.md` in agrippa-stack.

## Versioning

Consumers pin by git tag, never by branch. Cut a major-version tag (`v1`)
that floats forward as breaking changes are absorbed, plus exact-version
tags (`v1.2.0`) for consumers that need fixed pins. Both forms are valid:

```yaml
- uses: agrippa-io/github-actions/npm/actions/setup-yarn-project@v1
- uses: agrippa-io/github-actions/npm/actions/setup-yarn-project@v1.2.0
```

The internal CI workflow under `.github/workflows/` should run on every PR
so regressions are caught before a tag is cut.

## Adding a new action

1. Decide its domain. New domains get a top-level directory (mirrors `npm/`,
   `aws/`).
2. Put the action at `<domain>/actions/<kebab-case-name>/action.yml`.
3. For composite actions, declare `runs.using: composite` with a `steps:`
   list. For JS actions, see `src/actions/` for the wrapper convention.
4. Update the domain's `README.md` with: purpose, when to run, the input
   table, the output table, and a minimal usage example.
5. Open a PR. Once merged, retag (`v1` floating + a new exact tag).

## Adding a new reusable workflow

1. Put it at `.github/workflows/<name>.yml` — GitHub requires this exact
   path for reusable workflows.
2. Declare `on.workflow_call.inputs` / `secrets` explicitly. Avoid `secrets:
   inherit` semantics inside the reusable workflow — be explicit about what
   you require.
3. Reference composite actions from `<domain>/actions/...` rather than
   re-implementing their logic. The reusable workflow's job is
   orchestration, not implementation.

See [`npm/README.md`](./npm/README.md) for the action reference,
[`aws/README.md`](./aws/README.md) for the Docker/ECR workflows,
[`cost/README.md`](./cost/README.md) for `cost-inventory.yml` (sync the
Cost Planner's inventory on push, opt-in), [`runbooks/README.md`](./runbooks/README.md)
for `publish-runbook` (lint a repo's `runbook.yaml` on PRs, publish it to the
Run Book service on merge) and `check-runbook-urls` (every Grafana alert rule has its generated `runbook_url`), [`images/README.md`](./images/README.md) for `image-build.yml` (multi-arch
build, Trivy, cosign, push by digest, GitOps dispatch), and
[`MIGRATION.md`](./MIGRATION.md) for the per-consumer playbook (how to
wire ci.yml + release.yml in a new repo by archetype: npm package /
frontend app / docker-only service).

## ui-tests.yml (UI test stage in the cloud)

Reusable workflow (ui-test-runs-1 8.4, D17) for repos in `cloud` mode and for
`main`, `release/**` and tags: checks out, sets up Node, optionally builds
(`build-script`), runs `agrippa-uitest run --stage <stage>` and uploads
`test-results/` (`ui-run.json`, screenshots, video) as the artifact
`ui-run-<run id>` (`-<attempt>` on a re-run) even when the tests fail.
node-service-ci imports it during its GitHub sync (8.5), so no network path from
the runner to the developer machine is needed. In `CI_MODE=local` a PR runs
nothing (the `pr` stage ran in `ci:local`); `force: true` overrides.

`stage` empty derives it: PR `pr`, tag or `release/**` `release`, else `merge`.
The caller adds `ui-tests` to the `needs` of its `ci-ok` aggregate to block on it.

**Dispatched stages** (8.6): copy `ui/templates/uitest.yml` to `.github/workflows/uitest.yml`. It takes
the `workflow_dispatch` inputs `node-service-ci` sends (`stage`, `trigger`, `commit`, `consumes_kits`,
`source_repo`) and passes them to `ui-tests.yml` (`consumes-kits` runs only the suites that consume
those kits: `agrippa-uitest run --stage $stage --consumes $consumes_kits`).
The steps live in the composite action `ui/actions/run-ui-tests`, which
`verify.yml` reuses.

```yaml
jobs:
  ui-tests:
    uses: agrippa-io/github-actions/.github/workflows/ui-tests.yml@v1
    with: { npm-scope: '@agrippa-io' }
    secrets: { npm-token: '${{ secrets.NPM_TOKEN }}' }
```

## app-ci.yml and library-ci.yml (whole-repo CI in one call)

`project-templates-1` 4.2. A repo's `verify.yml` (app) or `ci.yml` (library) is a `uses:` line and a
few inputs; the jobs live here, so a CI change is one PR. `CI_MODE`, `RUNNER` and `RUNNER_SMALL` are
read inside the workflow, so `cloud`, `lean` and `local` give the same jobs and `ci-ok` result as the
hand-written files. Keep `paths-ignore: ['**/*.md']` on the caller's triggers so a `.md`-only change
starts no runner.

**`app-ci.yml`** (React / nginx apps): `verify` (lint, typecheck, contract check, build, tests,
gitleaks, via `verify.yml`), `image` (build and smoke test), `manifest-check`, `ui-tests` (the `pr`
stage, once `vars.UI_TESTS_CLOUD` is `true`), `ci-ok`, then `publish-docs`, `publish-runbook`
(`with-runbook: true`) and `cost-inventory`. Required inputs: `name`, `port`.

```yaml
jobs:
  ci:
    uses: agrippa-io/github-actions/.github/workflows/app-ci.yml@v1
    with:
      name: react-dev-portal
      port: 4501
      docs-name: Developer portal
    secrets:
      npm-token: ${{ secrets.NPM_TOKEN }}
      docs-client-secret: ${{ secrets.DOCS_PUBLISH_CLIENT_SECRET }}
      cost-planner-token: ${{ secrets.COST_PLANNER_TRIGGER_TOKEN }}
```

**`library-ci.yml`** (private `@agrippa-io` libraries): `lint`, `typecheck`, `test`, an optional
`test-int` (`test-script`), `build`, `exports-check` (runs `scripts/check-exports.js` after a build),
`gitleaks`, `ci-ok` and the TypeDoc `publish-docs` dry run. `release.yml` and `release-stage.yml`
stay in the repo. Required input: `name`.

```yaml
jobs:
  ci:
    uses: agrippa-io/github-actions/.github/workflows/library-ci.yml@v1
    with:
      name: '@agrippa-io/node-config'
    secrets:
      npm-token: ${{ secrets.NPM_TOKEN }}
      docs-client-secret: ${{ secrets.DOCS_PUBLISH_CLIENT_SECRET }}
```

Both call their parts at `@v1`; the reusable workflows are tagged and moved to `v1` in
`project-templates-1` 4.5, and 4.4 adds the test workflows and the `ci-local` gate rule.
