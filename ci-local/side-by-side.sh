#!/usr/bin/env bash
# Side by side (ci-run-tracking-1 3.6): does the split run fail like the unsplit script?
#
#   side-by-side.sh <repo-dir> [runs]     default 10 runs
#
# Takes the repo's real `ci:local` (or ciLocal.gates), splits it with split-gates.mjs, and builds a
# scratch repo whose gates are cheap stubs with the same names and the same `&&` structure. Run N
# fails gate (N-1 mod gates) with exit code 2+N (run 1 of a cycle past the last gate passes), then the
# scratch repo is run twice: `npm run ci:local` (unsplit) and `ci-local run` (split, the real runner).
# Both must end with the same exit code class and the same failing gate. Prints one line per run and
# exits 1 on the first difference. The real gates (docker, playwright) are not run: what is compared
# is the runner, which is all 3.1 changed.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="${1:?usage: side-by-side.sh <repo-dir> [runs]}"; RUNS="${2:-10}"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export CI_LOCAL_SKIP_INSTALL=1 CI_LOCAL_BASE=main CI_LOCAL_MD_LINT=skip CI_LOCAL_SKIP_GITLEAKS=1 CI_LOCAL_QUEUE_DIR="$T/queue"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset CI_SERVICE_URL CI_LOCAL_EPIC CI_LOCAL_ITEM CI_LOCAL_STEPS
NAMES=(); while IFS= read -r l; do NAMES+=("$l"); done < <(node "$HERE/split-gates.mjs" "$REPO" | cut -f1)
N=${#NAMES[@]}
[ "$N" -gt 0 ] || { echo "no gates in $REPO" >&2; exit 1; }
echo "$REPO: $N gates: ${NAMES[*]}"
node "$HERE/split-gates.mjs" "$REPO" | cut -f2 > "$T/cmds.txt"
git init -q --bare -b main "$T/origin.git"; git clone -q "$T/origin.git" "$T/work" 2>/dev/null
cd "$T/work"; git checkout -q -b main
echo base > a.txt; echo "{}" > package.json; git add .; git commit -qm init; git push -q origin main
bad=0
for run in $(seq 1 "$RUNS"); do
  k=$(( (run - 1) % (N + 1) )) # 0..N-1 fails that gate; N passes
  code=$((2 + run))
  git checkout -q main; git checkout -q -b "r$run"
  # the scratch repo: the same gate names, each a stub; ci:local is them joined by && (as the real one)
  node -e '
    const [names, k, code, log] = [process.argv[1].split("\n"), +process.argv[2], process.argv[3], process.argv[4]]
    const stubs = names.map((n, i) => `echo RAN:${n} >> ${log}` + (i === k ? `; exit ${code}` : ""))
    require("fs").writeFileSync("package.json", JSON.stringify({scripts: {"ci:local": stubs.join(" && ")}, ciLocal: {gates: stubs.map((run, i) => ({name: names[i], run}))}}))
  ' "$(printf '%s\n' "${NAMES[@]}")" "$k" "$code" "$T/ran.txt"
  echo "r$run" > a.txt; git add .; git commit -qm "run $run"
  # unsplit: the script as npm runs it (no ciLocal override read by npm)
  rm -f "$T/ran.txt"; npm run -s ci:local >/dev/null 2>&1; urc=$?
  ufail=""; [ "$urc" = 0 ] || ufail=$(tail -1 "$T/ran.txt" | sed 's/^RAN://')
  # split: the real runner, the gates named by the override (same commands as the script's parts)
  rm -f "$T/ran.txt"; "$HERE/ci-local" run >"$T/out.txt" 2>&1; src=$?
  sfail=""; grep -q '^ci-local: gate .* failed' "$T/out.txt" && sfail=$(sed -n 's/^ci-local: gate \(.*\) failed (\([0-9]*\))$/\1/p' "$T/out.txt" | tail -1)
  scode=$(sed -n 's/^ci-local: gate .* failed (\([0-9]*\))$/\1/p' "$T/out.txt" | tail -1)
  ok=yes
  if [ "$urc" = 0 ]; then [ "$src" = 0 ] || ok=no; else [ "$src" != 0 ] && [ "$scode" = "$urc" ] && [ "$sfail" = "$ufail" ] || ok=no; fi
  echo "run $run: unsplit rc=$urc fail=${ufail:--}; split rc=$src gate-rc=${scode:--} fail=${sfail:--}; same=$ok"
  [ "$ok" = yes ] || bad=1
done
exit $bad
