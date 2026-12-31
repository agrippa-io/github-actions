import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync, writeFileSync, readFileSync, existsSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { execFileSync } from 'node:child_process'
import { startRun, reportGate } from './run-report.mjs'

const repo = () => {
  const d = mkdtempSync(join(tmpdir(), 'rr-'))
  writeFileSync(join(d, 'package.json'), JSON.stringify({ scripts: { 'ci:local': 'npm run lint && npm run test' } }))
  const g = (...a) => execFileSync('git', a, { cwd: d, env: { ...process.env, GIT_AUTHOR_NAME: 'a', GIT_AUTHOR_EMAIL: 'a@a', GIT_COMMITTER_NAME: 'a', GIT_COMMITTER_EMAIL: 'a@a' } })
  g('init', '-q'); g('add', '.'); g('-c', 'commit.gpgsign=false', 'commit', '-qm', 'hello')
  return { d, sha: execFileSync('git', ['rev-parse', 'HEAD'], { cwd: d, encoding: 'utf8' }).trim() }
}

const fake = (answers = {}) => {
  const calls = []
  const fetchImpl = async (url, init) => {
    calls.push({ url, method: init.method, auth: init.headers.authorization, body: JSON.parse(init.body) })
    const a = answers[init.method] ?? { status: 200, json: {} }
    return { ok: a.status < 400, status: a.status, json: async () => a.json }
  }
  return { calls, fetchImpl }
}

const env = (extra = {}) => ({ CI_SERVICE_URL: 'http://ci', CI_SERVICE_KEY: 'sak_x', CI_LOCAL_EPIC: 'e1', CI_LOCAL_ITEM: '3.3', CI_LOCAL_RUN_FILE: join(mkdtempSync(join(tmpdir(), 'rrf-')), 'run.json'), ...extra })

test('start posts a queued v2 run with the steps and every gate pending, and keeps the id', async () => {
  const { d, sha } = repo()
  const f = fake({ POST: { status: 201, json: { id: 'u1', number: 7 } } })
  const e = env()
  const run = await startRun({ dir: d, repo: 'o/r', sha, state: 'queued', startedAt: '2026-01-01T00:00:00Z', host: 'box', branch: 'b' }, e, f.fetchImpl)
  assert.deepEqual(run, { id: 'u1', number: 7 })
  assert.deepEqual(JSON.parse(readFileSync(e.CI_LOCAL_RUN_FILE, 'utf8')), { id: 'u1', number: 7 })
  const [c] = f.calls
  assert.equal(c.url, 'http://ci/v1/runs')
  assert.equal(c.auth, 'Bearer sak_x')
  assert.equal(c.body.schema, 'ci-report/v2')
  assert.equal(c.body.state, 'queued')
  assert.deepEqual(c.body.steps, [{ epic: 'e1', item: '3.3' }])
  assert.deepEqual(c.body.gates, [{ name: 'lint', state: 'pending' }, { name: 'test', state: 'pending' }])
  assert.equal(c.body.commit.message, 'hello')
})

test('gate patches the kept run; durationMs is a number', async () => {
  const f = fake()
  const e = env()
  writeFileSync(e.CI_LOCAL_RUN_FILE, JSON.stringify({ id: 'u1' }))
  assert.equal(await reportGate({ name: 'lint', state: 'passed', startedAt: 't', durationMs: '5000' }, e, f.fetchImpl), true)
  assert.deepEqual(f.calls[0], { url: 'http://ci/v1/runs/u1/gates', method: 'PATCH', auth: 'Bearer sak_x', body: { name: 'lint', state: 'passed', startedAt: 't', durationMs: 5000 } })
})

test('nothing is posted without a service URL, a key or a kept run', async () => {
  const f = fake()
  const { d, sha } = repo()
  const a = { dir: d, repo: 'o/r', sha, state: 'queued', startedAt: 't', host: 'h', branch: 'b' }
  assert.equal(await startRun(a, { ...env(), CI_SERVICE_URL: '' }, f.fetchImpl), undefined)
  assert.equal(await startRun(a, { ...env(), CI_SERVICE_KEY: '' }, f.fetchImpl), undefined)
  const e = env()
  assert.equal(await reportGate({ name: 'x', state: 'running' }, e, f.fetchImpl), false)
  assert.equal(f.calls.length, 0)
})

test('a refusal or a service that is down is printed and ignored', async () => {
  const { d, sha } = repo()
  const e = env()
  const a = { dir: d, repo: 'o/r', sha, state: 'running', startedAt: 't', host: 'h', branch: 'b' }
  assert.equal(await startRun(a, e, fake({ POST: { status: 403, json: {} } }).fetchImpl), undefined)
  assert.equal(existsSync(e.CI_LOCAL_RUN_FILE), false)
  writeFileSync(e.CI_LOCAL_RUN_FILE, JSON.stringify({ id: 'u1' }))
  assert.equal(await reportGate({ name: 'x', state: 'running' }, e, async () => { throw new Error('down') }), false)
})
