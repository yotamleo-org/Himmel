#!/usr/bin/env bash
# evidence: a shell batch marked SUITE_FINAL_CHECK=1 gets the freed suite slot ahead of an earlier queued rank 5 run, and a batch with no wait budget still refuses at once
# verify: fix
# mutate: scripts/ci/run-shell-tests.sh::|| sem_rank=4
# not-shown: the real machine-wide slot budget, a real final check, a run stopped by a signal while it waits (https://www.gnu.org/software/bash/manual/bash.html#Signals)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
[ -f "$src/scripts/ci/run-shell-tests.sh" ] || fail "run-shell-tests.sh missing from the checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-13296.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, under its own TMPDIR
trap ': >"$w/holder.go"; : >"$w/five.go"; wait; rm -rf "$w"' EXIT
mkdir -p "$w/fix" || fail "fixture folder"
export ORDER="$w/order"
printf 'echo batch >>"%s"\n' "$ORDER" >"$w/fix/test-order.sh"

unset HIMMEL_SUITE_SLOT_HELD HIMMEL_SUITE_LOCK_HELD SUITE_LOCK SUITE_LOCK_WAIT SUITE_FINAL_CHECK
export HIMMEL_RUNTIME_PREFLIGHT=0 HIMMEL_SUITE_SLOTS=1 HIMMEL_SUITE_SEMAPHORE_DIR="$w/sem"
export HIMMEL_SUITE_LEDGER="$w/ledger" SUITE_LOCK_DIR="$w/lock"
export HIMMEL_TMP_ROOT="${HOME:?}/himmel_tmp"
lib="$src/scripts/lib/suite-semaphore.sh"
runner() { bash "$src/scripts/ci/run-shell-tests.sh" "$w/fix" </dev/null >"$w/runner.out" 2>&1; }
# shellcheck disable=SC2016  # expands in the child shell
waiter() { bash -c '. "$1"; suite_sem_acquire_ranked suite hint "$2" || exit; echo "rank-$2" >>"$ORDER"; : >"$3"; while [ ! -e "$4" ]; do sleep 0.1; done; suite_sem_release' _ "$lib" "$@"; }
until_true() { local i=0; while [ "$i" -lt 300 ]; do "$@" && return 0; sleep 0.1; i=$((i + 1)); done; return 1; }
# shellcheck disable=SC2329  # invoked through until_true
has_ticket() { compgen -G "$w/sem/queue/t.$1.*" >/dev/null; }
# shellcheck disable=SC2329  # invoked through until_true
two_queued() { [ "$(compgen -G "$w/sem/queue/t.*" | wc -l)" -ge 2 ]; }
bad=""

SUITE_LOCK_WAIT=60 waiter 0 "$w/holder.got" "$w/holder.go" &
holder=$!
until_true [ -e "$w/holder.got" ] || fail "the holder never took the slot"

runner &
refused=$!
for _ in $(seq 1 300); do
    ! has_ticket '[0-9]' || fail "the batch with no wait budget queued"
    kill -0 "$refused" 2>/dev/null || break
    sleep 0.1
done
! kill -0 "$refused" 2>/dev/null || fail "the batch with no wait budget waited"
wait "$refused"; rc=$?
echo "no wait budget, slot held: exit $rc"
[ "$rc" -eq 75 ] || bad="$bad no-wait-exit"

SUITE_LOCK_WAIT=60 waiter 5 "$w/five.got" "$w/five.go" &
five=$!
until_true has_ticket 5 || fail "the rank 5 waiter never queued"
SUITE_FINAL_CHECK=1 SUITE_LOCK_WAIT=60 runner &
batch=$!
until_true two_queued || fail "the batch never queued"
: >"$w/five.go"
: >"$w/holder.go"
wait "$batch"; rc=$?
wait "$holder" || bad="$bad holder"
wait "$five" && [ -e "$w/five.got" ] || bad="$bad rank-5-never-granted"
first="$(sed -n 2p "$ORDER")"
echo "first grant after the release: ${first:-nobody}; batch exit $rc"
[ "$first" = batch ] && [ "$rc" -eq 0 ] || bad="$bad order"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
fail "$bad"
