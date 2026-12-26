#!/usr/bin/env bash
# evidence: A thread that waits for a person, such as a sign-in, gets no message; lost-runs.sh lists it, and with --wake its chief (the open parent thread, or the thread given as --chief-thread for a thread without a parent) gets one message about that wait and no second one; a chief that waits for a person itself is told at a later run, and the record of sent messages has a limit.
# verify: feature
# mutate: scripts/t3/lost-runs.sh::chief = chief_of(t3, thread, options) if wait else None
# not-shown: A real T3 and the turn that follows a message (https://github.com/pingdotgg/t3code is not run); the suite puts a stand-in in place of scripts/t3/t3-send.sh that records each call and message.
# not-shown: Running the script on a timer (https://www.freedesktop.org/software/systemd/man/latest/systemd.timer.html); nothing is switched on by this change.
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

[ -f scripts/t3/lost-runs.sh ] || fail "no script that finds lost runs"
command -v python3 >/dev/null 2>&1 || { echo "setup: no python3"; exit 2; }
said="$(bash scripts/t3/lost-runs.sh --chief-thread 'not a thread' 2>&1)"
[ "$?" -eq 2 ] || fail "lost-runs.sh does not end with status 2 for a wrong --chief-thread"
case "$said" in *'--chief-thread is not a thread id'*) ;; *) fail "lost-runs.sh takes no chief who could be told" ;; esac
if ! out="$(bash scripts/t3/test-lost-runs.sh 2>&1)"; then
  fail "these checks of test-lost-runs.sh do not hold: $(printf '%s\n' "$out" | sed -n 's/^FAIL - \([^:]*\):.*/\1/p' | tr '\n' ';')"
fi
for row in "one look sends the chief one message" "the same wait is not told again"; do
  case "$out" in *"ok - $row"*) ;; *) fail "test-lost-runs.sh has no check: $row" ;; esac
done
echo "EVIDENCE-CLAIM holds"
