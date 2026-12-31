import { test } from 'node:test'
import assert from 'node:assert/strict'
import { resolveSteps, parseSteps } from './resolve-steps.mjs'

const reply = (status, body) => async () => ({ ok: status < 300, status, json: async () => body })
const ctx = { repo: 'agrippa-stack', branch: 'feat/x-1.2' }
const tracker = { EPIC_TRACKER_URL: 'http://t', EPIC_SESSION_TOKEN: 'tok' }

test('parseSteps reads a batch and drops junk and duplicates', () => {
  assert.deepEqual(parseSteps('a:1.2, b:3 ,bad,:x,c:,a:1.2'), [{ epic: 'a', item: '1.2' }, { epic: 'b', item: '3' }])
})

test('CI_LOCAL_STEPS wins over everything, with no lookup', async () => {
  const f = async () => { throw new Error('no call') }
  assert.deepEqual(await resolveSteps(ctx, { CI_LOCAL_STEPS: 'a:1,b:2', CI_LOCAL_EPIC: 'z', CI_LOCAL_ITEM: '9', ...tracker }, f), [{ epic: 'a', item: '1' }, { epic: 'b', item: '2' }])
})

test('CI_LOCAL_EPIC + CI_LOCAL_ITEM name the step; one alone does not', async () => {
  assert.deepEqual(await resolveSteps(ctx, { CI_LOCAL_EPIC: 'e', CI_LOCAL_ITEM: '3.2' }), [{ epic: 'e', item: '3.2' }])
  assert.deepEqual(await resolveSteps(ctx, { CI_LOCAL_EPIC: 'e' }), [])
})

test('lookup by repo and branch with the session token', async () => {
  const seen = []
  const f = async (url, init) => { seen.push({ url, auth: init.headers.authorization }); return reply(200, { steps: [{ epic: 'e', item: '1.1' }] })() }
  assert.deepEqual(await resolveSteps(ctx, tracker, f), [{ epic: 'e', item: '1.1' }])
  assert.equal(seen[0].url, 'http://t/v1/steps?repo=agrippa-stack&branch=feat%2Fx-1.2')
  assert.equal(seen[0].auth, 'Bearer tok')
})

test('an API key is swapped at the auth service first', async () => {
  const urls = []
  const f = async (url, init) => {
    urls.push(url)
    return url.endsWith('/auth/api-key/token') ? reply(200, { access_token: 'jwt' })() : (assert.equal(init.headers.authorization, 'Bearer jwt'), reply(200, [{ epic: 'e', item: '2' }])())
  }
  const env = { EPIC_TRACKER_URL: 'http://t', EPIC_TRACKER_API_KEY: 'sak_x', EPIC_AUTH_URL: 'http://a/' }
  assert.deepEqual(await resolveSteps(ctx, env, f), [{ epic: 'e', item: '2' }])
  assert.equal(urls[0], 'http://a/auth/api-key/token')
})

test('no credential, no URL, no answer, two steps or an error: no step', async () => {
  const boom = async () => { throw new Error('no call') }
  assert.deepEqual(await resolveSteps(ctx, { EPIC_TRACKER_URL: 'http://t' }, boom), [])
  assert.deepEqual(await resolveSteps(ctx, { EPIC_SESSION_TOKEN: 't' }, boom), [])
  assert.deepEqual(await resolveSteps(ctx, tracker, reply(200, { steps: [] })), [])
  assert.deepEqual(await resolveSteps(ctx, tracker, reply(200, { steps: [{ epic: 'a', item: '1' }, { epic: 'b', item: '2' }] })), [])
  assert.deepEqual(await resolveSteps(ctx, tracker, reply(404, {})), [])
  assert.deepEqual(await resolveSteps(ctx, tracker, async () => { throw new Error('down') }), [])
})
