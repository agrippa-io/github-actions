// Random re-check of a local `ci-ok` (ci-cost-1 D6, step 5.2).
// On a push to a default branch: find the merged PR, see whether its `ci-ok` came
// from the local runner (a commit status whose description starts with "local" or "ci-local" (ci-local posts "ci-local on <host>")),
// and if so draw against CI_RECHECK_RATE. Prints `picked=true|false` and `reason=...`
// lines for $GITHUB_OUTPUT. Never throws: a lookup failure means "not picked".
import { execFileSync } from 'node:child_process'
import { appendFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'

// '' or unset -> null (off). Anything not a number in (0, 1] -> 0 (never); above 1 -> 1.
export const parseRate = (raw) => {
  if (raw === undefined || raw === null || String(raw).trim() === '') return null
  const n = Number(raw)
  if (!Number.isFinite(n) || n <= 0) return 0
  return Math.min(n, 1)
}

// Statuses come newest first from the API; the latest `ci-ok` decides.
export const isLocalCiOk = (statuses, context = 'ci-ok') => {
  const s = (statuses ?? []).find((x) => x.context === context)
  return Boolean(s) && s.state === 'success' && /^(ci-)?local\b/i.test(s.description ?? '')
}

export const draw = (rate, rand = Math.random) => rate !== null && rate > 0 && rand() < rate

export const decide = ({ rate: rawRate, statuses, rand }) => {
  const rate = parseRate(rawRate)
  if (rate === null) return { picked: false, reason: 'off: CI_RECHECK_RATE is unset' }
  if (!isLocalCiOk(statuses)) return { picked: false, reason: 'ci-ok was not a local status' }
  return draw(rate, rand)
    ? { picked: true, reason: `drawn at rate ${rate}` }
    : { picked: false, reason: `not drawn at rate ${rate}` }
}

const gh = (...args) => JSON.parse(execFileSync('gh', ['api', ...args], { encoding: 'utf8' }))

// The merge commit has no status of its own: read the PR head's.
export const lookup = (repo, sha, api = gh) => {
  const prs = api(`repos/${repo}/commits/${sha}/pulls`)
  const pr = prs.find((p) => p.merged_at) ?? prs[0]
  if (!pr) return { pr: undefined, statuses: [] }
  return { pr: pr.number, statuses: api(`repos/${repo}/commits/${pr.head.sha}/statuses?per_page=100`) }
}

export const main = (env = process.env) => {
  let result
  try {
    if (parseRate(env.CI_RECHECK_RATE) === null) result = decide({ rate: env.CI_RECHECK_RATE })
    else {
      const { pr, statuses } = lookup(env.GITHUB_REPOSITORY, env.GITHUB_SHA)
      result = { ...decide({ rate: env.CI_RECHECK_RATE, statuses }), pr }
    }
  } catch (e) {
    result = { picked: false, reason: `lookup failed: ${e.message}` }
  }
  const lines = [`picked=${result.picked}`, `reason=${result.reason}`, `pr=${result.pr ?? ''}`]
  console.log(lines.join('\n'))
  if (env.GITHUB_OUTPUT) appendFileSync(env.GITHUB_OUTPUT, lines.join('\n') + '\n')
  return result
}

if (process.argv[1] === fileURLToPath(import.meta.url)) main()
