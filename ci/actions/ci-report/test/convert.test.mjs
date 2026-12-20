import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { test } from 'node:test'
import {
  convertCoverageSummary, convertJest, convertPlaywright, convertSuites, convertVitest, detectFormat
} from '../convert/index.mjs'

const fixture = (n) => JSON.parse(readFileSync(new URL(`./fixtures/${n}.json`, import.meta.url), 'utf8'))

const flat = (node, path = []) => [
  ...node.tests.map((t) => ({ path, ...t })),
  ...node.describes.flatMap((d) => flat(d, [...path, d.name]))
]
const byName = (tests, n) => tests.find((t) => t.name === n)

// The same nine-ish tests were run under each runner (see test/fixtures): one
// top-level test, nested describes outer > inner, one failure, one skip.
for (const [format, convert, root, file] of [
  ['vitest', convertVitest, '/work/', 'v/a.test.ts'],
  ['jest', convertJest, '/work/', 'j/a.test.js'],
  ['playwright', convertPlaywright, undefined, 'b.spec.ts']
]) {
  test(`${format}: keeps describe nesting, status, duration and failure`, () => {
    const report = fixture(format)
    assert.equal(detectFormat(report), format)
    const suites = convert(report, { root })
    assert.equal(suites.length, 1)
    const [suite] = suites
    assert.equal(suite.file, file)
    assert.equal(suite.name, file)
    assert.ok(Number.isInteger(suite.durationMs))

    const tests = flat(suite)
    assert.deepEqual(byName(tests, 'top level').path, [])
    assert.deepEqual(byName(tests, 'outer passes').path, ['outer'])
    assert.deepEqual(byName(tests, 'inner fails').path, ['outer', 'inner'])
    assert.equal(byName(tests, 'inner skipped').status, 'skipped')
    assert.equal(byName(tests, 'top level').status, 'passed')

    const failed = byName(tests, 'inner fails')
    assert.equal(failed.status, 'failed')
    assert.match(failed.failureMessage, /expect|Expected|3/)
    assert.doesNotMatch(failed.failureMessage, /\u001b/)
    assert.match(failed.failureStack, /\n\s+at /)
    assert.equal(byName(tests, 'top level').failureMessage, undefined)
    for (const t of tests) assert.ok(t.durationMs === undefined || Number.isInteger(t.durationMs))
  })

  test(`${format}: convertSuites detects the format`, () => {
    assert.deepEqual(convertSuites(fixture(format), { root }), convert(fixture(format), { root }))
  })
}

test('vitest and jest: durations and todo status', () => {
  const tests = flat(convertVitest(fixture('vitest'), { root: '/work/' })[0])
  assert.ok(byName(tests, 'inner passes').durationMs >= 20)
  assert.equal(byName(tests, 'inner todo').status, 'todo')
  assert.equal(byName(flat(convertJest(fixture('jest'))[0]), 'inner todo').status, 'todo')
})

test('describe blocks of one file are merged by name, not repeated', () => {
  const report = { testResults: [{ name: 'a.test.ts', assertionResults: [
    { ancestorTitles: ['a', 'b'], title: 'one', status: 'passed' },
    { ancestorTitles: ['a'], title: 'two', status: 'passed' },
    { ancestorTitles: ['a', 'b'], title: 'three', status: 'passed' }
  ] }] }
  const [suite] = convertVitest(report)
  assert.equal(suite.describes.length, 1)
  assert.deepEqual(suite.describes[0].tests.map((t) => t.name), ['two'])
  assert.deepEqual(suite.describes[0].describes[0].tests.map((t) => t.name), ['one', 'three'])
})

test('playwright: retries sum their time and the last result decides; projects are named', () => {
  const report = { config: {}, suites: [{ title: 'x.spec.ts', file: 'x.spec.ts', specs: [{ title: 'flaky', tests: [{
    projectName: 'chromium', status: 'flaky',
    results: [
      { status: 'failed', duration: 100, error: { message: 'boom', stack: 'boom\n    at x' } },
      { status: 'passed', duration: 50 }
    ] }] }] }] }
  const [suite] = convertPlaywright(report)
  assert.deepEqual(suite.tests, [{ name: 'flaky [chromium]', status: 'passed', durationMs: 150 }])
  assert.equal(suite.durationMs, 150)
})

test('playwright: timeouts fail and a skipped test with no result is skipped', () => {
  const report = { suites: [{ title: 'x', file: 'x', specs: [
    { title: 't', tests: [{ status: 'unexpected', results: [{ status: 'timedOut', duration: 5, errors: [{ message: 'Timeout 30000ms exceeded' }] }] }] },
    { title: 's', tests: [{ status: 'skipped', results: [] }] }
  ] }] }
  const [suite] = convertPlaywright(report)
  assert.equal(suite.tests[0].status, 'failed')
  assert.equal(suite.tests[0].failureMessage, 'Timeout 30000ms exceeded')
  assert.equal(suite.tests[0].failureStack, undefined)
  assert.equal(suite.tests[1].status, 'skipped')
})

test('a Jest file that failed to load keeps its error', () => {
  const report = { openHandles: [], testResults: [{ name: 'bad.test.js', status: 'failed', message: 'SyntaxError: nope', assertionResults: [] }] }
  const [suite] = convertJest(report)
  assert.equal(suite.tests[0].status, 'failed')
  assert.equal(suite.tests[0].failureMessage, 'SyntaxError: nope')
})

test('long names and messages are cut to the contract limits', () => {
  const report = { testResults: [{ name: 'a', assertionResults: [
    { ancestorTitles: [], title: 'x'.repeat(2000), status: 'failed', failureMessages: ['y'.repeat(30_000) + '\n    at z'] }
  ] }] }
  const [t] = convertVitest(report)[0].tests
  assert.equal(t.name.length, 1000)
  assert.equal(t.failureMessage.length, 20_000)
  assert.ok(t.failureStack.length <= 50_000)
})

test('coverage-summary.json becomes report.coverage', () => {
  assert.deepEqual(convertCoverageSummary(fixture('coverage-summary')), { lines: 91, statements: 90.91, branches: 75, functions: 90 })
  assert.throws(() => convertCoverageSummary({}), /coverage-summary/)
})

test('unknown or broken reports are rejected with a clear error', () => {
  assert.throws(() => convertSuites({ nope: 1 }), /unknown test report format/)
  assert.throws(() => convertVitest({}), /Vitest/)
  assert.throws(() => convertPlaywright({}), /Playwright/)
})
