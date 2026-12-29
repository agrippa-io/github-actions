# Score card action

`scorecard/actions/scorecard` scores the checkout and delivers the result
(`repo-scorecard-1`, D1, D6). It is called by the reusable `scorecard.yml`
workflow (step 3.2); use it directly only to try it.

1. Runs the vendored `agrippa-scorecard.cjs` (the `@agrippa-io/repo-audit` CLI as one
   bundle, no install) on the checkout and writes `scorecard.json`.
2. Writes the job summary (overall score and the CLI's table).
3. Uploads `scorecard.json` as the artifact `scorecard-<sha>` for 7 days.
   `node-service-ci` imports it from there.
4. When `service-url` and `service-key` (a `ci:write` key) are both set, probes
   `GET <url>/health` and then `POST <url>/v1/scorecards`. With either one empty
   the summary says the card was uploaded as an artifact only.

**It never fails the job.** A crash of the CLI, an unreachable service, a refused
POST or a missing `kind` is a warning annotation; the step exits 0.

| Input | Default | |
|---|---|---|
| `kind` | (required) | `service`, `app` or `library` |
| `working-directory` | `.` | the checkout to score |
| `repo`, `branch`, `sha` | the run's | what the card is recorded as |
| `service-url`, `service-key` | empty | the direct POST (artifact only when empty) |
| `node-version` | `20` | empty uses the runner's node |

Outputs: `outcome` (`scored` or `failed`), `post` (`posted`, `unchanged`, `skipped`,
`failed`), `file`.

## The vendored bundle

`agrippa-scorecard.cjs` is the file `@agrippa-io/repo-audit` ships as
`dist/agrippa-scorecard.cjs`; `CLI_SOURCE` records its version and sha256. Never edit it.

```bash
./build-cli.sh <version>   # or --latest: refresh the bundle and CLI_SOURCE from the published package
./build-cli.sh --check     # online: fails when the bundle is not the published version, or a newer one exists
./build-cli.sh --verify    # offline (CI): the bundle matches CLI_SOURCE
```

The bundle is a **placeholder** until `@agrippa-io/repo-audit` is released
(`repo-scorecard-1` 1.3): it exits 2, so the action warns and the job stays green.
Run `build-cli.sh --latest` once the package is out.

## Tests

`bash test/run.sh` runs `run.sh` against a fake CLI and a local stub CI service, and
`build-cli.sh` against a fake `npm` (needs node, python3, jq, curl). CI:
`.github/workflows/test-scorecard.yml`.
