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

test('no workflows directory: nothing to report', () => {
  assert.deepEqual(check(mkdtempSync(join(tmpdir(), 'gates-'))), [])
})
