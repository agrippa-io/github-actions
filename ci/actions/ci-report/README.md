# ci-report converters

Turn a test runner's JSON report into the `suites` of a `ci-report/v1` body
(`POST /v1/runs` on `node-service-ci`; contract: `node-service-ci/src/contracts/ciReport`).
Plain ESM, no dependencies, so `ci-local` and the `ci-report` action (local-ci-1 2.3, 2.4)
can both import them.

```js
import { convertSuites, convertCoverageSummary } from './convert/index.mjs'

const suites = convertSuites(JSON.parse(text), { root: process.cwd() }) // format is detected
const coverage = convertCoverageSummary(JSON.parse(summaryText))      // { lines, statements, branches, functions }
```

| Runner | Produce the report with | Converter |
|---|---|---|
| Vitest | `vitest run --reporter=json --outputFile=reports/vitest.json` | `convertVitest` |
| Jest | `jest --json --outputFile=reports/jest.json` | `convertJest` |
| Playwright | `playwright test --reporter=json` (`PLAYWRIGHT_JSON_OUTPUT_NAME`) | `convertPlaywright` |
| istanbul `json-summary` | `coverage/coverage-summary.json` | `convertCoverageSummary` |

What is kept: one suite per file (`root` is stripped from the path); nested `describe`
blocks from `ancestorTitles` (Vitest, Jest) or nested suites (Playwright), merged by name;
per-test status (`passed`, `failed`, `skipped`, `todo`), duration in whole ms, and for
failures the message (text before the first stack frame, ANSI colours removed) and the
stack. Names and texts are cut to the contract's limits. Playwright: the last retry
decides the status, retries' times add up, and a test run under a named project is
called `title [project]`.

The counts (`passed`, `failed`, …) are not sent; the service derives them from the tests.
Run, repo, sha, source, job and the rest of the body are the caller's to fill in.

## The action

`agrippa-io/github-actions/ci/actions/ci-report@v1` is a composite action: the last step of a
job, with `if: always()`. It reads `reports/*.json` and `coverage/coverage-summary.json`,
converts them, and POSTs a `source: github` report (repo, sha, PR, workflow, attempt, job
status) to `<service-url>/v1/runs`. It first probes `<service-url>/health` (5 s) and does
nothing if the service does not answer, so a runner that cannot reach the service (GitHub-hosted
runners cannot reach a local one) skips silently. It never fails the job.

```yaml
- if: always()
  uses: agrippa-io/github-actions/ci/actions/ci-report@v1
  with:
    service-url: ${{ vars.CI_SERVICE_URL }}
    service-key: ${{ secrets.CI_SERVICE_KEY }}
    suite: unit   # optional
```

Inputs: `service-url`, `service-key`, `job` (default the job id), `suite`, `status`
(default `job.status`), `working-directory`. `CI_SERVICE_TIMEOUT_MS` overrides the 5 s timeout.

## Suites (portal-nav-1 2.6)

`suite` is one of `unit`, `integration`, `e2e`, `load`, `other`; the portal's Testing pages filter on it.
Cypress/Playwright e2e jobs pass `suite: e2e`; k6 load jobs pass `suite: load` (k6 writes no report the
converter reads, so such a run posts status and timing only). Locally, `CI_REPORT_SUITE=e2e` (or `load`)
before `ci-local run` does the same (see `ci-local/README.md`).

## Tests

`node --test ci/actions/ci-report/test/*.test.mjs` (the poster's tests inject `fetch`). The fixtures in `test/fixtures` are
real reports (the same tests run under Vitest, Jest and Playwright, with a failure, a skip
and a todo), with machine paths rewritten.

## UI test runs and their media (ui-test-runs-1 3.3)

When the job left a `reports/ui-run.json` (a `ui-run/v1` from `@agrippa-io/ui-test`'s reporter),
the action also posts it to `/v1/runs`, then sends its media. The files sit in
`reports/ui-media/<attachment id>` (override with `CI_UI_MEDIA_DIR`; the report path with
`CI_UI_RUN_FILE`). For each batch of attachments the action asks `POST /v1/runs/:id/artifacts/uploads`
for presigned PUT URLs, PUTs the files straight to storage (the service key is not sent there),
and confirms with `.../artifacts/complete`. A file that was never captured is skipped; a failed PUT
leaves that attachment without media. Best effort like the rest: it never fails the job.
`ci-local` runs the same code (`ui-media.mjs`) after its own upload.
