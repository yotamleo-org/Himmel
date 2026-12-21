#!/usr/bin/env bash
# test-vm-lock.sh — hermetic coverage for vm-lock.sh: pure filesystem locking against a throwaway HIMMEL_VM_LOCK_DIR.
# Platform guard (linux-only): a bash test harness, no fake VBoxManage needed. Usage: bash scripts/vm/test-vm-lock.sh
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LOCKLIB="$REPO_ROOT/scripts/vm/vm-lock.sh"
[ -f "$LOCKLIB" ] || { echo "FAIL: $LOCKLIB not found" >&2; exit 1; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/test-vm-lock.XXXXXX") || exit 1
trap 'rm -rf "$WORK"' EXIT

FAILED=0
pass() { echo "PASS $1"; }
fail_case() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }

next_dir() {
    local d="$WORK/$1"
    mkdir -p "$d"
    printf '%s' "$d"
}

d=$(next_dir t1)
out=$(HIMMEL_VM_LOCK_DIR="$d" bash -c '. "'"$LOCKLIB"'"; vm_lock_acquire_waiting x; echo rc=$?; vm_lock_release x')
if grep -q '^rc=0$' <<< "$out"; then
    pass "T1 basic acquire/release round-trip"
else
    fail_case "T1 — $out"
fi

d=$(next_dir t2)
out=$(HIMMEL_VM_LOCK_DIR="$d" bash -c '
. "'"$LOCKLIB"'"
vm_lock_acquire_waiting x >/dev/null; echo first=$?
vm_lock_acquire_waiting x >/dev/null; echo second=$?
vm_lock_release x
')
if grep -q '^first=0$' <<< "$out" && grep -q '^second=0$' <<< "$out"; then
    pass "T2 re-entrancy: the holder can re-acquire its own lock"
else
    fail_case "T2 — $out"
fi

d=$(next_dir t3)
(
    HIMMEL_VM_LOCK_DIR="$d" bash -c '. "'"$LOCKLIB"'"; vm_lock_acquire_waiting x >/dev/null; sleep 3; vm_lock_release x'
) &
holder_pid=$!
sleep 0.5
out=$(HIMMEL_VM_LOCK_DIR="$d" bash -c '. "'"$LOCKLIB"'"; vm_lock_acquire_waiting x; echo rc=$?' 2>&1)
kill "$holder_pid" 2>/dev/null; wait "$holder_pid" 2>/dev/null || true
if grep -q '^rc=2$' <<< "$out" && grep -q "REFUSED: another run holds" <<< "$out"; then
    pass "T3 no-wait refuses instantly (rc=2) when another process holds the lock"
else
    fail_case "T3 — $out"
fi

d=$(next_dir t4)
(
    HIMMEL_VM_LOCK_DIR="$d" bash -c '. "'"$LOCKLIB"'"; vm_lock_acquire_waiting x >/dev/null; sleep 3; vm_lock_release x'
) &
holder_pid=$!
sleep 0.5
out=$(HIMMEL_VM_LOCK_DIR="$d" HIMMEL_VM_LOCK_WAIT=10 HIMMEL_VM_LOCK_WAIT_INTERVAL=1 \
    bash -c '. "'"$LOCKLIB"'"; vm_lock_acquire_waiting x; echo rc=$?; vm_lock_release x' 2>&1)
wait "$holder_pid" 2>/dev/null || true
if grep -q '^rc=0$' <<< "$out" && grep -q '^ACQUIRED: got the vm-lock' <<< "$out"; then
    pass "T4 a waiting caller acquires once the holder releases, and says so"
else
    fail_case "T4 — $out"
fi

d=$(next_dir t4b)
(
    HIMMEL_VM_LOCK_DIR="$d" bash -c '. "'"$LOCKLIB"'"; vm_lock_acquire_waiting x >/dev/null; sleep 4; vm_lock_release x'
) &
holder_pid=$!
sleep 0.5
HIMMEL_VM_LOCK_DIR="$d" HIMMEL_VM_LOCK_WAIT=90 \
    bash -c '. "'"$LOCKLIB"'"; echo stale=$HIMMEL_VM_QUEUE_STALE_AFTER; vm_lock_acquire_waiting x; echo rc=$?; vm_lock_release x' > "$d/out" 2>&1 &
waiter_pid=$!
sleep 1.5
seen1=$(grep -h '^seen=' "$d"/himmel-vm-lock-x*/[0-9]*/owner 2>/dev/null)
sleep 1.5
seen2=$(grep -h '^seen=' "$d"/himmel-vm-lock-x*/[0-9]*/owner 2>/dev/null)
t4b_start=$(date +%s)
wait "$holder_pid" 2>/dev/null || true
wait "$waiter_pid" 2>/dev/null || true
t4b_elapsed=$(( $(date +%s) - t4b_start ))
out=$(cat "$d/out")
if grep -q '^rc=0$' <<< "$out" && [ "$t4b_elapsed" -lt 5 ]; then
    pass "T4b on the default interval a freed lock is taken at once (${t4b_elapsed}s)"
else
    fail_case "T4b — ${t4b_elapsed}s: $out"
fi
if grep -q '^stale=180$' <<< "$out" && [ "$(grep -c '^WAITING:' <<< "$out")" -eq 1 ]; then
    pass "T4c fast retries keep queue staleness at 180s and one WAITING line per 60s"
else
    fail_case "T4c — $out"
fi
if [ -n "$seen1" ] && [ "$seen1" = "$seen2" ]; then
    pass "T4d the queue ticket is not rewritten on every fast retry"
else
    fail_case "T4d — seen '$seen1' then '$seen2'"
fi

d=$(next_dir t5)
(
    HIMMEL_VM_LOCK_DIR="$d" bash -c '. "'"$LOCKLIB"'"; vm_lock_acquire_waiting x >/dev/null; sleep 6; vm_lock_release x'
) &
holder_pid=$!
sleep 0.5
out=$(HIMMEL_VM_LOCK_DIR="$d" HIMMEL_VM_LOCK_WAIT=2 HIMMEL_VM_LOCK_WAIT_INTERVAL=1 \
    bash -c '. "'"$LOCKLIB"'"; vm_lock_acquire_waiting x; echo rc=$?' 2>&1)
kill "$holder_pid" 2>/dev/null; wait "$holder_pid" 2>/dev/null || true
if grep -q '^rc=5$' <<< "$out" \
   && grep -q '^GAVE UP: waited' <<< "$out" \
   && grep -qE "^VM-LOCK-WAIT EXPIRED after [0-9]+s — vm-lock 'x' NOT acquired$" <<< "$out"; then
    pass "T5 GAVE UP + the literal VM-LOCK-WAIT EXPIRED marker + exit 5 when the wait budget runs out"
else
    fail_case "T5 — $out"
fi

d=$(next_dir t6)
out=$(HIMMEL_VM_LOCK_DIR="$d" HIMMEL_VM_LOCK=0 bash -c '. "'"$LOCKLIB"'"; vm_lock_acquire_waiting x; echo rc=$?')
if grep -q '^rc=0$' <<< "$out" && [ ! -e "$d/himmel-vm-lock-x" ]; then
    pass "T6 HIMMEL_VM_LOCK=0 disables the lock entirely (no lock dir ever created)"
else
    fail_case "T6 — $out"
fi

d=$(next_dir t7)
mkdir -p "$d/himmel-vm-lock-x"
printf 'pid=99999999\nhost=%s\nstarted=%s\n' "$(hostname 2>/dev/null || echo h)" "$(( $(date +%s) - 999999 ))" \
    > "$d/himmel-vm-lock-x/owner"
out=$(HIMMEL_VM_LOCK_DIR="$d" HIMMEL_VM_LOCK_TTL=100 bash -c '. "'"$LOCKLIB"'"; vm_lock_acquire_waiting x; echo rc=$?; vm_lock_release x' 2>&1)
if grep -q '^rc=0$' <<< "$out" && grep -q 'NOTE: cleared an abandoned vm-lock' <<< "$out"; then
    pass "T7 a stale lock (dead pid, age past TTL) is reclaimed, loudly"
else
    fail_case "T7 — $out"
fi

d=$(next_dir t8)
(
    HIMMEL_VM_LOCK_DIR="$d" bash -c '. "'"$LOCKLIB"'"; vm_lock_acquire_waiting x >/dev/null; sleep 2; vm_lock_release x'
) &
holder_pid=$!
sleep 0.3
(
    HIMMEL_VM_LOCK_DIR="$d" HIMMEL_VM_LOCK_WAIT=8 HIMMEL_VM_LOCK_WAIT_INTERVAL=1 \
        bash -c '. "'"$LOCKLIB"'"; vm_lock_acquire_waiting x >/dev/null; sleep 1; vm_lock_release x'
) &
waiter_pid=$!
sleep 0.6
out=$(HIMMEL_VM_LOCK_DIR="$d" bash -c '. "'"$LOCKLIB"'"; vm_lock_acquire_waiting x; echo rc=$?' 2>&1)
wait "$holder_pid" 2>/dev/null || true
wait "$waiter_pid" 2>/dev/null || true
if grep -q '^rc=2$' <<< "$out" && grep -q "queued waiter(s) already ahead" <<< "$out"; then
    pass "T8 a no-wait caller yields to a live queued waiter rather than cutting in line"
else
    fail_case "T8 — $out"
fi

d=$(next_dir t9)
(
    HIMMEL_VM_LOCK_DIR="$d" bash -c '. "'"$LOCKLIB"'"; vm_lock_acquire_waiting x >/dev/null && { sleep 2; vm_lock_release x; }'
) &
holder_pid=$!
sleep 0.3
RESULT_FILE="$WORK/t9-order.log"
: > "$RESULT_FILE"
(
    HIMMEL_VM_LOCK_DIR="$d" HIMMEL_VM_LOCK_WAIT=10 HIMMEL_VM_LOCK_WAIT_INTERVAL=1 \
        bash -c '. "'"$LOCKLIB"'"; if vm_lock_acquire_waiting x >/dev/null; then echo first >> "'"$RESULT_FILE"'"; sleep 1; vm_lock_release x; else exit 1; fi'
) &
first_pid=$!
sleep 1.3
(
    HIMMEL_VM_LOCK_DIR="$d" HIMMEL_VM_LOCK_WAIT=10 HIMMEL_VM_LOCK_WAIT_INTERVAL=1 \
        bash -c '. "'"$LOCKLIB"'"; if vm_lock_acquire_waiting x >/dev/null; then echo second >> "'"$RESULT_FILE"'"; sleep 1; vm_lock_release x; else exit 1; fi'
) &
second_pid=$!
holder_rc=0; first_rc=0; second_rc=0
wait "$holder_pid" || holder_rc=$?
wait "$first_pid" || first_rc=$?
wait "$second_pid" || second_rc=$?
order=$(tr '\n' ',' < "$RESULT_FILE")
if [ "$order" = "first,second," ] && [ "$holder_rc" -eq 0 ] && [ "$first_rc" -eq 0 ] && [ "$second_rc" -eq 0 ]; then
    pass "T9 FIFO: the earlier-queued waiter acquires before the later one (all three acquisitions confirmed via exit status, not just marker order)"
else
    fail_case "T9 — order='$order' (want 'first,second,') holder_rc=$holder_rc first_rc=$first_rc second_rc=$second_rc"
fi

d=$(next_dir t10)
t10_out=$(HIMMEL_VM_LOCK_DIR="$d" bash -c '
. "'"$LOCKLIB"'"
vm_lock_acquire_waiting outer >/dev/null; echo outer_acquire_rc=$?
vm_lock_acquire_waiting inner >/dev/null; echo inner_acquire_rc=$?
[ -f "'"$d"'/himmel-vm-lock-outer/owner" ] && echo outer_present_after_inner_acquire=yes
vm_lock_release inner
[ -f "'"$d"'/himmel-vm-lock-outer/owner" ] && echo outer_present_after_inner_release=yes
[ -d "'"$d"'/himmel-vm-lock-inner" ] || echo inner_gone_after_inner_release=yes
vm_lock_release outer
[ -d "'"$d"'/himmel-vm-lock-outer" ] || echo outer_gone_after_outer_release=yes
')
if grep -q '^outer_acquire_rc=0$' <<< "$t10_out" \
   && grep -q '^inner_acquire_rc=0$' <<< "$t10_out" \
   && grep -q '^outer_present_after_inner_acquire=yes$' <<< "$t10_out" \
   && grep -q '^outer_present_after_inner_release=yes$' <<< "$t10_out" \
   && grep -q '^inner_gone_after_inner_release=yes$' <<< "$t10_out" \
   && grep -q '^outer_gone_after_outer_release=yes$' <<< "$t10_out"; then
    pass "T10 nested locks: acquiring+releasing an INNER lock never clobbers or drops an already-held OUTER lock's ownership"
else
    fail_case "T10 — $(printf '%s' "$t10_out" | tr '\n' ' ')"
fi

d=$(next_dir t11)
mkdir -p "$d/himmel-vm-lock-x"
mkdir -p "$d/himmel-vm-lock-x.claim"
printf 'pid=424242\n' > "$d/himmel-vm-lock-x.claim/owner"
t11_out=$(HIMMEL_VM_LOCK_DIR="$d" bash -c '. "'"$LOCKLIB"'"; vm_lock_acquire x; echo rc=$?' 2>&1)
t11_claim_owner=$(cat "$d/himmel-vm-lock-x.claim/owner" 2>/dev/null || echo MISSING)
if grep -q '^rc=1$' <<< "$t11_out" \
   && grep -q "REFUSED: lost the race to take over the vm-lock" <<< "$t11_out" \
   && [ "$t11_claim_owner" = "pid=424242" ]; then
    pass "T11 (CR finding codex-5, round 4) an incomplete (unbranded) takeover claim is never misjudged as stranded and dropped"
else
    fail_case "T11 — claim_owner='$t11_claim_owner' out:"
    printf '%s\n' "$t11_out" | sed 's/^/    /'
fi

_t1213_run() {
    # shellcheck disable=SC2016  # the inner script expands in the child bash
    HIMMEL_VM_LOCK_DIR="$1" bash -c '. "'"$LOCKLIB"'"
eval "_orig_drop() $(declare -f _vm_lock_drop | tail -n +2)"
_vm_lock_drop() {
    _orig_drop "$@"; local r=$?
    case "$1" in *.claim) _recreate "$1" ;; esac
    return "$r"
}
_recreate() { '"$2"'; }
_vm_lock_reclaim "$HIMMEL_VM_LOCK_DIR/himmel-vm-lock-x" ""; echo rc=$?' 2>&1
}

d=$(next_dir t12)
mkdir -p "$d/himmel-vm-lock-x" "$d/himmel-vm-lock-x.claim"
# shellcheck disable=SC2016  # $1 expands inside the child bash
t12_out=$(_t1213_run "$d" 'mkdir "$1" && printf "pid=424242\n" > "$1/owner"')
t12_claim_owner=$(cat "$d/himmel-vm-lock-x.claim/owner" 2>/dev/null || echo MISSING)
if grep -q '^rc=1$' <<< "$t12_out" \
   && ! grep -q "RECLAIM ERROR" <<< "$t12_out" \
   && [ "$t12_claim_owner" = "pid=424242" ]; then
    pass "T12 losing the second-mkdir takeover race to a mid-brand winner is contention (rc 1), not RECLAIM ERROR"
else
    fail_case "T12 — claim_owner='$t12_claim_owner' out:"
    printf '%s\n' "$t12_out" | sed 's/^/    /'
fi

d=$(next_dir t13)
mkdir -p "$d/himmel-vm-lock-x" "$d/himmel-vm-lock-x.claim"
# shellcheck disable=SC2016  # $1 expands inside the child bash
t13_out=$(_t1213_run "$d" ': > "$1"')
if grep -q '^rc=2$' <<< "$t13_out" \
   && grep -q "RECLAIM ERROR: could not create a takeover claim" <<< "$t13_out"; then
    pass "T13 a takeover claim path that cannot be created still returns rc 2 with RECLAIM ERROR"
else
    fail_case "T13 — out:"
    printf '%s\n' "$t13_out" | sed 's/^/    /'
fi

_tree_sum() { (cd "$1" && find . -print0 | LC_ALL=C sort -z | xargs -0 stat -c '%n %s %Y %a' 2>/dev/null) | sha256sum; }  # gnu-ok: Linux-only suite, as vm-lease.sh reads /proc
_holder_live() {
    local d="$1" vm="$2"; shift 2
    # shellcheck disable=SC2016  # $1 and $? expand inside the child bash
    env HIMMEL_VM_LOCK_DIR="$d" "$@" bash -c '. "'"$LOCKLIB"'"; vm_lock_holder_live "$1"; echo rc=$?' _ "$vm" 2>&1
}
_seed_stale_other() {
    mkdir -p "$1/himmel-vm-lock-other"
    printf 'pid=999999\nhost=%s\nstarted=1\n' "$(hostname)" > "$1/himmel-vm-lock-other/owner"
}
_check_live_row() {
    local row="$1" d="$2" vm="$3" want="$4"; shift 4
    local before after out
    before=$(_tree_sum "$d")
    out=$(_holder_live "$d" "$vm" "$@")
    after=$(_tree_sum "$d")
    if [ "$(sed -n 1p <<< "$out")" = "$want" ] && grep -q '^rc=0$' <<< "$out" && [ "$before" = "$after" ]; then
        pass "$row vm_lock_holder_live prints $want and changes nothing"
    else
        fail_case "$row — want $want, unchanged=$([ "$before" = "$after" ] && echo yes || echo no) out:"
        printf '%s\n' "$out" | sed 's/^/    /'
    fi
}
sleep 300 & LIVE_PID=$!
DEAD_PID=$(bash -c 'echo $$')
NOW=$(date +%s)
HOST=$(hostname)

d=$(next_dir t14); _seed_stale_other "$d"
mkdir -p "$d/himmel-vm-lock-x"; printf 'pid=%s\nhost=%s\nstarted=%s\n' "$LIVE_PID" "$HOST" "$NOW" > "$d/himmel-vm-lock-x/owner"
_check_live_row "T14 live holder:" "$d" x live

d=$(next_dir t15); _seed_stale_other "$d"
mkdir -p "$d/himmel-vm-lock-x"; printf 'pid=%s\nhost=%s\nstarted=%s\n' "$DEAD_PID" "$HOST" "$NOW" > "$d/himmel-vm-lock-x/owner"
_check_live_row "T15 dead (ESRCH) holder:" "$d" x dead

d=$(next_dir t16); _seed_stale_other "$d"
mkdir -p "$d/himmel-vm-lock-x"; printf 'pid=%s\nhost=elsewhere.invalid\nstarted=%s\n' "$LIVE_PID" "$NOW" > "$d/himmel-vm-lock-x/owner"
_check_live_row "T16 unprobeable (foreign-host) holder:" "$d" x unknown

d=$(next_dir t17); _seed_stale_other "$d"
mkdir -p "$d/himmel-vm-lock-x"; printf 'pid=%s\nhost=%s\nstarted=%s\n' "$LIVE_PID" "$HOST" "$((NOW - 20000))" > "$d/himmel-vm-lock-x/owner"
_check_live_row "T17 TTL-aged lock with a live pid:" "$d" x dead HIMMEL_VM_LOCK_TTL=14400

d=$(next_dir t18); _seed_stale_other "$d"
_check_live_row "T18 no lock:" "$d" x none

d=$(next_dir t19); _seed_stale_other "$d"
mkdir -p "$d/himmel-vm-lock-x/owner"
_check_live_row "T19 unreadable owner file:" "$d" x unknown
kill "$LIVE_PID" 2>/dev/null

echo
if [ "$FAILED" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
else
    echo "$FAILED FAILED"
    exit 1
fi
