import { test } from 'node:test'
import assert from 'node:assert/strict'
import { mkdtempSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { buildBody, push } from './push.mjs'

const guide = { schema: 'ui-guide/v1', guide: 'billing.first-invoice', manifest: 'billing.invoices', version: 1, steps: [{ id: 'a', target: 'save' }] }
const folder = (index) => {
  const d = mkdtempSync(join(tmpdir(), 'guides-'))
  writeFileSync(join(d, 'index.json'), JSON.stringify(index))
  writeFileSync(join(d, 'billing.first-invoice.json'), JSON.stringify(guide))
  return d
}
const SHA = 'abcdef0123456789abcdef0123456789abcdef01'

test('buildBody labels the push draft:<sha> and takes the catalog version from the index', () => {
  const dir = folder({ catalogVersion: '2026.12.24-abc', kitVersions: { '@agrippa-io/ui-kit': '1.2.0' }, guides: [{ file: 'billing.first-invoice.json' }] })
  assert.deepEqual(buildBody({ dir, sha: SHA }), {
    label: 'draft:abcdef0123', sourceCommit: SHA, kitVersions: { '@agrippa-io/ui-kit': '1.2.0' }, guides: [guide], catalogVersion: '2026.12.24-abc'
  })
})

test('an explicit catalog-version or catalog-id wins; with none it is an error', () => {
  const dir = folder({ guides: [{ file: 'billing.first-invoice.json' }] })
  assert.equal(buildBody({ dir, sha: SHA, catalogVersion: 'v9' }).catalogVersion, 'v9')
  const withId = buildBody({ dir, sha: SHA, catalogId: '11111111-1111-4111-8111-111111111111' })
  assert.equal(withId.catalogId, '11111111-1111-4111-8111-111111111111')
  assert.equal(withId.catalogVersion, undefined)
  assert.throws(() => buildBody({ dir, sha: SHA }), /no catalog version/)
})

test('no guides means nothing to push; an unusable file path is refused', () => {
  assert.equal(buildBody({ dir: folder({ guides: [] }), sha: SHA }), null)
  assert.throws(() => buildBody({ dir: folder({ guides: [{ file: '../x.json' }] }), sha: SHA, catalogVersion: 'v' }), /usable file/)
})

test('push posts to /guides with the bearer token; 201 and 200 succeed, others throw', async () => {
  const seen = []
  const fake = (status, body) => async (url, init) => { seen.push({ url, init }); return { status, text: async () => JSON.stringify(body) } }
  const ok = { catalogId: 'c', guides: [{}] }
  assert.deepEqual(await push({ apiUrl: 'https://x/ui/v1/', token: 't', body: { a: 1 }, fetchImpl: fake(201, ok) }), ok)
  assert.equal(seen[0].url, 'https://x/ui/v1/guides')
  assert.equal(seen[0].init.headers.authorization, 'Bearer t')
  assert.deepEqual(JSON.parse(seen[0].init.body), { a: 1 })
  await push({ apiUrl: 'https://x', token: 't', body: {}, fetchImpl: fake(200, ok) })
  await assert.rejects(push({ apiUrl: 'https://x', token: 't', body: {}, fetchImpl: fake(404, { code: 'GUIDE_CATALOG_UNKNOWN' }) }), /404.*GUIDE_CATALOG_UNKNOWN/)
})
