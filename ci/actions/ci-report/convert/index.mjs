// Converters to the suites of a ci-report/v1 body. Pure functions over parsed
// JSON; reading files and posting is left to the caller (ci-report action, ci-local).
import { convertCoverageSummary } from './coverage.mjs'
import { convertJest } from './jest.mjs'
import { convertPlaywright } from './playwright.mjs'
import { convertVitest } from './vitest.mjs'

export { convertCoverageSummary, convertJest, convertPlaywright, convertVitest }

// Vitest and Jest both carry testResults; Vitest's report has numTodoTests and
// no `openHandles` / `wasInterrupted`, and its file results omit `summary`.
export const detectFormat = (report) => {
  if (report && Array.isArray(report.suites) && report.config) return 'playwright'
  if (report && Array.isArray(report.testResults)) return 'openHandles' in report ? 'jest' : 'vitest'
  return undefined
}

export const convertSuites = (report, opts = {}) => {
  const format = opts.format ?? detectFormat(report)
  const fn = { vitest: convertVitest, jest: convertJest, playwright: convertPlaywright }[format]
  if (!fn) throw new Error('unknown test report format (expected Vitest, Jest or Playwright JSON)')
  return fn(report, opts)
}
