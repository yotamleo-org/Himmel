#!/usr/bin/env bash
# evidence: The chief waiter blocks on inotifywait when it exists, wakes on an inbox line within 5 s while a 30 s sample is in flight, skips the REST pr-watch poll of an uncovered row by default while the station poller is live and active (CHIEF_WAIT_PR_WATCH_REST=1 restores it), t3-send.sh caps one thread send at 20 s by default with or without GNU timeout, and thread-list.sh reads worktree paths in one database query instead of a serial thread show per thread.
# not-shown: a live inotifywait on the station (the suite stands one in); a live T3 server for thread-list.sh (https://man7.org/linux/man-pages/man1/inotifywait.1.html)
# verify: fix
# mutate:scripts/handover/chief-kit/chief-wait.sh:3784
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"

out="$(bash scripts/handover/chief-kit/test-chief-wait-inotify.sh 2>&1)"
rc=$?
echo "1. inotify suite: exit $rc, $(printf '%s\n' "$out" | grep -c '^PASS') pass, $(printf '%s\n' "$out" | grep -c '^FAIL') fail"
[ "$rc" -eq 0 ] || fail "the inotify suite exited $rc"
for row in \
    '(inotify) the idle nap runs inotifywait on the inbox' \
    '(sample) an inbox line wakes the waiter while a 30 s sample is in flight' \
    '(sample) a second waiter on the same inbox is woken the same way' \
    '(race) a line written after the loop-top peek and before the nap wakes at once' \
    '(duty) an inbox line during the duty sweep does not abort it' \
    '(rest) by default an uncovered row on an active poller makes no gh call' \
    '(rest) CHIEF_WAIT_PR_WATCH_REST=1 still polls an uncovered row' \
    '(rest) CHIEF_WAIT_PR_WATCH_REST=0 on an active poller makes no gh call'; do
    printf '%s\n' "$out" | grep -qxF "PASS: $row" || fail "no pass marker: $row"
done

out="$(bash scripts/t3/test-thread-list.sh 2>&1)"
rc=$?
echo "2. thread-list suite: exit $rc, $(printf '%s\n' "$out" | grep -c '^ok   W1') W1 rows ok"
[ "$rc" -eq 0 ] || fail "the thread-list suite exited $rc"
printf '%s\n' "$out" | grep -qxF 'ok   W1 thread show runs only for the thread the database lacks' || fail "no pass marker: W1 thread show"

out="$(bash scripts/t3/test-t3-send.sh 2>&1)"
rc=$?
echo "3. t3-send suite: exit $rc, $(printf '%s\n' "$out" | grep -c '^ok   C[1-4] ') cap rows ok"
[ "$rc" -eq 0 ] || fail "the t3-send suite exited $rc"
for row in \
    'C1 T3_SEND_TIMEOUT=unset caps the send at 20s' \
    'C2 with no GNU timeout a stuck send is still capped, exit 1'; do
    printf '%s\n' "$out" | grep -qxF "ok   $row" || fail "no pass marker: $row"
done

echo "EVIDENCE-CLAIM holds"
