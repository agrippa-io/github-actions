// Upload one ci-local run to node-service-ci as a ci-report/v1 (local-ci-1 2.3).
// usage: node upload.mjs <worktree> <repo> <sha> <status> <startedAt> <finishedAt> <host>
// Never throws and always exits 0: an upload problem must not fail a push.
import { existsSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { execFileSync } from 'node:child_process'
import { fileURLToPath } from 'node:url'
import { readRun } from './run-report.mjs'
import { postUiRun } from '../ci/actions/ci-report/ui-media.mjs'

const here = fileURLToPath(new URL('.', import.meta.url))
const SUITES = ['unit', 'integration', 'e2e', 'load', 'other']
const REPORTS = ['reports/vitest.json', 'reports/jest.json', 'reports/playwright.json']

const readKey = (env) => {
  if (env.CI_SERVICE_KEY) return env.CI_SERVICE_KEY.trim()
  if (env.CI_SERVICE_KEY_FILE && existsSync(env.CI_SERVICE_KEY_FILE)) return readFileSync(env.CI_SERVICE_KEY_FILE, 'utf8').trim()
  return undefined
}

const git = (cwd, ...args) => {
  try { return execFileSync('git', args, { cwd, encoding: 'utf8' }).trim() } catch { return undefined }
}

export const buildReport = async ({ dir, repo, sha, status, startedAt, finishedAt, host, suite }) => {
  const { convertSuites, convertCoverageSummary } = await import(join(here, '../ci/actions/ci-report/convert/index.mjs'))
  const suites = []
  for (const rel of REPORTS) {
    const file = join(dir, rel)
    if (!existsSync(file)) continue
    try { suites.push(...convertSuites(JSON.parse(readFileSync(file, 'utf8')), { root: dir })) } catch (e) {
      console.error(`ci-local: upload: skipping ${rel}: ${e.message}`)
    }
  }
  let coverage
  const cov = join(dir, 'coverage/coverage-summary.json')
  if (existsSync(cov)) {
    try { coverage = convertCoverageSummary(JSON.parse(readFileSync(cov, 'utf8'))) } catch { /* optional */ }
  }
  const message = git(dir, 'log', '-1', '--format=%B', sha)
  const author = git(dir, 'log', '-1', '--format=%an', sha)
  const committedAt = git(dir, 'log', '-1', '--format=%cI', sha)
  return {
    schema: 'ci-report/v1',
    repo,
    sha,
    commit: { message, author, committedAt },
    source: 'local',
    job: 'ci-local',
    ...(SUITES.includes(suite) ? { suite } : {}),
    host,
    status,
    startedAt,
    finishedAt,
    ...(coverage ? { coverage } : {}),
    suites
  }
}

/**
 * The final report as ci-report/v2 (ci-run-tracking-1 3.4): the v1 report with `state` (a stopped run
 * is `cancelled`), the steps and the gates `ci-local` kept for the run. A gate that never ran is
 * `skipped` after a failure and `cancelled` after a stop; a gate still `running` was cut short.
 * Without a kept run (the start was not posted) the v1 report goes as it is: the service reads it.
 */
export const toV2 = (v1, run) => {
  if (!run || !Array.isArray(run.gates) || run.gates.length === 0) return v1
  const { status, schema: _schema, ...rest } = v1
  const cut = status === 'cancelled' ? 'cancelled' : 'skipped'
  const gates = run.gates.map((g) => (g.state === 'pending' ? { ...g, state: cut } : g.state === 'running' ? { ...g, state: status === 'passed' ? 'passed' : status === 'cancelled' ? 'cancelled' : 'failed' } : g))
  return { ...rest, schema: 'ci-report/v2', state: status, steps: run.steps ?? [], gates }
}

export const upload = async (args, env = process.env, fetchImpl = fetch) => {
  const url = env.CI_SERVICE_URL
  if (!url) return 'skipped'
  const key = readKey(env)
  if (!key) { console.error('ci-local: upload skipped: CI_SERVICE_URL set but no CI_SERVICE_KEY'); return 'skipped' }
  try {
    const body = toV2(await buildReport({ ...args, suite: args.suite ?? env.CI_REPORT_SUITE }), readRun(env))
    const res = await fetchImpl(`${url.replace(/\/$/, '')}/v1/runs`, {
      method: 'POST',
      headers: { 'content-type': 'application/json', authorization: `Bearer ${key}` },
      body: JSON.stringify(body),
      signal: AbortSignal.timeout(Number(env.CI_SERVICE_TIMEOUT_MS ?? 10_000))
    })
    if (!res.ok) { console.error(`ci-local: upload failed: HTTP ${res.status}`); return 'failed' }
    console.log(`ci-local: uploaded ${args.sha.slice(0, 8)} (${body.state ?? body.status}) to ${url}`)
    // A UI test run (reports/ui-run.json) and its media: the screenshots and video the run captured.
    await postUiRun({ base: url, key, dir: args.dir, env, fetchImpl, log: (m) => console.error(`ci-local: ${m}`) })
    return 'uploaded'
  } catch (e) {
    console.error(`ci-local: upload failed: ${e.message}`)
    return 'failed'
  }
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const [dir, repo, sha, status, startedAt, finishedAt, host] = process.argv.slice(2)
  await upload({ dir, repo, sha, status, startedAt, finishedAt, host }).catch(() => {})
}
