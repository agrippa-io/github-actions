import { must } from './shared.mjs'

const pct = (m) => (m && typeof m.pct === 'number' && Number.isFinite(m.pct) ? m.pct : undefined)

// coverage/coverage-summary.json (istanbul `json-summary`) → report.coverage.
export const convertCoverageSummary = (summary) => {
  must(summary && summary.total, 'not a coverage-summary.json (no total)')
  const t = summary.total
  return Object.fromEntries(
    Object.entries({ lines: pct(t.lines), statements: pct(t.statements), branches: pct(t.branches), functions: pct(t.functions) })
      .filter(([, v]) => v !== undefined)
  )
}
