#!/usr/bin/env bash
# evidence: the keep floor is pinned: with the checked-in slice file (S0), the three slice-tagged cases report XFAIL with today's outcome, and an OVERDUE case fails the suite
# not-shown: the group 2 trust-floor suites, which CI runs, and the live probe P1, quoted in the PR body
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
[ -f scripts/lanes/test-keep-floor.sh ] || fail "the keep-floor suite is missing"
[ -f scripts/lanes/test-keep-floor-xfail.sh ] || fail "the xfail self-test is missing"

out="$(KEEP_FLOOR_GROUPS=tagged bash scripts/lanes/test-keep-floor.sh 2>&1)"
rc=$?
summary="$(printf '%s\n' "$out" | grep '^keep-floor:')"
echo "tagged group: $summary"
[ "$rc" -eq 0 ] || { printf '%s\n' "$out" | tail -n 5; fail "the tagged group exited $rc"; }
case "$summary" in *"(landed slices: S0 )") ;; *) fail "the checked-in slice file does not land exactly S0" ;; esac
[ "$(printf '%s\n' "$out" | grep -c '^XFAIL ')" -eq 3 ] || fail "the checked-in slice file did not give exactly three XFAIL cases"
echo "checked-in slice file: exactly three XFAIL cases"

out="$(bash scripts/lanes/test-keep-floor-xfail.sh 2>&1)"
rc=$?
summary="$(printf '%s\n' "$out" | grep '^keep-floor-xfail:')"
echo "self-test: $summary"
[ "$rc" -eq 0 ] || { printf '%s\n' "$out" | tail -n 5; fail "the xfail self-test exited $rc"; }
printf '%s\n' "$out" | grep -q '^ok   the suite fails once S3 is landed and its cases still fail' || fail "an OVERDUE case did not fail the suite"
echo "an OVERDUE case fails the suite"
echo "EVIDENCE-CLAIM holds"
exit 0
