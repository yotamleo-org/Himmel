#!/usr/bin/env bash
# Unit tests for the tri-state contract of proc_tree_process_alive and
# proc_tree_process_identity_matches in scripts/lib/proc-tree.sh.
#
# THE BUG: proc_tree_process_alive used a bare `kill -0 2>/dev/null`, which
# collapses "confirmed gone" and "the probe was refused/unavailable" into the
# same nonzero rc, which proc_tree_process_identity_matches then laundered into a
# CONFIRMED mismatch/exit (rc 1) even when the probe had told it nothing.
# proc_tree_terminate trusts that rc 1 to send a KILL signal, so a refused
# probe could be misread as green light. The existing suite passed while this
# bug was live -- it stubs proc_tree_process_identity_matches wholesale, never
# reaching proc_tree_process_alive -- so every case below calls the REAL
# proc_tree_process_alive and the REAL proc_tree_process_identity_matches.
#
# T7 gets a genuine ESRCH from the real `kill` builtin against a pid that
# cannot exist. A genuine EPERM needs a foreign-owned live process, so T8
# instead shadows `kill` with a function, which bash resolves before the
# builtin for a bare `kill` call -- exactly how proc_tree_process_alive
# invokes it -- so the call still goes through the real
# proc_tree_process_alive, only the OS-level kill(2) underneath is faked.
# shellcheck disable=SC2218  # T11 below re-defines proc_tree_process_identity_matches
# (already sourced from proc-tree.sh, real at T4-T6b) as a stub to confirm
# delegation; shellcheck's whole-file scan misreads the earlier REAL calls as
# forward references to that later local redefinition.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
fails=0

check() {
    if [ "$2" = "$3" ]; then
        echo "ok - $1"
    else
        echo "FAIL - $1: got [$2] want [$3]"
        fails=$((fails + 1))
    fi
}

# shellcheck source=proc-tree.sh
# shellcheck disable=SC1091
. "$HERE/proc-tree.sh"

rc=0; proc_tree_process_alive 2147483647 || rc=$?
check "T7 posix arm: genuine ESRCH -> confirmed absent (1)" "$rc" "1"

# shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_process_alive's bare `kill -0` call.
kill() {
    echo "kill: ($1) - Operation not permitted" >&2
    return 1
}
rc=0; proc_tree_process_alive 4242 || rc=$?
check "T8 posix arm: simulated EPERM -> probe unavailable (2), NOT confirmed" "$rc" "2"

rc=0; proc_tree_process_identity_matches 4242 "some-identity" || rc=$?
check "T5 identity_matches: probe unavailable -> rc 2, NEVER confirmed (1)" "$rc" "2"
unset -f kill

rc=0; proc_tree_process_identity_matches 2147483647 "some-identity" || rc=$?
check "T4 identity_matches: confirmed absence -> rc 1" "$rc" "1"

# shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_process_identity_matches below.
proc_tree_process_identity() { printf 'stub-identity\n'; }
rc=0; proc_tree_process_identity_matches $$ "stub-identity" || rc=$?
check "T6 identity_matches: alive + identity match -> rc 0" "$rc" "0"
rc=0; proc_tree_process_identity_matches $$ "other-identity" || rc=$?
check "T6b identity_matches: alive + identity mismatch -> rc 1" "$rc" "1"
unset -f proc_tree_process_identity

rc=0; proc_tree_liveness_matches 2147483647 "" || rc=$?
check "T9 liveness_matches: empty identity + confirmed-gone pid -> rc 1" "$rc" "1"

rc=0; proc_tree_liveness_matches $$ "" || rc=$?
check "T10 liveness_matches: empty identity + live pid -> rc 0 (own-process not refused)" "$rc" "0"

# shellcheck disable=SC2317,SC2329  # invoked indirectly by proc_tree_liveness_matches below.
proc_tree_process_identity_matches() { return 1; }
rc=0; proc_tree_liveness_matches 4242 "some-identity" || rc=$?
check "T11 liveness_matches: non-empty identity delegates to identity_matches (rc 1 propagated)" "$rc" "1"
unset -f proc_tree_process_identity_matches

# shellcheck source=proc-tree.sh
# shellcheck disable=SC1091
. "$HERE/proc-tree.sh"

sleep 60 & livepid=$!

recorded=$(TZ=Asia/Jerusalem proc_tree_process_identity "$livepid")
check "T12 identity: ps probe recorded a nonempty identity (not a vacuous pass)" "$([ -n "$recorded" ] && echo 1 || echo 0)" "1"
rc=0; TZ=UTC proc_tree_liveness_matches "$livepid" "$recorded" || rc=$?
check "T12 identity: TZ mismatch (recorded JLM, judged UTC) still matches live pid -> rc 0" "$rc" "0"
kill "$livepid" 2>/dev/null

long_arg=$(printf 'A%.0s' $(seq 1 200))
bash -c 'while :; do sleep 5; done' "$long_arg" & livepid=$!
recorded=$(COLUMNS=20 proc_tree_process_identity "$livepid")
check "T13 identity: ps probe recorded a nonempty identity (not a vacuous pass)" "$([ -n "$recorded" ] && echo 1 || echo 0)" "1"
rc=0; COLUMNS=200 proc_tree_liveness_matches "$livepid" "$recorded" || rc=$?
check "T13 identity: COLUMNS mismatch (recorded 20, judged 200) still matches live pid -> rc 0" "$rc" "0"

kill "$livepid" 2>/dev/null

if [ "$fails" -eq 0 ]; then
    echo "ALL PASS"
else
    echo "$fails FAILED"
    exit 1
fi
