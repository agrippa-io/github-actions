import { test } from 'node:test'
import assert from 'node:assert/strict'
import { parseRate, isLocalCiOk, draw, decide, lookup, main } from './recheck.mjs'

const local = [{ context: 'ci-ok', state: 'success', description: 'local · lint test · 4m12s · host' }]

test('parseRate: unset is off, junk is never, above 1 is clamped', () => {
  assert.equal(parseRate(undefined), null)
  assert.equal(parseRate(''), null)
  assert.equal(parseRate('  '), null)
  assert.equal(parseRate('0.1'), 0.1)
  assert.equal(parseRate('0'), 0)
  assert.equal(parseRate('-1'), 0)
  assert.equal(parseRate('abc'), 0)
  assert.equal(parseRate('5'), 1)
})

test('isLocalCiOk: only a successful ci-ok whose description starts with local', () => {
  assert.equal(isLocalCiOk(local), true)
  assert.equal(isLocalCiOk([{ context: 'ci-ok', state: 'success', description: 'Local run' }]), true)
  assert.equal(isLocalCiOk([{ context: 'ci-ok', state: 'success', description: 'localhost-ish' }]), false)
  assert.equal(isLocalCiOk([{ context: 'ci-ok', state: 'failure', description: 'local · x' }]), false)
  assert.equal(isLocalCiOk([{ context: 'other', state: 'success', description: 'local' }]), false)
  assert.equal(isLocalCiOk([]), false)
  assert.equal(isLocalCiOk(undefined), false)
})

test('isLocalCiOk: the newest ci-ok decides', () => {
  const s = [{ context: 'ci-ok', state: 'success', description: 'cloud' }, ...local]
  assert.equal(isLocalCiOk(s), false)
})

test('draw: strictly below the rate wins; 0 and null never; 1 always', () => {
  assert.equal(draw(0.1, () => 0.099), true)
  assert.equal(draw(0.1, () => 0.1), false)
  assert.equal(draw(0, () => 0), false)
  assert.equal(draw(null, () => 0), false)
  assert.equal(draw(1, () => 0.999999), true)
})

test('draw rate holds over many draws', () => {
  let hits = 0
  for (let i = 0; i < 20000; i++) if (draw(0.1)) hits++
  assert.ok(hits > 1700 && hits < 2300, `hits ${hits}`)
})

test('decide: off, not local, drawn, not drawn', () => {
  assert.equal(decide({ rate: undefined, statuses: local, rand: () => 0 }).picked, false)
  assert.match(decide({ rate: undefined, statuses: local }).reason, /off/)
  assert.match(decide({ rate: '1', statuses: [], rand: () => 0 }).reason, /not a local/)
  assert.equal(decide({ rate: '0.1', statuses: local, rand: () => 0.05 }).picked, true)
  assert.equal(decide({ rate: '0.1', statuses: local, rand: () => 0.5 }).picked, false)
})

test('lookup reads the merged PR head statuses', () => {
  const calls = []
  const api = (p) => { calls.push(p); return p.includes('/pulls') ? [{ number: 7, merged_at: 'x', head: { sha: 'h1' } }] : local }
  const r = lookup('o/r', 'm1', api)
  assert.equal(r.pr, 7)
  assert.deepEqual(calls, ['repos/o/r/commits/m1/pulls', 'repos/o/r/commits/h1/statuses?per_page=100'])
})

test('lookup: a direct push has no PR', () => {
  assert.deepEqual(lookup('o/r', 'm1', () => []), { pr: undefined, statuses: [] })
})

test('main: unset rate makes no API call and picks nothing', () => {
  const r = main({ GITHUB_REPOSITORY: 'o/r', GITHUB_SHA: 'x' })
  assert.equal(r.picked, false)
})

test('main: a failed lookup is not picked, never throws', () => {
  const r = main({ CI_RECHECK_RATE: '1', GITHUB_REPOSITORY: 'o/r', GITHUB_SHA: 'x', PATH: '/nonexistent' })
  assert.equal(r.picked, false)
  assert.match(r.reason, /lookup failed/)
})
