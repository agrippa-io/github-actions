import assert from 'node:assert/strict'
import { cpSync, mkdirSync, mkdtempSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { buildReport, post } from '../post.mjs'

const fx = (n) => new URL(`./fixtures/${n}.json`, import.meta.url)
const workdir = () => {
  const dir = mkdtempSync(join(tmpdir(), 'ci-report-'))
  mkdirSync(join(dir, 'reports'))
  mkdirSync(join(dir, 'coverage'))
  cpSync(fx('vitest'), join(dir, 'reports/vitest.json'))
  cpSync(fx('coverage-summary'), join(dir, 'coverage/coverage-summary.json'))
  return dir
}
const event = (obj) => {
  const f = join(mkdtempSync(join(tmpdir(), 'ci-event-')), 'event.json')
  writeFileSync(f, JSON.stringify(obj))
  return f
}
const env = (extra = {}) => ({
  GITHUB_REPOSITORY: 'agrippa-io/x', GITHUB_SHA: 'abcdef1234567', GITHUB_JOB: 'verify', GITHUB_WORKFLOW: 'verify',
  CI_SERVICE_URL: 'http://ci.local:4470/', CI_SERVICE_KEY: 'k', CI_REPORT_STATUS: 'failure', ...extra
})

test('builds a github report from reports, coverage and the PR event', () => {
  const r = buildReport(env({
    GITHUB_EVENT_PATH: event({ pull_request: { number: 7, title: 't', head: { sha: 'deadbeef1', ref: 'feat/a' } } })
  }), workdir())
  assert.equal(r.schema, 'ci-report/v1')
  assert.equal(r.source, 'github')
  assert.equal(r.sha, 'deadbeef1')
  assert.deepEqual(r.pullRequest, { number: 7, title: 't', headRef: 'feat/a' })
  assert.equal(r.status, 'failed')
  assert.ok(r.suites.length > 0)
  assert.ok(r.coverage)
})

test('maps job status and falls back to errored', () => {
  assert.equal(buildReport(env({ CI_REPORT_STATUS: 'success' }), workdir()).status, 'passed')
  assert.equal(buildReport(env({ CI_REPORT_STATUS: 'cancelled' }), workdir()).status, 'cancelled')
  assert.equal(buildReport(env({ CI_REPORT_STATUS: '' }), workdir()).status, 'errored')
})

test('skips without a url, an unreachable service, or a key; never throws', async () => {
  let calls = 0
  const f = async () => { calls++; throw new Error('ECONNREFUSED') }
  assert.equal(await post(env({ CI_SERVICE_URL: '' }), workdir(), f), 'skipped')
  assert.equal(calls, 0)
  assert.equal(await post(env(), workdir(), f), 'skipped')
  const ok = async () => ({ ok: true, status: 200 })
  assert.equal(await post(env({ CI_SERVICE_KEY: '' }), workdir(), ok), 'skipped')
})

test('probes /health then posts to /v1/runs with the bearer key', async () => {
  const seen = []
  const f = async (url, init) => { seen.push({ url, init }); return { ok: true, status: 200 } }
  assert.equal(await post(env({ CI_REPORT_STATUS: 'success' }), workdir(), f), 'uploaded')
  assert.equal(seen[0].url, 'http://ci.local:4470/health')
  assert.equal(seen[1].url, 'http://ci.local:4470/v1/runs')
  assert.equal(seen[1].init.headers.authorization, 'Bearer k')
  assert.equal(JSON.parse(seen[1].init.body).status, 'passed')
})

test('a rejected upload is reported, not thrown', async () => {
  const f = async (url) => (url.endsWith('/health') ? { ok: true, status: 200 } : { ok: false, status: 401 })
  assert.equal(await post(env(), workdir(), f), 'failed')
})
