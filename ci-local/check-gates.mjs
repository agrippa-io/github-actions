#!/usr/bin/env node
// check-gates: fail when a job in .github/workflows that can run on a pull request has no
// CI_MODE gate, directly or through a gated reusable workflow (ci-cost-1 fu-17).
//
// A workflow "can run on a PR" when its `on:` has pull_request / pull_request_target, or is
// workflow_call (a caller may be a PR workflow). A job is gated when
//   - its `if:` mentions CI_MODE, or
//   - it `uses:` a local reusable workflow whose jobs are all gated, or an
//     agrippa-io/github-actions reusable workflow (checked in that repo by this same script), or
//   - it `needs:` a gated job and its `if:` has no always() / !cancelled() / failure().
// A job (or a whole file) can opt out with `# ci-gate: exempt <reason>` on the job's key line
// (or anywhere in the file's header for the whole file), for jobs that must run in every mode.
//
// Usage: check-gates.mjs [repo-root]   (exit 1 and one line per ungated job)
import { readdirSync, readFileSync, existsSync } from 'node:fs'
import { join } from 'node:path'

const indentOf = (l) => l.match(/^ */)[0].length
const isBlank = (l) => /^\s*(#.*)?$/.test(l)

// Lines of the block under a top-level key, with their text.
function blockOf(lines, key, base = 0) {
  const i = lines.findIndex((l) => indentOf(l) === base && new RegExp(`^${key}:`).test(l.trim()))
  if (i < 0) return null
  const out = [lines[i]]
  for (let j = i + 1; j < lines.length; j++) {
    if (!isBlank(lines[j]) && indentOf(lines[j]) <= base) break
    out.push(lines[j])
  }
  return out
}

export function parseWorkflow(text) {
  const lines = text.split('\n')
  const on = blockOf(lines, 'on')
  const onText = on ? on.join('\n') : ''
  const triggers = new Set(onText.match(/\b(pull_request_target|pull_request|workflow_call)\b/g) || [])
  const fileExempt = lines.slice(0, 30).some((l) => /#\s*ci-gate:\s*exempt/.test(l))
  const jobsBlock = blockOf(lines, 'jobs') || []
  const jobs = {}
  let cur = null
  for (const l of jobsBlock.slice(1)) {
    if (isBlank(l) && !cur) continue
    if (indentOf(l) === 2 && /^\s{2}[\w-]+:/.test(l)) {
      const name = l.trim().split(':')[0]
      cur = jobs[name] = { name, exempt: /#\s*ci-gate:\s*exempt/.test(l), keys: {} }
      continue
    }
    if (!cur) continue
    if (/#\s*ci-gate:\s*exempt/.test(l)) cur.exempt = true
    if (indentOf(l) === 4 && /^\s{4}[\w-]+:/.test(l)) {
      cur.last = l.trim().split(':')[0]
      cur.keys[cur.last] = l.trim().slice(cur.last.length + 1)
    } else if (cur.last && indentOf(l) > 4) {
      cur.keys[cur.last] += '\n' + l
    }
  }
  return { triggers, fileExempt, jobs }
}

const needsOf = (job) => (job.keys.needs || '').replace(/[[\]\-,]/g, ' ').split(/\s+/).filter((s) => /^[\w-]+$/.test(s))

export function check(root) {
  const dir = join(root, '.github', 'workflows')
  if (!existsSync(dir)) return []
  const wfs = {}
  for (const f of readdirSync(dir).filter((f) => /\.ya?ml$/.test(f))) wfs[f] = parseWorkflow(readFileSync(join(dir, f), 'utf8'))
  const memo = {}
  const wfGated = (f, seen = []) => {
    if (f in memo) return memo[f]
    if (seen.includes(f)) return false
    const wf = wfs[f]
    if (!wf) return false
    return (memo[f] = wf.fileExempt || Object.values(wf.jobs).every((j) => jobGated(f, j, seen.concat(f))))
  }
  const jobGated = (f, job, seen) => {
    if (job.exempt) return true
    const cond = job.keys.if || ''
    if (/CI_MODE/.test(cond)) return true
    const uses = (job.keys.uses || '').trim().replace(/^['"]|['"]$/g, '')
    if (uses.startsWith('./.github/workflows/') && wfGated(uses.split('/').pop().split('@')[0], seen)) return true
    if (uses.startsWith('agrippa-io/github-actions/.github/workflows/')) {
      // A call of one of this repo's reusable workflows (service-ci, app-ci, library-ci, ...) is
      // gated when that workflow is; in any other repo the callee is checked here, so accept it.
      // Only a workflow_call file can be that callee: a consumer's own verify.yml that calls the
      // shared verify.yml has the same name, but it is the caller.
      const callee = uses.split('/').pop().split('@')[0]
      return wfs[callee]?.triggers.has('workflow_call') ? wfGated(callee, seen) : true
    }
    if (!/always\(\)|cancelled\(\)|failure\(\)/.test(cond)) {
      const wf = wfs[f]
      if (needsOf(job).some((n) => wf.jobs[n] && n !== job.name && jobGated(f, wf.jobs[n], seen.concat(job.name)))) return true
    }
    return false
  }
  const problems = []
  for (const [f, wf] of Object.entries(wfs)) {
    if (wf.triggers.size === 0 || wf.fileExempt) continue
    for (const job of Object.values(wf.jobs)) {
      if (!jobGated(f, job, [f])) problems.push(`${f}: job '${job.name}' can run on a pull request but has no CI_MODE gate`)
    }
  }
  return problems
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const problems = check(process.argv[2] || '.')
  for (const p of problems) console.error(`check-gates: ${p}`)
  if (problems.length) {
    console.error('check-gates: gate the job with `if: ${{ vars.CI_MODE != \'local\' || ... }}` (see verify.yml) or mark it `# ci-gate: exempt <reason>`')
    process.exit(1)
  }
}
