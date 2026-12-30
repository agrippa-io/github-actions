// A stand-in for agrippa-scorecard in the action's tests. FAKE_MODE: crash | garbage | empty.
'use strict'
const fs = require('node:fs')
const args = process.argv.slice(2)
const arg = (name) => args[args.indexOf(`--${name}`) + 1]
const mode = process.env.FAKE_MODE
if (mode === 'crash') { process.stderr.write('agrippa-scorecard: boom\n'); process.exit(2) }
const out = arg('out')
if (mode === 'garbage') fs.writeFileSync(out, 'not json')
else if (mode !== 'empty') {
  fs.writeFileSync(out, JSON.stringify({
    schema: 'scorecard/v1', repo: arg('repo'), branch: arg('branch'), sha: arg('sha'), kind: arg('kind'),
    dir: arg('dir'), overall: { score: 72 },
  }))
}
process.stdout.write(`Score card for ${arg('repo')}: overall 72\n`)
