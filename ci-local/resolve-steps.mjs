// Resolve the epic step(s) a ci-local run is for (ci-run-tracking-1 3.2, D1, D2).
// usage: node resolve-steps.mjs <repo> <branch>   → prints a JSON array [{ epic, item }] ([] when unknown)
// Never throws and always exits 0: a missing step must not fail a run or a push.
//
// Order: CI_LOCAL_STEPS (a batch: "epic:item,epic:item"), then CI_LOCAL_EPIC + CI_LOCAL_ITEM,
// then GET <EPIC_TRACKER_URL>/v1/steps?repo=&branch=. The lookup answering with none or
// several steps gives no step (the guess would be wrong). No credential: no lookup.
import { existsSync, readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'

const TIMEOUT_MS = 10000

const read = (env, name) => {
  if (env[name]) return env[name].trim()
  const file = env[`${name}_FILE`]
  if (file && existsSync(file)) return readFileSync(file, 'utf8').trim()
  return undefined
}

export const parseSteps = (text) => {
  const out = []
  for (const part of String(text ?? '').split(',')) {
    const p = part.trim()
    const i = p.indexOf(':')
    if (i <= 0 || i === p.length - 1) continue
    const step = { epic: p.slice(0, i).trim(), item: p.slice(i + 1).trim() }
    if (!out.some((s) => s.epic === step.epic && s.item === step.item)) out.push(step)
  }
  return out
}

// The same order as the epic CLI: a session token, else an API key swapped at node-auth-service.
// (An `epic login` credential lives in the OS keychain and is not read here.)
const bearer = async (env, fetchImpl) => {
  const session = read(env, 'EPIC_SESSION_TOKEN')
  if (session) return session
  const key = read(env, 'EPIC_TRACKER_API_KEY')
  if (!key || !env.EPIC_AUTH_URL) return undefined
  const res = await fetchImpl(`${env.EPIC_AUTH_URL.replace(/\/$/, '')}/auth/api-key/token`, {
    method: 'POST',
    headers: { accept: 'application/json', 'content-type': 'application/json', 'x-api-key': key },
    body: JSON.stringify({ audience: 'epic-tracker' }),
    signal: AbortSignal.timeout(TIMEOUT_MS)
  })
  if (!res.ok) throw new Error(`token exchange answered ${res.status}`)
  const data = await res.json()
  return typeof data.access_token === 'string' ? data.access_token : undefined
}

export const resolveSteps = async ({ repo, branch }, env = process.env, fetchImpl = fetch) => {
  const batch = parseSteps(env.CI_LOCAL_STEPS)
  if (batch.length) return batch
  if (env.CI_LOCAL_EPIC && env.CI_LOCAL_ITEM) return [{ epic: env.CI_LOCAL_EPIC.trim(), item: env.CI_LOCAL_ITEM.trim() }]
  const base = env.EPIC_TRACKER_URL
  if (!base || !repo || !branch) return []
  try {
    const token = await bearer(env, fetchImpl)
    if (!token) return []
    const url = `${base.replace(/\/$/, '')}/v1/steps?repo=${encodeURIComponent(repo)}&branch=${encodeURIComponent(branch)}`
    const res = await fetchImpl(url, {
      headers: { accept: 'application/json', authorization: `Bearer ${token}` },
      signal: AbortSignal.timeout(Number(env.CI_SERVICE_TIMEOUT_MS) || TIMEOUT_MS)
    })
    if (!res.ok) throw new Error(`answered ${res.status}`)
    const data = await res.json()
    const list = Array.isArray(data) ? data : data?.steps
    if (!Array.isArray(list) || list.length !== 1) return []
    const { epic, item } = list[0]
    return typeof epic === 'string' && typeof item === 'string' ? [{ epic, item }] : []
  } catch (e) {
    console.error(`ci-local: step lookup skipped: ${e.message}`)
    return []
  }
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const [repo, branch] = process.argv.slice(2)
  resolveSteps({ repo, branch }).then((s) => process.stdout.write(JSON.stringify(s)), () => process.stdout.write('[]'))
}
