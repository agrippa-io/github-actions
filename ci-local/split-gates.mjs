#!/usr/bin/env node
// Split a repo's `ci:local` script into its gates (ci-run-tracking-1 3.1).
//
//   node split-gates.mjs <repo-dir>   prints one gate per line: `<name>\t<command>`
//
// Order of precedence: package.json `ciLocal.gates` (an array of commands, or of {name, run}),
// else the top-level `&&` parts of the `ci:local` script, else the whole script as one gate.
// A top-level `||`, `;`, pipe, `&`, subshell, backtick, `$(` or newline means the script is not split.
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'

/** The top-level `&&` parts of a shell command line, or null when it must not be split. */
export function splitAnd(script) {
  const parts = []
  let cur = ''
  let q = null
  for (let i = 0; i < script.length; i++) {
    const c = script[i]
    const n = script[i + 1]
    if (c === '\\') { cur += c + (n ?? ''); i++; continue }
    if (q === "'") { cur += c; if (c === "'") q = null; continue }
    if (q === '"') {
      if (c === '`' || (c === '$' && n === '(')) return null
      cur += c
      if (c === '"') q = null
      continue
    }
    if (c === "'" || c === '"') { q = c; cur += c; continue }
    if (c === '\n' || c === '\r' || c === ';' || c === '|' || c === '(' || c === ')' || c === '`') return null
    if (c === '&') {
      if (n === '&') { parts.push(cur); cur = ''; i++; continue }
      const p = script[i - 1]
      if (p === '>' || p === '<' || n === '>') { cur += c; continue } // 2>&1, &>file
      return null
    }
    cur += c
  }
  if (q) return null
  parts.push(cur)
  const out = parts.map((s) => s.trim())
  return out.every(Boolean) ? out : null
}

function words(cmd) {
  return (cmd.match(/"[^"]*"|'[^']*'|\S+/g) ?? []).map((w) => w.replace(/^(["'])(.*)\1$/, '$2'))
}

/** A gate's name: the script of `npm run <name>` / `npm --prefix <dir> run <name>`, else the first word. */
export function gateName(cmd) {
  const w = words(cmd)
  while (w.length && /^[A-Za-z_][A-Za-z0-9_]*=/.test(w[0])) w.shift()
  if (w[0] === 'npm') {
    let i = 1
    while (i < w.length && w[i].startsWith('-')) {
      i += /^--?(prefix|workspace|w|C)$/.test(w[i]) ? 2 : 1
    }
    if (['run', 'run-script', 'rum', 'urn'].includes(w[i])) {
      i++
      while (i < w.length && w[i].startsWith('-')) i++
      if (w[i]) return w[i]
    }
  }
  // `npx eslint .`, `npm exec -- vitest run`, `pnpm exec tsc`: the tool, not the runner
  const tool = runnerTool(w)
  if (tool) return tool
  return w[0] ?? cmd
}

const RUNNER_FLAGS_WITH_VALUE = /^(--package|-p|--prefix|-w|--workspace|-C|--call|-c)$/

/** The tool an `npx` / `npm exec` / `pnpm exec|dlx` / `yarn dlx` / `bunx` command runs, else null. */
function runnerTool(w) {
  let i = 1
  if (w[0] === 'npx' || w[0] === 'pnpx' || w[0] === 'bunx') i = 1
  else if ((w[0] === 'npm' || w[0] === 'pnpm') && ['exec', 'x', 'dlx'].includes(w[1])) i = 2
  else if (w[0] === 'yarn' && w[1] === 'dlx') i = 2
  else return null
  while (i < w.length) {
    if (w[i] === '--') { i++; break }
    if (!w[i].startsWith('-')) break
    i += RUNNER_FLAGS_WITH_VALUE.test(w[i]) ? 2 : 1
  }
  const t = w[i]
  if (!t) return null
  // drop a scope and a version: `@scope/tool@1` -> `tool`
  const name = t.replace(/^@[^/]+\//, '').replace(/@[^@/]*$/, '')
  return name || null
}

function nameAll(gates) {
  const seen = new Map()
  return gates.map((g) => {
    const base = g.name ?? gateName(g.run)
    const n = (seen.get(base) ?? 0) + 1
    seen.set(base, n)
    return { name: n === 1 ? base : `${base}#${n}`, run: g.run }
  })
}

/** The gates of a repo: [{ name, run }]. Empty when there is no package.json gate source. */
export function gatesOf(dir) {
  let pkg
  try { pkg = JSON.parse(readFileSync(join(dir, 'package.json'), 'utf8')) } catch { return [] }
  const override = pkg.ciLocal?.gates
  if (Array.isArray(override) && override.length) {
    const list = override.map((g) => (typeof g === 'string' ? { run: g } : { name: g?.name, run: g?.run }))
    if (list.every((g) => typeof g.run === 'string' && g.run.trim() && (g.name === undefined || typeof g.name === 'string'))) {
      return nameAll(list)
    }
  }
  const script = pkg.scripts?.['ci:local']
  if (typeof script !== 'string' || !script.trim()) return []
  const parts = splitAnd(script)
  if (!parts || parts.length < 2) return [{ name: 'ci:local', run: 'npm run ci:local' }]
  return nameAll(parts.map((run) => ({ run })))
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  for (const g of gatesOf(process.argv[2] ?? '.')) {
    process.stdout.write(`${g.name.replace(/[\t\n]/g, ' ')}\t${g.run.replace(/[\n]/g, ' ')}\n`)
  }
}
