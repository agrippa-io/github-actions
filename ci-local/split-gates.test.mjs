import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { splitAnd, gateName, gatesOf } from './split-gates.mjs'

const repo = (pkg) => {
  const d = mkdtempSync(join(tmpdir(), 'split-'))
  writeFileSync(join(d, 'package.json'), JSON.stringify(pkg))
  return d
}

test('splits on top-level &&, not inside quotes', () => {
  assert.deepEqual(splitAnd('npm run lint && npm test'), ['npm run lint', 'npm test'])
  assert.deepEqual(splitAnd('echo "a && b" && x \'&&\''), ['echo "a && b"', "x '&&'"])
  assert.deepEqual(splitAnd('a 2>&1 && b &>/dev/null'), ['a 2>&1', 'b &>/dev/null'])
})

test('||, ;, pipe, &, subshell, newline: not split', () => {
  for (const s of ['a || b && c', 'a; b', 'a | b', 'a & b', '(a && b)', 'a\nb', 'a && $(b)', 'a && `b`', '&& a', 'a &&', 'echo "x']) {
    assert.equal(splitAnd(s), null, s)
  }
})

test('names: npm run, --prefix, flags, first word, env assignments', () => {
  assert.equal(gateName('npm run lint'), 'lint')
  assert.equal(gateName('npm run -s test:coverage'), 'test:coverage')
  assert.equal(gateName('npm --prefix apps/x run build'), 'build')
  assert.equal(gateName('npm run build --workspaces'), 'build')
  assert.equal(gateName('CI=1 node scripts/a.mjs'), 'node')
  assert.equal(gateName('bash deploy/x.sh'), 'bash')
  assert.equal(gateName('npm ci'), 'npm')
})

test('gatesOf: split, duplicate names, unsplit, override, none', () => {
  assert.deepEqual(gatesOf(repo({ scripts: { 'ci:local': 'npm run lint && npm run build && npm --prefix a run lint' } })), [
    { name: 'lint', run: 'npm run lint' },
    { name: 'build', run: 'npm run build' },
    { name: 'lint#2', run: 'npm --prefix a run lint' },
  ])
  assert.deepEqual(gatesOf(repo({ scripts: { 'ci:local': 'a || b' } })), [{ name: 'ci:local', run: 'npm run ci:local' }])
  assert.deepEqual(gatesOf(repo({ scripts: { 'ci:local': 'npm test' } })), [{ name: 'ci:local', run: 'npm run ci:local' }])
  assert.deepEqual(gatesOf(repo({ scripts: { 'ci:local': 'a && b' }, ciLocal: { gates: ['npm run x', { name: 'unit', run: 'vitest' }] } })), [
    { name: 'x', run: 'npm run x' },
    { name: 'unit', run: 'vitest' },
  ])
  assert.deepEqual(gatesOf(repo({ scripts: { 'ci:local': 'a && b' }, ciLocal: { gates: [1] } })).map((g) => g.name), ['a', 'b'])
  assert.deepEqual(gatesOf(repo({ name: 'x' })), [])
  assert.deepEqual(gatesOf('/nonexistent'), [])
})
