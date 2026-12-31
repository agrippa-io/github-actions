import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync, mkdirSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { check } from './check-gates.mjs'

const GATE = "if: ${{ vars.CI_MODE != 'local' }}"
function repo(files) {
  const root = mkdtempSync(join(tmpdir(), 'gates-'))
  mkdirSync(join(root, '.github/workflows'), { recursive: true })
  for (const [n, t] of Object.entries(files)) writeFileSync(join(root, '.github/workflows', n), t)
  return root
}

test('ungated PR job is reported, gated is not', () => {
  const r = repo({
    'a.yml': 'on:\n  pull_request:\njobs:\n  x:\n    runs-on: y\n  z:\n    ' + GATE + '\n    runs-on: y\n',
  })
  assert.deepEqual(check(r), ["a.yml: job 'x' can run on a pull request but has no CI_MODE gate"])
})

test('push-only workflow is ignored; workflow_call must be gated', () => {
  const r = repo({
    'p.yml': 'on: push\njobs:\n  x:\n    runs-on: y\n',
    'r.yml': 'on:\n  workflow_call:\njobs:\n  x:\n    runs-on: y\n',
  })
  assert.equal(check(r).length, 1)
  assert.match(check(r)[0], /^r\.yml/)
})

test('local reusable workflow: gated through the callee, needs, and exempt', () => {
  const r = repo({
    'caller.yml': 'on: [pull_request]\njobs:\n  a:\n    uses: ./.github/workflows/callee.yml\n  b:\n    needs: [a]\n    runs-on: y\n  c: # ci-gate: exempt release\n    runs-on: y\n',
    'callee.yml': 'on:\n  workflow_call:\njobs:\n  x:\n    ' + GATE + '\n    runs-on: y\n',
  })
  assert.deepEqual(check(r), [])
})

test('ungated callee leaks to its caller; always() defeats needs', () => {
  const r = repo({
    'caller.yml': 'on: pull_request\njobs:\n  a:\n    uses: ./.github/workflows/callee.yml\n  b:\n    needs: a\n    if: always()\n    runs-on: y\n',
    'callee.yml': 'on:\n  workflow_call:\njobs:\n  x:\n    runs-on: y\n',
  })
  const p = check(r).join('\n')
  assert.match(p, /caller\.yml: job 'a'/)
  assert.match(p, /caller\.yml: job 'b'/)
})

for (const kind of ['service', 'app', 'library']) {
  const call = `on: pull_request\njobs:\n  ci:\n    uses: agrippa-io/github-actions/.github/workflows/${kind}-ci.yml@v1\n    with:\n      name: x\n    secrets: inherit\n`

  test(`${kind}-ci: a job that only calls it is accepted in a consumer repo`, () => {
    assert.deepEqual(check(repo({ 'ci.yml': call })), [])
  })

  test(`${kind}-ci: a call is gated when the callee is gated, and flagged when it is not`, () => {
    const gated = repo({ 'ci.yml': call, [`${kind}-ci.yml`]: 'on:\n  workflow_call:\njobs:\n  x:\n    ' + GATE + '\n    runs-on: y\n' })
    assert.deepEqual(check(gated), [])
    const leaky = repo({ 'ci.yml': call, [`${kind}-ci.yml`]: 'on:\n  workflow_call:\njobs:\n  x:\n    runs-on: y\n' })
    assert.match(check(leaky).join('\n'), /ci\.yml: job 'ci'/)
  })
}

test('a consumer verify.yml that calls the shared verify.yml is accepted; its other jobs still need a gate', () => {
  const call = 'on:\n  pull_request:\njobs:\n  verify:\n    uses: agrippa-io/github-actions/.github/workflows/verify.yml@v1\n'
  assert.deepEqual(check(repo({ 'verify.yml': call })), [])
  assert.deepEqual(check(repo({ 'verify.yml': call + '  extra:\n    runs-on: y\n' })), ["verify.yml: job 'extra' can run on a pull request but has no CI_MODE gate"])
})

test('no workflows directory: nothing to report', () => {
  assert.deepEqual(check(mkdtempSync(join(tmpdir(), 'gates-'))), [])
})
