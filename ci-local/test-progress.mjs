#!/usr/bin/env node
// ci-local's test counter: the gates' output is piped through it. Every byte goes on to stdout
// unchanged; on the way it counts the tests that passed, failed and were skipped, and keeps
// `<ticket>.tests.json` beside the run's queue ticket up to date, so the Epic Tracker's Queue
// page can show "212 / 480 tests, 211 passed, 1 failed" while the run works.
//
//   <gates> 2>&1 | node test-progress.mjs <progress file> [<totals file>]
//
// The totals file is the progress file of the repo's last passing run: its `total` is how many
// tests this run should execute (`expected`). Best effort all the way: whatever goes wrong here
// is ignored, and it always exits 0, so it can never fail a run.
//
// Understood output: vitest (a line per finished file, then its summary), jest (summary),
// playwright (list reporter lines, then its summary) and node:test (summary).
import { readFileSync, renameSync, writeFileSync } from 'node:fs'
import { StringDecoder } from 'node:string_decoder'
import { pathToFileURL } from 'node:url'

// eslint-disable-next-line no-control-regex
const ANSI = /\x1b\[[0-9;?]*[A-Za-z]/g
const VITEST_FILE = /^\s*[✓❯×✗↓]\s+\S.*\((\d+) tests?((?: \| \d+ \w+)*)\)/
const VITEST_SUMMARY = /^\s*Tests\s+(\d.*?)\s*\((\d+)\)\s*$/
const JEST_SUMMARY = /^Tests:\s+(.*?)(\d+) total\s*$/
const PLAYWRIGHT_TEST = /^\s+(✓|ok|✘|x|-)\s+\d+\s+.*›/
const PLAYWRIGHT_OTHER = /^\s+(\d+) (failed|flaky|skipped|did not run|interrupted)\s*$/
const PLAYWRIGHT_PASSED = /^\s+(\d+) passed \(.+\)\s*$/
const NODE_TEST = /^(?:#|ℹ) (pass|fail|skipped|todo) (\d+)\s*$/

const zero = () => ({ passed: 0, failed: 0, skipped: 0 })
const add = (a, b) => ({ passed: a.passed + b.passed, failed: a.failed + b.failed, skipped: a.skipped + b.skipped })

/** "2 failed | 3 passed | 1 skipped" (vitest) or "1 failed, 12 passed, " (jest) as counts. */
function parts(text) {
  const out = zero()
  for (const [, n, word] of text.matchAll(/(\d+) (\w+)/g)) {
    if (word === 'passed') out.passed += Number(n)
    else if (word === 'failed') out.failed += Number(n)
    else if (word === 'skipped' || word === 'todo' || word === 'pending') out.skipped += Number(n)
  }
  return out
}

/**
 * Counts tests from output lines. `done` holds the test commands that printed their summary;
 * `current` is the command still running, counted file by file (or test by test), and replaced
 * by its summary's exact numbers when that comes.
 */
export function createCounter() {
  let done = zero()
  let current = zero()
  /** Playwright prints "N failed", "N skipped" before its closing "N passed (time)". */
  let pending = zero()
  const commit = (counts) => {
    done = add(done, counts)
    current = zero()
    pending = zero()
  }
  return {
    line(raw) {
      const line = raw.replace(ANSI, '')
      let m
      if ((m = VITEST_FILE.exec(line))) {
        const rest = parts(m[2])
        current = add(current, { passed: Math.max(0, Number(m[1]) - rest.failed - rest.skipped), failed: rest.failed, skipped: rest.skipped })
      } else if ((m = VITEST_SUMMARY.exec(line))) commit(parts(m[1]))
      else if ((m = JEST_SUMMARY.exec(line))) commit(parts(m[1]))
      else if ((m = PLAYWRIGHT_PASSED.exec(line))) commit(add(pending, { passed: Number(m[1]), failed: 0, skipped: 0 }))
      else if ((m = PLAYWRIGHT_OTHER.exec(line))) {
        const n = Number(m[1])
        // A flaky test passed in the end; one that did not run was not executed.
        pending = add(pending, { passed: m[2] === 'flaky' ? n : 0, failed: m[2] === 'failed' || m[2] === 'interrupted' ? n : 0, skipped: m[2] === 'skipped' || m[2] === 'did not run' ? n : 0 })
      } else if ((m = PLAYWRIGHT_TEST.exec(line))) {
        if (line.includes('(retry #')) return
        const mark = m[1]
        current = add(current, { passed: mark === '✓' || mark === 'ok' ? 1 : 0, failed: mark === '✘' || mark === 'x' ? 1 : 0, skipped: mark === '-' ? 1 : 0 })
      } else if ((m = NODE_TEST.exec(line))) {
        const n = Number(m[2])
        done = add(done, { passed: m[1] === 'pass' ? n : 0, failed: m[1] === 'fail' ? n : 0, skipped: m[1] === 'skipped' || m[1] === 'todo' ? n : 0 })
      }
    },
    counts() {
      const c = add(done, current)
      return { ...c, total: c.passed + c.failed + c.skipped }
    }
  }
}

/** The `total` of the last passing run's file; null when there is none or it can't be read. */
export function expectedTotal(totalsFile) {
  if (!totalsFile) return null
  try {
    const total = JSON.parse(readFileSync(totalsFile, 'utf8')).total
    return Number.isInteger(total) && total > 0 ? total : null
  } catch {
    return null
  }
}

function main([progressFile, totalsFile]) {
  const counter = createCounter()
  const expected = expectedTotal(totalsFile)
  let written = ''
  const write = () => {
    if (!progressFile) return
    const body = JSON.stringify({ ...counter.counts(), expected })
    if (body === written) return
    try {
      writeFileSync(`${progressFile}.tmp`, `${body.slice(0, -1)},"updatedAt":"${new Date().toISOString()}"}\n`)
      renameSync(`${progressFile}.tmp`, progressFile)
      written = body
    } catch {
      // No queue directory, a full disk: the run goes on without counts.
    }
  }
  write()
  const timer = setInterval(write, 1000)
  let rest = ''
  const decoder = new StringDecoder('utf8')
  process.stdout.on('error', () => {}) // a closed reader must not end the gates
  process.stdin.on('data', (chunk) => {
    process.stdout.write(chunk)
    const lines = (rest + decoder.write(chunk)).split(/\r?\n|\r/)
    rest = lines.pop()
    for (const line of lines) counter.line(line)
  })
  process.stdin.on('end', () => {
    if (rest) counter.line(rest)
    clearInterval(timer)
    write()
  })
  process.stdin.on('error', () => clearInterval(timer))
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) main(process.argv.slice(2))
