# Migration playbook — adopting `agrippa-io/github-actions` in a consumer repo

This is the per-repo recipe for adopting the shared workflows. Pin to
[`@v1`](https://github.com/agrippa-io/github-actions/releases) for routine
consumption; use exact tags (`@v1.2.0`) when reproducibility matters.

Four consumer archetypes cover almost everything in the workspace:

1. **Published npm package** (a `@agrippa-io/*` library) — full CI + release flow.
2. **Frontend / unpublished node project** (Vite app, e2e harness) — CI gates only, no publish.
3. **Docker-only service** (a node service deployed as a container) — CI gates + Docker push, no npm publish.
4. **Helm / infra repo** (the `agrippa-stack` deploy workspace) — `helm`-based CI gates + gitflow, no build artifact.

For each archetype, copy the matching template into the consumer's
`.github/workflows/`, adjust the inputs to the project's conventions, and
follow the per-archetype notes below.

`apps/react-components` (the reference implementation) is archetype 1 and
exercises every primitive in the shared repo. When in doubt, look at how
react-components does it.

## Package manager (npm or yarn)

The `npm-format` / `npm-lint` / `npm-test` / `npm-build` reusable workflows are
**package-manager-agnostic**. They call the `setup-node-project` composite,
which detects yarn vs npm from the lockfile (`yarn.lock` → yarn,
`package-lock.json` → npm) and runs the matching install + commands. So the
yaml below is identical whether your repo is yarn (`react-components`) or npm
(every node service) — no per-repo flag needed. Force it with
`package-manager: npm | yarn` only if a repo has both lockfiles or none.

Two npm-vs-yarn semantics to know:

- **`test-command`** is a *binary + args* run via `yarn` / `npx` — e.g.
  `vitest run --coverage` (default), `jest --coverage`, `mocha dist/**/*.spec.js`.
  It is **not** a package.json script name. `build-script`, by contrast, *is* a
  script name (`yarn <s>` / `npm run <s>`).
- DB-backed test suites that don't self-manage a database (Testcontainers) can
  set **`with-postgres: true`** on the `test` job — it starts a throwaway
  Postgres and exposes `DATABASE_URL=postgres://ci:ci@localhost:5432/ci`.

## The `ci-ok` gate is mandatory

Every consumer's `ci.yml` **must** end with a `ci-ok` job that `needs` all
other jobs (see archetype 4 for the canonical shape). The org branch ruleset
requires the single check **`ci-ok`** on `main` / `develop*` / `release/**`, so
a repo without it will have its PRs blocked. Repos with nothing to build
(Dockerfile-only images, placeholders) still need a trivially-green `ci-ok`.

## Prerequisites

Each consumer needs:

- **Repo secrets**
  - `NPM_TOKEN` — npm automation token with publish access to the scope (archetypes 1, 2, 3 if private deps).
  - `RELEASE_TOKEN` — GitHub PAT with `Contents: read and write`. Required for archetype 1 (the `release-stage` workflow pushes the release branch + commits the package.json bump via the contents API). Optional for archetypes 2 and 3.
  - `AWS_DEPLOY_ROLE_ARN` — IAM role ARN trusted for OIDC. Required for archetypes that push to ECR.
- **GitHub Environments** (`dev`, `staging`, `prod`) — gate publishes with manual approvals + environment-scoped secrets, only needed for archetype 1.
- **Branch protection on `main`** — the shared release flow does NOT require any bypass; the version bump arrives via the squash-merge of the release PR, and tags are created remotely via `repos.createRelease`. So `main` can be as strict as you like (required reviews, signed commits, linear history) without conflicts.
- **GitHub Actions allow-list** at the org level — `agrippa-io/github-actions` is public, so no `access_level` flips are required. Just confirm org Settings → Actions → "Allow all actions and reusable workflows" or that this repo is on the allow-list.

---

## Archetype 1: published npm package

**Example:** `apps/react-components` ([live ci.yml](https://github.com/agrippa-io/react-components/blob/develop/.github/workflows/ci.yml)).

### `.github/workflows/ci.yml`

```yaml
name: ci
on:
  pull_request:
    branches: [develop, 'release/**', main]
concurrency:
  group: ci-${{ github.workflow }}-${{ github.ref }}
  cancel-in-progress: true

jobs:
  format:
    uses: agrippa-io/github-actions/.github/workflows/npm-format.yml@v1
    with: { npm-scope: '@agrippa-io' }
    secrets: { npm-token: '${{ secrets.NPM_TOKEN }}' }

  lint:
    uses: agrippa-io/github-actions/.github/workflows/npm-lint.yml@v1
    with: { npm-scope: '@agrippa-io' }
    secrets: { npm-token: '${{ secrets.NPM_TOKEN }}' }

  test:
    uses: agrippa-io/github-actions/.github/workflows/npm-test.yml@v1
    with:
      npm-scope: '@agrippa-io'
      with-playwright: true   # only if your tests mount a real browser
    secrets: { npm-token: '${{ secrets.NPM_TOKEN }}' }

  build:
    needs: [format, lint, test]
    uses: agrippa-io/github-actions/.github/workflows/npm-build.yml@v1
    with:
      npm-scope: '@agrippa-io'
      with-storybook: true    # only if you publish a Storybook static site
      artifact-name: dist-${{ github.event.pull_request.head.sha }}
    secrets: { npm-token: '${{ secrets.NPM_TOKEN }}' }

  publish-canary:
    needs: build
    if: github.event.pull_request.draft == false
    runs-on: ubuntu-latest
    permissions: { contents: read, pull-requests: write }
    steps:
      # Canary publish stays inline — the PR-comment install snippet is
      # package-specific. See react-components ci.yml for the pattern.
```

### `.github/workflows/release.yml`

```yaml
name: release
on:
  push: { branches: ['release/**', main] }
concurrency:
  group: release-${{ github.ref }}
  cancel-in-progress: false

jobs:
  # Re-validate on every push (the same 4 jobs as ci.yml).
  format: { uses: agrippa-io/github-actions/.github/workflows/npm-format.yml@v1, with: { npm-scope: '@agrippa-io' }, secrets: { npm-token: '${{ secrets.NPM_TOKEN }}' } }
  lint:   { uses: agrippa-io/github-actions/.github/workflows/npm-lint.yml@v1,   with: { npm-scope: '@agrippa-io' }, secrets: { npm-token: '${{ secrets.NPM_TOKEN }}' } }
  test:   { uses: agrippa-io/github-actions/.github/workflows/npm-test.yml@v1,   with: { npm-scope: '@agrippa-io', with-playwright: true }, secrets: { npm-token: '${{ secrets.NPM_TOKEN }}' } }
  build:  { needs: [format, lint, test], uses: agrippa-io/github-actions/.github/workflows/npm-build.yml@v1, with: { npm-scope: '@agrippa-io', with-storybook: true }, secrets: { npm-token: '${{ secrets.NPM_TOKEN }}' } }

  # dev publishes need a PR-number lookup.
  compute-dev-suffix:
    if: github.ref == 'refs/heads/develop'
    needs: build
    runs-on: ubuntu-latest
    permissions: { contents: read, pull-requests: read }
    outputs:
      suffix: ${{ steps.dev.outputs.suffix }}
    steps:
      - id: dev
        uses: agrippa-io/github-actions/npm/actions/compute-dev-suffix@v1

  publish-dev:
    if: github.ref == 'refs/heads/develop'
    needs: [build, compute-dev-suffix]
    uses: agrippa-io/github-actions/.github/workflows/npm-publish-prerelease.yml@v1
    with:
      npm-scope: '@agrippa-io'
      dist-tag: dev
      version-suffix: ${{ needs.compute-dev-suffix.outputs.suffix }}
    secrets: { npm-token: '${{ secrets.NPM_TOKEN }}' }

  publish-staging:
    if: startsWith(github.ref, 'refs/heads/release/')
    needs: build
    uses: agrippa-io/github-actions/.github/workflows/npm-publish-prerelease.yml@v1
    with:
      npm-scope: '@agrippa-io'
      dist-tag: staging
      version-suffix: rc.${{ github.run_number }}
    secrets: { npm-token: '${{ secrets.NPM_TOKEN }}' }

  publish-prod:
    if: github.ref == 'refs/heads/main'
    needs: build
    uses: agrippa-io/github-actions/.github/workflows/npm-publish-latest.yml@v1
    with: { npm-scope: '@agrippa-io' }
    secrets: { npm-token: '${{ secrets.NPM_TOKEN }}' }

  # Optional: also push a Docker image (drop this job if you don't ship Docker).
  publish-docker:
    if: github.ref == 'refs/heads/main'
    needs: publish-prod
    uses: agrippa-io/github-actions/.github/workflows/docker-publish-ecr.yml@v1
    with:
      registry-url: ${{ vars.URL_DOCKER_REGISTRY }}
      aws-region: us-west-1
      tag: ${{ needs.publish-prod.outputs.tag }}
    secrets:
      aws-role-arn: ${{ secrets.AWS_DEPLOY_ROLE_ARN }}
      buildkit-secret-value: ${{ secrets.NPM_TOKEN }}

  sync-develop:
    if: github.ref == 'refs/heads/main'
    needs: publish-prod
    uses: agrippa-io/github-actions/.github/workflows/gitflow-sync-back.yml@v1
    with: { version: '${{ needs.publish-prod.outputs.version }}' }
    secrets: { release-token: '${{ secrets.RELEASE_TOKEN }}' }
```

### `.github/workflows/release-stage.yml`

```yaml
name: release-stage
on:
  workflow_dispatch:
    inputs:
      version: { description: 'Release version (semver, e.g. 0.1.0)', required: true, type: string }
jobs:
  cut-release-branch:
    uses: agrippa-io/github-actions/.github/workflows/npm-release-stage.yml@v1
    with: { version: '${{ inputs.version }}' }
    secrets: { release-token: '${{ secrets.RELEASE_TOKEN }}' }
```

### Things to adjust per-repo

- **`npm-scope`** — defaults all use `@agrippa-io`; change if the package is on a different scope.
- **`with-playwright`** in `npm-test` — set `true` only if the test suite mounts browser tests (Storybook addon-vitest, Playwright e2e). Default `false` avoids the ~30s install on every CI run.
- **`with-storybook`** in `npm-build` — set `true` only if you publish a Storybook static site. Most packages don't.
- **`max-warnings`** in `npm-lint` — defaults to `0` (strict gate). Set to `-1` to disable while migrating a noisy codebase.
- **`source-glob`** in `npm-format` — adjust if your prettier convention differs from `src/**/*.{ts,tsx}`.
- **`test-command`** in `npm-test` — defaults to `vitest run --coverage`. For mocha / jest, override (e.g. `'test'` to use the `yarn test` script).
- **Drop `publish-docker`** entirely if you don't ship Docker.

---

## Archetype 2: frontend / unpublished node project

**Example:** `apps/react-stockmarket` (no tests, no publish, just lint + build).

### `.github/workflows/ci.yml`

```yaml
name: ci
on:
  pull_request:
    branches: [main]
concurrency:
  group: ci-${{ github.workflow }}-${{ github.ref }}
  cancel-in-progress: true

jobs:
  lint:
    uses: agrippa-io/github-actions/.github/workflows/npm-lint.yml@v1
    with:
      npm-scope: '@agrippa-io'
      lint-paths: '.'    # adjust if your `yarn lint` script differs
    secrets: { npm-token: '${{ secrets.NPM_TOKEN }}' }

  build:
    needs: lint
    uses: agrippa-io/github-actions/.github/workflows/npm-build.yml@v1
    with:
      npm-scope: '@agrippa-io'
      upload-artifact: false    # uploaded `dist/` not useful for non-publishing apps
    secrets: { npm-token: '${{ secrets.NPM_TOKEN }}' }
```

### Things to adjust per-repo

- **Skip `format`/`test`** if the project doesn't have prettier / a test suite. Don't add them just to satisfy a template.
- **`lint-paths`** — adapt to the project's eslint invocation. Vite-scaffolded apps usually take `'.'` with no `--ext` flag.
- **`upload-artifact: false`** — `dist/` isn't useful as a CI artifact for non-publishing apps. (If you deploy from CI, separately push it to your hosting provider.)
- **Drop release.yml entirely** unless you have a deploy step worth automating. Vite-style "preview" can run on local dev only.

---

## Archetype 3: Docker-only service

**Example:** `apps/node-service-gateway` (node service deployed as ECR image, no npm publish).

### `.github/workflows/ci.yml`

```yaml
name: ci
on:
  pull_request:
    branches: [main]
jobs:
  format: { uses: agrippa-io/github-actions/.github/workflows/npm-format.yml@v1, with: { npm-scope: '@agrippa-io' }, secrets: { npm-token: '${{ secrets.NPM_TOKEN }}' } }
  lint:   { uses: agrippa-io/github-actions/.github/workflows/npm-lint.yml@v1,   with: { npm-scope: '@agrippa-io' }, secrets: { npm-token: '${{ secrets.NPM_TOKEN }}' } }
  test:   { uses: agrippa-io/github-actions/.github/workflows/npm-test.yml@v1,   with: { npm-scope: '@agrippa-io' }, secrets: { npm-token: '${{ secrets.NPM_TOKEN }}' } }
  build:
    needs: [format, lint, test]
    uses: agrippa-io/github-actions/.github/workflows/npm-build.yml@v1
    with:
      npm-scope: '@agrippa-io'
      upload-artifact: false
    secrets: { npm-token: '${{ secrets.NPM_TOKEN }}' }
```

### `.github/workflows/release.yml`

Two flavors. **Simple** (one job; lint+test+build happens implicitly inside the Docker build):

```yaml
name: release
on:
  push: { branches: [main] }
jobs:
  release:
    uses: agrippa-io/github-actions/.github/workflows/docker-only-release.yml@v1
    with:
      registry-url: ${{ vars.URL_DOCKER_REGISTRY }}
      aws-region: us-west-1
    secrets:
      aws-role-arn: ${{ secrets.AWS_DEPLOY_ROLE_ARN }}
```

**Gated** (validate first, then push):

```yaml
name: release
on:
  push: { branches: [main] }
jobs:
  format: { uses: agrippa-io/github-actions/.github/workflows/npm-format.yml@v1, with: { npm-scope: '@agrippa-io' }, secrets: { npm-token: '${{ secrets.NPM_TOKEN }}' } }
  lint:   { uses: agrippa-io/github-actions/.github/workflows/npm-lint.yml@v1,   with: { npm-scope: '@agrippa-io' }, secrets: { npm-token: '${{ secrets.NPM_TOKEN }}' } }
  test:   { uses: agrippa-io/github-actions/.github/workflows/npm-test.yml@v1,   with: { npm-scope: '@agrippa-io' }, secrets: { npm-token: '${{ secrets.NPM_TOKEN }}' } }
  build:  { needs: [format, lint, test], uses: agrippa-io/github-actions/.github/workflows/npm-build.yml@v1, with: { npm-scope: '@agrippa-io', upload-artifact: false }, secrets: { npm-token: '${{ secrets.NPM_TOKEN }}' } }

  publish-docker:
    needs: build
    uses: agrippa-io/github-actions/.github/workflows/docker-only-release.yml@v1
    with:
      registry-url: ${{ vars.URL_DOCKER_REGISTRY }}
      aws-region: us-west-1
    secrets:
      aws-role-arn: ${{ secrets.AWS_DEPLOY_ROLE_ARN }}
```

### Things to adjust per-repo

- **No `release-stage.yml` needed** — there's no semver version to track. Each push to main is its own release tagged by short SHA.
- **`URL_DOCKER_REGISTRY`** must be set as a repo or environment variable.
- **AWS role trust policy** must include the consumer repo's identity. See [`aws/README.md`](./aws/README.md#aws-side-prerequisites).
- **Tag immutability on the ECR repo** is recommended so the short-SHA tags can't be overwritten.

---

## Archetype 4: Helm / infra repo

**Example:** `agrippa-stack` — the `repos-agrippa` deploy workspace (Helm chart,
docker-compose, scripts). It builds no npm package or image, so CI validates
the Helm chart instead of running a build.

### `.github/workflows/ci.yml`

```yaml
name: ci
on:
  pull_request:
    branches: [develop, 'release/**', main]
concurrency:
  group: ci-${{ github.workflow }}-${{ github.ref }}
  cancel-in-progress: true

jobs:
  helm:
    uses: agrippa-io/github-actions/.github/workflows/helm-validate.yml@v1
    with: { chart-path: deploy/helm/agrippa-stack }

  shellcheck:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - run: shellcheck --severity=warning deploy/scripts/*.sh

  # Aggregate gate — the org ruleset requires this one stable check name.
  ci-ok:
    name: ci-ok
    if: always()
    needs: [helm, shellcheck]
    runs-on: ubuntu-latest
    steps:
      - run: |
          [ "${{ needs.helm.result }}" = "success" ] \
            && [ "${{ needs.shellcheck.result }}" = "success" ]
```

> **Org-wide convention:** every consumer's `ci.yml` ends with a `ci-ok` job
> that `needs` all other jobs. The org branch ruleset then requires the single
> check `ci-ok` for every repo, regardless of each repo's individual jobs —
> one ruleset enforces Git Flow workspace-wide.

### `.github/workflows/release.yml`

Re-validate on push; on `main`, back-merge to `develop` (read the chart
version from `Chart.yaml` in a prior job and pass it to `gitflow-sync-back`):

```yaml
name: release
on:
  push: { branches: ['release/**', main] }
concurrency: { group: 'release-${{ github.ref }}', cancel-in-progress: false }

jobs:
  helm:
    uses: agrippa-io/github-actions/.github/workflows/helm-validate.yml@v1
    with: { chart-path: deploy/helm/agrippa-stack }

  sync-develop:
    if: github.ref == 'refs/heads/main'
    needs: helm
    uses: agrippa-io/github-actions/.github/workflows/gitflow-sync-back.yml@v1
    with: { version: '<chart version from Chart.yaml>' }
    secrets: { release-token: '${{ secrets.RELEASE_TOKEN }}' }
```

### Things to adjust per-repo

- **`chart-path`** — the directory containing `Chart.yaml`.
- **`helm-validate`** lints the chart and renders `values.yaml` plus every
  `values-*.yaml` overlay (skipping `*.example.yaml`). Name per-environment
  overlays `values-<env>.yaml`.
- **`release-stage.yml`** bumps `Chart.yaml` `version` (not `package.json`) —
  see agrippa-stack's copy for the inline cut-branch + promotion-PR steps.
- **Only `RELEASE_TOKEN`** is required (for `gitflow-sync-back` and
  `release-stage`); the CI gates themselves need no secrets.

---

## Staged publishing (npm, 2026+)

npm now pushes CI toward **staging**: CI uploads the version, and a maintainer
approves it with 2FA before it becomes installable. Granular tokens lose direct
publishing in **January 2027**, and staging needs no 2FA from CI
([npm docs](https://docs.npmjs.com/staged-publishing)). Both publish workflows
take `mode`:

| `mode` | Runs | Token needed |
|---|---|---|
| `publish` (default) | `npm publish` | granular token with "Bypass 2FA" (until Jan 2027) |
| `stage` | `npm stage publish` (installs npm `>= 11.15.0` first; override with `npm-version`) | granular token, **"Read and write (stage only)"** is enough |

```yaml
publish-prod:
  uses: agrippa-io/github-actions/.github/workflows/npm-publish-latest.yml@v1
  with: { npm-scope: '@agrippa-io', access: restricted, mode: stage }
  secrets: { npm-token: '${{ secrets.NPM_TOKEN }}' }
```

**No approval: trusted publishing.** Set the repo variable
`NPM_TRUSTED_PUBLISHING=true` and `npm-publish-latest` publishes directly over
OIDC, with no token and no 2FA, whatever `mode` says. npm must first list the
repo's `release.yml` as a trusted publisher:
[`npm/scripts/setup-trusted-publishing.sh`](npm/scripts/setup-trusted-publishing.sh)
does both for the libraries you name. Run it just before their next release,
because npm drops a new trusted publisher that isn't used within two days. The
job runs on a GitHub-hosted runner (npm accepts no others) and falls back to
staging if npm refuses. The caller job needs `id-token: write`. Prereleases
(`npm-publish-prerelease`) take the same OIDC path when the variable is set.

After a stage run, the job summary prints the next step. A maintainer approves
the version, which publishes it with the dist-tag it was staged under:

```bash
npm stage list @agrippa-io/<pkg>        # find the stage id
npm stage approve <stage-id>            # 2FA; the version goes live
npm stage reject <stage-id>             # or discard it
```

You can also approve on npmjs.com under **Staged Packages**, in batches of up
to 100. Points to know:

- A staged version's dist-tag is fixed. To change it, reject and re-stage.
- A staged version takes its semver slot, so it can't be staged twice.
- The first stage of a brand-new package creates a placeholder `0.0.0-stage` version.
- `npm-publish-latest` still creates the `vX.Y.Z` tag and GitHub release at stage
  time, so they can exist before the npm version is approved.
- Dependabot only sees **approved** versions, so library updates reach services
  after approval.

## Consuming private `@agrippa-io` libraries (Dependabot cascade)

For repos that depend on the shared service libraries (shared-libs-1). When a
library releases, Dependabot opens a lockfile PR in each consumer, CI runs, and
patch/minor updates merge themselves once `ci-ok` is green.

### `.github/dependabot.yml`

```yaml
version: 2
registries:
  npm-agrippa:
    type: npm-registry
    url: https://registry.npmjs.org
    token: ${{ secrets.NPM_TOKEN }}   # org *Dependabot* secret
    replaces-base: true
updates:
  - package-ecosystem: npm
    directory: /
    target-branch: develop
    registries: [npm-agrippa]
    schedule: { interval: daily }
    # Dependabot's default release-age cooldown would hold back our own
    # releases for days; they are already 2FA-approved on npm, so skip it.
    cooldown:
      default-days: 3
      exclude: ['@agrippa-io/*']
    allow:
      - dependency-name: '@agrippa-io/*'
    groups:
      agrippa:
        patterns: ['@agrippa-io/*']
    commit-message: { prefix: deps }
```

### `.github/workflows/dependabot-automerge.yml`

```yaml
name: dependabot-automerge
on: pull_request
permissions: { contents: write, pull-requests: write }
jobs:
  automerge:
    if: github.actor == 'dependabot[bot]'
    uses: agrippa-io/github-actions/.github/workflows/dependabot-automerge.yml@v1
```

Policy (inputs to override): patch + minor auto-merge; majors need a human
(`allow-major: false`); `@agrippa-io/node-authz-client` and
`@agrippa-io/platform-contracts` always need a human (`require-review`); merge
commits (`merge-method: merge`).

### Prerequisites

- **Org Dependabot secret `NPM_TOKEN`.** Dependabot runs see Dependabot secrets
  only, not Actions secrets. The same secret lets the consumer's `ci.yml` install
  private packages on Dependabot PRs.
- **Repo setting "Allow auto-merge"** (Settings → General; see the `operator-allow-auto-merge` walkthrough (node-service-docs `docs/recipes/operator-allow-auto-merge.md`)).
- **Docker builds** mount the token as a BuildKit secret, never as a build arg:
  ```dockerfile
  RUN --mount=type=secret,id=npm_token \
      if [ -s /run/secrets/npm_token ]; then \
        echo "//registry.npmjs.org/:_authToken=$(cat /run/secrets/npm_token)" > .npmrc; \
      fi && npm ci && rm -f .npmrc
  ```
  `docker-publish-ecr.yml` already passes `buildkit-secret-value: ${{ secrets.NPM_TOKEN }}`.

## CI modes (ci-cost-1)

The reusable workflows read `CI_MODE` (`cloud` | `lean` | `local`; an org variable, and a repo variable overrides it). **It is per repo: a new repo follows the org value, so check it with `npm run ci-mode -- status` in agrippa-stack.** See the "CI_MODE gate" section of the README for what each mode skips.

For a consumer's `ci.yml`:

- Trigger on `pull_request` (and `push` for `main` and `release/**`, not `develop`), each with `paths-ignore: ['**/*.md']`: a change that touches only `.md` files never starts a runner, in any mode. Run `scripts/ci-mode-codemod` in agrippa-stack to add this to existing workflows.
- In `local` mode a PR's `ci-ok` is the commit status `ci-local` posts. The `ci-ok` job must therefore name itself `ci-cloud-skipped` when it is skipped for that reason, never `ci-ok` (a skipped required check counts as passing). The codemod does this.
- Add a `ci:local` script to `package.json` (or a `ci-local.sh`) that mirrors the workflow's gates: it is what `ci-local push` runs.
- Kill switch: `npm run ci-mode -- off | on | restore | status`. `restore` turns Actions back **on**; `set` and `runner` change `CI_MODE` and `RUNNER` only. Runbook: `docs/runbooks/ci-mode.md` in node-service-epic-tracker.

## Migrating an existing repo

For repos that already have workflows:

1. Open a feature branch and **add the new files alongside** the old ones (e.g. name them `ci.new.yml`). Keep both in place so you can run them in parallel for a few PRs and compare outcomes.
2. Once the new workflow's been green across 3-4 PRs covering different change types (lint failure, test failure, all-pass), **delete the old workflow file in a follow-up PR**.
3. **Update `RELEASE.md`** (if the consumer has one) to reflect the new setup. Point at the shared workflows' README for inputs/outputs.

For repos that have **no workflows yet**:

1. Pick the matching archetype above.
2. Drop the file in `.github/workflows/`.
3. Add the required repo secrets (see Prerequisites).
4. Open a draft PR and watch the run. Iterate on inputs.
5. Mark ready + merge.

## Common gotchas

- **`npm-token` is required by setup-yarn-project** even for installs from the public registry — that's because `setup-node` always writes the `.npmrc` token line when `scope` is set, and yarn errors if `NODE_AUTH_TOKEN` is empty. Just pass `secrets.NPM_TOKEN` and forget about it.
- **`with-storybook: true`** requires the repo to have a `build:storybook` script. Without it, the build step fails with `script not found: build:storybook`.
- **`with-playwright: true`** adds ~30s of install time on a cold cache, ~5s warm. Don't enable unless tests actually mount a browser.
- **The `compute-dev-suffix` action needs `permissions: pull-requests: read`** on the calling job — the lookup is a REST call that requires that scope.
- **Reusable workflows can't use `secrets: inherit` if they declare specific `secrets:` blocks** — declare each secret explicitly when calling, or use `inherit` if you control both ends.
