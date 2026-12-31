#!/usr/bin/env node
// Tell node-service-ci how a ci-local run is going (ci-run-tracking-1 3.3, D1, D4, D10).
//
//   node run-report.mjs start <dir> <repo> <sha> <state> <startedAt> <host> <branch>
//       POST /v1/runs: a ci-report/v2 with the run's steps, every gate `pending` and `state`
//       (`queued` while it waits for a slot). Keeps { id, number } in $CI_LOCAL_RUN_FILE.
//   node run-report.mjs line
//       Prints `ci-local: run <n> for <epic> <item>: <portal url>` for the run `start` kept (3.5);
//       the URL needs CI_PORTAL_URL, else only the number.
//   node run-report.mjs attest
//       Prints the attestation's extra JSON fields (`,"runNumber":n,"runUrl":"..."`), or nothing.
//   node run-report.mjs gate <name> <state> [startedAt] [durationMs]
//       PATCH /v1/runs/:id/gates for the run `start` kept.
//
// Best effort, as upload.mjs: no CI_SERVICE_URL, no key, no run kept, a service that is down, a
// refusal or a slow answer (CI_SERVICE_TIMEOUT_MS, 10 s) is printed and ignored. Always exits 0.
import { existsSync, readFileSync, writeFileSync, mkdirSync } from 'node:fs'
import { dirname } from 'node:path'
import { execFileSync } from 'node:child_process'
import { fileURLToPath } from 'node:url'
import { gatesOf } from './split-gates.mjs'
import { resolveSteps } from './resolve-steps.mjs'

const key = (env) => {
  if (env.CI_SERVICE_KEY) return env.CI_SERVICE_KEY.trim()
  if (env.CI_SERVICE_KEY_FILE && existsSync(env.CI_SERVICE_KEY_FILE)) return readFileSync(env.CI_SERVICE_KEY_FILE, 'utf8').trim()
  return undefined
}

const git = (cwd, ...args) => {
  try { return execFileSync('git', args, { cwd, encoding: 'utf8' }).trim() } catch { return undefined }
}

const call = async (env, fetchImpl, method, path, body) => {
  const url = env.CI_SERVICE_URL
  const k = key(env)
  if (!url) return undefined
  if (!k) { console.error('ci-local: run report skipped: CI_SERVICE_URL set but no CI_SERVICE_KEY'); return undefined }
  const res = await fetchImpl(`${url.replace(/\/$/, '')}${path}`, {
    method,
    headers: { 'content-type': 'application/json', authorization: `Bearer ${k}` },
    body: JSON.stringify(body),
    signal: AbortSignal.timeout(Number(env.CI_SERVICE_TIMEOUT_MS) || 10_000)
  })
  if (!res.ok) throw new Error(`HTTP ${res.status}`)
  return res.json().catch(() => ({}))
}

/** The run's page in the portal, or undefined without CI_PORTAL_URL or a number. */
export const runUrl = (run, env = process.env) => {
  const base = env.CI_PORTAL_URL?.trim().replace(/\/$/, '')
  if (!base || !run || run.number === undefined || !run.repo) return undefined
  return `${base}/projects/${encodeURIComponent(run.repo.split('/').pop())}/ci/runs/${run.number}`
}

/** `ci-local: run 4127 for merge-graph-1 6.7: <url>`; undefined when the run has no number. */
export const runLine = (run, env = process.env) => {
  if (!run || run.number === undefined) return undefined
  const steps = (run.steps ?? []).map((s) => `${s.epic} ${s.item}`).join(', ')
  const url = runUrl(run, env)
  return `ci-local: run ${run.number}${steps ? ` for ${steps}` : ''}${url ? `: ${url}` : ''}`
}

/** The extra fields of the attestation: `,"runNumber":4127,"runUrl":"..."` (JSON), or ''. */
export const attestFields = (env = process.env) => {
  const run = readRun(env)
  if (!run || run.number === undefined) return ''
  const url = runUrl(run, env)
  return `,"runNumber":${JSON.stringify(run.number)}${url ? `,"runUrl":${JSON.stringify(url)}` : ''}`
}

/** POST the start of a run. Returns { id, number } (kept in CI_LOCAL_RUN_FILE) or undefined. */
export const startRun = async ({ dir, repo, sha, state, startedAt, host, branch }, env = process.env, fetchImpl = fetch) => {
  if (!env.CI_SERVICE_URL) return undefined
  try {
    const steps = await resolveSteps({ repo, branch }, env, fetchImpl)
    const body = {
      schema: 'ci-report/v2',
      repo,
      sha,
      commit: { message: git(dir, 'log', '-1', '--format=%B', sha), author: git(dir, 'log', '-1', '--format=%an', sha), committedAt: git(dir, 'log', '-1', '--format=%cI', sha) },
      source: 'local',
      job: 'ci-local',
      host,
      state,
      startedAt,
      steps,
      gates: gatesOf(dir).map((g) => ({ name: g.name, state: 'pending' })),
      suites: []
    }
    const data = await call(env, fetchImpl, 'POST', '/v1/runs', body)
    if (!data || typeof data.id !== 'string') return undefined
    const run = { id: data.id, ...(data.number !== undefined ? { number: data.number } : {}), repo, ...(steps.length ? { steps } : {}), gates: body.gates }
    if (env.CI_LOCAL_RUN_FILE) {
      mkdirSync(dirname(env.CI_LOCAL_RUN_FILE), { recursive: true })
      writeFileSync(env.CI_LOCAL_RUN_FILE, JSON.stringify(run))
    }
    const line = runLine(run, env)
    if (line) console.log(line)
    return run
  } catch (e) {
    console.error(`ci-local: run start not reported: ${e.message}`)
    return undefined
  }
}

/** The run `startRun` kept in CI_LOCAL_RUN_FILE: { id, number?, steps, gates }, or undefined. */
export const readRun = (env = process.env) => {
  const file = env.CI_LOCAL_RUN_FILE
  if (!file || !existsSync(file)) return undefined
  try { return JSON.parse(readFileSync(file, 'utf8')) } catch { return undefined }
}

/** Remember a gate's state in the kept run, so the final report (3.4) carries every gate. */
const keepGate = (env, gate) => {
  const run = readRun(env)
  if (!run) return
  const gates = Array.isArray(run.gates) ? run.gates : []
  const i = gates.findIndex((g) => g.name === gate.name)
  if (i >= 0) gates[i] = gate; else gates.push(gate)
  try { writeFileSync(env.CI_LOCAL_RUN_FILE, JSON.stringify({ ...run, gates })) } catch { /* best effort */ }
}

/** PATCH one gate's state on the run `startRun` kept. */
export const reportGate = async ({ name, state, startedAt, durationMs }, env = process.env, fetchImpl = fetch) => {
  const file = env.CI_LOCAL_RUN_FILE
  if (!env.CI_SERVICE_URL || !file || !existsSync(file)) return false
  try {
    const { id } = JSON.parse(readFileSync(file, 'utf8'))
    if (!id) return false
    const gate = { name, state, ...(startedAt ? { startedAt } : {}), ...(durationMs !== undefined && durationMs !== '' ? { durationMs: Number(durationMs) } : {}) }
    keepGate(env, gate)
    await call(env, fetchImpl, 'PATCH', `/v1/runs/${encodeURIComponent(id)}/gates`, gate)
    return true
  } catch (e) {
    console.error(`ci-local: gate ${name} not reported: ${e.message}`)
    return false
  }
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const [cmd, ...a] = process.argv.slice(2)
  try {
    if (cmd === 'start') {
      const [dir, repo, sha, state, startedAt, host, branch] = a
      await startRun({ dir, repo, sha, state, startedAt, host, branch })
    } else if (cmd === 'line') {
      const line = runLine(readRun(process.env))
      if (line) console.log(line)
    } else if (cmd === 'attest') {
      process.stdout.write(attestFields())
    } else if (cmd === 'gate') {
      const [name, state, startedAt, durationMs] = a
      await reportGate({ name, state, startedAt, durationMs })
    }
  } catch { /* best effort */ }
}
