import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync, mkdirSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { check, lintWorkflow, parseOn } from './workflow-md-lint.mjs'

const OK = "on:\n  pull_request:\n    paths-ignore: ['**/*.md']\n  push:\n    branches: [main]\n    paths-ignore:\n      - '**/*.md'\n  workflow_dispatch:\njobs: {}\n"

test('parseOn reads maps, lists, inline and bare forms', () => {
  assert.deepEqual(parseOn(OK), {
    pull_request: { 'paths-ignore': ['**/*.md'] },
    push: { branches: ['main'], 'paths-ignore': ['**/*.md'] },
    workflow_dispatch: null,
  })
  assert.deepEqual(parseOn('on: push\njobs: {}\n'), { push: null })
  assert.deepEqual(parseOn('"on": [push, pull_request]\n'), { push: null, pull_request: null })
  assert.deepEqual(parseOn('on:\n  - push # c\n  - workflow_call\n'), { push: null, workflow_call: null })
  assert.deepEqual(parseOn('name: x\n'), {})
  assert.deepEqual(parseOn('on:\njobs:\n'), {})
  assert.deepEqual(parseOn('on:\n  push: {}\n  schedule:\n    - cron: "0 1 * * *"\n  ??\n'), { push: {}, schedule: null })
})

test('a workflow with the filter passes', () => {
  assert.deepEqual(lintWorkflow('ci.yml', OK), [])
})

test('missing paths-ignore is reported per event; own paths and tag-only push are fine', () => {
  assert.deepEqual(lintWorkflow('a.yml', 'on:\n  pull_request:\n  push:\n    branches: [main]\n'), [
    "pull_request lacks paths-ignore: ['**/*.md'] (only scorecard.yml may run on .md-only changes)",
    "push lacks paths-ignore: ['**/*.md'] (only scorecard.yml may run on .md-only changes)",
  ])
  assert.deepEqual(lintWorkflow('a.yml', "on:\n  pull_request:\n    paths: ['src/**']\n  push:\n    tags: ['v*']\n"), [])
  assert.equal(lintWorkflow('a.yml', 'on: push\n').length, 1)
})

test('scorecard.yml: push to the default branches and dispatch only, no path filter', () => {
  const good = 'on:\n  push:\n    branches: [main, master, develop]\n  workflow_dispatch:\n'
  assert.deepEqual(lintWorkflow('scorecard.yml', good), [])
  assert.deepEqual(lintWorkflow('scorecard.yml', 'on:\n  pull_request:\n  push:\n    branches: [feat/x]\n    paths-ignore: ["**/*.md"]\n'), [
    'pull_request is not allowed: scorecard.yml runs on push and workflow_dispatch only',
    'push must not filter paths: scorecard.yml runs on .md-only merges (D7)',
    'push.branches must list only main, master, develop',
  ])
  assert.equal(lintWorkflow('scorecard.yml', 'on: workflow_dispatch\n').length, 1)
})

test('the reusable scorecard.yml itself (workflow_call) is not the caller and is not checked', () => {
  assert.deepEqual(lintWorkflow('scorecard.yml', 'on:\n  workflow_call:\n    inputs: {}\n'), [])
})

test('check lints every workflow file of a repo, and a repo without workflows', () => {
  const root = mkdtempSync(join(tmpdir(), 'mdlint-'))
  assert.deepEqual(check(root), [])
  mkdirSync(join(root, '.github/workflows'), { recursive: true })
  writeFileSync(join(root, '.github/workflows/ci.yml'), OK)
  writeFileSync(join(root, '.github/workflows/bad.yaml'), 'on: pull_request\n')
  writeFileSync(join(root, '.github/workflows/notes.txt'), 'on: push\n')
  assert.deepEqual(check(root), ["bad.yaml: pull_request lacks paths-ignore: ['**/*.md'] (only scorecard.yml may run on .md-only changes)"])
})

test('release.yml may push without paths-ignore, but not run on pull_request', () => {
  assert.deepEqual(lintWorkflow('release.yml', 'on:\n  push:\n    branches: [main]\n'), [])
  assert.equal(lintWorkflow('release.yml', 'on:\n  pull_request:\n').length, 1)
  assert.equal(lintWorkflow('other.yml', 'on:\n  push:\n    branches: [main]\n').length, 1)
})
