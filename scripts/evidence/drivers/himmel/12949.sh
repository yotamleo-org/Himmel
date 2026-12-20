#!/usr/bin/env bash
# evidence: The chief waiter blocks on inotifywait when it exists and wakes on an inbox line within 5 s while a 30 s sample is in flight; a watch row the live poller covers is not read over REST while a merged or closed one still wakes; t3-send.sh caps its first thread lookup and its send at 20 s by default with or without GNU timeout; thread-list.sh reads worktree paths in one database query.
# not-shown: a live inotifywait (https://man7.org/linux/man-pages/man1/inotifywait.1.html) on the station, which the suite stands in; a live T3 server
# verify: fix
# mutate: scripts/t3/t3-send.sh:57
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
echo "3. t3-send suite: exit $rc, $(printf '%s\n' "$out" | grep -c '^ok   C[1-5] ') cap rows ok"
[ "$rc" -eq 0 ] || fail "the t3-send suite exited $rc"
for row in \
    'C1 T3_SEND_TIMEOUT=unset caps the send at 20s' \
    'C2 with no GNU timeout a stuck send is still capped, exit 1' \
    'C5 capbin: a stuck thread lookup is capped, exit 1' \
    'C5 nobin: a stuck thread lookup is capped, exit 1'; do
    printf '%s\n' "$out" | grep -qxF "ok   $row" || fail "no pass marker: $row"
done

out="$(bash scripts/handover/chief-kit/test-chief-wait-cp-events.sh 2>&1)"
rc=$?
echo "4. cp-events suite: exit $rc, $(printf '%s\n' "$out" | grep -c '^FAIL') fail"
[ "$rc" -eq 0 ] || fail "the cp-events suite exited $rc"
for row in \
    '(skip) a covered row on an active inbox makes no gh call' \
    "(gone) a merged watched PR out of the live poller's open set still wakes" \
    "(gone) a closed watched PR out of the live poller's open set still wakes"; do
    printf '%s\n' "$out" | grep -qxF "PASS: $row" || fail "no pass marker: $row"
done

echo "EVIDENCE-CLAIM holds"
