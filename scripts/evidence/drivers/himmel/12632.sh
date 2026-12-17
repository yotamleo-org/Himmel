#!/usr/bin/env bash
# evidence: close-sweep.sh judges a live pid through the no-/proc path of the process helper, and does not count it gone when that lookup fails, even when signalling it is not permitted.
# not-shown: stock macOS itself (BSD ps and bash 3.2 are not exercised by this Linux run), the close records' proc_start written by session-pid.sh and close-wrapped-worker.sh on a Mac (they still read /proc), and the sibling suites of this macOS port that stay for the next slice
# verify: fix
set -o pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

root="${EVIDENCE_REPO:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)}"
sweep="$root/scripts/handover/chief-kit/close-sweep.sh"

unset CLAUDE_SESSIONS_PROC
export PROC_ROOT=/proc
. "$root/scripts/lib/proc-query.sh" || fail "cannot load proc-query.sh"
proc_has_procfs() { return 1; }
eval "$(sed -n -e '/^proc_start_time() /p' -e '/^pid_gone() {/,/^}/p' "$sweep")"
[ "$(type -t pid_gone)" = function ] || fail "cannot read pid_gone from close-sweep.sh"

sleep 30 & live=$!
trap 'kill "$live" 2>/dev/null' EXIT
want="$(proc_start "$live")" || fail "the helper cannot read a live pid"

! pid_gone "$live" "$want" || fail "a live pid with its own start time is counted gone"
pid_gone "$live" "not-its-start" || fail "a reused pid is not counted gone"
ps() { return 1; }
! pid_gone "$live" "$want" || fail "a live pid is counted gone when the lookup fails"
sleep 0 & dead=$!; wait "$dead"
pid_gone "$dead" "$want" || fail "an absent pid is not counted gone when the lookup fails"
kill() { [ "$1" = -0 ] && [ "$2" = "$live" ] && { echo "kill: ($2) - $says" >&2; return "$rc"; }; command kill "$@"; }
says="Operation not permitted" rc=1
! pid_gone "$live" "$want" || fail "a live pid this user may not signal is counted gone"
says="No such process" rc=0
! pid_gone "$live" "$want" || fail "a live pid is counted gone though signalling it succeeded"
echo "EVIDENCE-CLAIM holds"
