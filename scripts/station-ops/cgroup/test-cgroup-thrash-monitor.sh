#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2034  # pass/fail chains are single commands; CR_* and the ledger path are read by the sourced cgroup-run.sh
# Usage: bash scripts/station-ops/cgroup/test-cgroup-thrash-monitor.sh
# Promise: a thrashing batch cgroup, a recent thrash row or a dead suite-semaphore ticket stops being reported by doctor C144, or cgroup-run.sh stops flagging a thrashed scope.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO="$(cd "$HERE/../../.." && pwd -P)"
DOC="$REPO/scripts/himmel-doctor.sh"
RUN="$REPO/scripts/lib/cgroup-run.sh"
failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; failures=$((failures + 1)); }
has() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }

W="$(mktemp -d "${TMPDIR:?}/cgroup-thrash.XXXXXX")" || exit 2
trap 'rm -rf "$W"' EXIT

mkscope() {
    local d="$1/$2"
    mkdir -p "$d"
    printf '%s\n' "$3" > "$d/memory.current"
    printf '%s\n' "$4" > "$d/memory.high"
    printf '%s\n' "$5" > "$d/memory.swap.current"
    printf 'some avg10=0.00 avg60=0.00 avg300=0.00 total=0\nfull avg10=0.00 avg60=%s avg300=%s total=%s\n' "$6" "$6" "${7:-0}" > "$d/memory.pressure"
}

doctor() {
    HOME="$W/home" HIMMEL_CGROUP_FS="$1" HIMMEL_CGROUP_EVENTS_LEDGER="$2" HIMMEL_SUITE_SEMAPHORE_DIR="$3" HIMMEL_SUITE_SLOTS="${DOC_SLOTS-1}" \
        bash "$DOC" --root "$REPO" --only C144 --no-color 2>&1
}

GIB=1073741824
mkdir -p "$W/home"

echo "== RED: thrashing scope + dead-PID ticket + recent ledger row =="
mkscope "$W/red-fs/user.slice/user-1000.slice/user@1000.service/himmel.slice/himmel-batch.slice" himmel-batch-suite-1-1.scope $((6 * GIB + 262144000)) $((6 * GIB)) $((2 * GIB)) 32.50
sem="$W/red-sem"; mkdir -p "$sem/queue"
( exit 0 ) & dead=$!; wait "$dead"
printf 'pid=%s\nidentity=posix:x\n' "$dead" > "$sem/queue/t.1"
touch -t 202001010000 "$sem/queue/t.1"
ts="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
printf '{"ts":"%s","cause":"cgroup-thrash","unit":"himmel-batch-suite-9-9.scope","ticket":"ABC-7"}\n' "$ts" > "$W/red-ledger.jsonl"
printf 'torn-line-not-json\n' >> "$W/red-ledger.jsonl"
out="$(doctor "$W/red-fs" "$W/red-ledger.jsonl" "$sem")"
has "$out" "FAIL C144-cgroup-thrash" && has "$out" "himmel-batch-suite-1-1.scope" && has "$out" "swap=2048MiB" && has "$out" "avg60=32.50" && pass "live thrashing scope FAILs with unit, swap and PSI" || fail "scope finding: $out"
has "$out" "SHELLCHECK_RANGE_JOBS=1" && pass "remediation names SHELLCHECK_RANGE_JOBS=1" || fail "remediation: $out"
has "$out" "1 cgroup-thrash row(s)" && has "$out" "ABC-7" && pass "recent ledger row WARNs with latest unit and ticket" || fail "ledger finding: $out"
has "$out" "1 dead-PID queue ticket(s)" && pass "stale dead-PID ticket WARNs" || fail "ticket finding: $out"

echo "== negative control: healthy scope + live ticket + clean ledger =="
mkscope "$W/ok-fs/user.slice" himmel-batch-suite-2-2.scope $((2 * GIB)) $((6 * GIB)) 0 0.00
sem="$W/ok-sem"; mkdir -p "$sem/queue"
printf 'pid=%s\nidentity=\n' "$$" > "$sem/queue/t.1"
touch -t 202001010000 "$sem/queue/t.1"
: > "$W/ok-ledger.jsonl"
out="$(doctor "$W/ok-fs" "$W/ok-ledger.jsonl" "$sem")"
has "$out" "OK   C144-cgroup-thrash" && has "$out" "Summary: 0 FAIL  0 WARN" && pass "clean fixture is OK with no WARN or FAIL" || fail "clean: $out"

echo "== old ledger row and a memory.high=max scope stay quiet =="
mkscope "$W/max-fs/user.slice" himmel-batch-suite-3-3.scope $((7 * GIB)) max $((2 * GIB)) 40.00
printf '{"ts":"2020-01-01T00:00:00Z","cause":"cgroup-thrash","unit":"u"}\n' > "$W/old-ledger.jsonl"
out="$(doctor "$W/max-fs" "$W/old-ledger.jsonl" "$W/none")"
has "$out" "OK   C144-cgroup-thrash" && pass "non-numeric memory.high and a 24h+ old row are ignored" || fail "quiet: $out"

echo "== a scope a few KiB under memory.high with heavy pressure still FAILs =="
mkscope "$W/near-fs/user.slice" himmel-batch-suite-4-4.scope $((6 * GIB - 4096)) $((6 * GIB)) 0 40.00
out="$(doctor "$W/near-fs" "$W/ok-ledger.jsonl" "$W/none")"
has "$out" "FAIL C144-cgroup-thrash" && pass "pressure just under memory.high is flagged" || fail "near-high: $out"

echo "== slots held past cap with a live waiter =="
sem="$W/cap-sem"; mkdir -p "$sem/queue" "$sem/slot-0"
printf 'pid=%s\nstarted=%s\n' "$$" "$(( $(date +%s) - 4000 ))" > "$sem/slot-0/owner"
printf 'pid=%s\nidentity=\n' "$$" > "$sem/queue/t.1"
out="$(doctor "$W/none" "$W/ok-ledger.jsonl" "$sem")"
has "$out" "suite slot(s) have been held past 1200s with 1 waiter" && pass "all slots over cap with a waiter WARNs" || fail "cap: $out"

echo "== the default slot budget is the semaphore's 3 =="
sem3="$W/cap-sem3"; mkdir -p "$sem3/queue"
for n in 1 2 3; do
    mkdir -p "$sem3/slot-$n"
    printf 'pid=%s\nstarted=%s\n' "$$" "$(( $(date +%s) - 4000 ))" > "$sem3/slot-$n/owner"
done
printf 'pid=%s\nidentity=\n' "$$" > "$sem3/queue/t.1"
out="$(DOC_SLOTS="" doctor "$W/none" "$W/ok-ledger.jsonl" "$sem3")"
has "$out" "3 suite slot(s) have been held past 1200s" && pass "three held slots hit the default budget" || fail "default budget: $out"

echo "== cgroup-run.sh: cr_child records swap peak and full stall =="
unit="himmel-batch-suite-5-5.scope"
mkscope "$W/run-fs/user.slice" "$unit" $((6 * GIB)) $((6 * GIB)) 0 1.00 45000000
printf '%s\n' $((7 * GIB)) > "$W/run-fs/user.slice/$unit/memory.peak"
printf '%s\n' $((512 * 1048576)) > "$W/run-fs/user.slice/$unit/memory.swap.peak"
printf '0::/user.slice/%s\n' "$unit" > "$W/proc-cgroup"
CGROUP_RUN_FS="$W/run-fs" CGROUP_RUN_PROC_CGROUP="$W/proc-cgroup" CGROUP_RUN_OOM_ADJ="$W/oom" \
    bash "$RUN" --child "$W/res" "$unit" observe 0 -- true
res="$(cat "$W/res")"
has "$res" "swap_peak=536870912" && has "$res" "full_stall_us=45000000" && pass "result file carries swap_peak and full_stall_us" || fail "res: $res"

echo "== cr_child survives an unreadable memory.pressure =="
rm -f "$W/run-fs/user.slice/$unit/memory.pressure"
mkdir "$W/run-fs/user.slice/$unit/memory.pressure"
for want in 0 7; do
    CGROUP_RUN_FS="$W/run-fs" CGROUP_RUN_PROC_CGROUP="$W/proc-cgroup" CGROUP_RUN_OOM_ADJ="$W/oom" \
        bash "$RUN" --child "$W/res2" "$unit" observe 0 -- bash -c "exit $want" 2>"$W/res2.err"
    got=$?
    [ "$got" = "$want" ] && grep -q "peak=$((7 * GIB))" "$W/res2" && ! grep -q 'unbound' "$W/res2.err" \
        && pass "exit $want survives and peak is recorded" || fail "exit $want: got $got; $(cat "$W/res2" "$W/res2.err")"
done

lib="$W/cgroup-run-lib.sh"
sed '$d' "$RUN" > "$lib"
thrash_rows() {
    ( set +u
      HOME="$W/home" HIMMEL_CGROUP_EVENTS_LEDGER="$1"
      # shellcheck disable=SC1090
      . "$lib"
      CR_UNIT="$unit"; CR_BOUND=true; export HIMMEL_TICKET=ABC-7
      shift; cr_row scoped true "" "$@"; cr_thrash "$@" "$((6 * GIB))" ) 2>&1
}
err="$(thrash_rows "$W/l1.jsonl" $((7 * GIB)) 536870912 45000000)"
has "$err" "cgroup thrash detected" && pass "over the stall threshold warns on stderr" || fail "warn: $err"
[ "$(grep -c '"cause":"cgroup-thrash"' "$W/l1.jsonl")" = 1 ] && grep -q '"swap_peak_bytes":536870912' "$W/l1.jsonl" && grep -q '"mem_full_stall_us":45000000' "$W/l1.jsonl" && pass "ledger holds the scoped row fields and one cgroup-thrash row" || fail "ledger: $(cat "$W/l1.jsonl")"

err="$(thrash_rows "$W/l2.jsonl" $((5 * GIB)) 1048576 1000)"
has "$err" "thrash" && fail "quiet run warned: $err" || pass "under both thresholds: no warning"
! grep -q 'cgroup-thrash' "$W/l2.jsonl" && pass "under both thresholds: no cgroup-thrash row" || fail "quiet ledger: $(cat "$W/l2.jsonl")"

err="$(thrash_rows "$W/l3.jsonl" $((7 * GIB)) 536870912 0)"
has "$err" "cgroup thrash detected" && pass "swap over 256 MiB with peak over memory.high alone triggers" || fail "swap path: $err"
err="$(thrash_rows "$W/l4.jsonl" $((5 * GIB)) 536870912 0)"
has "$err" "thrash" && fail "swap without peak over high warned: $err" || pass "swap alone, peak under memory.high: quiet"

echo
[ "$failures" -eq 0 ] && { echo "all passed"; exit 0; }
echo "$failures failed"
exit 1
