// Push the compiled guides of a build to the UI catalog service as drafts
// (ui-guides-1 3.2, D10). Input: the folder `agrippa-guide compile` wrote,
// `<dir>/index.json` = { kitVersions?, catalogVersion?, guides: [{ file }] }.
// POST /guides { label, sourceCommit, catalogVersion|catalogId, kitVersions, guides }.
// The merge sync publishes the same files after the merge; this only drafts.
import { readFileSync } from 'node:fs'
import { join } from 'node:path'

/** Build the request body from the compiler's output folder. */
export function buildBody({ dir, sha, catalogVersion, catalogId, label }) {
  const index = JSON.parse(readFileSync(join(dir, 'index.json'), 'utf8'))
  const files = Array.isArray(index.guides) ? index.guides : []
  if (files.length === 0) return null
  const guides = files.map((e) => {
    if (typeof e?.file !== 'string' || e.file.includes('..') || e.file.startsWith('/')) throw new Error(`${dir}/index.json lists a guide without a usable file`)
    return JSON.parse(readFileSync(join(dir, e.file), 'utf8'))
  })
  const body = { label: label || `draft:${sha.slice(0, 10)}`, sourceCommit: sha, kitVersions: index.kitVersions ?? {}, guides }
  if (catalogId) body.catalogId = catalogId
  else {
    const v = catalogVersion || index.catalogVersion
    if (!v) throw new Error('no catalog version: pass catalog-version or catalog-id, or let the compiler write catalogVersion in index.json')
    body.catalogVersion = v
  }
  return body
}

/** POST it. 200 and 201 succeed; anything else throws with the service's message. */
export async function push({ apiUrl, token, body, fetchImpl = fetch }) {
  const res = await fetchImpl(`${apiUrl.replace(/\/$/, '')}/guides`, {
    method: 'POST',
    headers: { 'content-type': 'application/json', authorization: `Bearer ${token}` },
    body: JSON.stringify(body)
  })
  const text = await res.text()
  if (res.status !== 200 && res.status !== 201) throw new Error(`POST /guides ${res.status}: ${text.slice(0, 500)}`)
  return JSON.parse(text)
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const env = process.env
  const body = buildBody({ dir: env.GUIDES_DIR, sha: env.GITHUB_SHA ?? '0000000', catalogVersion: env.CATALOG_VERSION, catalogId: env.CATALOG_ID, label: env.LABEL })
  if (!body) { console.log('No compiled guides: nothing to push.'); process.exit(0) }
  if (!env.API_URL || !env.TOKEN) { console.log('::notice::No api-url or token: guides compiled and checked, not pushed.'); process.exit(0) }
  const out = await push({ apiUrl: env.API_URL, token: env.TOKEN, body })
  console.log(`Pushed ${out.guides.length} guide(s) as drafts against catalog ${out.catalogId}.`)
}
