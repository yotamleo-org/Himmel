#!/usr/bin/env bash
# evidence: The semaphore sweep removes old dead and malformed tickets and keeps fresh malformed tickets. A batch cgroup that sits over memory.high with 2 GiB in swap and a 32% memory.pressure full average gets a cgroup-thrash ledger row and a stderr warning from cgroup-run.sh, and the doctor's C144 check reports the live cgroup and a recent thrash row, while a healthy cgroup stays quiet.
# verify: feature
# mutate: scripts/lib/suite-semaphore.sh::_suite_sem_reap "$name" "$_SQ_TPID" "$_SQ_TID" || true
# not-shown: a real systemd scope under memory reclaim, live queue contention and macOS; the cgroup files are fixtures (kernel docs https://docs.kernel.org/)
# shellcheck disable=SC2329,SC2034  # emit is called by the sourced check; CR_* are read by the sourced cgroup-run.sh
set -u

ROOT="${EVIDENCE_REPO:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)}"
cd "$ROOT" || { echo "EVIDENCE-CLAIM fails: no repository root"; exit 1; }
LIB=scripts/lib
RUN="$LIB/cgroup-run.sh"
CHK="$LIB/doctor-cgroup-checks.sh"
[ -f "$CHK" ] || { echo "EVIDENCE-CLAIM fails: $CHK is absent at this commit"; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "EVIDENCE-CLAIM fails: jq is missing"; exit 1; }

w="$(mktemp -d "${TMPDIR:?}/ev-13078.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
bad=""
gib=1073741824

scope() {
    mkdir -p "$1"
    printf '%s\n' "$2" > "$1/memory.current"
    printf '%s\n' $((6 * gib)) > "$1/memory.high"
    printf '%s\n' "$3" > "$1/memory.swap.current"
    printf 'some avg10=0.00 avg60=0.00 avg300=0.00 total=0\nfull avg10=0.00 avg60=%s avg300=%s total=0\n' "$4" "$4" > "$1/memory.pressure"
}

echo "1. a batch cgroup over memory.high with 2 GiB in swap and full avg60=32.50, beside a healthy one"
scope "$w/fs/user.slice/user-7.slice/manager-7.service/himmel.slice/himmel-batch.slice/himmel-batch-suite-1-1.scope" $((6 * gib + 262144000)) $((2 * gib)) 32.50
scope "$w/fs/user.slice/himmel-batch-suite-2-2.scope" $((2 * gib)) 0 0.00
printf '{"ts":"%s","cause":"cgroup-thrash","unit":"himmel-batch-suite-9-9.scope","ticket":"ABC-7"}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$w/ledger.jsonl"
(
    emit() { printf '%s %s: %s\n' "$1" "$2" "$3" >> "$w/emitted"; }
    HIMMEL_CGROUP_FS="$w/fs" HIMMEL_CGROUP_EVENTS_LEDGER="$w/ledger.jsonl" HIMMEL_SUITE_SEMAPHORE_DIR="$w/none"
    export HIMMEL_CGROUP_FS HIMMEL_CGROUP_EVENTS_LEDGER HIMMEL_SUITE_SEMAPHORE_DIR
    # shellcheck disable=SC1090
    . "$CHK"
    cgroup_check_thrash_and_semaphore
) > /dev/null 2>&1
got="$(cat "$w/emitted" 2>/dev/null)"
printf '%s\n' "${got//$w/<scratch>}" | cut -c1-200 | sed 's/^/   /'
case "$got" in *"FAIL C144-cgroup-thrash: "*"himmel-batch-suite-1-1.scope"*"swap=2048MiB"*) ;; *) bad="$bad live-scope" ;; esac
case "$got" in *"himmel-batch-suite-2-2.scope"*) bad="$bad healthy-flagged" ;; esac
case "$got" in *"1 cgroup-thrash row(s)"*"ABC-7"*) ;; *) bad="$bad ledger-row" ;; esac

echo "2. cgroup-run.sh after a run whose scope peaked over memory.high with 512 MiB of swap peak"
lib="$w/lib.sh"
sed '$d' "$RUN" > "$lib"
err="$(
    HOME="$w/home"; HIMMEL_CGROUP_EVENTS_LEDGER="$w/events.jsonl"
    export HOME HIMMEL_CGROUP_EVENTS_LEDGER
    # shellcheck disable=SC1090
    . "$lib"
    CR_UNIT=one.scope; CR_BOUND=true
    cr_thrash $((7 * gib)) 536870912 45000000 $((6 * gib)) 2>&1
)"
echo "   stderr: $(printf '%s' "$err" | cut -c1-58)"
rows="$(grep -c '"cause":"cgroup-thrash"' "$w/events.jsonl" 2>/dev/null)"
echo "   cgroup-thrash rows: ${rows:-0}"
case "$err" in *"cgroup thrash detected"*) ;; *) bad="$bad no-warning" ;; esac
[ "${rows:-0}" = 1 ] || bad="$bad no-row"

echo "3. sweep a queue with a dead owner and two malformed tickets"
# shellcheck disable=SC1091
. "$LIB/suite-semaphore.sh"

_SQ_QUEUE="$w/queue"
_SQ_NAME=''
mkdir "$_SQ_QUEUE"
dead="$_SQ_QUEUE/t.0.0000000001.dead"
old="$_SQ_QUEUE/t.0.0000000002.old"
fresh="$_SQ_QUEUE/t.0.0000000003.fresh"
true & pid=$!
wait "$pid"
printf 'pid=%s\nidentity=exited\n' "$pid" > "$dead" || bad="$bad fixture"
touch -t 202001010000 "$dead" "$old" || bad="$bad backdate"
touch "$fresh" || bad="$bad fixture"
if declare -F _suite_sem_sweep_dead >/dev/null; then
    _suite_sem_sweep_dead
fi
echo "   remaining tickets:"
find "$_SQ_QUEUE" -type f | sed "s|.*/||" | sort
[ ! -e "$dead" ] || bad="$bad dead-owner"
[ ! -e "$old" ] || bad="$bad old-malformed"
[ -f "$fresh" ] || bad="$bad fresh-removed"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
