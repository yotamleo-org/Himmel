#!/usr/bin/env bash
# evidence: a .test.ts row of the tree-invariant list goes to vitest and a row of unknown type is refused by name, and neither is run as a shell script.
# verify: fix
# mutate: scripts/ci/run-tree-invariant-suites.sh::*) echo "run-tree-invariant-suites: unknown file type, not run: $1"; false ;;
set -u
# not-shown: a real vitest run (https://vitest.dev), the real rows of the list and the Actions job that reads it
cd "${EVIDENCE_REPO:-.}" || exit 2

[ -f scripts/ci/run-tree-invariant-suites.sh ] || { echo "setup: the runner is absent"; exit 2; }
. scripts/lib/prim.sh || exit 2
w="$(TMPDIR="${TMPDIR:?}" tmpdir)" || { echo "setup: no scratch directory"; exit 2; }
trap 'rm -rf "$w"' EXIT

t="$w/tree"
mkdir -p "$t/scripts/ci" "$t/scripts/lib" "$t/scripts/ci-orchestrator/tests" "$t/scripts/ci-orchestrator/node_modules/.bin" || exit 2
cp scripts/ci/run-tree-invariant-suites.sh "$t/scripts/ci/" || exit 2
cp scripts/lib/prim.sh "$t/scripts/lib/" || exit 2
printf '#!/usr/bin/env bash\necho "$*" > "%s/vitest-ran"\n' "$w" > "$t/scripts/ci-orchestrator/node_modules/.bin/vitest"
chmod +x "$t/scripts/ci-orchestrator/node_modules/.bin/vitest"
printf 'touch "%s/ts-shelled"\n' "$w" > "$t/scripts/ci-orchestrator/tests/a.test.ts"
printf 'touch "%s/unknown-shelled"\n' "$w" > "$t/scripts/ci/probe.py"
printf '%s\t^x$\n' scripts/ci-orchestrator/tests/a.test.ts scripts/ci/probe.py > "$t/list.txt"

( cd "$t" && TMPDIR="$w" bash scripts/ci/run-tree-invariant-suites.sh list.txt ) > "$w/out" 2>&1; rc=$?
echo "runner exit $rc"
cat "$w/out"

bad=""
if [ -e "$w/vitest-ran" ]; then echo "the .test.ts row went to vitest: $(cat "$w/vitest-ran")"; else bad="$bad ts-not-to-vitest"; fi
[ ! -e "$w/ts-shelled" ] || bad="$bad ts-run-by-a-shell"
[ ! -e "$w/unknown-shelled" ] || bad="$bad unknown-run-by-a-shell"
grep -qF 'unknown file type, not run: scripts/ci/probe.py' "$w/out" || bad="$bad unknown-not-refused-by-name"
[ "$rc" -ne 0 ] || bad="$bad runner-exit-0"

if [ -z "$bad" ]; then echo 'EVIDENCE-CLAIM holds'; else echo "EVIDENCE-CLAIM fails: a row did not go where claimed:$bad"; exit 1; fi
