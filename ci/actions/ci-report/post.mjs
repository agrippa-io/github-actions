// The ci-report action's poster (local-ci-1 2.4): reads the job's test reports, converts
// them to ci-report/v1 and POSTs to node-service-ci. Never throws, always exits 0.
import { existsSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { convertCoverageSummary, convertSuites } from './convert/index.mjs'
import { postUiRun } from './ui-media.mjs'

const REPORTS = ['reports/vitest.json', 'reports/jest.json', 'reports/playwright.json']
const STATUS = { success: 'passed', failure: 'failed', cancelled: 'cancelled' }
const SUITES = ['unit', 'integration', 'e2e', 'load', 'other']

const readJson = (file) => JSON.parse(readFileSync(file, 'utf8'))

const eventPayload = (env) => {
  try { return env.GITHUB_EVENT_PATH ? readJson(env.GITHUB_EVENT_PATH) : {} } catch { return {} }
}

export const buildReport = (env = process.env, dir = process.cwd()) => {
  const suites = []
  for (const rel of REPORTS) {
    const file = join(dir, rel)
    if (!existsSync(file)) continue
    try { suites.push(...convertSuites(readJson(file), { root: dir })) } catch (e) {
      console.error(`ci-report: skipping ${rel}: ${e.message}`)
    }
  }
  let coverage
  const cov = join(dir, 'coverage/coverage-summary.json')
  if (existsSync(cov)) {
    try { coverage = convertCoverageSummary(readJson(cov)) } catch { /* optional */ }
  }
  const event = eventPayload(env)
  const pr = event.pull_request
  const sha = pr?.head?.sha ?? env.GITHUB_SHA
  const headCommit = event.head_commit
  const now = new Date().toISOString()
  return {
    schema: 'ci-report/v1',
    repo: env.GITHUB_REPOSITORY,
    sha,
    ...(headCommit ? { commit: { message: headCommit.message, author: headCommit.author?.name, committedAt: headCommit.timestamp } } : {}),
    ...(pr ? { pullRequest: { number: pr.number, title: pr.title, headRef: pr.head?.ref } } : {}),
    source: 'github',
    job: env.CI_REPORT_JOB || env.GITHUB_JOB || 'job',
    ...(SUITES.includes(env.CI_REPORT_SUITE) ? { suite: env.CI_REPORT_SUITE } : {}),
    workflow: env.GITHUB_WORKFLOW,
    attempt: Number(env.GITHUB_RUN_ATTEMPT) || 1,
    status: STATUS[env.CI_REPORT_STATUS] ?? 'errored',
    finishedAt: now,
    ...(coverage ? { coverage } : {}),
    suites
  }
}

const timeout = (env) => AbortSignal.timeout(Number(env.CI_SERVICE_TIMEOUT_MS ?? 5000))

export const post = async (env = process.env, dir = process.cwd(), fetchImpl = fetch) => {
  const base = (env.CI_SERVICE_URL ?? '').trim().replace(/\/$/, '')
  if (!base) { console.log('ci-report: no service-url, skipped'); return 'skipped' }
  try {
    const health = await fetchImpl(`${base}/health`, { signal: timeout(env) })
    if (!health.ok) { console.log(`ci-report: service answered HTTP ${health.status}, skipped`); return 'skipped' }
  } catch {
    console.log('ci-report: service not reachable from this runner, skipped')
    return 'skipped'
  }
  const key = (env.CI_SERVICE_KEY ?? '').trim()
  if (!key) { console.log('ci-report: service-key is empty, skipped'); return 'skipped' }
  try {
    const body = buildReport(env, dir)
    const res = await fetchImpl(`${base}/v1/runs`, {
      method: 'POST',
      headers: { 'content-type': 'application/json', authorization: `Bearer ${key}` },
      body: JSON.stringify(body),
      signal: timeout(env)
    })
    if (!res.ok) { console.log(`ci-report: upload failed: HTTP ${res.status}`); return 'failed' }
    console.log(`ci-report: uploaded ${body.sha.slice(0, 8)} (${body.status})`)
    // A UI test run (reports/ui-run.json) and its media go to the same service.
    await postUiRun({ base, key, dir, env, fetchImpl })
    return 'uploaded'
  } catch (e) {
    console.log(`ci-report: upload failed: ${e.message}`)
    return 'failed'
  }
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  await post().catch(() => {})
}
