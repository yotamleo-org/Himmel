#!/usr/bin/env bash
# evidence: with the setting PREPUBLISH_LEFT_OUT on boat, pr-check-prepublish.sh check --tests github sends only the test that GitHub leaves out to Boat, certifies the change when that test is green there, and verify accepts the certificate; a red, skipped or cut test, no answer and a busy Boat give no certificate, and nothing starts on this computer instead; without the setting the change is refused as before; the program on the machine runs a daily test of main's own tier list with main's own runner, green as green and red as red; Google is never asked for a machine; a daily test of main's tier list is left to the daily job on GitHub, asked of no machine and named in the output, only when the change touches neither it nor its program, it did not fail here, and the whole list was not asked of a test machine.
# verify: feature
# mutate: scripts/cr/pr-check-prepublish.sh::daily_left "$tmp/open-suites" "$tmp/red"
# not-shown: a run on a real Boat sandbox and how long the left-out tests take there; the pull request names those runs (https://github.com/yotamleo-org/Himmel)
# not-shown: the hours and starts of Boat's plan, a start that costs money, the never-to-Boat list, a fenced path and a damaged answer, which scripts/cr/test-pr-check-offbox.sh covers (https://github.com/yotamleo-org/Himmel)
# not-shown: the operator's own setting on this computer (https://github.com/yotamleo-org/Himmel)
# not-shown: the daily job on GitHub itself and the line it gives the chief when it is red, which scripts/handover/chief-kit/test-tick-fields-late.sh covers (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

case_dir="$(mktemp -d "${TMPDIR:?}/ev-14216.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT

cases=(left-out-setting left-out-boat-only daily-batch)
for name in "${cases[@]}"; do
    grep -q "^case_${name//-/_}() {" scripts/cr/test-pr-check-offbox.sh || fail "$name-not-there"
done
HIMMEL_TMP_ROOT="$case_dir" bash scripts/cr/test-pr-check-prepublish.sh --part left-out > "$case_dir/last-check.log" 2>&1 &
last_check=$!
suite="$(HIMMEL_TMP_ROOT="$case_dir" bash scripts/cr/test-pr-check-offbox.sh "${cases[@]}" 2>&1)"
sent=$?
wait "$last_check"
rc=$?

echo "what is sent, and what the machine runs: exit $sent"
grep -E '^(PASS|FAIL|SKIP) ' <<<"$suite" | cut -c 1-160
[ "$sent" = 0 ] || fail "client-cases-exit-$sent"
for name in "${cases[@]}"; do
    grep -q "^PASS $name: " <<<"$suite" || fail "$name-not-shown"
done
echo "the last check with the setting: exit $rc"
grep -E '^(ok|FAIL) - L[DP]' "$case_dir/last-check.log" | cut -c 1-240
[ "$rc" = 0 ] || fail "last-check-rows-exit-$rc"
for row in LP1 LP2 LP3 LP4 LP5 LP6 LD1 LD2 LD3 LD4 LD5 LD6 LD7; do
    grep -q "^ok - $row " "$case_dir/last-check.log" || fail "$row-not-shown"
done

echo "EVIDENCE-CLAIM holds"
