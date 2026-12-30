#!/usr/bin/env node
// workflow-md-lint: the `.md`-only rule for every repo's workflows (repo-scorecard-1 fu-13, D7).
//
// A change that touches only `.md` files never starts a runner, so every workflow that runs on
// `pull_request` or on a push to branches carries `paths-ignore: ['**/*.md']` (or its own `paths`
// filter). The one exception is `scorecard.yml` (the score card caller): nine of the 17 audit
// checks read documentation, so it must run on `.md`-only merges and so must NOT ignore them, and
// it may only run on push to main / master / develop and on workflow_dispatch.
//
// This is the same rule as deploy/scripts/workflow-md-lint.mjs in agrippa-stack, with a small
// reader for the `on:` block instead of the `yaml` package, so it runs in any repo without an install.
// Usage: workflow-md-lint.mjs [repo-root]   (exit 1 and one line per problem)
import { existsSync, readdirSync, readFileSync } from 'node:fs'
import { basename, join } from 'node:path'
import { fileURLToPath } from 'node:url'

export const EXCEPTION = 'scorecard.yml'
// release.yml's push must also run on .md-only merges to main/release (the gitflow back-merge
// PR opens from it), so it may push without paths-ignore: the same allowlist as agrippa-stack's lint.
export const PUSH_ALLOWLIST = ['release.yml']
export const MD_GLOB = '**/*.md'
export const SCORECARD_BRANCHES = ['main', 'master', 'develop']

const indentOf = (l) => l.match(/^ */)[0].length
const isBlank = (l) => /^\s*(#.*)?$/.test(l)
const stripComment = (s) => s.replace(/(^|\s)#.*$/, '').trim()
const unquote = (s) => s.replace(/^(['"])(.*)\1$/, '$2')

function scalarOrList(v) {
  if (v === '') return null
  if (v.startsWith('[')) return v.replace(/^\[|\]$/g, '').split(',').map((x) => unquote(x.trim())).filter(Boolean)
  return unquote(v)
}

/**
 * The `on:` block of a workflow as { event: { key: value } | null }: only what the rule reads
 * (the event names and, under each, paths / paths-ignore / branches / tags as lists).
 *
 * @param {string} text
 * @returns {Record<string, Record<string, unknown> | null>}
 */
export function parseOn(text) {
  const lines = text.split('\n').filter((l) => !isBlank(l))
  const i = lines.findIndex((l) => indentOf(l) === 0 && /^["']?on["']?:/.test(l))
  if (i < 0) return {}
  const inline = scalarOrList(stripComment(lines[i].replace(/^["']?on["']?:/, '')))
  if (inline !== null) return Object.fromEntries([].concat(inline).map((e) => [e, null]))
  const block = []
  for (let j = i + 1; j < lines.length && indentOf(lines[j]) > 0; j++) block.push(lines[j])
  const events = {}
  const base = block.length ? indentOf(block[0]) : 0
  let event = null
  let key = null
  for (const line of block) {
    const ind = indentOf(line)
    const t = stripComment(line.trim())
    if (ind === base) {
      if (t.startsWith('- ')) { events[unquote(t.slice(2).trim())] = null; continue }
      const m = t.match(/^([\w-]+):\s*(.*)$/)
      if (!m) continue
      event = m[1]
      events[event] = m[2] === '' ? null : {}
      key = null
    } else if (event) {
      const item = t.match(/^-\s+(.*)$/)
      if (item && key) {
        events[event][key] = [...(events[event][key] ?? []), unquote(item[1])]
        continue
      }
      const m = t.match(/^([\w-]+):\s*(.*)$/)
      if (!m) continue
      events[event] ??= {}
      key = m[1]
      events[event][key] = scalarOrList(m[2]) ?? []
    }
  }
  return events
}

/**
 * Problems in one workflow; empty when it follows the rule.
 *
 * @param {string} name file name (the exception is matched on it)
 * @param {string} text the workflow
 * @returns {string[]}
 */
export function lintWorkflow(name, text) {
  const events = parseOn(text)
  const problems = []
  if (basename(name) === EXCEPTION) {
    if ('workflow_call' in events) return problems // the reusable workflow itself (agrippa-io/github-actions), not a caller
    for (const event of Object.keys(events)) {
      if (event !== 'push' && event !== 'workflow_dispatch') problems.push(`${event} is not allowed: scorecard.yml runs on push and workflow_dispatch only`)
    }
    const push = events.push
    if (push?.['paths-ignore'] !== undefined || push?.paths !== undefined) problems.push('push must not filter paths: scorecard.yml runs on .md-only merges (D7)')
    const branches = push?.branches
    if (!Array.isArray(branches) || branches.some((b) => !SCORECARD_BRANCHES.includes(b))) problems.push(`push.branches must list only ${SCORECARD_BRANCHES.join(', ')}`)
    return problems
  }
  for (const event of ['pull_request', 'pull_request_target', 'push']) {
    if (!(event in events)) continue
    const filter = events[event] ?? {}
    const tagsOnly = event === 'push' && filter.tags !== undefined && filter.branches === undefined
    if (tagsOnly || filter.paths !== undefined) continue
    if (event === 'push' && PUSH_ALLOWLIST.includes(basename(name))) continue
    const ignore = filter['paths-ignore']
    if (!Array.isArray(ignore) || !ignore.includes(MD_GLOB)) problems.push(`${event} lacks paths-ignore: ['${MD_GLOB}'] (only ${EXCEPTION} may run on .md-only changes)`)
  }
  return problems
}

/**
 * One line per problem for every workflow under `<root>/.github/workflows`.
 *
 * @param {string} root
 * @returns {string[]}
 */
export function check(root) {
  const dir = join(root, '.github/workflows')
  if (!existsSync(dir)) return []
  return readdirSync(dir).sort().filter((n) => /\.ya?ml$/.test(n))
    .flatMap((n) => lintWorkflow(n, readFileSync(join(dir, n), 'utf8')).map((p) => `${n}: ${p}`))
}

/* node:coverage disable */
if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const problems = check(process.argv[2] ?? '.')
  for (const p of problems) process.stdout.write(`${p}\n`)
  process.exitCode = problems.length > 0 ? 1 : 0
}
/* node:coverage enable */
