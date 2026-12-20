import { compact, failure, ms, must, name, newSuite, place } from './shared.mjs'

const STATUS = { passed: 'passed', failed: 'failed', pending: 'skipped', skipped: 'skipped', disabled: 'skipped', todo: 'todo' }

// Vitest `--reporter=json` and Jest `--json` share one shape: testResults[]
// (one per file) with assertionResults[] carrying ancestorTitles, title,
// status, duration and failureMessages.
export const convertJestLike = (report, { root, kind = 'Jest' } = {}) => {
  must(report && Array.isArray(report.testResults), `not a ${kind} JSON report (no testResults)`)
  return report.testResults.map((file) => {
    const suite = newSuite(String(file.name ?? file.testFilePath ?? 'unknown'), root)
    for (const a of file.assertionResults ?? []) {
      const status = STATUS[a.status] ?? 'failed'
      place(suite, a.ancestorTitles ?? [], compact({
        name: name(a.title),
        status,
        durationMs: ms(a.duration),
        ...(status === 'failed' ? failure(a.failureMessages) : {})
      }))
    }
    // A file that failed to load has no assertions; keep its error visible.
    if (!suite.tests.length && !suite.describes.length && file.status === 'failed') {
      suite.tests.push({ name: '(file failed to run)', status: 'failed', ...failure([file.message]) })
    }
    const wall = typeof file.startTime === 'number' && typeof file.endTime === 'number' ? ms(file.endTime - file.startTime) : undefined
    return compact({ ...suite, durationMs: wall })
  })
}
