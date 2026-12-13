#!/usr/bin/env bash
# evidence: the keep floor is pinned: with S0 landed, the three slice-tagged cases report XFAIL with today's outcome, and an OVERDUE case fails the suite
# not-shown: the group 2 trust-floor suites, which CI runs, and the live probe P1, quoted in the PR body
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
[ -f scripts/lanes/test-keep-floor.sh ] || fail "the keep-floor suite is missing"
[ -f scripts/lanes/test-keep-floor-xfail.sh ] || fail "the xfail self-test is missing"
[ "$(cat scripts/lanes/keep-floor-slice)" = "S0" ] || fail "the slice file does not list exactly S0"
echo "slice file lists exactly S0"

out="$(bash scripts/lanes/test-keep-floor-xfail.sh 2>&1)"
rc=$?
summary="$(printf '%s\n' "$out" | grep '^keep-floor-xfail:')"
echo "self-test: $summary"
[ "$rc" -eq 0 ] || { printf '%s\n' "$out" | grep '^FAIL '; fail "the xfail self-test exited $rc"; }
printf '%s\n' "$out" | grep -q '^ok   S0 landed: exactly 3 XFAIL lines' || fail "S0 did not show exactly three XFAIL cases"
echo "S0 landed: exactly three XFAIL cases"
printf '%s\n' "$out" | grep -q '^ok   the suite fails once S3 is landed and its cases still fail' || fail "an OVERDUE case did not fail the suite"
echo "an OVERDUE case fails the suite"
echo "EVIDENCE-CLAIM holds"
exit 0
