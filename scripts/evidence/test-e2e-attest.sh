#!/usr/bin/env bash
# shellcheck disable=SC2016
# Promise: a browser journey is attested per test with its raw statuses, and only one expected, first-time pass counts.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ATT="$HERE/e2e-attest.mjs"
REPORT="$HERE/fixtures/e2e-attest/report.json"
mkdir -p "${TMPDIR:-$HOME/himmel_tmp}"
TMP="$(mktemp -d "${TMPDIR:-$HOME/himmel_tmp}/test-e2e-attest.XXXXXX")" || exit 1
trap 'rm -rf -- "$TMP"' EXIT
FAILS=0
ok() { printf 'ok   %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; FAILS=$((FAILS + 1)); }
check() { if "${@:2}" >/dev/null 2>&1; then ok "$1"; else bad "$1"; fi; }

H=0123456789012345678901234567890123456789
attest() { GITHUB_WORKSPACE=/repo node "$ATT" "$@"; }

attest "$REPORT" "$H" 42 2 >"$TMP/out.json" 2>"$TMP/err"
check "attest: a real report is attested" test $? -eq 0
check "attest: the header binds schema, head, run and attempt" \
    jq -e --arg h "$H" '.schema==3 and .head_sha==$h and .run_id==42 and .run_attempt==2' "$TMP/out.json"

S=scripts/config-ui/tests/e2e
cat >"$TMP/want" <<EOF
["$S/basic.e2e.ts","passes","passed",["passed"]]
["$S/basic.e2e.ts","is skipped","skipped",["skipped"]]
["$S/basic.e2e.ts","fails as expected","failed",["failed"]]
["$S/basic.e2e.ts","fails then passes","passed",["failed","passed"]]
["$S/basic.e2e.ts","outer > inner > nested passes","passed",["passed"]]
["$S/dup.e2e.ts","runs twice","passed",["passed"]]
["$S/dup.e2e.ts","runs twice","passed",["passed"]]
EOF
jq -c '.tests[] | [.spec,.title,.expected_status,.statuses]' "$TMP/out.json" | LC_ALL=C sort >"$TMP/got"
LC_ALL=C sort "$TMP/want" >"$TMP/want.sorted"
check "attest: the exact entries, one per test, the empty spec adding none" diff "$TMP/want.sorted" "$TMP/got"

pass() {
    ATT="$ATT" node -e 'import(process.env.ATT).then((m) => { const a = JSON.parse(require("fs").readFileSync(process.argv[1])); process.exit(m.passes(a, process.argv[2], process.argv[3]) ? 0 : 1); })' \
        "$TMP/out.json" "$S/$1" "$2"
}
refused() { pass "$@"; [ $? -eq 1 ]; }
check "pass rule: a genuine pass is accepted" pass basic.e2e.ts passes
check "pass rule: a nested describe pass is accepted" pass basic.e2e.ts "outer > inner > nested passes"
check "pass rule: a skip beside the pass is refused" refused basic.e2e.ts "is skipped"
check "pass rule: an expected failure is refused" refused basic.e2e.ts "fails as expected"
check "pass rule: a retried test is refused" refused basic.e2e.ts "fails then passes"
check "pass rule: a duplicate title is refused" refused dup.e2e.ts "runs twice"
check "pass rule: a missing test is refused" refused basic.e2e.ts "no such test"

attest "$REPORT" not-a-sha 42 2 >/dev/null 2>"$TMP/err"
check "attest: a bad head is a usage error" test $? -eq 2
attest "$TMP/missing.json" "$H" 42 2 >"$TMP/none" 2>/dev/null
check "attest: an unreadable report exits 2 with no attestation" test "$? $(wc -c <"$TMP/none")" = "2 0"
GITHUB_WORKSPACE=/elsewhere node "$ATT" "$REPORT" "$H" 42 2 >"$TMP/none" 2>/dev/null
check "attest: a spec outside the workspace is refused" test "$? $(wc -c <"$TMP/none")" = "2 0"

WF="$HERE/../../.github/workflows/config-ui-e2e.yml"
for want in 'ref: ${{ github.event.pull_request.head.sha }}' 'bunx playwright test --reporter=list,json' \
    'PLAYWRIGHT_JSON_OUTPUT_NAME: ${{ github.workspace }}/report.json' 'working-directory: ${{ github.workspace }}' \
    'node scripts/evidence/e2e-attest.mjs report.json "$(git rev-parse HEAD)" "$GITHUB_RUN_ID" "$GITHUB_RUN_ATTEMPT" > e2e-attest.json' \
    'name: config-ui-e2e-attest' 'path: e2e-attest.json'; do
    check "workflow: $want" grep -qF -- "$want" "$WF"
done
check "workflow: config-ui e2e also runs at night" grep -qE '^  schedule:' "$WF"

PAGES="$HERE/../../.github/workflows/pages.yml"
for want in '--reporter=list,json' 'PLAYWRIGHT_JSON_OUTPUT_NAME: ${{ github.workspace }}/docs-site-report.json' \
    'node scripts/evidence/e2e-attest.mjs docs-site-report.json' 'name: docs-site-e2e-attest'; do
    check "pages: $want" grep -qF -- "$want" "$PAGES"
done

if [ "$FAILS" -eq 0 ]; then echo "all passed"; else echo "$FAILS failed"; fi
[ "$FAILS" -eq 0 ]
