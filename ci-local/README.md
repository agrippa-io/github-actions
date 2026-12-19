# ci-local

Run a repo's CI gates on your machine and post the `ci-ok` commit status, so GitHub Actions
does not have to (epic `ci-cost-1`). Needs `git`, `gh` (authenticated) and the repo's `ci:local` npm script.

```bash
ci-local run          # fetch, refuse when behind base, run `npm run ci:local` in a clean worktree of HEAD
ci-local post <sha>   # post commit status `ci-ok` (waits up to 60 s for the SHA to reach the remote)
ci-local push [args]  # run, then `git push [args]`, then post
```

- **Base** is `origin/HEAD`'s branch (else `develop`, else `main`); override with `CI_LOCAL_BASE`.
- **Behind base** (`origin/<base>` not an ancestor of HEAD): refuses; rebase and run again.
- **Docs-only** (every file changed against the base is `.md`): the checks are skipped (D10) and the attestation says so.
- **Install**: the worktree runs `yarn install --frozen-lockfile` or `npm ci` first; `CI_LOCAL_SKIP_INSTALL=1` skips it.
- **Attestation**: `.git/ci-local/<sha>.json` (sha, base, result `passed`/`skipped-docs-only`, times, host). `post` refuses without one.
- Env: `CI_LOCAL_CONTEXT` (default `ci-ok`), `CI_LOCAL_WAIT` (seconds, default 60).

Test: `bash ci-local/ci-local.test.sh`.
