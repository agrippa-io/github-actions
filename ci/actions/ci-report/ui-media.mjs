// A UI test run's report and media (ui-test-runs-1 3.3): shared by the ci-report action and ci-local.
// Posts `reports/ui-run.json` (a ui-run/v1, written by @agrippa-io/ui-test's reporter) to
// node-service-ci, then sends each attachment file straight to storage through the presigned
// URLs the service hands out (the JSON body never carries media). Never throws.
import { existsSync, readFileSync } from 'node:fs'
import { join } from 'node:path'

const UI_RUN_FILE = 'reports/ui-run.json'
const MEDIA_DIR = 'reports/ui-media'
const BATCH = 100

const jsonHeaders = (key) => ({ 'content-type': 'application/json', authorization: `Bearer ${key}` })

/** Where each attachment's file is: `<media dir>/<attachment id>`. A missing file is skipped (it was never captured). */
export const findMedia = (report, dir, env = process.env) => {
  const mediaDir = join(dir, env.CI_UI_MEDIA_DIR || MEDIA_DIR)
  return (report.attachments ?? [])
    .map((a) => ({ ref: a.id, path: join(mediaDir, a.id), contentType: a.contentType }))
    .filter((m) => existsSync(m.path))
}

const post = async (fetchImpl, url, key, body, signal) => {
  const res = await fetchImpl(url, { method: 'POST', headers: jsonHeaders(key), body: JSON.stringify(body), signal })
  if (!res.ok) throw new Error(`${new URL(url).pathname} answered HTTP ${res.status}`)
  return res.json()
}

/**
 * Returns 'none' (no ui-run report), 'uploaded', 'partial' (the run is stored, some media is not) or 'failed'.
 * `log` is where progress goes (console.log in the action, console.error in ci-local).
 */
export const postUiRun = async ({ base, key, dir, env = process.env, fetchImpl = fetch, log = console.log }) => {
  const file = join(dir, env.CI_UI_RUN_FILE || UI_RUN_FILE)
  if (!existsSync(file)) return 'none'
  const signal = () => AbortSignal.timeout(Number(env.CI_SERVICE_TIMEOUT_MS ?? 10_000))
  const root = base.replace(/\/$/, '')
  try {
    const report = JSON.parse(readFileSync(file, 'utf8'))
    const { id } = await post(fetchImpl, `${root}/v1/runs`, key, report, signal())
    const media = findMedia(report, dir, env)
    if (media.length === 0) { log(`ui-run: reported ${report.suite} (no media files)`); return 'uploaded' }
    const byRef = new Map(media.map((m) => [m.ref, m]))
    let stored = 0
    for (let i = 0; i < media.length; i += BATCH) {
      const refs = media.slice(i, i + BATCH).map((m) => m.ref)
      const { uploads } = await post(fetchImpl, `${root}/v1/runs/${id}/artifacts/uploads`, key, { refs }, signal())
      const sent = []
      for (const u of uploads) {
        try {
          const res = await fetchImpl(u.url, {
            method: u.method,
            headers: u.headers,
            body: readFileSync(byRef.get(u.ref).path),
            signal: AbortSignal.timeout(Number(env.CI_UI_UPLOAD_TIMEOUT_MS ?? 120_000))
          })
          if (res.ok) sent.push(u.ref)
          else log(`ui-run: media ${u.ref} not stored: HTTP ${res.status}`)
        } catch (e) { log(`ui-run: media ${u.ref} not stored: ${e.message}`) }
      }
      if (sent.length > 0) {
        const { completed } = await post(fetchImpl, `${root}/v1/runs/${id}/artifacts/complete`, key, { refs: sent }, signal())
        stored += completed.length
      }
    }
    log(`ui-run: reported ${report.suite}, ${stored}/${media.length} media files stored`)
    return stored === media.length ? 'uploaded' : 'partial'
  } catch (e) {
    log(`ui-run: upload failed: ${e.message}`)
    return 'failed'
  }
}
