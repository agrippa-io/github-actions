import { compact, failure, ms, must, name, newSuite, place } from './shared.mjs'

const STATUS = { passed: 'passed', failed: 'failed', timedOut: 'failed', interrupted: 'failed', skipped: 'skipped' }

const convertTest = (spec, t) => {
  const results = t.results ?? []
  const last = results.at(-1)
  const status = t.status === 'skipped' || !last ? 'skipped' : (STATUS[last.status] ?? 'failed')
  const title = t.projectName ? `${spec.title} [${t.projectName}]` : spec.title
  const errors = last?.errors?.length ? last.errors : last?.error ? [last.error] : []
  return compact({
    name: name(title),
    status,
    // Retries count: the wall time spent on the test.
    durationMs: results.length ? ms(results.reduce((n, r) => n + (r.duration ?? 0), 0)) : undefined,
    // The stack starts with the message; fall back to the message alone.
    ...(status === 'failed' ? failure([errors.map((e) => e.stack ?? e.message).join('\n')]) : {})
  })
}

const walk = (node, path, suite) => {
  for (const spec of node.specs ?? []) {
    for (const t of spec.tests ?? []) place(suite, path, convertTest(spec, t))
  }
  for (const child of node.suites ?? []) walk(child, [...path, child.title], suite)
}

const total = (node) =>
  node.tests.reduce((n, t) => n + (t.durationMs ?? 0), 0) + node.describes.reduce((n, d) => n + total(d), 0)

// Playwright `--reporter=json`: top-level suites are files; nested suites are
// describe blocks; specs hold tests (one per project) with a result per retry.
export const convertPlaywright = (report, { root } = {}) => {
  must(report && Array.isArray(report.suites), 'not a Playwright JSON report (no suites)')
  return report.suites.map((s) => {
    const suite = newSuite(String(s.file ?? s.title ?? 'unknown'), root)
    walk(s, [], suite)
    return { ...suite, durationMs: total(suite) }
  })
}
