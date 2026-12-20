// Shared helpers for the ci-report/v1 converters (no dependencies, plain ESM).
// Limits mirror the zod contract in node-service-ci (src/contracts/ciReport).

const ANSI = /\u001b\[[0-9;]*[A-Za-z]/g
const MAX_MESSAGE = 20_000
const MAX_STACK = 50_000
const MAX_NAME = 1000

export const stripAnsi = (s) => String(s ?? '').replace(ANSI, '')

const clip = (s, max) => (s.length > max ? s.slice(0, max) : s)

export const name = (s, fallback = '(unnamed)') => {
  const v = String(s ?? '').trim()
  return clip(v.length ? v : fallback, MAX_NAME)
}

export const ms = (n) => (typeof n === 'number' && Number.isFinite(n) && n >= 0 ? Math.round(n) : undefined)

export const compact = (o) => Object.fromEntries(Object.entries(o).filter(([, v]) => v !== undefined))

// Failure texts → { failureMessage, failureStack }. The message is the text up
// to the first stack frame; the stack is the whole text (only when it has frames).
export const failure = (texts) => {
  const full = stripAnsi((texts ?? []).filter(Boolean).join('\n\n')).trim()
  if (!full) return {}
  const cut = full.search(/\n\s+at /)
  return compact({
    failureMessage: clip(cut === -1 ? full : full.slice(0, cut), MAX_MESSAGE),
    failureStack: cut === -1 ? undefined : clip(full, MAX_STACK)
  })
}

// A file suite being built: tests directly in it, and a tree of describes.
export const newSuite = (file, root) => {
  const rel = root && file.startsWith(root) ? file.slice(root.length).replace(/^\/+/, '') : file
  return { name: name(rel), file: clip(rel, MAX_NAME), tests: [], describes: [] }
}

// Put a test under its describe path (one entry per ancestorTitles level).
export const place = (suite, path, test) => {
  let node = suite
  for (const title of path) {
    const t = name(title)
    let next = node.describes.find((d) => d.name === t)
    if (!next) {
      next = { name: t, describes: [], tests: [] }
      node.describes.push(next)
    }
    node = next
  }
  node.tests.push(test)
}

export const must = (cond, msg) => {
  if (!cond) throw new Error(msg)
}
