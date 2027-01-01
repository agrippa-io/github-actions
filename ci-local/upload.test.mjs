import { test } from 'node:test'
import assert from 'node:assert/strict'
import { createServer } from 'node:http'
import { mkdtempSync, mkdirSync, writeFileSync, copyFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, dirname } from 'node:path'
import { fileURLToPath } from 'node:url'
import { execFileSync } from 'node:child_process'
import { upload, buildReport, toV2 } from './upload.mjs'

const fx = join(dirname(fileURLToPath(import.meta.url)), '../ci/actions/ci-report/test/fixtures')

const repoDir = () => {
  const d = mkdtempSync(join(tmpdir(), 'ciup-'))
  const g = (...a) => execFileSync('git', a, { cwd: d, env: { ...process.env, GIT_AUTHOR_NAME: 'a', GIT_AUTHOR_EMAIL: 'a@a', GIT_COMMITTER_NAME: 'a', GIT_COMMITTER_EMAIL: 'a@a' } })
  g('init', '-q'); writeFileSync(join(d, 'x'), '1'); g('add', '.'); g('-c', 'commit.gpgsign=false', 'commit', '-qm', 'hello')
  mkdirSync(join(d, 'reports')); mkdirSync(join(d, 'coverage'))
  copyFileSync(join(fx, 'vitest.json'), join(d, 'reports/vitest.json'))
  copyFileSync(join(fx, 'coverage-summary.json'), join(d, 'coverage/coverage-summary.json'))
  return { d, sha: execFileSync('git', ['rev-parse', 'HEAD'], { cwd: d, encoding: 'utf8' }).trim() }
}

const serve = (status) => new Promise((resolve) => {
  const seen = []
  const s = createServer((req, res) => {
    let b = ''
    req.on('data', (c) => { b += c })
    req.on('end', () => { seen.push({ auth: req.headers.authorization, url: req.url, body: JSON.parse(b) }); res.statusCode = status; res.end('{}') })
  }).listen(0, '127.0.0.1', () => resolve({ s, seen, url: `http://127.0.0.1:${s.address().port}` }))
})

test('builds a ci-report/v1 with suites, coverage, commit, host and times', async () => {
  const { d, sha } = repoDir()
  const r = await buildReport({ dir: d, repo: 'o/r', sha, status: 'passed', startedAt: '2026-01-01T00:00:00Z', finishedAt: '2026-01-01T00:01:00Z', host: 'box' })
  assert.equal(r.schema, 'ci-report/v1')
  assert.equal(r.source, 'local')
  assert.equal(r.host, 'box')
  assert.equal(r.commit.message, 'hello')
  assert.ok(r.suites.length > 0)
  assert.equal(typeof r.coverage.lines, 'number')
})

test('posts to /v1/runs with the key', async () => {
  const { d, sha } = repoDir()
  const { s, seen, url } = await serve(201)
  const out = await upload({ dir: d, repo: 'o/r', sha, status: 'passed', startedAt: 'a', finishedAt: 'b', host: 'h' }, { CI_SERVICE_URL: url, CI_SERVICE_KEY: 'sak_x' })
  s.close()
  assert.equal(out, 'uploaded')
  assert.equal(seen[0].url, '/v1/runs')
  assert.equal(seen[0].auth, 'Bearer sak_x')
})

test('skips without a URL or key, and never throws on HTTP 500 or a dead port', async () => {
  const { d, sha } = repoDir()
  const a = { dir: d, repo: 'o/r', sha, status: 'failed', startedAt: 'a', finishedAt: 'b', host: 'h' }
  assert.equal(await upload(a, {}), 'skipped')
  assert.equal(await upload(a, { CI_SERVICE_URL: 'http://127.0.0.1:1' }), 'skipped')
  assert.equal(await upload(a, { CI_SERVICE_URL: 'http://127.0.0.1:1', CI_SERVICE_KEY: 'k' }), 'failed')
  const { s, url } = await serve(500)
  assert.equal(await upload(a, { CI_SERVICE_URL: url, CI_SERVICE_KEY: 'k' }), 'failed')
  s.close()
})

test('sends a valid suite and drops an invalid one', async () => {
  const { d, sha } = repoDir()
  const base = { dir: d, repo: 'o/r', sha, status: 'passed', startedAt: 'a', finishedAt: 'b', host: 'h' }
  assert.equal((await buildReport({ ...base, suite: 'e2e' })).suite, 'e2e')
  assert.equal('suite' in (await buildReport({ ...base, suite: 'bogus' })), false)
  assert.equal('suite' in (await buildReport(base)), false)
})

test('upload takes the suite from CI_REPORT_SUITE', async () => {
  const { d, sha } = repoDir()
  const { s, seen, url } = await serve(201)
  await upload({ dir: d, repo: 'o/r', sha, status: 'passed', startedAt: 'a', finishedAt: 'b', host: 'h' }, { CI_SERVICE_URL: url, CI_SERVICE_KEY: 'k', CI_REPORT_SUITE: 'load' })
  s.close()
  assert.equal(seen[0].body.suite, 'load')
})
