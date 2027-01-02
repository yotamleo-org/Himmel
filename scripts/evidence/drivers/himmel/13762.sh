#!/usr/bin/env bash
# evidence: CI's Node steps check that every test file they start has reported the end of its run.
# verify: fix
# mutate: scripts/ci/node-suite-reporter.mjs::if (finished.has(file)) continue;::+1
# not-shown: a finished GitHub run with this change (https://github.com/yotamleo-org/Himmel)
set -u

cd "${EVIDENCE_REPO:-.}" || { echo "setup: no checkout"; exit 2; }
command -v node >/dev/null 2>&1 || { echo "setup: node is absent"; exit 2; }
reporter="$PWD/scripts/ci/node-suite-reporter.mjs"
[ -f "$reporter" ] && [ -f .github/workflows/ci.yml ] || { echo "setup: the reporter or ci.yml is absent"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-13762.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
bad=""

echo "import test from 'node:test'; test('a', () => {}); test('b', () => {});" > "$w/complete.test.mjs"
echo "import test from 'node:test'; test('a', () => {}); test('b', () => { process.exit(0); });" > "$w/incomplete.test.mjs"

row() {
    local label="$1" want="$2" rc=0 named
    shift 2
    "$@" > "$w/out" 2>&1 || rc=$?
    named="$(sed -n 's#^node-suite-reporter: .*/\([a-z]*\)\.test\.mjs did not report the end of its run$#\1#p' "$w/out")"
    echo "   $label: exit $rc, named: ${named:-none}"
    [ "$rc:$named" = "$want" ] || { bad="$bad [$label]"; echo "   expected exit ${want%%:*}, named: ${want#*:}"; }
}
direct() { node --test --test-reporter="$reporter" --test-reporter-destination="$w/direct.jsonl" --test-reporter=spec --test-reporter-destination=stdout "$@"; }
step() { node --test "${options[@]}" "$@"; }

echo "node $(node --version)"
echo "1. test files run with the reporter"
row "a file that reports its end" 0: direct "$w/complete.test.mjs"
row "a file without its end record" 1:incomplete direct "$w/incomplete.test.mjs"
row "both in one run" 1:incomplete direct "$w/complete.test.mjs" "$w/incomplete.test.mjs"

echo "2. the same with the options of the luna-mcp step in ci.yml"
read -ra options <<<"$(sed -n 's#^.* --label node-suites/luna-mcp -- node --test \(--test-reporter=.*\) [^ ]*$#\1#p' .github/workflows/ci.yml |
    sed -e 's#"##g' -e "s#\$GITHUB_WORKSPACE#$PWD#" -e "s#\$RUNNER_TEMP/js-suite-report#$w#")"
[ "${#options[@]}" -gt 0 ] || { echo "setup: ci.yml has no luna-mcp step with a reporter"; exit 2; }
row "the step, a file that reports its end" 0: step "$w/complete.test.mjs"
row "the step, a file without its end record" 1:incomplete step "$w/incomplete.test.mjs"

if [ -z "$bad" ]; then echo "EVIDENCE-CLAIM holds"; else echo "EVIDENCE-CLAIM fails: not as claimed:$bad"; exit 1; fi
