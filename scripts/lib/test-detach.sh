#!/usr/bin/env bash
# test-detach.sh — regression test for scripts/lib/detach.sh.
#
# Usage: bash scripts/lib/test-detach.sh
#
# Guards the two properties detach_run must hold so a SessionEnd hook never
# overruns its budget (the recurring "Hook cancelled"):
#   1. detach_run RETURNS IMMEDIATELY — independent of how long the child runs.
#      The bug: without setsid the old ( cmd & ) double-fork let
#      the shell INTERMITTENTLY wait for the backgrounded child at exit, so a
#      slow child blocked the caller. `disown` removes the job from the shell's
#      table so neither the call nor the caller's exit waits for it.
#   2. The child STILL RUNS to completion after the caller returns (detach must
#      not drop the work — the refresh/crystallization has to land).
#
# The caller-returns cases assert ORDERING, not a wall-clock bound:
# the child is held on a release file the test only creates AFTER the caller has
# come back, so "the caller did not wait" reads as "the child's completion marker
# is still absent on return". A blocking detach never sees the release, so the
# child times out and writes its marker BEFORE the caller returns — the case
# fails the same on an idle or a loaded host.
#
# Exit: 0 = all pass, 1 = at least one failed.
set -uo pipefail

LIB_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=/dev/null
. "$LIB_DIR/detach.sh"

PASSED=0
FAILED=0
pass() { echo "PASS $1"; PASSED=$((PASSED + 1)); }
fail() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

HOLD_TICKS=300
HELD="i=0; while [ ! -e \"\$1\" ] && [ \"\$i\" -lt $HOLD_TICKS ]; do sleep 0.1; i=\$((i + 1)); done; : > \"\$2\""
MARKER="$TMP/child-done"
RELEASE="$TMP/release"

detach_run sh -c "$HELD" held "$RELEASE" "$MARKER"
if [ ! -e "$MARKER" ]; then
    pass "detach_run returned while the held child was still running"
else
    fail "detach_run waited for the child to complete"
fi
: > "$RELEASE"

i=0
while [ ! -e "$MARKER" ] && [ "$i" -lt 60 ]; do sleep 0.2; i=$((i + 1)); done
if [ -e "$MARKER" ]; then
    pass "detached child ran to completion (marker landed)"
else
    fail "detached child never completed (work dropped)"
fi

MARKER3="$TMP/exit-child-done"
RELEASE3="$TMP/exit-release"
DETACH_NO_SETSID=1 HELD="$HELD" bash -c ". '$LIB_DIR/detach.sh'; detach_run sh -c \"\$HELD\" held '$RELEASE3' '$MARKER3'"
if [ ! -e "$MARKER3" ]; then
    pass "caller shell exited while the held child was still running"
else
    fail "caller shell waited for the child at exit"
fi
: > "$RELEASE3"
i=0
while [ ! -e "$MARKER3" ] && [ "$i" -lt 60 ]; do sleep 0.2; i=$((i + 1)); done
if [ -e "$MARKER3" ]; then
    pass "no-setsid fallback: child still completed after the caller exited"
else
    fail "no-setsid fallback: child never completed (disown dropped the work)"
fi

MARKER4="$TMP/inline-done"
(export HIMMEL_DETACH_INLINE=1; detach_run sh -c ": > '$MARKER4'")
if [ -e "$MARKER4" ]; then
    pass "HIMMEL_DETACH_INLINE=1 runs the work inline (nothing escapes the Stop worker)"
else
    fail "HIMMEL_DETACH_INLINE=1 still detached — queued work escapes the concurrency bound"
fi

QDIR="$TMP/queue"
(export HIMMEL_STOP_QUEUE_DIR="$QDIR"; detach_queued detach-suite-case5 sh -c ':')
if grep -q '"ev":"enqueued"' "$QDIR/queue.jsonl" 2>/dev/null; then
    pass "detach_queued left a durable queue entry"
else
    fail "detach_queued wrote no queue entry (fell back to a detached tree?)"
fi

MARKER6="$TMP/fallback-done"
(export HIMMEL_STOP_QUEUE_OFF=1; detach_queued detach-suite-case6 sh -c ": > '$MARKER6'")
i=0
while [ ! -e "$MARKER6" ] && [ "$i" -lt 60 ]; do sleep 0.2; i=$((i + 1)); done
if [ -e "$MARKER6" ]; then
    pass "HIMMEL_STOP_QUEUE_OFF=1 falls back to detach_run (work still lands)"
else
    fail "HIMMEL_STOP_QUEUE_OFF=1 dropped the work instead of falling back"
fi

echo "---"
echo "PASSED=$PASSED FAILED=$FAILED"
[ "$FAILED" = 0 ]
