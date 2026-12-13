#!/usr/bin/env bash
# evidence: quiet-run names the right runner for a JS/TS test file and a positive SUITE_LOCK_WAIT queues at rank 5 for a busy slot
# not-shown: the real machine-wide slot budget, a live worker session, the worker permission allowlist
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="$PWD"
[ -f "$src/scripts/quiet-run.sh" ] || fail "quiet-run.sh missing from the checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-12763.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, under its own TMPDIR
trap 'rm -rf "$w"' EXIT
r="$w/repo"
mkdir -p "$r/lib" "$r/ci" || fail "fixture folders"
git init -q "$r" || fail "git init"
cp "$src/scripts/quiet-run.sh" "$r/" || fail "copy of quiet-run.sh"
cp "$src"/scripts/lib/{chokepoint-seam-guard.sh,himmel-tmp.sh,suite-semaphore.sh,proc-tree.sh} "$r/lib/" || fail "copy of the libraries"
cp "$src/scripts/ci/suite-ledger.sh" "$r/ci/" || fail "copy of the ledger library"
printf 'echo ran\n' >"$r/test-quick.sh"
printf 'while [ ! -e %q ]; do sleep 0.1; done\n' "$w/release" >"$r/test-hold.sh"

unset HIMMEL_SUITE_SLOT_HELD SUITE_LOCK_WAIT
export HIMMEL_SUITE_SLOTS=1 HIMMEL_SUITE_SEMAPHORE_DIR="$w/sem" HIMMEL_SUITE_LEDGER="$w/ledger"
export HIMMEL_TMP_ROOT="${HOME:?}/himmel_tmp"
cd "$r" || fail "fixture directory"
rows() { if [ -f "$w/ledger" ]; then grep -c '"kind":"suite-run"' "$w/ledger"; else echo 0; fi; }
bad=""

echo "== quiet-run.sh suite -- bash foo.test.ts"
out="$(bash quiet-run.sh suite -- bash foo.test.ts 2>&1)"; rc=$?
printf '%s\n   exit %s, ledger rows %s\n' "$out" "$rc" "$(rows)"
[ "$rc" -eq 2 ] && [ "$(rows)" = 0 ] || bad="$bad refusal-exit-or-ledger"
case "$out" in
    'ERR quiet-run-usage: '*'; run: bash scripts/cr/impacted-suites.sh --run foo.test.ts') ;;
    *) bad="$bad no-runner-guidance" ;;
esac

echo "== one private slot held, then SUITE_LOCK_WAIT=5"
bash quiet-run.sh suite -- bash test-hold.sh >"$w/holder.out" 2>&1 &
holder=$!
for _ in $(seq 1 100); do [ -f "$w/sem/slot-1/owner" ] && break; sleep 0.1; done
[ -f "$w/sem/slot-1/owner" ] || fail "the holder never took the slot: $(cat "$w/holder.out")"
bash quiet-run.sh suite -- bash test-quick.sh >/dev/null 2>&1; rc=$?
echo "   no wait: exit $rc, ledger rows $(rows)"
[ "$rc" -eq 75 ] && [ "$(rows)" = 0 ] || bad="$bad busy-exit-or-ledger"
SUITE_LOCK_WAIT=5 bash quiet-run.sh suite -- bash test-quick.sh >/dev/null 2>&1 &
waiter=$!
ticket=""
for _ in $(seq 1 40); do
    ticket="$(find "$w/sem" -name 't.5.*' 2>/dev/null)"
    [ -n "$ticket" ] && break
    sleep 0.05
done
: >"$w/release"
wait "$waiter"; rc=$?
wait "$holder"
if [ -n "$ticket" ]; then echo "   rank 5 queue ticket: yes"; else echo "   rank 5 queue ticket: no"; bad="$bad not-ranked"; fi
echo "   waiter: exit $rc, ledger rows $(rows)"
[ "$rc" -eq 0 ] && [ "$(rows)" = 2 ] || bad="$bad waiter-exit-or-ledger"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
fail "$bad"
