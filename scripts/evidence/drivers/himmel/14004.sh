#!/usr/bin/env bash
# evidence: the offbox judge counts a Node suite built under luna-mcp/dist and a coloured Vitest total and rejects the same file name from another package and a coloured failure.
# verify: fix
# mutate: scripts/cr/pr-check-offbox.sh::sub("/tests/", "/dist/tests/", built)
# not-shown: a run on a real test machine, with a second user; the trial run of the last check on a test machine uses this program (https://github.com/yotamleo-org/Himmel)
# not-shown: the offbox and prepublish suites cover machine selection, checkout checks and ruled skips (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

case_dir="$(mktemp -d "${HOME:?}/ev-14004.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT

cat >"$case_dir/case" <<'CASE'
case_js_verdicts() {
    local T="marketplace/plugins/luna-mcp/tests"
    jobs_are audit.test.ts
    answer_here 'body() { echo "OFFBOX-NODE ended /there/marketplace/plugins/luna-mcp/dist/tests/audit.test.js"; }'
    check "js-verdicts: built suite passes" says audit.test.ts pass 0
    answer_here 'body() { echo "OFFBOX-NODE ended /there/marketplace/plugins/other/dist/tests/audit.test.js"; }'
    check "js-verdicts: other package refused" says audit.test.ts red 125 "stopped early"
    T=scripts/t
    jobs_are good-vitest.test.ts
    answer_here 'body() { printf "\033[2m      Tests \033[22m \033[32m39 passed\033[39m (39)\n"; }'
    check "js-verdicts: coloured pass counts" says good-vitest.test.ts pass 0
    answer_here 'body() { printf "\033[2m      Tests \033[22m \033[31m1 failed\033[39m | 38 passed (39)\n"; }'
    check "js-verdicts: coloured failure refused" says good-vitest.test.ts red 125 "exit 0, but a summary line counts a failure"
}
CASE
awk -v here="$PWD/scripts/cr" -v extra="$case_dir/case" '
    /^HERE=/ {print "HERE=\"" here "\""; next}
    /^STATION_CASES="/ {while ((getline line <extra) > 0) print line; sub(/"/, "\"js-verdicts ")}
    {print}' scripts/cr/test-pr-check-offbox.sh >"$case_dir/suite.sh" || fail setup-suite

export HIMMEL_TMP_ROOT="$case_dir"
rc=0
bash "$case_dir/suite.sh" js-verdicts >"$case_dir/log" 2>&1 || rc=$?
grep -E '^(PASS|FAIL) js-verdicts:' "$case_dir/log" | sed -E '/^FAIL/s/ \(rc=.*//'
[ "$rc" = 0 ] || fail "js-verdicts-exit-$rc"
for row in "built suite passes" "other package refused" "coloured pass counts" "coloured failure refused"; do
    grep -qxF "PASS js-verdicts: $row" "$case_dir/log" || fail row-not-shown
done
echo "EVIDENCE-CLAIM holds"
