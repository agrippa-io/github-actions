import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, dirname } from 'node:path'
import { fileURLToPath } from 'node:url'
import { spawnSync } from 'node:child_process'
import { createCounter, expectedTotal } from './test-progress.mjs'

const script = join(dirname(fileURLToPath(import.meta.url)), 'test-progress.mjs')
const count = (lines) => {
  const c = createCounter()
  for (const l of lines) c.line(l)
  return c.counts()
}

test('vitest: files count as they finish, and the summary replaces them', () => {
  const files = [
    ' RUN  v2.1.9 /repo',
    ' \x1b[32m✓\x1b[39m src/a.test.ts (9 tests) 5ms',
    ' ❯ |unit| src/b.test.ts (5 tests | 2 failed | 1 skipped) 12ms',
    ' ↓ src/c.test.ts (3 tests | 3 skipped)',
    ' ✓ src/d.test.ts (1 test) 2ms'
  ]
  assert.deepEqual(count(files), { passed: 12, failed: 2, skipped: 4, total: 18 })
  const summary = [' Test Files  1 failed | 2 passed | 1 skipped (4)', '      Tests  2 failed | 12 passed | 3 skipped | 1 todo (18)']
  assert.deepEqual(count([...files, ...summary]), { passed: 12, failed: 2, skipped: 4, total: 18 })
  // a second test command adds to the first
  assert.deepEqual(count([...files, ...summary, ' ✓ e2e/x.test.ts (4 tests) 1s']), { passed: 16, failed: 2, skipped: 4, total: 22 })
})

test('jest: the summary line', () => {
  assert.deepEqual(count(['PASS src/a.test.ts', 'Test Suites: 1 failed, 3 passed, 4 total', 'Tests:       1 failed, 2 skipped, 12 passed, 15 total']), { passed: 12, failed: 1, skipped: 2, total: 15 })
})

test('playwright: a line per test, then the summary; a retry is not a second test', () => {
  const lines = [
    '  ✓  1 [chromium] › a.spec.ts:3:1 › opens (1.2s)',
    '  ✘  2 [chromium] › a.spec.ts:9:1 › saves (2.0s)',
    '  ✘  3 [chromium] › a.spec.ts:9:1 › saves (retry #1) (2.0s)',
    '  -  4 [chromium] › a.spec.ts:20:1 › later'
  ]
  assert.deepEqual(count(lines), { passed: 1, failed: 1, skipped: 1, total: 3 })
  assert.deepEqual(count([...lines, '  1 failed', '    [chromium] › a.spec.ts:9:1 › saves', '  1 flaky', '  1 skipped', '  1 did not run', '  1 passed (4.1s)']), { passed: 2, failed: 1, skipped: 2, total: 5 })
})

test('node:test: the closing counts, TAP or spec', () => {
  assert.deepEqual(count(['# tests 7', '# pass 5', '# fail 1', '# skipped 1', '# todo 0']), { passed: 5, failed: 1, skipped: 1, total: 7 })
  assert.deepEqual(count(['ℹ tests 3', 'ℹ pass 3', 'ℹ fail 0']), { passed: 3, failed: 0, skipped: 0, total: 3 })
})

test('other output counts nothing', () => {
  assert.deepEqual(count(['✖ 3 problems (3 errors, 0 warnings)', 'Tests are great (12)', '  12 files changed', 'src/x.ts(4,2): error TS1005']), { passed: 0, failed: 0, skipped: 0, total: 0 })
})

test('expectedTotal reads the last passing run, or null', () => {
  const d = mkdtempSync(join(tmpdir(), 'tp-'))
  writeFileSync(join(d, 'ok.json'), '{"passed":40,"failed":0,"skipped":2,"total":42}')
  writeFileSync(join(d, 'bad.json'), 'nope')
  assert.equal(expectedTotal(join(d, 'ok.json')), 42)
  assert.equal(expectedTotal(join(d, 'bad.json')), null)
  assert.equal(expectedTotal(join(d, 'none.json')), null)
  assert.equal(expectedTotal(undefined), null)
})

test('as a filter: passes the output through, writes the progress file, exits 0', () => {
  const d = mkdtempSync(join(tmpdir(), 'tp-'))
  writeFileSync(join(d, 'totals.json'), '{"total":20}')
  const input = ' ✓ src/a.test.ts (9 tests) 5ms\n ❯ src/b.test.ts (2 tests | 1 failed) 3ms\nno newline at the end'
  const run = spawnSync('node', [script, join(d, 'p.tests.json'), join(d, 'totals.json')], { input, encoding: 'utf8' })
  assert.equal(run.status, 0)
  assert.equal(run.stdout, input)
  const { updatedAt, ...counts } = JSON.parse(readFileSync(join(d, 'p.tests.json'), 'utf8'))
  assert.deepEqual(counts, { passed: 10, failed: 1, skipped: 0, total: 11, expected: 20 })
  assert.ok(!Number.isNaN(Date.parse(updatedAt)))
  // nowhere to write: still a clean pass-through
  const blind = spawnSync('node', [script, join(d, 'missing-dir', 'p.json')], { input: 'x\n', encoding: 'utf8' })
  assert.equal(blind.status, 0)
  assert.equal(blind.stdout, 'x\n')
})
