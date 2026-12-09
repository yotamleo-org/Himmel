#!/usr/bin/env bash
# Promise: a worker that runs merge-on-green in the foreground gets at most 15 lines back, naming the run log that holds the whole transcript, and a refusal still names its failing checks and its reason.
# selector: tree-scan
# shellcheck disable=SC2016,SC2034  # fixture scripts are written literally; MOG_LIB_ONLY and MOG_SETUP_SHA are read by the sourced harness
set -uo pipefail
MOG_LIB_ONLY=1
# shellcheck source=scripts/handover/test-merge-on-green.sh
. "$(dirname "${BASH_SOURCE[0]}")/test-merge-on-green.sh"
export ARMAUTOMERGE=1
unset MERGE_ON_GREEN_FULL_OUTPUT _MOG_CHILD

SM_OUT="$MOG_SUITE_TMP/summary.out"
SM_NOISE=$(i=0; while [ "$i" -lt 40 ]; do printf '  watch: tick %s\n' "$i"; i=$((i + 1)); done)
SM_FAILED='check-ci: checks FAILED — required check(s) failed: unit-linux, lint-docs'

sm_lines() { { cat "$SM_OUT" 2>/dev/null; printf '%s\n' "$LAST_ERR"; } | grep -c .; }
sm_log() { sed -n 's/^merge-on-green: full log: //p' "$SM_OUT" | head -n 1; }
sm_log_err() { printf '%s\n' "$LAST_ERR" | sed -n 's/^merge-on-green: full log: //p' | head -n 1; }

: > "$SM_OUT"
STUB_SHA="feedface99" STUB_NWO="acme/private-repo" STUB_CI_OUT="$SM_NOISE" MOG_STDOUT="$SM_OUT" \
    run_mog 0 "summary: merged run"
n=$(sm_lines)
if [ "$n" -le 15 ]; then pass; else fail "summary: merged run printed $n lines, bound is 15"; fi
runlog=$(sm_log)
if [ -n "$runlog" ] && [ -s "$runlog" ]; then pass; else fail "summary: merged run names no readable run log ('$runlog')"; fi
case "$runlog" in "$LAST_TMP"/*merge-on-green-runs/run-*.log) pass ;; *) fail "summary: run log '$runlog' is not beside the audit log under $LAST_TMP" ;; esac
if grep -q 'merged PR #77 @ feedface99' "$SM_OUT"; then pass; else fail "summary: merged run lost the merged line: $(cat "$SM_OUT")"; fi
if grep -q 'watch: tick 39' "$runlog" 2>/dev/null && grep -q ' merge-on-green MERGED ' "$runlog" 2>/dev/null; then pass; else fail "summary: run log lacks the full transcript"; fi
if grep -q 'watch: tick' "$SM_OUT"; then fail "summary: merged run leaked the gate noise to the terminal"; else pass; fi

: > "$SM_OUT"
STUB_CI_RC=1 STUB_CI_OUT="$SM_FAILED"$'\n'"$SM_NOISE" MOG_STDOUT="$SM_OUT" run_mog 14 "summary: refused run"
n=$(sm_lines)
if [ "$n" -le 15 ]; then pass; else fail "summary: refused run printed $n lines, bound is 15"; fi
assert_err_has "summary: refusal keeps the failing check names" "unit-linux, lint-docs"
assert_err_has "summary: refusal keeps its exit code" "merge-on-green: exit 14"
assert_err_has "summary: refusal keeps its reason" "check-ci"
runlog=$(sm_log_err)
if [ -n "$runlog" ] && [ -s "$runlog" ]; then pass; else fail "summary: refused run names no readable run log ('$runlog')"; fi
if grep -q 'watch: tick' <<< "$LAST_ERR"; then fail "summary: refused run leaked the gate noise to the terminal"; else pass; fi

SM_JOBS=$(i=1; while [ "$i" -le 20 ]; do printf "check-ci: failed job 'job-%s'\n" "$i"; i=$((i + 1)); done)
: > "$SM_OUT"
STUB_CI_RC=1 STUB_CI_OUT="$SM_JOBS" MOG_STDOUT="$SM_OUT" run_mog 14 "summary: refused run, many failing jobs"
n=$(sm_lines)
if [ "$n" -le 15 ]; then pass; else fail "summary: many-failures run printed $n lines, bound is 15"; fi
assert_err_has "summary: the first failing job name survives the line cap" "failed job 'job-1'"
assert_err_has "summary: the refusal reason survives the line cap" "merge-on-green: exit 14"

: > "$SM_OUT"
MERGE_ON_GREEN_FULL_OUTPUT=1 STUB_SHA="feedface99" STUB_NWO="acme/private-repo" STUB_CI_OUT="$SM_NOISE" MOG_STDOUT="$SM_OUT" \
    run_mog 0 "summary: full-output switch"
assert_err_has "summary: MERGE_ON_GREEN_FULL_OUTPUT=1 keeps the transcript on the terminal" "watch: tick 39"
if grep -q 'merge-on-green: full log:' "$SM_OUT"; then fail "summary: full-output run still printed a summary"; else pass; fi

SM_MUT=$(mktemp "${MOG_SUITE_TMP:?}/mog-summary-mutant.XXXXXX") || { echo "FAIL: mktemp failed" >&2; exit 1; }
sed 's/^_mog_wrap=1$/_mog_wrap=0/' "$MOG" > "$SM_MUT"
if cmp -s "$MOG" "$SM_MUT"; then
    fail "summary RED setup: the mutant is identical to the script (the wrapper's '_mog_wrap=1' line moved)"
else
    : > "$SM_OUT"
    MOG_SRC="$SM_MUT" STUB_SHA="feedface99" STUB_NWO="acme/private-repo" STUB_CI_OUT="$SM_NOISE" MOG_STDOUT="$SM_OUT" \
        run_mog 0 "summary RED: merged run without the wrapper"
    n=$(sm_lines)
    if [ "$n" -gt 15 ] && ! grep -q 'full log:' "$SM_OUT"; then pass; else fail "summary RED: the unwrapped run printed $n lines / named a log; the bound would not have caught it"; fi
    : > "$SM_OUT"
    MOG_SRC="$SM_MUT" STUB_CI_RC=1 STUB_CI_OUT="$SM_FAILED"$'\n'"$SM_NOISE" MOG_STDOUT="$SM_OUT" \
        run_mog 14 "summary RED: refused run without the wrapper"
    n=$(sm_lines)
    if [ "$n" -gt 15 ]; then pass; else fail "summary RED: the unwrapped refusal printed $n lines; the bound would not have caught it"; fi
fi
rm -f "$SM_MUT"

echo
echo "merge-on-green summary: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
