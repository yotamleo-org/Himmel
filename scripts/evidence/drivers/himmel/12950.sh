#!/usr/bin/env bash
# evidence: a vm-lock waiter on the default 60 s interval takes a freed lock within seconds, still logs one WAITING line and keeps queue staleness at 180 s.
# verify: fix
# mutate: scripts/vm/vm-lock.sh::reported="$now"
# not-shown: the machine suite lock, the launch scripts, the bus waker and the graph refresh, which their own suites cover (https://www.gnu.org/software/bash/manual/bash.html)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
lib="$PWD/scripts/vm/vm-lock.sh"
[ -f "$lib" ] || fail "no scripts/vm/vm-lock.sh"
w="$(mktemp -d "${TMPDIR:?}/ev-12950.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

echo "a holder keeps the lock 3 s; a second caller queues with a 10 s budget"
HIMMEL_VM_LOCK_DIR="$w" bash -c '. "$1"; vm_lock_acquire_waiting x >/dev/null; sleep 3; vm_lock_release x' _ "$lib" &
holder=$!
sleep 0.5
start=$SECONDS
out="$(HIMMEL_VM_LOCK_DIR="$w" HIMMEL_VM_LOCK_WAIT=10 \
    bash -c '. "$1"; echo "stale=$HIMMEL_VM_QUEUE_STALE_AFTER"; vm_lock_acquire_waiting x; echo "rc=$?"; vm_lock_release x' _ "$lib" 2>&1)"
took=$(( SECONDS - start ))
wait "$holder"
lines="$(grep -c '^WAITING:' <<<"$out")"
echo "   seconds to get the lock: $took, WAITING lines: $lines, $(grep '^stale=' <<<"$out")"
grep -q '^rc=0$' <<<"$out" || fail "the queued caller never took the lock"
[ "$took" -lt 6 ] || fail "the queued caller took $took s to see a lock freed after about 3 s"
[ "$lines" -eq 1 ] || fail "$lines WAITING lines inside one 60 s interval"
grep -q '^stale=180$' <<<"$out" || fail "queue staleness moved off 180 s"

echo "EVIDENCE-CLAIM holds"
