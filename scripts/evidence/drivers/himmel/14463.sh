#!/usr/bin/env bash
# evidence: a daily test of main's tier list is left to the daily job on GitHub by pr-check-prepublish.sh, asked of no machine and named in the output, only when the change touches neither it nor its program, it did not fail here, and the whole list was not asked of a test machine; verify refuses a certificate that leaves out a daily test the change asks for.
# verify: feature
# mutate: scripts/cr/pr-check-prepublish.sh::daily_left "$tmp/open-suites" "$tmp/red"
# not-shown: a run on a real Boat sandbox and how long the tests take there; the pull request names those runs (https://github.com/yotamleo-org/Himmel)
# not-shown: the operator's own setting on this computer (https://github.com/yotamleo-org/Himmel)
# not-shown: the daily job on GitHub itself and the line it gives the chief when it is red, which scripts/handover/chief-kit/test-tick-fields-late.sh covers (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

case_dir="$(mktemp -d "${TMPDIR:?}/ev-14463.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT

grep -q "^case_daily_batch() {" scripts/cr/test-pr-check-offbox.sh || fail "daily-batch-not-there"
grep -q 'wb_row "LD1 ' scripts/cr/test-pr-check-prepublish.sh || fail "LD1-not-shown"
HIMMEL_TMP_ROOT="$case_dir" bash scripts/cr/test-pr-check-prepublish.sh --part left-out daily >"$case_dir/last-check.log" 2>&1 &
last_check=$!
suite="$(HIMMEL_TMP_ROOT="$case_dir" bash scripts/cr/test-pr-check-offbox.sh daily-batch 2>&1)"
sent=$?
wait "$last_check"
rc=$?

echo "what the machine runs: exit $sent"
grep -E '^(PASS|FAIL|SKIP) ' <<<"$suite" | cut -c 1-160
[ "$sent" = 0 ] || fail "client-cases-exit-$sent"
grep -q "^PASS daily-batch: " <<<"$suite" || fail daily-batch-not-shown
echo "the last check: exit $rc"
grep -E '^(ok|FAIL) - LD' "$case_dir/last-check.log" | cut -c 1-240
[ "$rc" = 0 ] || fail "last-check-rows-exit-$rc"
for row in LD1 LD2 LD3 LD4 LD5 LD6 LD7; do
    grep -q "^ok - $row " "$case_dir/last-check.log" || fail "$row-not-shown"
done

echo "EVIDENCE-CLAIM holds"
