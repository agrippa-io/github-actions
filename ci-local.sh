#!/usr/bin/env bash
# Local CI gates for github-actions (ci-cost-1 2.6): ci-local runs this when the repo
# has no package.json. Mirrors ci.yml (gitleaks), lint.yml (YAML syntax) and the shell
# tests the test-*.yml workflows run. Needs gitleaks, ruby and shellcheck on PATH.
set -euo pipefail
cd "$(dirname "$0")"

need() { command -v "$1" >/dev/null || { echo "ci-local.sh: $1 is required (brew install $1)" >&2; exit 1; }; }
step() { echo; echo "== $*"; }
need gitleaks; need ruby; need shellcheck

step "gitleaks (ci.yml)"
gitleaks detect --source . --no-banner --redact

step "YAML syntax (lint.yml)"
fail=0; count=0
while IFS= read -r f; do
  count=$((count + 1))
  if ! err=$(ruby -ryaml -e 'begin; YAML.load_stream(File.read(ARGV[0])); rescue => e; STDERR.puts(e.message.lines.first.to_s.strip); exit 1; end' "$f" 2>&1); then
    echo "error: $f: $err" >&2; fail=1
  fi
done < <(find .github ci npm aws docs security cost runbooks scorecard -type f \( -name '*.yml' -o -name '*.yaml' \) | sort)
[ "$fail" -eq 0 ] || { echo "one or more YAML files failed to parse" >&2; exit 1; }
echo "All $count YAML files parsed cleanly."

step "shellcheck + shell tests (test-cost-inventory, test-publish-docs, test-publish-runbook)"
shellcheck cost/actions/cost-inventory/trigger.sh cost/actions/cost-inventory/test/run.sh
bash cost/actions/cost-inventory/test/run.sh
shellcheck docs/actions/publish-docs/publish.sh docs/actions/publish-docs/test/run.sh
bash docs/actions/publish-docs/test/run.sh
shellcheck runbooks/actions/publish-runbook/publish.sh runbooks/actions/publish-runbook/build-cli.sh \
  runbooks/actions/publish-runbook/test/run.sh runbooks/actions/check-runbook-urls/check.sh \
  runbooks/actions/check-runbook-urls/test/run.sh
runbooks/actions/publish-runbook/build-cli.sh --verify
bash runbooks/actions/publish-runbook/test/run.sh
bash runbooks/actions/check-runbook-urls/test/run.sh

step "score card action (test-scorecard)"
shellcheck scorecard/actions/scorecard/run.sh scorecard/actions/scorecard/build-cli.sh scorecard/actions/scorecard/test/run.sh
scorecard/actions/scorecard/build-cli.sh --verify
bash scorecard/actions/scorecard/test/run.sh

step "ui actions (test-publish-guides)"
node --test ui/actions/publish-guides/push.test.mjs

step "ci-local"
shellcheck ci-local/ci-local ci-local/ci-local.test.sh
bash ci-local/ci-local.test.sh
node ci-local/check-gates.mjs .
node --test ci/actions/ci-report/test/convert.test.mjs ci/actions/ci-report/test/ui-media.test.mjs ci-local/upload.test.mjs ci-local/check-gates.test.mjs ci-local/test-progress.test.mjs
