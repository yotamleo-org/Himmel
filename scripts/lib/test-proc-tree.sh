#!/usr/bin/env bash
# shellcheck disable=SC2218  # T11 below re-defines proc_tree_process_identity_matches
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

started() {
    local i=0
    until [[ "$(ps -ww -o command= -p "$livepid")" == "$1"* ]] || [ "$i" -ge 50 ]; do sleep 0.1; i=$((i + 1)); done
}
sleep 60 & livepid=$!
started 'sleep 60'

recorded=$(TZ=Asia/Jerusalem proc_tree_process_identity "$livepid")
check "T12 identity: ps probe recorded a nonempty identity (not a vacuous pass)" "$([ -n "$recorded" ] && echo 1 || echo 0)" "1"
rc=0; TZ=UTC proc_tree_liveness_matches "$livepid" "$recorded" || rc=$?
check "T12 identity: TZ mismatch (recorded JLM, judged UTC) still matches live pid -> rc 0" "$rc" "0"
kill "$livepid" 2>/dev/null

long_arg=$(printf 'A%.0s' $(seq 1 200))
bash -c 'while :; do sleep 5; done' "$long_arg" & livepid=$!
started 'bash -c'
recorded=$(COLUMNS=20 proc_tree_process_identity "$livepid")
check "T13 identity: ps probe recorded a nonempty identity (not a vacuous pass)" "$([ -n "$recorded" ] && echo 1 || echo 0)" "1"
rc=0; COLUMNS=200 proc_tree_liveness_matches "$livepid" "$recorded" || rc=$?
check "T13 identity: COLUMNS mismatch (recorded 20, judged 200) still matches live pid -> rc 0" "$rc" "0"

kill "$livepid" 2>/dev/null

# shellcheck source=prim.sh
. "$HERE/prim.sh" || exit 1
once=$(tmpdir) || exit 1
# shellcheck disable=SC2317,SC2329  # called by proc_tree_group_members
ps() {
    rmdir "$once" 2>/dev/null && return 143
    echo ' 4243  4242 S'
}
check "T14 group_members: a ps that was stopped is asked once more" "$(proc_tree_group_members 4242)" "4243"
unset -f ps
check "T14b group_members: nothing on stderr" "$(proc_tree_group_members 4242 2>&1 >/dev/null)" ""
rc=0; proc_tree_group_alive 2147483647 || rc=$?
check "T14 group_alive: a group without a process is gone" "$rc" "1"
check "T14 group_members: nothing is printed on stderr" "$(proc_tree_group_members "$$" 2>&1 >/dev/null)" ""

said=$(env LC_ALL=xx_NONE bash -s -- "$HERE/proc-tree.sh" 2>&1 <<'SH'
. "$1"
id=$(proc_tree_process_identity "$$")
echo "identity ${id%%:*}"
proc_tree_process_alive 2147483647
echo "gone: rc $?"
( readonly LC_ALL=C; proc_tree_process_alive 2147483647; echo "gone in a fixed language: rc $?" )
ps() { echo "own ps, language $LC_ALL, zone $TZ, columns ${COLUMNS:-none}"; }
COLUMNS=80
proc_tree_process_identity "$$"
readonly TZ=Asia/Tokyo
proc_tree_process_identity "$$"
echo "fixed zone: rc $?"
SH
)
check "T15 with a missing language a process is found" "$(grep '^identity' <<< "$said")" "identity posix"
check "T15 a ps function of the caller is asked" "$(grep '^posix' <<< "$said")" "posix:own ps, language C, zone UTC, columns none"
check "T15 a caller with a fixed time zone gets no identity" "$(grep '^fixed' <<< "$said")" "fixed zone: rc 1"
check "T15 with a missing language a process that is gone reads as gone" "$(grep '^gone:' <<< "$said")" "gone: rc 1"
check "T15 a process that is gone reads as gone when the language is fixed" "$(grep '^gone in' <<< "$said")" "gone in a fixed language: rc 1"
check "T15 neither function switches the language of bash itself" "$(grep -c 'proc-tree.sh: .*setlocale' <<< "$said")" "0"

if [ "$fails" -eq 0 ]; then
    echo "ALL PASS"
else
    echo "$fails FAILED"
    exit 1
fi
