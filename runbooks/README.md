# runbooks/

Actions for the **Run Book service** (`node-service-runbooks`, epic runbooks-0).

## `publish-runbook`: lint on PRs, publish on merge

A repo's run book is its `runbook.yaml` and the procedure markdown it points at
(D2: repo-authored, pushed from CI). This action:

1. **Always lints** with the `agrippa-runbook` CLI. These are the rules the
   service applies on publish, run in `repo` scope, so Grafana alert files and
   dashboards are checked too. Every issue becomes an annotation on the
   procedure file and line, or on `runbook.yaml` with the path into the
   manifest. Any error fails the step. Warnings do not. Since v1.18.0
   (runbooks-0 4.2) lint also reads each procedure's structured format (front
   matter `severity` / `lastReviewed` / `escalation`, and the Symptoms /
   Likely causes / Diagnosis / Mitigation / Escalation sections): malformed
   front matter or step ids are a `procedure-format` error, and a procedure an
   alert opens that lacks a section or a `lastReviewed` date gets a
   `procedure-has-sections` / `procedure-reviewed` warning. The format is
   described in node-service-runbooks `src/lib/procedureStructure/README.md`.
2. **Publishes** on a push to `develop` or `main` (`mode: auto`) with
   `PUT {api-url}/sources/{key}/versions/{version}`. The body is
   `{ runbookSpaceKey | runbookSpaceId, gitSha, manifest, bundle, inventory, deploy }`, where
   `bundle` holds every `procedures[].path` with its markdown plus (since
   v1.16.0, runbooks-0 4.1) the Grafana alerting YAML: every
   `grafana/provisioning/alerting/*.yaml` and each file an alert's `source.file`
   names, which the service parses into its alert-rule inventory and binds to
   procedures by rule uid. `inventory`
   (since v1.16.0, runbooks-0 5.1) is the technology inventory the CLI derives
   from `package.json`, `package-lock.json`, `deploy.yaml` and the `Dockerfile`
   next to `runbook.yaml`. An inventory file that does not parse becomes a
   `technology inventory` warning annotation; the publish goes on. A dry run
   prints a summary of it. `deploy` (since v1.22.0, runbooks-0 6.1) is
   deploy.yaml's `name` and `dependencies.services` / `datastores`, which the
   service merges with `dependsOn` and the Kafka topics into the declared
   dependency graph. It is left out without a deploy.yaml; an entry that is not
   a slug becomes a `dependency graph` warning annotation. Since v1.24.0
   (runbooks-0 6.3) the warnings the service answers with are annotated too,
   except those lint already reported. They are the dependency drift a PR's
   lint cannot see: `dependency-unseen` and `dependency-undeclared` compare
   what the run book declares with live traces. They never fail the step.

| Answer | Step |
|---|---|
| 201 created | succeeds, outcome `created` |
| 200 unchanged (same content already published) | succeeds, outcome `unchanged`, so retries are safe |
| 409 | fails: same version with different content, or the source belongs to another space or kind. Bump the version |
| 422 | fails: the server's lint issues are annotated like the local ones |
| anything else | fails, with the response body |

**Opt-in and safe for every repo's CI.** With no `api-url`, or no
`runbooks:publish` credentials, publishing is skipped. The step prints a
`::notice::`, sets outcome `skipped` and succeeds. Until the `runbooks-publish`
OIDC client exists in an environment, merges lint and skip.

Since v1.19.0 (runbooks-0 4.3) lint also applies `alert-has-runbook-url`: every
rule in `grafana/provisioning/alerting/*.yaml` must carry the generated
`runbook_source` / `runbook_base_url` labels and `runbook_url` (see
[`check-runbook-urls`](#check-runbook-urls-every-alert-rule-has-its-runbook_url)).
Run `agrippa-runbook annotate` before bumping to v1.19.0.

Since v1.20.0 (runbooks-0 5.3) `runbook.yaml` procedures may name the
technology catalog keys they apply to (`technologies: [datastore:postgres]`).
The `platform-technology` source uses them to share procedures that every run
book inherits per technology. A procedure with `technologies` is never
`procedure-unused`. In the `platform-technology` source, a procedure without
them is a `procedure-has-technology` warning. Older tags reject the field as a
schema error.

Since v1.21.0 (runbooks-0 8.1) procedure steps may name a type in their
attribute block, `{#id .type}`: `link`, `explore` (a ```` ```promql ```` /
```` ```logql ```` block), `command`, `check` (a ```` ```check ```` YAML block
naming an allow-listed read-only query and a pass condition) or `decision`
(nested items linking to `#step-id`). `procedure-format` reports a bad type,
payload or decision goto with file and line. Older tags read `{#id .type}` as
plain text: the file still lints, but its steps are not typed and keep the
`<section>-<n>` id.

Since v1.23.0 (runbooks-0 6.4) a `dependsOn` entry may carry a `failurePolicy`:
`behaviour`, `userImpact`, `timeoutMs`, `retry`, `breaker` and `fallback`. A
`retry`, `circuit-breaker` or `degraded` behaviour without its `retry`,
`breaker` or `fallback` is a `failure-policy-complete` error. A `critical`
dependency without a policy is a `critical-dependency-has-failure-policy`
warning. Older tags reject the field as a schema error.

Since v1.25.0 (runbooks-0 7.1) a workflow's steps may be the calls and messages
of a cross-service flow: `type` `request`, `produce` or `consume`, with
`service`, `operation` or `topic`, `success`, `failurePolicy` and `recovery`.
`failure-policy-complete` and `procedure-ref-resolves` check them too. Older
tags reject these steps as a schema error.

Since v1.26.0 (runbooks-0 7.2) lint also checks a workflow's topics.
`workflow-topic-produced` fails when a step consumes a topic that nothing in the
run book produces, neither `technology.queues` nor a `produce` step.
`workflow-topic-declared` fails when a step of the run book's own service uses a
topic its `queues` do not list. A publish can also answer with the warning
`workflow-topic-mismatch`: the platform's event contracts or another run book
contradict a step.

### Wire a repo

```yaml
# .github/workflows/ci.yml
  runbook:
    runs-on: ${{ vars.RUNNER_SMALL || vars.RUNNER || 'ubuntu-latest' }}
    steps:
      - uses: actions/checkout@v4
      - uses: agrippa-io/github-actions/runbooks/actions/publish-runbook@v1.16.0
        with:
          api-url: ${{ vars.RUNBOOKS_API_URL }}
          token-url: ${{ vars.RUNBOOKS_TOKEN_URL }}
          client-id: ${{ vars.RUNBOOKS_PUBLISH_CLIENT_ID }}
          client-secret: ${{ secrets.RUNBOOKS_PUBLISH_CLIENT_SECRET }}
```

Feed the job into the repo's `ci-ok` gate. On pull requests it lints. On a
push to `develop` or `main` it lints and then publishes. No `npm install` is
needed: the CLI is vendored in the action.

| Setting | Where | What |
|---|---|---|
| `vars.RUNBOOKS_API_URL` | org (or repo) variable | Run Book API base, e.g. `https://api.<env>/runbooks/v1` |
| `vars.RUNBOOKS_TOKEN_URL` | org variable | OIDC token endpoint (client credentials) |
| `vars.RUNBOOKS_PUBLISH_CLIENT_ID` | org variable | the `runbooks-publish` client's id |
| `secrets.RUNBOOKS_PUBLISH_CLIENT_SECRET` | org secret | its secret |

| Input | Default | |
|---|---|---|
| `path` | `.` | directory holding `runbook.yaml`, or the file, relative to `working-directory` |
| `mode` | `auto` | `auto`: lint, and on a push to develop or main also publish. `lint`: lint only. `publish`: lint and publish |
| `api-url` | `''` (skip publishing) | Run Book API base URL |
| `token` | `''` | a ready `runbooks:publish` token (masked), instead of client credentials |
| `token-url` / `client-id` / `client-secret` | `''` | client-credentials grant with scope `runbooks:publish` |
| `version` | `<package.json version>+<short sha>` | the version label (see below) |
| `runbook-space-key` | `platform` | space for the first publish of the source |
| `runbook-space-id` | `''` | space id, instead of the key |
| `working-directory` | `.` | holds `package.json` and the run book. Annotation paths are prefixed with it |
| `node-version` | `20` | Node to set up for the CLI. Empty uses the runner's |
| `dry-run` | `false` | lint, build and print the request, send nothing |

| Output | |
|---|---|
| `outcome` | `linted`, `created`, `unchanged`, `skipped` or `dry-run` |
| `version` | the version label, when publishing |
| `status` | HTTP status, empty when nothing was sent |
| `errors` / `warnings` | lint counts; after a publish `warnings` includes the service's own |

**Version label.** The default is `<package.json version>+<short sha>`, e.g.
`1.4.0+abc1234`. Versions are immutable on the server. A per-commit label means
every merge publishes a new version, and re-running a job gets `200 unchanged`.
To publish under a fixed label, pass `version`: a release tag, say. The source
key is the manifest's `key`.

### The vendored CLI

`agrippa-runbook.cjs` is an esbuild bundle of `src/cli/agrippaRunbook` from
`agrippa-io/node-service-runbooks`. The bundle includes the shared
`src/lib/runbookLint` module the service runs on publish. Nothing is published
to npm, so there is no 2FA gate.

- `CLI_SOURCE` records the repo, the commit, the esbuild version and the sha256.
- The bundle's banner names the commit.

| Command | What |
|---|---|
| `build-cli.sh <commit> [repo-dir]` | rebuild from a node-service-runbooks commit and update `CLI_SOURCE`. Do this after a lint-rule change merges there, then cut a new tag |
| `build-cli.sh --check [repo-dir]` | rebuild `CLI_SOURCE`'s commit and fail if the vendored bundle differs (the build is reproducible) |
| `build-cli.sh --verify` | offline: the bundle's sha256 and banner match `CLI_SOURCE`. CI runs this |

The CLI has three commands: `lint [dir] --format json`, used for the annotations,
`payload [dir]`, which gives the `manifest` and `bundle` for the PUT, and
`annotate [targets] [--source key] [--check]` (4.3), which `check-runbook-urls` runs. See
node-service-runbooks `src/cli/agrippaRunbook/README.md`.

### Tests

- `runbooks/actions/publish-runbook/test/run.sh` runs `publish.sh` and the real
  bundle against a stub Run Book API (`test/stub_server.py`). It covers lint
  annotations, the auto mode, every server answer and its warnings, the skip path, dry runs and
  input errors.
- `runbooks/actions/check-runbook-urls/test/run.sh` runs `check.sh` with the
  vendored CLI over annotated and stale fixtures: annotations, outputs, a
  foreign source key and the missing-key usage error.
- `.github/workflows/test-publish-runbook.yml` runs shellcheck,
  `build-cli.sh --verify`, both `run.sh` scripts and the composite actions
  themselves: lint, skipped, dry run, lint errors, annotated and stale rules.

## `check-runbook-urls`: every alert rule has its runbook_url

Every provisioned Grafana alert rule carries a generated `runbook_url`
(runbooks-0 4.3; node-service-runbooks `src/lib/alertRunbookUrl`):

```yaml
labels:
  runbook_source: <source key>
  runbook_base_url: ${RUNBOOKS_PUBLIC_URL}   # Grafana expands labels, not annotations
annotations:
  runbook_url: '{{ index $labels "runbook_base_url" }}/runbooks/v1/alerts/<uid>/runbook?source=<source key>'
```

The link opens the rule's procedure through the Run Book service's redirect,
and the base URL comes from the Grafana container's `RUNBOOKS_PUBLIC_URL` in
each environment. This action runs the vendored CLI's
`agrippa-runbook annotate --check` and fails with one `::error` annotation per
missing or wrong entry. Use it where `publish-runbook` does not lint: repos with
no `runbook.yaml` yet, and agrippa-stack's helm alerting files.

| Input | Default | What |
|---|---|---|
| `paths` | `.` | space-separated directories (their `grafana/provisioning/alerting/*.yaml`) or YAML files, relative to `working-directory` |
| `source` | runbook.yaml's `key` | the source key the rules belong to (required without a `runbook.yaml`) |
| `working-directory` | `.` | |
| `node-version` | `20` | empty uses the runner's node |

Output: `problems`, the number of missing or wrong entries.

```yaml
# .github/workflows/ci.yml
  runbook-urls:
    runs-on: ${{ vars.RUNNER_SMALL || vars.RUNNER || 'ubuntu-latest' }}
    steps:
      - uses: actions/checkout@v4
      - uses: agrippa-io/github-actions/runbooks/actions/check-runbook-urls@v1.19.0
        with:
          source: node-service-billing
```

To fix a failure, run the CLI and commit the result:

```bash
node agrippa-runbook.cjs annotate --source node-service-billing   # from the repo root
```

You can also run `npm run runbook:annotate` in node-service-runbooks. The
generated entries are idempotent, so re-running changes nothing.
