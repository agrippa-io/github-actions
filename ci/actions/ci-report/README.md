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

## Tests

`node --test ci/actions/ci-report/test/convert.test.mjs`. The fixtures in `test/fixtures` are
real reports (the same tests run under Vitest, Jest and Playwright, with a failure, a skip
and a todo), with machine paths rewritten.
