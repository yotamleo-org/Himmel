#!/usr/bin/env bash
# evidence: A thread that waits for a person, such as a sign-in, gets no message; lost-runs.sh lists it, and with --wake its chief (the open parent thread, or the thread given as --chief-thread for a thread without a parent) gets one message about that wait and no second one; a chief that waits for a person itself is told at a later run, and the record of sent messages has a limit.
# verify: feature
# mutate: scripts/t3/lost-runs.sh::chief = chief_of(t3, thread, options) if wait else None
# not-shown: A real T3 and the turn that follows a message (https://github.com/pingdotgg/t3code is not run); the suite's stand-in for its command line answers t3-send.sh and counts.
# not-shown: Running the script on a timer (https://www.freedesktop.org/software/systemd/man/latest/systemd.timer.html); nothing is switched on by this change.
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

[ -f scripts/t3/lost-runs.sh ] || fail "no script that finds lost runs"
command -v python3 >/dev/null 2>&1 || { echo "setup: no python3"; exit 2; }
bash scripts/t3/test-lost-runs.sh 2>&1 || fail "a check of test-lost-runs.sh does not hold"
echo "EVIDENCE-CLAIM holds"
