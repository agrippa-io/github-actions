import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync, mkdirSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { postUiRun, findMedia } from '../ui-media.mjs'

const report = {
  schema: 'ui-run/v1',
  suite: 'Payment',
  attachments: [
    { id: 'att_v1', kind: 'video', contentType: 'video/webm', bytes: 5 },
    { id: 'att_s1', kind: 'screenshot', contentType: 'image/png', bytes: 3 },
    { id: 'att_gone', kind: 'screenshot', contentType: 'image/png', bytes: 3 }
  ]
}

const project = ({ withReport = true } = {}) => {
  const d = mkdtempSync(join(tmpdir(), 'uimedia-'))
  mkdirSync(join(d, 'reports/ui-media'), { recursive: true })
  if (withReport) writeFileSync(join(d, 'reports/ui-run.json'), JSON.stringify(report))
  writeFileSync(join(d, 'reports/ui-media/att_v1'), 'video')
  writeFileSync(join(d, 'reports/ui-media/att_s1'), 'png')
  return d
}

// A fake service + storage: records calls, answers the three routes and the presigned PUT.
const fake = ({ putStatus = 200, completeAll = true } = {}) => {
  const calls = []
  const fetchImpl = async (url, init = {}) => {
    const u = new URL(url)
    const body = typeof init.body === 'string' ? JSON.parse(init.body) : init.body
    calls.push({ method: init.method, path: u.pathname, headers: init.headers, body })
    const json = (o) => ({ ok: true, status: 200, json: async () => o })
    if (u.pathname === '/v1/runs') return json({ id: 'run-1', created: true })
    if (u.pathname.endsWith('/artifacts/uploads')) {
      return json({ uploads: body.refs.map((ref) => ({ ref, key: `k/${ref}`, url: `http://store.test/put/${ref}`, method: 'PUT', headers: { 'Content-Type': 'x/y' } })), missing: [] })
    }
    if (u.pathname.endsWith('/artifacts/complete')) return json({ completed: completeAll ? body.refs : [], missing: [] })
    return { ok: putStatus === 200, status: putStatus }
  }
  return { calls, fetchImpl }
}

test('findMedia keeps only attachments whose file exists', () => {
  assert.deepEqual(findMedia(report, project()).map((m) => m.ref), ['att_v1', 'att_s1'])
})

test('no reports/ui-run.json: nothing happens', async () => {
  const { calls, fetchImpl } = fake()
  assert.equal(await postUiRun({ base: 'http://svc', key: 'k', dir: project({ withReport: false }), fetchImpl, log() {} }), 'none')
  assert.equal(calls.length, 0)
})

test('posts the run, PUTs each file to its presigned URL, then completes', async () => {
  const { calls, fetchImpl } = fake()
  const out = await postUiRun({ base: 'http://svc/', key: 'sak_x', dir: project(), fetchImpl, log() {} })
  assert.equal(out, 'uploaded')
  assert.deepEqual(calls.map((c) => `${c.method} ${c.path}`), [
    'POST /v1/runs', 'POST /v1/runs/run-1/artifacts/uploads', 'PUT /put/att_v1', 'PUT /put/att_s1', 'POST /v1/runs/run-1/artifacts/complete'
  ])
  assert.deepEqual(calls[1].body, { refs: ['att_v1', 'att_s1'] })
  assert.equal(calls[1].headers.authorization, 'Bearer sak_x')
  assert.equal(calls[2].headers['Content-Type'], 'x/y')
  assert.equal(calls[2].headers.authorization, undefined, 'the key never goes to storage')
  assert.deepEqual(calls[4].body, { refs: ['att_v1', 'att_s1'] })
})

test('a failed PUT is not completed and the result is partial', async () => {
  const { calls, fetchImpl } = fake({ putStatus: 403 })
  const out = await postUiRun({ base: 'http://svc', key: 'k', dir: project(), fetchImpl, log() {} })
  assert.equal(out, 'partial')
  assert.ok(!calls.some((c) => c.path.endsWith('/complete')))
})

test('never throws: a service error is reported as failed', async () => {
  const fetchImpl = async () => ({ ok: false, status: 500 })
  const lines = []
  assert.equal(await postUiRun({ base: 'http://svc', key: 'k', dir: project(), fetchImpl, log: (m) => lines.push(m) }), 'failed')
  assert.match(lines[0], /HTTP 500/)
})
