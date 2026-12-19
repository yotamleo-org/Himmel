#!/usr/bin/env bash
# evidence: The chief waiter blocks on inotifywait when it exists, wakes on an inbox line within 5 s while a 30 s sample is in flight, retires the REST pr-watch poll for an uncovered row only on CHIEF_WAIT_PR_WATCH_REST=0, and thread-list.sh reads worktree paths in one database query instead of a serial thread show per thread.
# not-shown: a live inotifywait on the station (the suite stands one in); a live T3 server for thread-list.sh
# mutate: scripts/handover/chief-kit/chief-wait.sh:1060
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"

echo "1. bash scripts/handover/chief-kit/test-chief-wait-inotify.sh"
out="$(bash scripts/handover/chief-kit/test-chief-wait-inotify.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(PASS|FAIL)'
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "the inotify suite exited $rc"
for row in \
    '(inotify) the idle nap runs inotifywait on the inbox' \
    '(sample) an inbox line wakes the waiter while a 30 s sample is in flight' \
    '(rest) CHIEF_WAIT_PR_WATCH_REST=0 on an active poller makes no gh call'; do
    printf '%s\n' "$out" | grep -qxF "PASS: $row" || fail "no pass marker: $row"
done

echo "2. bash scripts/t3/test-thread-list.sh"
out="$(bash scripts/t3/test-thread-list.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(ok   W1|FAIL)'
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "the thread-list suite exited $rc"
printf '%s\n' "$out" | grep -qxF 'ok   W1 thread show runs only for the thread the database lacks' || fail "no pass marker: W1 thread show"

echo "EVIDENCE-CLAIM holds"
