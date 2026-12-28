// Self-test of the reusable CI workflows (project-templates-1 4.4): service-ci, app-ci, library-ci.
// They cannot run end to end here (each checks out the repo root and needs a private npm token), so
// this checks what a caller depends on: the workflow_call contract, that every job is gated by
// CI_MODE (check-gates), and that the caller documented in the header passes check-gates.
// Usage: node --test ci-local/reusable-ci.test.mjs   (KIND=service|app|library narrows it)
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync, mkdtempSync, mkdirSync, writeFileSync, cpSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, dirname } from 'node:path'
import { fileURLToPath } from 'node:url'
import { check, parseWorkflow } from './check-gates.mjs'

const root = join(dirname(fileURLToPath(import.meta.url)), '..')
const wfDir = join(root, '.github', 'workflows')

const EXPECT = {
  service: { required: ['name'], jobs: ['lint', 'typecheck', 'test', 'build', 'gitleaks', 'manifest-check', 'gate', 'publish-docs'], gate: 'gate' },
  app: { required: ['name', 'port'], jobs: ['verify', 'image', 'manifest-check', 'ci-ok', 'publish-docs'], gate: 'ci-ok' },
  library: { required: ['name'], jobs: ['lint', 'typecheck', 'test', 'build', 'exports-check', 'gitleaks', 'ci-ok', 'publish-docs'], gate: 'ci-ok' },
}

for (const kind of Object.keys(EXPECT).filter((k) => !process.env.KIND || process.env.KIND === k)) {
  const file = `${kind}-ci.yml`
  const text = readFileSync(join(wfDir, file), 'utf8')
  const want = EXPECT[kind]

  test(`${file}: is a workflow_call workflow with the required inputs`, () => {
    assert.match(text, /^on:\n {2}workflow_call:/m)
    const inputs = text.slice(text.indexOf('    inputs:'), text.indexOf('\njobs:'))
    for (const name of want.required) {
      const block = inputs.split('\n').findIndex((l) => l === `      ${name}:`)
      assert.ok(block >= 0, `input ${name} missing`)
      assert.match(inputs.split('\n').slice(block, block + 6).join('\n'), /required: true/, `${name} is not required`)
    }
  })

  test(`${file}: has the jobs a caller counts on, each gated by CI_MODE`, () => {
    const wf = parseWorkflow(text)
    for (const j of want.jobs) assert.ok(wf.jobs[j], `job ${j} missing`)
    const gate = wf.jobs[want.gate]
    assert.match(gate.keys.if || '', /CI_MODE/)
    assert.deepEqual(check(root).filter((p) => p.startsWith(file)), [])
  })

  test(`${file}: the caller in its header passes check-gates`, () => {
    const m = text.match(/^# {3,}ci:\n((?:# {3,}.*\n)+)/m)
    assert.ok(m, 'no caller example in the header')
    const dir = mkdtempSync(join(tmpdir(), 'reusable-'))
    mkdirSync(join(dir, '.github/workflows'), { recursive: true })
    const job = m[0].replace(/^# {3}/gm, '')
    writeFileSync(join(dir, '.github/workflows/ci.yml'), `on: pull_request\njobs:\n${job}`)
    assert.deepEqual(check(dir), [])
    // and next to the real callee, the same caller is gated through it
    cpSync(join(wfDir, file), join(dir, '.github/workflows', file))
    assert.deepEqual(check(dir).filter((p) => p.startsWith('ci.yml')), [])
  })
}
