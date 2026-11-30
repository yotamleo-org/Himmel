#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
JDS="$HERE/judge-dir.sh"
BASE="${HIMMEL_TMP_ROOT:-$HOME/himmel_tmp}"
mkdir -p "$BASE" || { echo "FATAL: cannot create $BASE"; exit 1; }
T="$(mktemp -d "$BASE/test-judge-dir.XXXXXX")" || { echo "FATAL: mktemp -d failed"; exit 1; }
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/sessions"
UID_NOW="$(id -u)"

fails=0
check() {
    if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got [$2] want [$3]"; fails=$((fails+1)); fi
}
jd() { env -u TMP_REAP_TMP_ROOT TMP_REAP_SESSIONS_DIR="$T/sessions" "$@"; }

legacy_before="$([ -e "/tmp/claude-$UID_NOW/j9801" ] && echo present || echo absent)"
d="$(jd HIMMEL_TMP_ROOT="$T/root" bash "$JDS" 9801 2>/dev/null)"; rc=$?
check "1. rc 0" "$rc" "0"
check "1. dir is under the disk temp root" "$d" "$T/root/claude-$UID_NOW/j9801"
check "1. holder written" "$([ -s "$d/.holder" ] && echo yes || echo no)" "yes"
check "1. this run made nothing under /tmp/claude-uid/j9801" "$([ -e "/tmp/claude-$UID_NOW/j9801" ] && echo present || echo absent)" "$legacy_before"

err="$(jd HIMMEL_TMP_ROOT=/dev/shm/jd-test bash "$JDS" 9802 2>&1 >"$T/refused.out")"; rc=$?
check "2. a tmpfs root is refused (rc non-zero)" "$([ "$rc" -ne 0 ] && echo yes || echo no)" "yes"
check "2. refusal prints nothing on stdout" "$(cat "$T/refused.out")" ""
check "2. refusal names the disk temp root" "$(printf '%s\n' "$err" | grep -q 'no disk temp root' && echo yes || echo no)" "yes"

d="$(jd HIMMEL_TMP_ROOT="$T/root" bash "$JDS" 9801 b 2>/dev/null)"
check "3. suffix keeps the naming" "$d" "$T/root/claude-$UID_NOW/j9801b"

d="$(TMP_REAP_TMP_ROOT="$T/ovr" TMP_REAP_SESSIONS_DIR="$T/sessions" bash "$JDS" 9803 2>/dev/null)"
check "4. TMP_REAP_TMP_ROOT override" "$d" "$T/ovr/claude-$UID_NOW/j9803"

if [ "$fails" = 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
