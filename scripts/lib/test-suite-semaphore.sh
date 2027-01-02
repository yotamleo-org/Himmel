#!/usr/bin/env bash
# Tests for scripts/lib/suite-semaphore.sh, the machine-wide suite concurrency
# budget, through its two chokepoints: scripts/quiet-run.sh
# (label `suite`) and scripts/ci/run-shell-tests.sh.
# shellcheck disable=SC2329,SC2016,SC2012  # the ranked-entry row helpers are invoked indirectly (rq_until, rq_pass_row)
set -uo pipefail

PART=a
if [ "${1:-}" = --part ]; then
    case "${2:-}" in
        a|b|c) PART="$2" ;;
        *) echo "test-suite-semaphore.sh: --part takes a, b or c" >&2; exit 1 ;;
    esac
fi
_part() { [ "$PART" = "$1" ]; }

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=portable-time.sh
. "$REPO_ROOT/scripts/lib/portable-time.sh" || exit 1
QUIET_RUN="$REPO_ROOT/scripts/quiet-run.sh"
RUNNER="$REPO_ROOT/scripts/ci/run-shell-tests.sh"

FAILED=0
CASES=0
SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/test-suite-semaphore.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
BG_PIDS=''
# shellcheck disable=SC2329,SC2317  # invoked via trap
cleanup() {
    local p
    for p in $BG_PIDS; do
        kill -TERM "$p" 2>/dev/null || true
    done
    for p in $BG_PIDS; do
        wait "$p" 2>/dev/null || true
    done
    rm -rf "$SCRATCH"
}
trap cleanup EXIT
printf '#!/usr/bin/env bash\nexit 0\n' > "$SCRATCH/noop-reaper.sh"
export HIMMEL_REAP_ORPHAN_SCOPES="$SCRATCH/noop-reaper.sh"

pass() { CASES=$((CASES + 1)); echo "PASS $1"; }
fail() { CASES=$((CASES + 1)); FAILED=$((FAILED + 1)); echo "FAIL $1"; }

N_SEM=0
new_sem() {
    N_SEM=$((N_SEM + 1))
    SEM="$SCRATCH/sem-$N_SEM"
}

qr() {
    local sem="$1"; shift
    local -a envs=()
    while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do envs+=("$1"); shift; done
    shift
    env -u HIMMEL_SUITE_SLOT_HELD -u SUITE_LOCK_WAIT -u HIMMEL_SUITE_SLOTS \
        HIMMEL_SUITE_SEMAPHORE_DIR="$sem" ${envs[@]+"${envs[@]}"} \
        bash "$QUIET_RUN" suite -- "$@" </dev/null
}

wait_file() {
    local i=0
    while [ ! -e "$1" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
    [ -e "$1" ]
}

start_holder() {
    local sem="$1" tag="$2"; shift 2
    SLEEPER_FILE="$SCRATCH/sleeper-$tag.pid"
    # shellcheck disable=SC2016  # $$ and $0 expand in the inner sh
    qr "$sem" "$@" -- sh -c 'echo $$ >"$0"; exec sleep 60' "$SLEEPER_FILE" >/dev/null 2>&1 &
    HOLDER=$!
    BG_PIDS="$BG_PIDS $HOLDER"
    wait_file "$SLEEPER_FILE"
    QR_PID=$(sed -n 's/^pid=//p' "$sem"/slot-*/owner 2>/dev/null | tail -1)
}

stop_holder() {
    local sp
    sp=$(cat "$SLEEPER_FILE" 2>/dev/null) || sp=''
    [ -n "$sp" ] && kill -TERM "$sp" 2>/dev/null
    wait "$HOLDER" 2>/dev/null || true
}

if _part a; then
new_sem
start_holder "$SEM" one HIMMEL_SUITE_SLOTS=1
ERR=$(qr "$SEM" HIMMEL_SUITE_SLOTS=1 -- true 2>&1 >/dev/null); RC=$?
if [ "$RC" = "75" ] \
   && grep -q "pid ${QR_PID:-none}" <<<"$ERR" \
   && grep -q "label suite" <<<"$ERR" \
   && grep -qF "SUITE_LOCK_WAIT=60 bash scripts/quiet-run.sh suite -- true" <<<"$ERR" \
   && grep -qF "do not loop on rc 75" <<<"$ERR"; then
    pass "second concurrent suite -> rc 75 naming holder pid, label and retry shape"
else
    fail "second concurrent suite -- expected rc 75 + holder pid ${QR_PID:-none} + retry line, got rc=$RC err: $ERR"
fi

stop_holder
if [ ! -e "$SEM/slot-1" ]; then
    pass "holder releases its slot on exit"
else
    fail "holder left $SEM/slot-1 behind after exiting"
fi
if qr "$SEM" -- true >/dev/null 2>&1 && [ ! -e "$SEM/slot-1" ]; then
    pass "a suite after the holder exits proceeds"
else
    fail "a suite after the holder exits did not proceed"
fi

new_sem
start_holder "$SEM" wait HIMMEL_SUITE_SLOTS=1
( sleep 1; kill -TERM "$(cat "$SLEEPER_FILE")" 2>/dev/null ) &
BG_PIDS="$BG_PIDS $!"
if qr "$SEM" HIMMEL_SUITE_SLOTS=1 SUITE_LOCK_WAIT=20 -- true >/dev/null 2>&1; then
    pass "SUITE_LOCK_WAIT=20 waits for the busy slot, then proceeds"
else
    fail "SUITE_LOCK_WAIT=20 did not acquire after the holder released"
fi
wait "$HOLDER" 2>/dev/null || true

new_sem
start_holder "$SEM" killed HIMMEL_SUITE_SLOTS=1
kill -KILL "${QR_PID:-none}" 2>/dev/null
wait "$HOLDER" 2>/dev/null || true
kill -TERM "$(cat "$SLEEPER_FILE")" 2>/dev/null || true
ERR=$(qr "$SEM" HIMMEL_SUITE_SLOTS=1 -- true 2>&1 >/dev/null); RC=$?
if [ "$RC" = "0" ] && grep -q "reclaimed" <<<"$ERR"; then
    pass "kill -9'd runner's stale slot is reclaimed"
else
    fail "stale slot of a kill -9'd runner -- expected rc 0 + reclaimed note, got rc=$RC err: $ERR"
fi

new_sem
mkdir -p "$SEM/slot-1"
printf 'pid=%s\nidentity=posix:not-this-process\nlabel=suite\nstarted=%s\n' "$$" "$(date +%s)" >"$SEM/slot-1/owner"
if qr "$SEM" -- true >/dev/null 2>&1 && [ ! -e "$SEM/slot-1" ]; then
    pass "slot whose owner identity mismatches (pid reuse) is reclaimed"
else
    fail "slot whose owner identity mismatches was not reclaimed"
fi

new_sem
start_holder "$SEM" ttl HIMMEL_SUITE_SLOTS=1
ERR=$(qr "$SEM" HIMMEL_SUITE_SLOTS=1 HIMMEL_SUITE_SLOT_TTL=1 SUITE_LOCK_WAIT=5 -- true 2>&1 >/dev/null); RC=$?
if [ "$RC" = "0" ] && grep -q reclaimed <<<"$ERR"; then
    pass "slot older than HIMMEL_SUITE_SLOT_TTL is reclaimed"
else
    fail "slot older than HIMMEL_SUITE_SLOT_TTL was not reclaimed -- rc=$RC: $ERR"
fi
stop_holder

new_sem
# shellcheck disable=SC2016  # $0 expands in the inner sh
OUT=$(qr "$SEM" -- sh -c 'bash "$0" suite -- true' "$QUIET_RUN" 2>&1); RC=$?
if [ "$RC" = "0" ]; then
    pass "nested quiet-run under the slot holder proceeds (re-entrant)"
else
    fail "nested quiet-run under the slot holder -- expected rc 0, got rc=$RC: $OUT"
fi

new_sem
start_holder "$SEM" forged HIMMEL_SUITE_SLOTS=1
ERR=$(qr "$SEM" HIMMEL_SUITE_SLOTS=1 HIMMEL_SUITE_SLOT_HELD="$SEM/slot-1" -- true 2>&1 >/dev/null); RC=$?
if [ "$RC" = "75" ]; then
    pass "forged HIMMEL_SUITE_SLOT_HELD from a non-descendant is refused (rc 75)"
else
    fail "forged HIMMEL_SUITE_SLOT_HELD -- expected rc 75, got rc=$RC err: $ERR"
fi
stop_holder

new_sem
start_holder "$SEM" two-a HIMMEL_SUITE_SLOTS=2
H1=$HOLDER; S1=$SLEEPER_FILE
start_holder "$SEM" two-b HIMMEL_SUITE_SLOTS=2
H2=$HOLDER
if [ -e "$SEM/slot-1" ] && [ -e "$SEM/slot-2" ]; then
    pass "HIMMEL_SUITE_SLOTS=2 admits two concurrent suites"
else
    fail "HIMMEL_SUITE_SLOTS=2 did not admit two concurrent suites"
fi
qr "$SEM" HIMMEL_SUITE_SLOTS=2 -- true >/dev/null 2>&1; RC=$?
if [ "$RC" = "75" ]; then
    pass "HIMMEL_SUITE_SLOTS=2 refuses the third (rc 75)"
else
    fail "HIMMEL_SUITE_SLOTS=2 third suite -- expected rc 75, got rc=$RC"
fi
stop_holder
HOLDER=$H1; SLEEPER_FILE=$S1
stop_holder
wait "$H2" 2>/dev/null || true

new_sem
FIX="$SCRATCH/fixture-root"
mkdir -p "$FIX"
printf '#!/usr/bin/env bash\nexit 0\n' >"$FIX/test-ok.sh"
start_holder "$SEM" runner HIMMEL_SUITE_SLOTS=1
env -u HIMMEL_SUITE_SLOT_HELD -u HIMMEL_SUITE_LOCK_HELD -u SUITE_LOCK_WAIT \
    HIMMEL_SUITE_SEMAPHORE_DIR="$SEM" HIMMEL_SUITE_SLOTS=1 TMPDIR="$SCRATCH" HIMMEL_RUNTIME_PREFLIGHT=0 \
    bash "$RUNNER" "$FIX" >"$SCRATCH/runner.out" 2>&1 </dev/null; RC=$?
if [ "$RC" = "75" ]; then
    pass "run-shell-tests.sh refuses while another suite holds the slot (rc 75)"
else
    fail "run-shell-tests.sh under a busy slot -- expected rc 75, got rc=$RC: $(tail -5 "$SCRATCH/runner.out")"
fi
stop_holder

new_sem
DEF_HOLDERS=''; DEF_SLEEPERS=''
for t in a b c; do
    start_holder "$SEM" "def-$t"
    DEF_HOLDERS="$DEF_HOLDERS $HOLDER"; DEF_SLEEPERS="$DEF_SLEEPERS $SLEEPER_FILE"
done
if [ -e "$SEM/slot-1" ] && [ -e "$SEM/slot-3" ] && [ ! -e "$SEM/slot-4" ]; then
    pass "default HIMMEL_SUITE_SLOTS admits 3 concurrent suites"
else
    fail "default HIMMEL_SUITE_SLOTS did not admit exactly 3 concurrent suites"
fi
qr "$SEM" -- true >/dev/null 2>&1; RC=$?
if [ "$RC" = "75" ]; then
    pass "default HIMMEL_SUITE_SLOTS refuses the 4th (rc 75)"
else
    fail "default HIMMEL_SUITE_SLOTS 4th suite -- expected rc 75, got rc=$RC"
fi
for sp in $DEF_SLEEPERS; do kill -TERM "$(cat "$sp" 2>/dev/null)" 2>/dev/null; done
for h in $DEF_HOLDERS; do wait "$h" 2>/dev/null || true; done

new_sem
OLD_HOLDERS=''; OLD_SLEEPERS=''
for t in a b; do
    start_holder "$SEM" "old-$t" HIMMEL_SUITE_SLOTS=2
    OLD_HOLDERS="$OLD_HOLDERS $HOLDER"; OLD_SLEEPERS="$OLD_SLEEPERS $SLEEPER_FILE"
    [ -n "${OLD1_HOLDER:-}" ] || { OLD1_HOLDER=$HOLDER; OLD1_SLEEPER=$SLEEPER_FILE; }
done
start_holder "$SEM" new-a
NEW_HOLDER=$HOLDER; NEW_SLEEPER=$SLEEPER_FILE
qr "$SEM" HIMMEL_SUITE_SLOTS=2 -- true >/dev/null 2>&1; RC_OLD=$?
if [ -e "$SEM/slot-3" ] && [ "$RC_OLD" = "75" ]; then
    pass "mixed fleet: new process takes slot-3, an old 2-slot process is refused (rc 75, no hang)"
else
    fail "mixed fleet -- expected slot-3 held and old rc 75, got slot-3=$([ -e "$SEM/slot-3" ] && echo present || echo absent) rc=$RC_OLD"
fi
kill -TERM "$(cat "$OLD1_SLEEPER")" 2>/dev/null
wait "$OLD1_HOLDER" 2>/dev/null || true
qr "$SEM" HIMMEL_SUITE_SLOTS=2 -- true >/dev/null 2>&1; RC_OLD=$?
if [ "$RC_OLD" = "0" ]; then
    pass "mixed fleet: an old process proceeds once an old holder releases (no deadlock)"
else
    fail "mixed fleet -- expected old rc 0 after an old holder left, got rc=$RC_OLD"
fi
for sp in $OLD_SLEEPERS $NEW_SLEEPER; do kill -TERM "$(cat "$sp" 2>/dev/null)" 2>/dev/null; done
for h in $OLD_HOLDERS $NEW_HOLDER; do wait "$h" 2>/dev/null || true; done

new_sem
start_holder "$SEM" octal HIMMEL_SUITE_SLOTS=1
( sleep 1; kill -TERM "$(cat "$SLEEPER_FILE")" 2>/dev/null ) &
BG_PIDS="$BG_PIDS $!"
START=$(date +%s)
qr "$SEM" HIMMEL_SUITE_SLOTS=1 SUITE_LOCK_WAIT=08 -- true >/dev/null 2>&1; RC=$?
ELAPSED=$(( $(date +%s) - START ))
if [ "$RC" = "0" ] && [ "$ELAPSED" -ge 1 ]; then
    pass "SUITE_LOCK_WAIT=08 (leading zero) waits for the holder (${ELAPSED}s) instead of bypassing the budget"
else
    fail "SUITE_LOCK_WAIT=08 (leading zero) -- expected rc 0 after >=1s wait, got rc=$RC after ${ELAPSED}s (a fast rc 0 means the budget was silently bypassed)"
fi
wait "$HOLDER" 2>/dev/null || true

new_sem
env -u HIMMEL_SUITE_SLOT_HELD -u HIMMEL_SUITE_LOCK_HELD -u SUITE_LOCK_WAIT \
    HIMMEL_SUITE_SEMAPHORE_DIR="$SEM" HIMMEL_SUITE_SLOTS=1 TMPDIR="$SCRATCH" HIMMEL_RUNTIME_PREFLIGHT=0 \
    bash "$RUNNER" "$FIX" >"$SCRATCH/runner-ok.out" 2>&1 </dev/null; RC=$?
if [ "$RC" = "0" ] && [ ! -e "$SEM/slot-1" ]; then
    pass "run-shell-tests.sh releases its semaphore slot on a successful run"
else
    fail "run-shell-tests.sh slot release -- expected rc 0 + no slot-1, got rc=$RC slot-1=$([ -e "$SEM/slot-1" ] && echo present || echo absent): $(tail -5 "$SCRATCH/runner-ok.out")"
fi

new_sem
mkdir -p "$SEM"
(
    . "$REPO_ROOT/scripts/lib/suite-semaphore.sh"
    umask 0777
    _suite_sem_try "$SEM/slot-1" testlabel
    echo "rc=$? held=$HIMMEL_SUITE_SLOT_HELD"
) >"$SCRATCH/try14.out" 2>/dev/null
TRY_RC=$(sed -n 's/^rc=\([0-9]*\).*/\1/p' "$SCRATCH/try14.out")
if [ "$TRY_RC" = "0" ] && [ -e "$SEM/slot-1/owner" ]; then
    fail "_suite_sem_try -- unwritable slot: expected rc!=0 and no dir left behind, got rc=$TRY_RC with an owner file present (should be impossible if this is failing correctly)"
elif [ "$TRY_RC" = "0" ] && [ ! -e "$SEM/slot-1/owner" ]; then
    fail "_suite_sem_try -- unwritable slot: got rc=0 (claimed success) with NO owner file written -- an ownerless slot was claimed as held"
elif [ -d "$SEM/slot-1" ]; then
    fail "_suite_sem_try -- unwritable slot: rc=$TRY_RC (failure correctly reported) but the mkdir'd slot dir was left behind, still blocking that slot"
else
    pass "_suite_sem_try reports failure and cleans up the slot when the owner-file write fails"
fi

new_sem
OUT=$(HIMMEL_SUITE_SEMAPHORE_DIR="$SEM" HIMMEL_SUITE_SLOTS=00 bash "$QUIET_RUN" suite -- true 2>&1 </dev/null); RC=$?
if [ "$RC" = "0" ]; then
    pass "HIMMEL_SUITE_SLOTS=00 falls back to the default budget instead of a 0-slot pool"
else
    fail "HIMMEL_SUITE_SLOTS=00 -- expected rc 0 (default budget), got rc=$RC: $OUT"
fi

new_sem
mkdir -p "$SEM/slot-1"
DEAD_PID=$(sh -c 'echo $$')
printf 'pid=%s\nidentity=\nlabel=suite\nstarted=%s\n' "$DEAD_PID" "$(date +%s)" >"$SEM/slot-1/owner"
START=$(date +%s)
ERR=$(qr "$SEM" -- true 2>&1 >/dev/null); RC=$?
ELAPSED=$(( $(date +%s) - START ))
if [ "$RC" = "0" ] && grep -q reclaimed <<<"$ERR" && [ "$ELAPSED" -lt 30 ]; then
    pass "dead holder with empty identity reclaimed in ${ELAPSED}s, not the ${HIMMEL_SUITE_SLOT_TTL:-14400}s TTL"
else
    fail "dead holder with empty identity -- expected rc 0 + reclaimed note within seconds, got rc=$RC after ${ELAPSED}s: $ERR"
fi

new_sem
FAKE_PS_DIR="$SCRATCH/fake-ps-bin"
mkdir -p "$FAKE_PS_DIR"
printf '#!/bin/sh\ncase "$*" in *lstart*) exit 1 ;; esac\nexec %s "$@"\n' "$(command -v ps)" >"$FAKE_PS_DIR/ps"
chmod +x "$FAKE_PS_DIR/ps"
SNAP="$SCRATCH/owner17.snapshot"
# shellcheck disable=SC2016  # $0/$1/$2 expand in the inner sh, not this shell
OUT=$(qr "$SEM" HIMMEL_SUITE_SLOTS=1 "PATH=$FAKE_PS_DIR:$PATH" -- \
    sh -c 'cp "$1/slot-1/owner" "$2" 2>/dev/null; bash "$0" suite -- true' \
    "$QUIET_RUN" "$SEM" "$SNAP" 2>&1); RC=$?
OWNER_ID=$(sed -n 's/^identity=//p' "$SNAP" 2>/dev/null)
if [ ! -s "$SNAP" ]; then
    fail "fault-injection setup: owner snapshot $SNAP was not captured (cp failed) -- cannot verify the ps shim fired, an empty OWNER_ID here would be a false pass"
elif [ -n "$OWNER_ID" ]; then
    fail "fault-injection setup: holder's owner identity is [$OWNER_ID], expected empty -- the ps shim was not exercised, skip is not a pass"
elif [ "$RC" = "0" ]; then
    pass "nested quiet-run under an empty-identity live holder proceeds (re-entrant)"
else
    fail "nested quiet-run under an empty-identity live holder -- expected rc 0, got rc=$RC: $OUT"
fi

if grep -q 'SUITE_LOCK_TTL' "$REPO_ROOT/scripts/ci/run-shell-tests.sh" \
    && grep -q 'HIMMEL_SUITE_SLOT_TTL' "$REPO_ROOT/scripts/lib/suite-semaphore.sh"; then
    pass "TTL-overlap documented: scan lock (SUITE_LOCK_TTL) and semaphore (HIMMEL_SUITE_SLOT_TTL) remain two independent, independently-overridable 14400s-default clocks, not unified by ACME-1838"
else
    fail "TTL-overlap documentation row: expected both SUITE_LOCK_TTL (scan lock) and HIMMEL_SUITE_SLOT_TTL (semaphore) to still exist as distinct env knobs"
fi

new_sem
mkdir -p "$SEM"
(
    set -e
    . "$REPO_ROOT/scripts/lib/suite-semaphore.sh"
    # shellcheck disable=SC2030  # detail is intentionally local to this holder
    HIMMEL_SUITE_SLOT_DETAIL=$'worker=N3665\n range=base..head\tsuites=3\r\033\177'
    _suite_sem_try "$SEM/slot-1" suite
    cp "$SEM/slot-1/owner" "$SCRATCH/detail.owner"
    _suite_sem_read_owner "$SEM/slot-1"
    printf '%s\n' "${SO_DETAIL:-}" >"$SCRATCH/detail.read"
    suite_sem_release
    unset HIMMEL_SUITE_SLOT_DETAIL
    _suite_sem_try "$SEM/slot-1" suite
    cp "$SEM/slot-1/owner" "$SCRATCH/no-detail.owner"
    _suite_sem_read_owner "$SEM/slot-1"
    printf '%s' "${SO_DETAIL:-}" >"$SCRATCH/no-detail.read"
    suite_sem_release
    printf -v HIMMEL_SUITE_SLOT_DETAIL '%0205d' 0
    export HIMMEL_SUITE_SLOT_DETAIL
    _suite_sem_try "$SEM/slot-1" suite
    cp "$SEM/slot-1/owner" "$SCRATCH/bounded-detail.owner"
    suite_sem_release
)
DETAIL_SETUP_RC=$?
if [ "$DETAIL_SETUP_RC" = "0" ] \
    && [ "$(grep -c '^detail=' "$SCRATCH/detail.owner")" = "1" ] \
    && grep -qxF 'detail=worker=N3665 range=base..headsuites=3' "$SCRATCH/detail.owner" \
    && grep -qxF 'worker=N3665 range=base..headsuites=3' "$SCRATCH/detail.read"; then
    pass "holder detail strips controls, records one line and reads it back"
else
    fail "holder detail was missing, unsanitised, duplicated or not read back"
fi
if [ "$DETAIL_SETUP_RC" = "0" ] && [ -f "$SCRATCH/no-detail.owner" ] \
    && ! grep -q '^detail=' "$SCRATCH/no-detail.owner" && [ ! -s "$SCRATCH/no-detail.read" ]; then
    pass "unset holder detail is omitted and does not retain a previous owner's detail"
else
    fail "unset holder detail left a detail field or retained a previous owner's detail"
fi
BOUNDED_DETAIL=$(sed -n 's/^detail=//p' "$SCRATCH/bounded-detail.owner")
printf -v EXPECTED_DETAIL '%0200d' 0
if [ "$DETAIL_SETUP_RC" = "0" ] && [ "$BOUNDED_DETAIL" = "$EXPECTED_DETAIL" ]; then
    pass "holder detail is cut at 200 characters"
else
    fail "holder detail -- expected 200 characters, got ${#BOUNDED_DETAIL}"
fi

. "$REPO_ROOT/scripts/lib/suite-semaphore.sh"
new_sem
mkdir -p "$SEM/slot-1"
CAP_STARTED=$(( $(date +%s) - 10 ))
CAP_ID=$(proc_tree_process_identity "$$")
printf 'pid=%s\nidentity=%s\nlabel=suite\nstarted=%s\ndetail=worker=N3665 range=base..head suites=3\n' \
    "$$" "$CAP_ID" "$CAP_STARTED" >"$SEM/slot-1/owner"
ERR=$(qr "$SEM" HIMMEL_SUITE_SLOTS=1 HIMMEL_SUITE_SLOT_CAP=1 -- true 2>&1 >/dev/null); RC=$?
if [ "$RC" = "75" ] \
    && grep -qE "slot-1: pid $$, label suite, age [0-9]+s.*HELD PAST CAP.*worker=N3665 range=base\.\.head suites=3" <<<"$ERR" \
    && [ -f "$SEM/long-held.log" ] && [ "$(wc -l <"$SEM/long-held.log")" -eq 1 ] \
    && grep -qE "^[0-9]+ slot-1 pid=$$ label=suite age=[0-9]+s started=$CAP_STARTED detail=worker=N3665 range=base\.\.head suites=3$" "$SEM/long-held.log"; then
    pass "busy acquire returns 75, marks the live holder past cap and logs its detail"
else
    fail "past-cap holder -- expected rc 75, marked report and one log row, got rc=$RC: $ERR"
fi
ERR=$(qr "$SEM" HIMMEL_SUITE_SLOTS=1 HIMMEL_SUITE_SLOT_CAP=1 -- true 2>&1 >/dev/null); RC=$?
if [ "$RC" = "75" ] && [ -f "$SEM/long-held.log" ] \
    && [ "$(wc -l <"$SEM/long-held.log")" -eq 1 ]; then
    pass "a repeated busy acquire does not log the same slot, pid and start twice"
else
    fail "repeated busy acquire duplicated or omitted the past-cap holder log (rc=$RC)"
fi
CAP_STARTED=$((CAP_STARTED - 1))
printf 'pid=%s\nidentity=%s\nlabel=suite\nstarted=%s\ndetail=worker=N3665 range=base..head suites=3\n' \
    "$$" "$CAP_ID" "$CAP_STARTED" >"$SEM/slot-1/owner"
qr "$SEM" HIMMEL_SUITE_SLOTS=1 HIMMEL_SUITE_SLOT_CAP=1 -- true >/dev/null 2>&1; RC=$?
if [ "$RC" = "75" ] && [ -f "$SEM/long-held.log" ] \
    && [ "$(wc -l <"$SEM/long-held.log")" -eq 2 ]; then
    pass "the same slot and pid with a different start gets a new log row"
else
    fail "past-cap dedupe incorrectly suppressed a different holder start (rc=$RC)"
fi

new_sem
mkdir -p "$SEM/slot-1"
printf 'pid=%s\nidentity=%s\nlabel=suite\nstarted=%s\n' \
    "$$" "$CAP_ID" "$CAP_STARTED" >"$SEM/slot-1/owner"
REPORTERS=''
for _reporter in 1 2; do
    (
        # shellcheck disable=SC2329  # invoked by the sourced busy reporter
        grep() {
            local rc=0
            command grep "$@" || rc=$?
            sleep 1
            return "$rc"
        }
        export HIMMEL_SUITE_SLOT_CAP=1
        _suite_sem_busy_report "$SEM" 1 retry >/dev/null 2>&1
    ) &
    REPORTERS="$REPORTERS $!"
    BG_PIDS="$BG_PIDS $!"
done
REPORTERS_OK=1
for REPORTER_PID in $REPORTERS; do wait "$REPORTER_PID" || REPORTERS_OK=0; done
if [ "$REPORTERS_OK" = "1" ] && [ -f "$SEM/long-held.log" ] \
    && [ "$(wc -l <"$SEM/long-held.log")" -eq 1 ] \
    && [ ! -e "$SEM/slot-1/long-held.lock" ]; then
    pass "concurrent busy reporters append one holder row and leave no logging guard"
else
    fail "concurrent busy reporters duplicated the holder row or leaked their logging guard"
fi

for CAP_VALUE in 1200 '' 0 00 bad -1; do
    new_sem
    mkdir -p "$SEM/slot-1"
    printf 'pid=%s\nidentity=%s\nlabel=suite\nstarted=%s\n' \
        "$$" "$CAP_ID" "$CAP_STARTED" >"$SEM/slot-1/owner"
    ERR=$(qr "$SEM" HIMMEL_SUITE_SLOTS=1 "HIMMEL_SUITE_SLOT_CAP=$CAP_VALUE" -- true 2>&1 >/dev/null); RC=$?
    if [ "$RC" = "75" ] && ! grep -q 'HELD PAST CAP' <<<"$ERR" && [ ! -e "$SEM/long-held.log" ]; then
        pass "holder below cap is not marked or logged (cap=[$CAP_VALUE])"
    else
        fail "holder below/default cap was marked or logged (cap=[$CAP_VALUE], rc=$RC): $ERR"
    fi
done

new_sem
mkdir -p "$SEM/slot-1" "$SEM/long-held.log"
printf 'pid=%s\nidentity=%s\nlabel=suite\nstarted=%s\n' \
    "$$" "$CAP_ID" "$CAP_STARTED" >"$SEM/slot-1/owner"
# shellcheck disable=SC2016  # $1 and the trap expand in the child shell
ERR=$(env -u HIMMEL_SUITE_SLOT_HELD -u SUITE_LOCK_WAIT \
    HIMMEL_SUITE_SEMAPHORE_DIR="$SEM" HIMMEL_SUITE_SLOTS=1 HIMMEL_SUITE_SLOT_CAP=1 \
    bash -eu -c '. "$1"; trap '\''printf "ERR trap\\n" >&2'\'' ERR; suite_sem_acquire suite retry' \
    _ "$REPO_ROOT/scripts/lib/suite-semaphore.sh" 2>&1); RC=$?
if [ "$RC" = "75" ] && grep -q 'HELD PAST CAP' <<<"$ERR" \
    && [ "$(grep -c '^ERR suite-semaphore:' <<<"$ERR")" = "1" ] \
    && [ "$(grep -c '^ERR trap$' <<<"$ERR")" = "1" ] \
    && ! grep -qiE 'directory|permission denied' <<<"$ERR"; then
    pass "unwritable log preserves busy rc 75 without an extra error or ERR trap"
else
    fail "unwritable log changed the busy result or leaked an error (rc=$RC): $ERR"
fi

sem_dir_for() {
    # shellcheck disable=SC2016  # $1 expands in the child shell
    env -u HIMMEL_SUITE_SEMAPHORE_DIR "$@" \
        bash -c '. "$1"; suite_sem_dir' _ "$REPO_ROOT/scripts/lib/suite-semaphore.sh"
}
TMP_A="$SCRATCH/tmp-a"; TMP_B="$SCRATCH/tmp-b"
mkdir -p "$TMP_A" "$TMP_B"
DIR_A=$(sem_dir_for TMPDIR="$TMP_A"); DIR_B=$(sem_dir_for TMPDIR="$TMP_B")
if [ -n "$DIR_A" ] && [ "$DIR_A" = "$DIR_B" ]; then
    pass "two processes with different TMPDIR share one default semaphore dir"
else
    fail "different TMPDIR gave different default semaphore dirs: [$DIR_A] vs [$DIR_B]"
fi
case "$DIR_A" in
    "$TMP_A"/*|"$TMP_B"/*) fail "default semaphore dir [$DIR_A] still lives under TMPDIR" ;;
    *) pass "default semaphore dir is not under TMPDIR" ;;
esac

SEAM_DIR=$(sem_dir_for TMPDIR="$TMP_A" HIMMEL_SUITE_SEMAPHORE_DIR="$SCRATCH/seam")
if [ "$SEAM_DIR" = "$SCRATCH/seam" ]; then
    pass "HIMMEL_SUITE_SEMAPHORE_DIR still picks the semaphore dir"
else
    fail "HIMMEL_SUITE_SEMAPHORE_DIR ignored, got [$SEAM_DIR]"
fi
fi

SQ_LIB="$REPO_ROOT/scripts/lib/suite-semaphore.sh"
SQ_DRV="$SCRATCH/ranked-waiter.sh"
cat >"$SQ_DRV" <<'EOS'
#!/usr/bin/env bash
# usage: ranked-waiter.sh <name> <rank> <log> <rowdir>
# env: SQ_LIB, SQ_POINTS, SQ_MUTANT (colon list of files sourced after the lib),
#      SQ_INSIDE (dir), SQ_CHILD (1: also run a re-entrant child call)
set -u
name="$1" rank="$2" log="$3" rowdir="$4"
unset HIMMEL_SUITE_SLOT_HELD
export HIMMEL_TEST_FIXTURE=1 HIMMEL_SUITE_SEM_BARRIER="$rowdir" HIMMEL_SUITE_SEM_BARRIER_POINTS="${SQ_POINTS:-}"
export SQ_ROWDIR="$rowdir"
# shellcheck disable=SC1090
. "$SQ_LIB"
if [ -n "${SQ_MUTANT:-}" ]; then
    oldifs=$IFS; IFS=:
    for m in $SQ_MUTANT; do
        # shellcheck disable=SC1090
        . "$m"
    done
    IFS=$oldifs
fi
s=$(date +%s)
printf '%s %s invoked start=%s\n' "$name" "$$" "$s" >>"$log"
suite_sem_acquire_ranked fast-local "hint $name" "$rank"; rc=$?
e=$(date +%s)
if [ "$rc" -ne 0 ]; then
    printf '%s %s rc=%s grant=%s waited=%s deadline=%s end=%s\n' \
        "$name" "$$" "$rc" "$SUITE_SEM_GRANT" "$SUITE_SEM_WAITED" "$SUITE_SEM_DEADLINE" "$e" >>"$log"
    exit 0
fi
printf '%s %s acquired grant=%s waited=%s deadline=%s end=%s at=%s\n' \
    "$name" "$$" "$SUITE_SEM_GRANT" "$SUITE_SEM_WAITED" "$SUITE_SEM_DEADLINE" "$e" "$SUITE_SEM_ACQUIRED_AT" >>"$log"
if [ -n "${SQ_INSIDE:-}" ]; then
    : >"$SQ_INSIDE/$$"
    printf '%s %s inside=%s\n' "$name" "$$" "$(find "$SQ_INSIDE" -type f | wc -l | tr -d ' ')" >>"$log"
fi
if [ "${SQ_CHILD:-}" = 1 ]; then
    # shellcheck disable=SC2016  # expands in the child shell
    bash -c '. "$1"; suite_sem_acquire_ranked fast-local hint 5; printf "child rc=%s grant=%s\n" "$?" "$SUITE_SEM_GRANT"' _ "$SQ_LIB" >>"$log" 2>&1
fi
i=0
while [ ! -e "$rowdir/release.$name" ] && [ "$i" -lt 1500 ]; do sleep 0.1; i=$((i + 1)); done
[ -z "${SQ_INSIDE:-}" ] || rm -f "$SQ_INSIDE/$$"
suite_sem_release
exit 0
EOS

MUT_DIR="$SCRATCH/mutants"
mkdir -p "$MUT_DIR"
MUT_COUNT="$MUT_DIR/count.sh"
cat >"$MUT_COUNT" <<'EOS'
eval "$(declare -f _suite_sem_try_all | sed '1s/_suite_sem_try_all/_suite_sem_try_all_orig/')"
_suite_sem_try_all() { printf 'x\n' >>"$SQ_ROWDIR/tries.$$"; _suite_sem_try_all_orig "$@"; }
EOS
MUT_DECIDE0="$MUT_DIR/decide0.sh"
printf '_suite_sem_rank_decide() { return 0; }\n' >"$MUT_DECIDE0"
MUT_EARLY="$MUT_DIR/early-commit.sh"
cat >"$MUT_EARLY" <<'EOS'
eval "$(declare -f _suite_sem_barrier | sed '1s/_suite_sem_barrier/_suite_sem_barrier_orig/')"
_suite_sem_barrier() {
    if [ "$1" = granted ] && [ -n "$_SQ_OLDEST" ] && [ "$_SQ_NAME" != "$_SQ_OLDEST" ]; then
        printf '%s %s\n' "$((_SQ_COUNT + 1))" "$_SQ_OLDEST" >"$_SQ_QUEUE/streak"
    fi
    _suite_sem_barrier_orig "$@"
}
EOS
MUT_NOCHECK="$MUT_DIR/nocheck.sh"
cat >"$MUT_NOCHECK" <<'EOS'
_suite_sem_note_grant() {
    local cnt
    if [ "$_SQ_NAME" = "$_SQ_OLDEST" ] || [ -z "$_SQ_OLDEST" ]; then cnt='0 -'; else cnt="$((_SQ_COUNT + 1)) $_SQ_OLDEST"; fi
    printf '%s\n' "$cnt" >"$_SQ_QUEUE/streak"
    rm -f "$_SQ_OWN"
    _suite_sem_finish ranked 0
}
EOS
MUT_PLAINMV="$MUT_DIR/plain-mv.sh"
cat >"$MUT_PLAINMV" <<'EOS'
_suite_sem_note_grant() {
    printf '0 -\n' >"$_SQ_QUEUE/.s.$$"
    mv -f "$_SQ_QUEUE/.s.$$" "$_SQ_QUEUE/streak"
    rm -f "$_SQ_OWN"
    _suite_sem_finish uncontended 0
}
EOS
MUT_RESTART="$MUT_DIR/restart-budget.sh"
cat >"$MUT_RESTART" <<'EOS'
_suite_sem_queue_fallback() {
    local rc
    [ -z "$_SQ_OWN" ] || rm -f "$_SQ_OWN" 2>/dev/null
    printf 'suite-semaphore: queue unavailable (%s); waiting unranked\n' "$1" >&2
    if _suite_sem_acquire_until "$_SQ_LABEL" "$_SQ_HINT" "$(( $(date +%s) + ${SUITE_LOCK_WAIT:-0} ))"; then rc=0; else rc=$?; fi
    _suite_sem_finish fallback "$rc"
}
EOS
MUT_REAPDEL="$MUT_DIR/reap-delete.sh"
cat >"$MUT_REAPDEL" <<'EOS'
_suite_sem_reap() { rm -f "$_SQ_QUEUE/$1"; return 0; }
EOS

skip() { echo "SKIP $1"; }
SQ_ROOT=0
[ "$(id -u)" = 0 ] && SQ_ROOT=1

RQN=0; RB=''; SEM=''; LOG=''; QD=''; RQ_BAD=0; RQ_ROW=''; RQ_NAMES=''; RQ_KILLED=''; RQ_MUT=''; RQ_INSIDE=''
rq_new() {
    RQN=$((RQN + 1))
    RQ_ROW="$1"; RQ_BAD=0; RQ_NAMES=''; RQ_KILLED=''; RQ_MUT=''; RQ_INSIDE=''
    RB="$SCRATCH/rq-$RQN"; SEM="$RB/sem"; LOG="$RB/order.log"; QD="$SEM/queue"
    mkdir -p "$RB" "$SEM"
    : >"$LOG"
}
rq_start() {
    local name="$1" rank="$2"; shift 2
    env -u HIMMEL_SUITE_SLOT_HELD -u SUITE_LOCK_WAIT -u HIMMEL_SUITE_SLOT_TTL \
        HIMMEL_SUITE_SEMAPHORE_DIR="$SEM" HIMMEL_SUITE_SLOTS=1 HIMMEL_SUITE_SLOT_POLL=1 SUITE_LOCK_WAIT=120 \
        SQ_LIB="$SQ_LIB" SQ_MUTANT="$RQ_MUT" SQ_INSIDE="${RQ_INSIDE:-}" "$@" \
        bash "$SQ_DRV" "$name" "$rank" "$LOG" "$RB" >"$RB/$name.out" 2>"$RB/$name.err" </dev/null &
    printf '%s' "$!" >"$RB/$name.pid"
    BG_PIDS="$BG_PIDS $!"
    RQ_NAMES="$RQ_NAMES $name"
}
rq_pid() { cat "$RB/$1.pid"; }
rq_until() {
    local i=0
    [ "$RQ_BAD" -eq 0 ] || return 1
    while [ "$i" -lt 300 ]; do
        "$@" && return 0
        sleep 0.1
        i=$((i + 1))
    done
    RQ_BAD=1
    printf '  timeout [%s] waiting: %s\n' "$RQ_ROW" "$*"
    return 1
}
rq_check() {
    local d="$1"; shift
    "$@" && return 0
    RQ_BAD=1
    printf '  not ok [%s]: %s\n' "$RQ_ROW" "$d"
    return 1
}
rq_eq() {
    [ "$2" = "$3" ] && return 0
    RQ_BAD=1
    printf '  not ok [%s]: %s: got [%s] want [%s]\n' "$RQ_ROW" "$1" "$2" "$3"
    return 1
}
rq_has_log() { grep -Eq "$1" "$LOG"; }
rq_has_file() { [ -e "$1" ]; }
rq_no_file() { [ ! -e "$1" ] && [ ! -L "$1" ]; }
rq_acquired() { grep -Eq "^$1 [0-9]+ acquired" "$LOG"; }
rq_returned() { grep -Eq "^$1 [0-9]+ (acquired|rc=)" "$LOG"; }
rq_visit() { [ -e "$RB/$(rq_pid "$1").$2.$3" ]; }
rq_wait_visit() { rq_until rq_visit "$1" "$2" "$3"; }
rq_go() { [ "$RQ_BAD" -eq 0 ] || return 0; : >"$RB/$(rq_pid "$1").$2.$3.go"; }
rq_open() { printf '%s\n' "$3" >"$RB/$(rq_pid "$1").$2.open"; }
rq_release() { : >"$RB/release.$1"; }
rq_kill() { kill -KILL "$(rq_pid "$1")" 2>/dev/null; wait "$(rq_pid "$1")" 2>/dev/null; RQ_KILLED="$RQ_KILLED $1"; }
rq_order() { sed -n 's/^\([A-Za-z0-9]*\) [0-9]* acquired.*/\1/p' "$LOG" | tr '\n' ' ' | sed 's/ $//'; }
rq_line() { grep -E "^$1 [0-9]+ (acquired|rc=)" "$LOG" | tail -1; }
rq_field() { rq_line "$1" | tr ' ' '\n' | sed -n "s/^$2=//p" | tail -1; }
rq_start_field() { grep -E "^$1 [0-9]+ invoked" "$LOG" | tail -1 | sed -n 's/.*start=//p'; }
rq_errcount() { grep -c -- "$2" "$RB/$1.err" 2>/dev/null || true; }
rq_streak() { cat "$QD/streak" 2>/dev/null; }
rq_ticket_names() { find "$QD" -maxdepth 1 -name 't.*' 2>/dev/null | sed 's|.*/||' | LC_ALL=C sort; }
rq_ticket_of() { rq_ticket_names | grep -E -- "-$(rq_pid "$1")-" | head -1; }
rq_mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null; }
rq_ident() {
    # shellcheck disable=SC2016  # expands in the child shell
    bash -c '. "$1/scripts/lib/proc-tree.sh"; proc_tree_process_identity "$2"' _ "$REPO_ROOT" "$1"
}
rq_sleeper() {
    sleep 120 &
    RQ_SLEEPER=$!
    BG_PIDS="$BG_PIDS $RQ_SLEEPER"
}
rq_slot_owner() { sed -n 's/^pid=//p' "$SEM/slot-1/owner" 2>/dev/null; }
rq_slot_free() { [ ! -e "$SEM/slot-1" ]; }
rq_count_acquired() { grep -Ec ' acquired ' "$LOG" || true; }
rq_nth_acquired() { grep -E ' acquired ' "$LOG" | sed -n "${1}p" | cut -d' ' -f1; }
rq_have_n_acquired() { [ "$(rq_count_acquired)" -ge "$1" ]; }
rq_drain() {
    local i=1 who
    while [ "$i" -le "$1" ]; do
        rq_until rq_have_n_acquired "$i" || return 1
        who=$(rq_nth_acquired "$i")
        rq_release "$who"
        i=$((i + 1))
    done
}
rq_end() {
    local n pid i k
    for n in $RQ_NAMES; do rq_release "$n"; done
    for n in $RQ_NAMES; do
        case " $RQ_KILLED " in *" $n "*) continue ;; esac
        pid=$(rq_pid "$n")
        i=0
        while kill -0 "$pid" 2>/dev/null && [ "$i" -lt 300 ]; do sleep 0.1; i=$((i + 1)); done
        if kill -0 "$pid" 2>/dev/null; then
            kill -KILL "$pid" 2>/dev/null
            RQ_BAD=1
            printf '  not ok [%s]: %s did not exit\n' "$RQ_ROW" "$n"
        fi
        wait "$pid" 2>/dev/null || true
    done
    for k in "$RB"/*.err; do
        [ -e "$k" ] || continue
        if grep -q 'barrier timeout' "$k"; then
            RQ_BAD=1
            printf '  not ok [%s]: barrier timeout in %s\n' "$RQ_ROW" "${k##*/}"
        fi
    done
    [ -z "${RQ_SLEEPER:-}" ] || kill -KILL "$RQ_SLEEPER" 2>/dev/null
    chmod -R u+rwx "$RB" 2>/dev/null || true
    [ "$RQ_BAD" -eq 0 ]
}
rq_pass_row() {
    local label="$1" fn="$2"
    RQ_EXTRA_MUT=''
    if [ -n "${SQ_ONLY:-}" ] && ! [[ $label =~ $SQ_ONLY ]]; then return 0; fi
    if "$fn"; then pass "$label"; else fail "$label"; fi
}
rq_control() {
    if [ -n "${SQ_ONLY:-}" ] && ! [[ "$1 control" =~ $SQ_ONLY ]]; then return 0; fi
    RQ_EXTRA_MUT="$4"
    if "$3" >/dev/null 2>&1; then
        fail "CONTROL $1 $2 did not fail"
    else
        pass "CONTROL $1 $2 failed as expected"
    fi
    RQ_EXTRA_MUT=''
}
RQ_EXTRA_MUT=''
rq_mut() {
    local m="$1"
    [ -z "$RQ_EXTRA_MUT" ] || m="${m:+$m:}$RQ_EXTRA_MUT"
    RQ_MUT="$m"
}
rq_hold() {
    rq_start H 0
    rq_until rq_acquired H
}
rq_enq() {
    local name="$1" rank="$2" points="$3"; shift 3
    rq_start "$name" "$rank" "SQ_POINTS=enqueued${points:+,$points}" "$@"
    rq_wait_visit "$name" enqueued 1
    rq_go "$name" enqueued 1
    rq_open "$name" enqueued 1
    rq_until rq_ticket_exists "$name"
}
rq_ticket_exists() { [ -n "$(rq_ticket_of "$1")" ]; }

rq_not() { ! "$@"; }
rq_no_tickets() { [ -z "$(rq_ticket_names)" ]; }
rq_grep_err() { grep -q -- "$2" "$RB/$1.err"; }
rq_not_inside() { ! grep -Eq 'inside=([2-9]|[1-9][0-9])' "$LOG"; }
sq_order_of() { bash -c '. "$1"; suite_sem_queue_order "$2"' _ "$SQ_LIB" "$1" 2>"$RB/qo.err" | tr '\n' ' '; }
sq_tree_sum() { (find "$1" | LC_ALL=C sort; find "$1" -type f -exec cat {} +) 2>/dev/null | cksum; }

sq1() {
    rq_new SQ1; rq_mut ''
    rq_hold
    rq_enq L 9 ''
    rq_enq A 0 ''
    rq_release H
    rq_until rq_acquired A
    rq_release A
    rq_until rq_acquired L
    rq_eq 'order' "$(rq_order)" 'H A L'
    rq_eq 'A grant' "$(rq_field A grant)" ranked
    rq_eq 'L grant' "$(rq_field L grant)" ranked
    rq_end
}

sq2a() {
    rq_new SQ2a; rq_mut ''
    local q="$RB/q" q2="$RB/q2" t0="t.0.0000000002.n2" t9="t.9.0000000001.n1" ident before after
    mkdir -p "$q" "$q2"
    rq_sleeper
    ident=$(rq_ident "$RQ_SLEEPER")
    printf 'pid=%s\nidentity=%s\n' "$RQ_SLEEPER" "$ident" >"$q/$t9"
    printf 'pid=%s\nidentity=%s\n' "$RQ_SLEEPER" "$ident" >"$q/$t0"
    before=$(sq_tree_sum "$q")
    printf '3 %s\n' "$t9" >"$q/streak"
    rq_eq 'count 3 keeps rank order' "$(sq_order_of "$q")" "$t0 $t9 "
    printf '4 %s\n' "$t9" >"$q/streak"
    rq_eq 'count 4 puts the oldest first' "$(sq_order_of "$q")" "$t9 $t0 "
    printf '4 t.9.0000000001.other\n' >"$q/streak"
    rq_eq 'a stale oldest name is ignored' "$(sq_order_of "$q")" "$t0 $t9 "
    printf 'x\n' >"$q/streak"
    rq_eq 'malformed streak reads as 0' "$(sq_order_of "$q")" "$t0 $t9 "
    rm -f "$q/streak"
    mkdir "$q/streak"
    rq_eq 'directory streak reads as 0' "$(sq_order_of "$q")" "$t0 $t9 "
    rq_check 'no stderr' test ! -s "$RB/qo.err"
    rmdir "$q/streak"
    after=$(sq_tree_sum "$q")
    rq_eq 'the function writes nothing' "$after" "$before"
    printf 'pid=%s\nidentity=%s\n' "$RQ_SLEEPER" "$ident" >"$q2/t.5.0000000004.b"
    printf 'pid=%s\nidentity=%s\n' "$RQ_SLEEPER" "$ident" >"$q2/t.5.0000000003.a"
    rq_eq 'equal ranks list in seq order' "$(sq_order_of "$q2")" 't.5.0000000003.a t.5.0000000004.b '
    rq_end
}

sq2c() {
    rq_new SQ2c; rq_mut ''
    local lname a who i=1
    rq_hold
    rq_enq L 9 ''
    lname=$(rq_ticket_of L)
    for a in A1 A2 A3 A4 A5; do rq_enq "$a" 0 ''; done
    rq_release H
    for who in A1 A2 A3 A4; do
        rq_until rq_acquired "$who"
        rq_eq "streak after $who" "$(rq_streak)" "$i $lname"
        rq_release "$who"
        i=$((i + 1))
    done
    rq_until rq_acquired L
    rq_eq 'L grant' "$(rq_field L grant)" aged
    rq_eq 'streak after L' "$(rq_streak)" '0 -'
    rq_release L
    rq_until rq_acquired A5
    rq_eq 'order' "$(rq_order)" 'H A1 A2 A3 A4 L A5'
    rq_end
}

sq2d() {
    rq_new SQ2d; rq_mut ''

    rq_hold
    rq_start L 9 SQ_POINTS=pre-try,yielded
    rq_wait_visit L pre-try 1
    rq_start A 0 SQ_POINTS=pre-try
    rq_wait_visit A pre-try 1
    rq_release H
    rq_until rq_slot_free
    rq_go L pre-try 1
    rq_wait_visit L yielded 1
    rq_check 'slot free while L is paused' rq_slot_free
    rq_check 'L has not acquired' rq_not rq_has_log '^L [0-9]+ acquired'
    rq_go A pre-try 1
    rq_until rq_acquired A
    rq_go L yielded 1
    rq_open L pre-try 1; rq_open L yielded 1; rq_open A pre-try 1
    rq_release A
    rq_until rq_acquired L
    rq_eq 'order' "$(rq_order)" 'H A L'
    rq_end
}

sq2e() {
    rq_new SQ2e; rq_mut ''

    local lname
    rq_hold
    rq_start L 9 SQ_POINTS=pre-try
    rq_wait_visit L pre-try 1
    lname=$(rq_ticket_of L)
    printf '3 %s\n' "$lname" >"$QD/streak"
    rq_start A 1 SQ_POINTS=pre-try,yielded
    rq_wait_visit A pre-try 1
    rq_start B 0 SQ_POINTS=pre-try
    rq_wait_visit B pre-try 1
    rq_release H
    rq_until rq_slot_free
    rq_go B pre-try 1
    rq_until rq_acquired B
    rq_eq 'streak after B' "$(rq_streak)" "4 $lname"
    rq_release B
    rq_until rq_slot_free
    rq_go A pre-try 1
    rq_wait_visit A yielded 1
    rq_go L pre-try 1
    rq_until rq_acquired L
    rq_go A yielded 1
    rq_open L pre-try 1; rq_open A pre-try 1; rq_open A yielded 1
    rq_release L
    rq_until rq_acquired A
    rq_eq 'order' "$(rq_order)" 'H B L A'
    rq_eq 'L grant' "$(rq_field L grant)" aged
    rq_end
}

sq2fa() {
    rq_new SQ2f-a; rq_mut ''
    rq_start W 0 SQ_POINTS=granted
    rq_wait_visit W granted 1
    rq_kill W
    rq_start X 9 SUITE_LOCK_WAIT=10
    rq_until rq_acquired X
    rq_check 'X names the slot reclaim' rq_grep_err X 'reclaimed slot-1'
    rq_release X
    rq_until rq_slot_free
    rq_check 'no ticket of W or X remains' rq_no_tickets
    rq_end
}

sq2fb() {
    rq_new SQ2f-b; rq_mut ''
    local oname
    rq_hold
    rq_enq O 9 ''
    oname=$(rq_ticket_of O)
    printf '2 %s\n' "$oname" >"$QD/streak"
    rq_enq W 0 granted
    rq_enq X 0 ''
    rq_release H
    rq_wait_visit W granted 1
    rq_eq 'streak while W is paused' "$(rq_streak)" "2 $oname"
    rq_kill W
    rq_eq 'streak after the kill' "$(rq_streak)" "2 $oname"
    rq_until rq_acquired X
    rq_eq 'streak after X' "$(rq_streak)" "3 $oname"
    rq_release X
    rq_until rq_acquired O
    rq_eq 'streak after O' "$(rq_streak)" '0 -'
    rq_end
}

sq2g() {
    rq_new SQ2g; rq_mut ''
    local i=0 wpid
    rq_start W 9 SQ_POINTS=holding
    rq_wait_visit W holding 1
    wpid=$(rq_pid W)
    rq_start X 0 SQ_POINTS=holding
    rq_until rq_ticket_exists X
    while [ "$i" -lt 5 ]; do
        sleep 1
        rq_eq 'slot owner stays W' "$(rq_slot_owner)" "$wpid"
        rq_check 'X has no holding visit' rq_no_file "$RB/$(rq_pid X).holding.1"
        rq_check 'no reclaim line' rq_not rq_grep_err X reclaimed
        i=$((i + 1))
    done
    rq_go W holding 1
    rq_wait_visit X holding 1
    rq_go X holding 1
    rq_open W holding 1; rq_open X holding 1
    rq_until rq_acquired X
    rq_release X
    rq_until rq_acquired W
    rq_eq 'order' "$(rq_order)" 'X W'
    rq_end
}

sq2h() {
    rq_new SQ2h; rq_mut ''
    local oname
    RQ_INSIDE="$RB/inside"; mkdir -p "$RQ_INSIDE"
    rq_hold
    rq_enq O 9 ''
    oname=$(rq_ticket_of O)
    printf '2 %s\n' "$oname" >"$QD/streak"
    rq_enq W 0 granted
    rq_release H
    rq_wait_visit W granted 1
    rq_start X 9 SQ_POINTS=yielded HIMMEL_SUITE_SLOT_TTL=2
    rq_until rq_grep_err X reclaimed
    rq_wait_visit X yielded 1
    rq_go W granted 1
    rq_wait_visit W granted 2
    rq_eq 'W printed one slot lost line' "$(rq_errcount W 'slot lost')" 1
    rq_eq 'streak unchanged at the rendezvous' "$(rq_streak)" "2 $oname"
    rq_check 'W has not acquired' rq_not rq_has_log '^W [0-9]+ acquired'
    rq_eq 'owner is W again' "$(rq_slot_owner)" "$(rq_pid W)"
    rq_go W granted 2; rq_open W granted 2; rq_go X yielded 1; rq_open X yielded 1
    rq_until rq_acquired W
    rq_eq 'streak after W' "$(rq_streak)" "3 $oname"
    rq_release W
    rq_until rq_acquired O
    rq_eq 'streak after O' "$(rq_streak)" '0 -'
    rq_release O
    rq_until rq_acquired X
    rq_eq 'order' "$(rq_order)" 'H W O X'
    rq_check 'inside counter stays 1' rq_not_inside
    rq_end
}

sq3_variant() {
    local v="$1"
    rq_new "SQ3$v"; rq_mut ''
    local -a extra=()
    case "$v" in
        a) : >"$QD" ;;
        b) mkdir -p "$RB/qtarget"; ln -s "$RB/qtarget" "$QD" ;;
        c) mkdir -p "$QD"; chmod 000 "$QD" ;;
        d) mkdir -p "$QD"; : >"$QD/seq.d" ;;
        e)
            mkdir -p "$RB/shim"
            printf '#!/bin/sh\nexit 1\n' >"$RB/shim/ps"
            chmod +x "$RB/shim/ps"
            extra=("PATH=$RB/shim:$PATH")
            ;;
    esac
    rq_start W 3 ${extra[@]+"${extra[@]}"}
    rq_until rq_acquired W
    rq_eq 'rc 0 grant fallback' "$(rq_field W grant)" fallback
    rq_eq 'one queue unavailable line' "$(rq_errcount W 'queue unavailable')" 1
    rq_end
}

sq3_held() {
    rq_new SQ3-held; rq_mut ''
    local d e
    : >"$QD"
    rq_hold
    rq_start W 3 SUITE_LOCK_WAIT=2
    rq_until rq_returned W
    d=$(rq_field W deadline); e=$(rq_field W end)
    rq_eq 'rc 75' "$(rq_field W rc)" 75
    rq_eq 'grant fallback' "$(rq_field W grant)" fallback
    rq_check 'returns no later than deadline + 1' test "$e" -le "$((d + 1))"
    rq_eq 'one busy report' "$(rq_errcount W '^ERR suite-semaphore: all')" 1
    rq_eq 'one queue unavailable line' "$(rq_errcount W 'queue unavailable')" 1
    rq_end
}

sq3_lockdir() {
    rq_new SQ3-lockdir; rq_mut ''
    : >"$RB/semfile"
    rq_start W 3 HIMMEL_SUITE_SEMAPHORE_DIR="$RB/semfile"
    rq_until rq_returned W
    rq_eq 'rc 2' "$(rq_field W rc)" 2
    rq_eq 'grant error' "$(rq_field W grant)" error
    rq_check 'no queue written' rq_no_file "$RB/semfile/queue"
    rq_end
}

sq3m() {
    rq_new "SQ3m-$1"; rq_mut ''
    local s d e tk
    rq_hold
    rq_start W 5 SUITE_LOCK_WAIT=12 SQ_POINTS=enqueued
    rq_until rq_has_log '^W [0-9]+ invoked'
    s=$(rq_start_field W)
    rq_wait_visit W enqueued 1
    rq_go W enqueued 1; rq_open W enqueued 1
    rq_until rq_ticket_exists W
    tk="$QD/$(rq_ticket_of W)"
    rq_until sq_mtime_at_least "$tk" "$((s + 4))"
    mv "$QD" "$RB/qold"
    : >"$QD"
    if [ "$1" = release ]; then
        while [ "$(date +%s)" -lt "$((s + 8))" ]; do sleep 0.2; done
        rq_release H
    fi
    rq_until rq_returned W
    d=$(rq_field W deadline); e=$(rq_field W end)
    rq_check 'deadline is start + 12 or 13' test "$((d - s))" -ge 12 -a "$((d - s))" -le 13
    rq_eq 'one queue unavailable line' "$(rq_errcount W 'queue unavailable')" 1
    rq_eq 'grant fallback' "$(rq_field W grant)" fallback
    if [ "$1" = held ]; then
        rq_eq 'rc 75' "$(rq_field W rc)" 75
        rq_eq 'one busy report' "$(rq_errcount W '^ERR suite-semaphore: all')" 1
        rq_check 'e in [d, d+1]' test "$e" -ge "$d" -a "$e" -le "$((d + 1))"
    else
        rq_check 'acquired before the deadline' rq_acquired W
        rq_check 'e before d' test "$e" -lt "$d"
        rq_eq 'W owns slot-1' "$(rq_slot_owner)" "$(rq_pid W)"
    fi

    rq_end
}
sq_mtime_at_least() { local m; m=$(rq_mtime "$1"); [ -n "$m" ] && [ "$m" -ge "$2" ]; }

sq3g() {
    rq_new SQ3g; rq_mut "$MUT_COUNT"
    rq_start W 3 SQ_POINTS=holding
    rq_wait_visit W holding 1
    chmod 000 "$QD"
    rq_go W holding 1; rq_open W holding 1
    rq_until rq_acquired W
    rq_eq 'grant degraded' "$(rq_field W grant)" degraded
    rq_eq 'one queue degraded line' "$(rq_errcount W 'queue degraded')" 1
    rq_eq 'W owns slot-1' "$(rq_slot_owner)" "$(rq_pid W)"
    chmod 755 "$QD"
    rq_check 'streak untouched' rq_no_file "$QD/streak"
    rq_eq 'one real slot try' "$(wc -l <"$RB/tries.$(rq_pid W)" | tr -d ' ')" 1
    rq_end
}

sq3p() {
    rq_new SQ3p; rq_mut "$MUT_COUNT"
    mkdir -p "$QD/streak"
    : >"$QD/streak/sentinel"
    rq_start W 3
    rq_until rq_acquired W
    rq_eq 'grant degraded' "$(rq_field W grant)" degraded
    rq_eq 'one queue degraded (streak line' "$(rq_errcount W 'queue degraded (streak')" 1
    rq_eq 'W owns slot-1' "$(rq_slot_owner)" "$(rq_pid W)"
    rq_check 'streak is still a directory' test -d "$QD/streak"
    rq_eq 'streak contents unchanged' "$(ls "$QD/streak")" sentinel
    rq_eq 'one real slot try' "$(wc -l <"$RB/tries.$(rq_pid W)" | tr -d ' ')" 1
    rq_end
}

sq3w() {
    rq_new SQ3w; rq_mut "$MUT_COUNT"
    mkdir -p "$QD"
    printf '0 -\n' >"$QD/streak"
    rq_start W 3 SQ_POINTS=granted
    rq_wait_visit W granted 1
    rm -f "$QD/streak"
    mkdir "$QD/streak"
    : >"$QD/streak/sentinel"
    rq_go W granted 1; rq_open W granted 1
    rq_until rq_acquired W
    rq_eq 'grant degraded' "$(rq_field W grant)" degraded
    rq_eq 'one queue degraded (streak line' "$(rq_errcount W 'queue degraded (streak')" 1
    rq_eq 'W owns slot-1' "$(rq_slot_owner)" "$(rq_pid W)"
    rq_eq 'directory holds only the sentinel' "$(ls -A "$QD/streak")" sentinel
    rq_eq 'one real slot try' "$(wc -l <"$RB/tries.$(rq_pid W)" | tr -d ' ')" 1
    rq_check 'own ticket removed' rq_no_tickets
    rq_end
}

sq3k() {
    rq_new SQ3k; rq_mut ''
    mkdir -p "$QD/seq.d/1"
    rq_start W 3 SQ_POINTS=granted
    rq_wait_visit W granted 1
    chmod 555 "$QD/seq.d"
    rq_go W granted 1; rq_open W granted 1
    rq_until rq_acquired W
    chmod 755 "$QD/seq.d"
    rq_eq 'grant uncontended' "$(rq_field W grant)" uncontended
    rq_eq 'streak committed' "$(rq_streak)" '0 -'
    rq_eq 'one queue cleanup failed line' "$(rq_errcount W 'queue cleanup failed')" 1
    rq_check 'kept number was 2' test -d "$QD/seq.d/2"
    rq_end
}

sq3r() {
    rq_new SQ3r; rq_mut ''
    local lname
    rq_hold
    rq_enq L 9 ''
    lname=$(rq_ticket_of L)
    rq_enq A 0 ''
    printf 'x y\n' >"$QD/streak"
    rq_release H
    rq_until rq_acquired A
    rq_eq 'A grant ranked' "$(rq_field A grant)" ranked
    rq_eq 'one malformed warning' "$(rq_errcount A 'streak malformed; reset')" 1
    rq_eq 'streak after A' "$(rq_streak)" "1 $lname"
    rq_end
}

sq3x_a() {
    rq_new SQ3x-a; rq_mut "$MUT_COUNT"
    : >"$QD"
    rq_hold
    rq_start W 3 SUITE_LOCK_WAIT=0
    rq_until rq_returned W
    rq_eq 'rc 75' "$(rq_field W rc)" 75
    rq_eq 'grant fallback' "$(rq_field W grant)" fallback
    rq_eq 'one real slot try' "$(wc -l <"$RB/tries.$(rq_pid W)" | tr -d ' ')" 1
    rq_eq 'one queue unavailable line' "$(rq_errcount W 'queue unavailable')" 1
    rq_eq 'one busy report' "$(rq_errcount W '^ERR suite-semaphore: all')" 1
    rq_release H
    rq_until rq_slot_free
    rq_start V 3 SUITE_LOCK_WAIT=0
    rq_until rq_acquired V
    rq_eq 'free slot: grant fallback' "$(rq_field V grant)" fallback
    rq_end
}

sq3x_b() {
    rq_new SQ3x-b; rq_mut ''
    rq_start W 3 SUITE_LOCK_WAIT=1 HIMMEL_SUITE_SEM_BARRIER_MAX=30 SQ_POINTS=pre-try
    rq_wait_visit W pre-try 1
    sleep 3
    rq_check 'no barrier timeout while pending' rq_not rq_grep_err W 'barrier timeout'
    rq_check 'visit still pending' rq_not rq_returned W
    rq_go W pre-try 1; rq_open W pre-try 1
    rq_until rq_returned W
    rq_eq 'rc 75' "$(rq_field W rc)" 75
    rq_eq 'grant expired' "$(rq_field W grant)" expired
    rq_check 'no slot' rq_slot_free
    rq_check 'no ticket' rq_no_tickets
    rq_end
}

sq3e_non() {
    rq_new SQ3e-non; rq_mut ''
    local s d r ack
    rq_start A 0 SQ_POINTS=pre-try
    rq_wait_visit A pre-try 1
    rq_start W 9 SUITE_LOCK_WAIT=3 SQ_POINTS=holding
    rq_until rq_has_log '^W [0-9]+ invoked'
    s=$(rq_start_field W)
    rq_wait_visit W holding 1
    ack=$(date +%s)
    while [ "$(date +%s)" -lt "$((s + 5))" ] || [ "$(date +%s)" -lt "$((ack + 4))" ]; do sleep 0.2; done
    r=$(date +%s)
    rq_go W holding 1; rq_open W holding 1
    rq_until rq_returned W
    d=$(rq_field W deadline)
    rq_check 'released at least a second after the deadline' test "$r" -ge "$((d + 1))"
    rq_eq 'rc 75' "$(rq_field W rc)" 75
    rq_eq 'grant expired' "$(rq_field W grant)" expired
    rq_check 'W holds no slot' rq_slot_free
    rq_check 'W ticket removed' rq_not rq_ticket_exists W
    rq_go A pre-try 1; rq_open A pre-try 1
    rq_until rq_acquired A
    rq_end
}

sq3e_ent() {
    rq_new SQ3e-ent; rq_mut ''
    rq_start W 9 SUITE_LOCK_WAIT=1 SQ_POINTS=holding
    rq_wait_visit W holding 1
    sleep 3
    rq_go W holding 1; rq_open W holding 1
    rq_until rq_acquired W
    rq_eq 'grant uncontended' "$(rq_field W grant)" uncontended
    rq_end
}

sq4() {
    rq_new SQ4; rq_mut ''
    local r
    rq_hold
    rq_enq D 0 ''
    rq_kill D
    rq_start W 9
    rq_until rq_ticket_exists W
    r=$(date +%s)
    rq_release H
    rq_until rq_acquired W
    rq_eq 'W grant' "$(rq_field W grant)" uncontended
    rq_check 'within 6 s of the release' test "$(rq_field W end)" -le "$((r + 6))"
    rq_check "D's ticket is gone" rq_no_tickets
    rq_end
}

sq4a() {
    rq_new SQ4a; rq_mut ''
    local oname
    rq_hold
    rq_enq O 9 ''
    oname=$(rq_ticket_of O)
    rq_kill O
    printf '4 %s\n' "$oname" >"$QD/streak"
    rq_enq W 5 ''
    rq_enq V 5 ''
    rq_release H
    rq_until rq_acquired W
    rq_release W
    rq_until rq_acquired V
    rq_eq 'order' "$(rq_order)" 'H W V'
    rq_check "O's ticket is gone" rq_not test -e "$QD/$oname"
    rq_check 'no grant is aged' rq_not rq_has_log 'grant=aged'
    rq_end
}

sq4p() {
    rq_new "SQ4p-$1"; rq_mut ''

    local dname ident
    rq_start D 0 SQ_POINTS=enqueued
    rq_wait_visit D enqueued 1
    rq_until rq_ticket_exists D
    dname=$(rq_ticket_of D)
    rq_kill D
    if [ "$1" = a ]; then
        rq_start W 9 SQ_POINTS=pre-reap
    else
        rq_start W 9 SQ_POINTS=pre-reap,yielded
    fi
    rq_wait_visit W pre-reap 1
    if [ "$1" = a ]; then
        rm -f "$QD/$dname"
        rq_go W pre-reap 1; rq_open W pre-reap 1
        rq_until rq_acquired W
        rq_eq 'grant uncontended' "$(rq_field W grant)" uncontended
    else
        rq_sleeper
        ident=$(rq_ident "$RQ_SLEEPER")
        printf 'pid=%s\nidentity=%s\n' "$RQ_SLEEPER" "$ident" >"$QD/$dname"
        rq_go W pre-reap 1; rq_open W pre-reap 1
        rq_wait_visit W yielded 1
        rq_check 'rewritten ticket restored' grep -q "pid=$RQ_SLEEPER" "$QD/$dname"
        rq_check 'no tomb left' rq_no_tombs
        kill -KILL "$RQ_SLEEPER" 2>/dev/null
        rq_go W yielded 1; rq_open W yielded 1
        rq_until rq_acquired W
    fi
    rq_end
}
rq_no_tombs() { [ -z "$(find "$QD" -maxdepth 1 -name '.tomb.*' 2>/dev/null)" ]; }

sq4r() {
    rq_new SQ4r; rq_mut ''
    local r
    mkdir -p "$QD"
    rq_sleeper
    printf 'pid=%s\nidentity=%s\n' "$RQ_SLEEPER" 'posix:not the same process' >"$QD/t.0.0000000001.reuse-1-1"
    r=$(date +%s)
    rq_start W 9
    rq_until rq_acquired W
    rq_check 'within 8 s' test "$(rq_field W end)" -le "$((r + 8))"
    rq_check 'the reused-pid ticket is gone' rq_not test -e "$QD/t.0.0000000001.reuse-1-1"
    rq_end
}

rq_unsignalable_pid() {
    local p err
    for p in $(ps -e -o pid= 2>/dev/null); do
        err=$(export LC_ALL=C; kill -0 "$p" 2>&1 >/dev/null) || case "$err" in
            *"not permitted"*) printf '%s\n' "$p"; return 0 ;;
        esac
    done
    return 1
}

sq4u() {
    rq_new SQ4u; rq_mut ''
    local victim
    victim=$(rq_unsignalable_pid)
    mkdir -p "$QD"
    printf 'pid=%s\nidentity=%s\n' "$victim" 'posix:not that process' >"$QD/t.0.0000000001.eperm-1-1"
    rq_start W 9
    rq_until rq_ticket_exists W
    sleep 4
    rq_check 'W has not acquired while the ticket is fresh' rq_not rq_acquired W
    portable_touch_ago 2 "$QD/t.0.0000000001.eperm-1-1"
    rq_until rq_acquired W
    rq_check 'the inconclusive ticket still exists' test -e "$QD/t.0.0000000001.eperm-1-1"
    rq_end
}

sq5() {
    rq_new SQ5; rq_mut ''
    local ident r
    mkdir -p "$QD"
    rq_sleeper
    ident=$(rq_ident "$RQ_SLEEPER")
    printf 'pid=%s\nidentity=%s\n' "$RQ_SLEEPER" "$ident" >"$QD/t.0.0000000001.stall-1-1"
    portable_touch_ago 2 "$QD/t.0.0000000001.stall-1-1"
    r=$(date +%s)
    rq_start W 9
    rq_until rq_acquired W
    rq_check 'within 8 s' test "$(rq_field W end)" -le "$((r + 8))"
    rq_check 'the stalled ticket is kept' test -e "$QD/t.0.0000000001.stall-1-1"
    rq_end
    touch "$QD/t.0.0000000001.stall-1-1"
    rq_eq 'a touched ticket is listed first' "$(sq_order_of "$QD")" 't.0.0000000001.stall-1-1 '
    [ "$RQ_BAD" -eq 0 ]
}

sq6() {
    rq_new SQ6; rq_mut ''
    mkdir -p "$QD"
    : >"$QD/junk"
    : >"$QD/t.x.1"
    : >"$QD/t.0.0000000007"
    : >"$QD/t.0.0000000008.n"
    printf 'pid=abc\nidentity=x\n' >"$QD/t.0.0000000009.n"
    rq_start W 9
    rq_until rq_acquired W
    rq_eq 'grant uncontended' "$(rq_field W grant)" uncontended
    rq_eq 'nothing on stderr' "$(wc -c <"$RB/W.err" | tr -d ' ')" 0
    rq_check 'all five files still exist' test -e "$QD/junk" -a -e "$QD/t.x.1" -a -e "$QD/t.0.0000000007" -a -e "$QD/t.0.0000000008.n" -a -e "$QD/t.0.0000000009.n"
    rq_end
}

sq7() {
    rq_new SQ7; rq_mut ''
    local d e
    rq_hold
    rq_start W 4 SUITE_LOCK_WAIT=2
    rq_until rq_returned W
    d=$(rq_field W deadline); e=$(rq_field W end)
    rq_eq 'rc 75' "$(rq_field W rc)" 75
    rq_eq 'grant expired' "$(rq_field W grant)" expired
    rq_check 'e in [deadline, deadline + 2]' test "$e" -ge "$d" -a "$e" -le "$((d + 2))"
    rq_eq 'one busy report' "$(rq_errcount W '^ERR suite-semaphore: all')" 1
    rq_eq 'one queue: line' "$(rq_errcount W 'suite-semaphore: queue:')" 1
    rq_check 'no ticket of W' rq_no_tickets
    rq_end
}

sq8() {
    rq_new SQ8; rq_mut ''
    rq_hold
    rq_start W 4 SUITE_LOCK_WAIT=30
    sleep 2
    rq_release H
    rq_until rq_acquired W
    rq_check 'waited at least 1' test "$(rq_field W waited)" -ge 1
    rq_check 'acquired-at is set' test -n "$(rq_field W at)"
    rq_check 'deadline is set' test -n "$(rq_field W deadline)"
    rq_end || return 1
    rq_new SQ8-slots; rq_mut ''
    rq_start W 4 HIMMEL_SUITE_SLOTS=2
    rq_until rq_acquired W
    rq_eq 'grant uncontended' "$(rq_field W grant)" uncontended
    rq_check 'waited within the whole-second clock step' test "$(rq_field W waited)" -le 2
    rq_check 'no ticket' rq_no_tickets
    rq_end || return 1
    if [ "${BASH_VERSINFO[0]}" -ge 4 ]; then
        local rc
        # shellcheck disable=SC2016  # expands in the child shell
        env -u HIMMEL_SUITE_SLOT_HELD HIMMEL_SUITE_SEMAPHORE_DIR="$RB/sub-sem" HIMMEL_SUITE_SLOTS=1 \
            bash -c '. "$1"; ( suite_sem_acquire_ranked fast-local hint 3 ) 2>/dev/null' _ "$SQ_LIB"
        rc=$?
        [ "$rc" -eq 2 ]
    fi
}

sq9() {
    rq_new SQ9; rq_mut ''
    local before after rc
    mkdir -p "$QD/seq.d/7"
    rq_sleeper
    printf 'pid=%s\nidentity=%s\n' "$RQ_SLEEPER" "$(rq_ident "$RQ_SLEEPER")" >"$QD/t.0.0000000001.plain-1-1"
    printf '2 t.0.0000000001.plain-1-1\n' >"$QD/streak"
    before=$(sq_tree_sum "$QD")
    # shellcheck disable=SC2016  # expands in the child shell
    env -u HIMMEL_SUITE_SLOT_HELD HIMMEL_SUITE_SEMAPHORE_DIR="$SEM" HIMMEL_SUITE_SLOTS=1 \
        bash -c '. "$1"; suite_sem_acquire suite hint; echo rc=$?; suite_sem_release' _ "$SQ_LIB" >"$RB/plain.out" 2>&1
    rc=$(sed -n 's/^rc=//p' "$RB/plain.out")
    rq_eq 'plain acquire rc' "$rc" 0
    after=$(sq_tree_sum "$QD")
    rq_eq 'queue untouched' "$after" "$before"
    rq_end
}

sq15() {
    rq_new SQ15; rq_mut ''
    local dead dident live lident old=202001010000
    mkdir -p "$QD"
    sleep 120 & dead=$!
    dident=$(rq_ident "$dead")
    kill "$dead"; wait "$dead" 2>/dev/null || true
    rq_sleeper; live=$RQ_SLEEPER
    lident=$(rq_ident "$live")
    printf 'pid=%s\nidentity=%s\n' "$dead" "$dident" >"$QD/t.0.0000000001.deadold-1-1"
    printf 'pid=%s\nidentity=%s\n' "$dead" "$dident" >"$QD/t.0.0000000002.deadnew-1-1"
    printf 'garbage\n' >"$QD/t.0.0000000003.junkold-1-1"
    printf 'garbage\n' >"$QD/t.0.0000000004.junknew-1-1"
    printf 'pid=%s\nidentity=%s\n' "$live" "$lident" >"$QD/t.0.0000000005.liveold-1-1"
    touch -t "$old" "$QD/t.0.0000000001.deadold-1-1" "$QD/t.0.0000000003.junkold-1-1" "$QD/t.0.0000000005.liveold-1-1"
    rq_hold
    rq_start W 9 SQ_POINTS=enqueued
    rq_wait_visit W enqueued 1
    rq_check 'dead old ticket reaped' test ! -e "$QD/t.0.0000000001.deadold-1-1"
    rq_check 'ownerless old ticket reaped' test ! -e "$QD/t.0.0000000003.junkold-1-1"
    rq_check 'dead fresh ticket kept' test -e "$QD/t.0.0000000002.deadnew-1-1"
    rq_check 'ownerless fresh ticket kept' test -e "$QD/t.0.0000000004.junknew-1-1"
    rq_check 'live old ticket kept' test -e "$QD/t.0.0000000005.liveold-1-1"
    rq_go W enqueued 1
    rq_open W enqueued 1
    rq_end
}

sq10() {
    rq_new SQ10; rq_mut ''
    local n i=1
    RQ_INSIDE="$RB/inside"; mkdir -p "$RQ_INSIDE"
    rq_hold
    for n in D1:0 D2:9 D3:3 D4:0 D5:9 D6:5; do rq_enq "${n%%:*}" "${n##*:}" ''; done
    rq_release H
    rq_drain 7
    rq_until rq_have_n_acquired 7
    rq_check 'every logged count is 1' rq_not_inside
    rq_eq "seven inside lines" "$(grep -c inside=1 "$LOG")" 7
    rq_end
}

sq11() {
    rq_new SQ11; rq_mut ''
    rq_start H 3 SQ_CHILD=1
    rq_until rq_has_log '^child rc='
    rq_check 'child rc 0 grant reentrant' rq_has_log '^child rc=0 grant=reentrant'
    rq_check 'no ticket created by the child' rq_no_tickets
    rq_end
}

sq12a() {
    rq_new SQ12a; rq_mut ''
    local n1 n2 n3
    rq_hold
    rq_enq W1 5 ''
    rq_enq W2 5 ''
    n1=$(rq_ticket_of W1 | cut -d. -f3); n2=$(rq_ticket_of W2 | cut -d. -f3)
    rq_check 'distinct kept numbers' test "$n1" != "$n2"
    rq_check 'seq order' test "$n1" -lt "$n2"
    rq_release H
    rq_until rq_acquired W1
    rq_enq W3 5 ''
    n3=$(rq_ticket_of W3 | cut -d. -f3)
    rq_check 'a new waiter number exceeds all earlier numbers' test "$n3" -gt "$n2"
    rq_release W1
    rq_until rq_acquired W2
    rq_release W2
    rq_until rq_acquired W3
    rq_eq 'order' "$(rq_order)" 'H W1 W2 W3'

    rq_end
}

sq12b() {
    rq_new SQ12b; rq_mut ''
    local n1 n2
    rq_hold
    rq_start W1 5 SQ_POINTS=pre-claim
    rq_wait_visit W1 pre-claim 1
    rq_enq W2 5 ''
    rq_enq W3 0 ''
    rq_release H
    rq_until rq_acquired W3
    rq_check 'seq.d/2 was pruned' rq_no_file "$QD/seq.d/2"
    rq_go W1 pre-claim 1; rq_open W1 pre-claim 1
    rq_until rq_ticket_exists W1
    n1=$(rq_ticket_of W1 | cut -d. -f3); n2=$(rq_ticket_of W2 | cut -d. -f3)
    rq_eq 'W1 kept number is 4 (H took 1, W2 2, W3 3)' "$n1" 0000000004
    rq_eq 'W2 kept number is 2' "$n2" 0000000002
    rq_release W3
    rq_until rq_acquired W2
    rq_release W2
    rq_until rq_acquired W1
    rq_eq 'order' "$(rq_order)" 'H W3 W2 W1'
    rq_end
}

sq13a() {
    rq_new SQ13a; rq_mut ''
    rq_hold
    rq_enq W 5 ''
    mv "$QD" "$RB/qold"
    mkdir "$QD"
    rq_until rq_grep_err W 'queue unavailable'
    rq_release H
    rq_until rq_acquired W
    rq_eq 'one queue unavailable line' "$(rq_errcount W 'queue unavailable')" 1
    rq_eq 'grant fallback' "$(rq_field W grant)" fallback
    rq_end
}

sq13b() {
    rq_new SQ13b; rq_mut ''
    local wname rank n10 ident sum_before mt_before other
    rq_hold
    rq_start W 5 SQ_POINTS=pre-try
    rq_wait_visit W pre-try 1
    wname=$(rq_ticket_of W)
    rank=$(echo "$wname" | cut -d. -f2); n10=$(echo "$wname" | cut -d. -f3)
    mv "$QD" "$RB/qold"
    mkdir "$QD"
    rq_sleeper
    ident=$(rq_ident "$RQ_SLEEPER")
    other="t.$rank.$n10.other-1-1"
    printf 'pid=%s\nidentity=%s\n' "$RQ_SLEEPER" "$ident" >"$QD/$other"
    sum_before=$(cksum <"$QD/$other"); mt_before=$(rq_mtime "$QD/$other")
    rq_go W pre-try 1; rq_open W pre-try 1
    rq_until rq_grep_err W 'queue unavailable'
    rq_release H
    rq_until rq_acquired W
    rq_eq 'grant fallback' "$(rq_field W grant)" fallback
    rq_eq "S ticket bytes" "$(cksum <"$QD/$other")" "$sum_before"
    rq_eq "S ticket mtime" "$(rq_mtime "$QD/$other")" "$mt_before"
    rq_end
}

sq13c() {
    rq_new SQ13c; rq_mut ''
    local wname rank n10 ident other
    rq_start W 5 SQ_POINTS=holding
    rq_wait_visit W holding 1
    wname=$(rq_ticket_of W)
    rank=$(echo "$wname" | cut -d. -f2); n10=$(echo "$wname" | cut -d. -f3)
    mv "$QD" "$RB/qold"
    mkdir "$QD"
    rq_sleeper
    ident=$(rq_ident "$RQ_SLEEPER")
    other="t.$rank.$n10.other-1-1"
    printf 'pid=%s\nidentity=%s\n' "$RQ_SLEEPER" "$ident" >"$QD/$other"
    rq_go W holding 1; rq_open W holding 1
    rq_until rq_acquired W
    rq_eq 'grant degraded' "$(rq_field W grant)" degraded
    rq_eq 'W owns slot-1' "$(rq_slot_owner)" "$(rq_pid W)"
    rq_check 'S ticket present' test -e "$QD/$other"
    rq_eq 'S ticket content' "$(sed -n 's/^pid=//p' "$QD/$other")" "$RQ_SLEEPER"
    rq_end
}

rq_slot2_owner() { sed -n 's/^pid=//p' "$SEM/slot-2/owner" 2>/dev/null; }
rq_no_decide_lock() { [ ! -e "$QD/.decide.lock" ] && [ ! -e "$QD/.decide.lock.reclaim" ]; }
rq_hold2() {
    rq_start H1 0 HIMMEL_SUITE_SLOTS=2
    rq_until rq_acquired H1
    rq_start H2 0 HIMMEL_SUITE_SLOTS=2
    rq_until rq_acquired H2
}

sq14a() {
    rq_new SQ14a; rq_mut ''
    rq_hold2
    rq_eq 'H1 owns slot-1' "$(rq_slot_owner)" "$(rq_pid H1)"
    rq_eq 'H2 owns slot-2' "$(rq_slot2_owner)" "$(rq_pid H2)"
    rq_enq W 5 '' HIMMEL_SUITE_SLOTS=2
    sleep 2
    rq_check 'W is still queued' rq_not rq_acquired W
    rq_check 'W keeps its ticket' rq_ticket_exists W
    rq_release H1
    rq_until rq_acquired W
    rq_eq 'W took the freed slot-1' "$(rq_slot_owner)" "$(rq_pid W)"
    rq_eq 'H2 still owns slot-2' "$(rq_slot2_owner)" "$(rq_pid H2)"
    rq_eq 'order' "$(rq_order)" 'H1 H2 W'
    rq_check 'no ticket left' rq_no_tickets
    rq_check 'no decision lock left' rq_no_decide_lock
    rq_end
}

sq14b() {
    rq_new SQ14b; rq_mut ''
    rq_hold2
    rq_enq L 5 '' HIMMEL_SUITE_SLOTS=2
    rq_enq A 1 '' HIMMEL_SUITE_SLOTS=2
    rq_release H2
    rq_until rq_acquired A
    sleep 2
    rq_check 'L is still queued' rq_not rq_acquired L
    rq_release A
    rq_until rq_acquired L
    rq_eq 'order' "$(rq_order)" 'H1 H2 A L'
    rq_eq 'A grant' "$(rq_field A grant)" ranked
    rq_check 'no decision lock left' rq_no_decide_lock
    rq_end
}

sq14c() {
    rq_new SQ14c; rq_mut ''
    local lname a
    rq_hold2
    rq_enq L 9 '' HIMMEL_SUITE_SLOTS=2
    lname=$(rq_ticket_of L)
    for a in A1 A2 A3 A4 A5; do rq_enq "$a" 0 '' HIMMEL_SUITE_SLOTS=2; done
    rq_release H1
    rq_until rq_acquired A1
    rq_eq 'streak after A1' "$(rq_streak)" "1 $lname"
    rq_release H2
    rq_until rq_acquired A2
    rq_eq 'streak after A2' "$(rq_streak)" "2 $lname"
    rq_release A1
    rq_until rq_acquired A3
    rq_eq 'streak after A3' "$(rq_streak)" "3 $lname"
    rq_release A2
    rq_until rq_acquired A4
    rq_eq 'streak after A4' "$(rq_streak)" "4 $lname"
    rq_release A3
    rq_until rq_acquired L
    rq_eq 'L grant' "$(rq_field L grant)" aged
    rq_eq 'streak after L' "$(rq_streak)" '0 -'
    rq_release A4
    rq_until rq_acquired A5
    rq_eq 'order' "$(rq_order)" 'H1 H2 A1 A2 A3 A4 L A5'
    rq_check 'no decision lock left' rq_no_decide_lock
    rq_end
}

sq14d() {
    rq_new SQ14d; rq_mut ''
    rq_hold2
    rq_enq D 0 '' HIMMEL_SUITE_SLOTS=2
    rq_kill D
    rq_start W 9 HIMMEL_SUITE_SLOTS=2
    rq_until rq_ticket_exists W
    rq_release H1
    rq_until rq_acquired W
    rq_check "D's ticket is gone" rq_no_tickets
    rq_check 'no decision lock left' rq_no_decide_lock
    rq_end
}

sq14e() {
    rq_new SQ14e; rq_mut ''
    local ident
    mkdir -p "$QD/.decide.lock"
    rq_sleeper
    ident=$(rq_ident "$RQ_SLEEPER")
    kill -KILL "$RQ_SLEEPER" 2>/dev/null
    wait "$RQ_SLEEPER" 2>/dev/null
    printf 'pid=%s\nidentity=%s\n' "$RQ_SLEEPER" "$ident" >"$QD/.decide.lock/owner"
    rq_start W 5 HIMMEL_SUITE_SLOTS=2
    rq_until rq_acquired W
    rq_check 'the stale lock was reclaimed' rq_grep_err W 'reclaimed a stale decision lock'
    rq_check 'no decision lock left' rq_no_decide_lock
    rq_end
}

sq14g() {
    rq_new SQ14g; rq_mut ''
    local ident
    mkdir -p "$QD/.decide.lock"
    rq_sleeper
    ident=$(rq_ident "$RQ_SLEEPER")
    printf 'pid=%s\nidentity=%s\n' "$RQ_SLEEPER" "$ident" >"$QD/.decide.lock/owner"
    rq_check 'aged the lock three minutes' portable_touch_ago 3 "$QD/.decide.lock"
    rq_start W 5 HIMMEL_SUITE_SLOTS=2
    rq_until rq_ticket_exists W
    sleep 7
    rq_check 'W has not acquired past a live holder' rq_not rq_acquired W
    rq_check 'the live holder lock is untouched' test -d "$QD/.decide.lock"
    rq_check 'aged the lock eleven minutes' portable_touch_ago 11 "$QD/.decide.lock"
    rq_until rq_acquired W
    rq_check 'the hung live holder lock was reclaimed' rq_grep_err W 'reclaimed a stale decision lock'
    rq_check 'no decision lock left' rq_no_decide_lock
    rq_end
}

sq14f() {
    rq_new SQ14f; rq_mut ''
    local n
    RQ_INSIDE="$RB/inside"; mkdir -p "$RQ_INSIDE"
    rq_hold2
    for n in D1:0 D2:9 D3:3 D4:0 D5:9 D6:5; do rq_enq "${n%%:*}" "${n##*:}" '' HIMMEL_SUITE_SLOTS=2; done
    rq_drain 8
    rq_until rq_have_n_acquired 8
    rq_check 'never more than two inside' rq_not grep -Eq 'inside=([3-9]|[1-9][0-9])' "$LOG"
    rq_check 'no ticket left' rq_no_tickets
    rq_check 'no decision lock left' rq_no_decide_lock
    rq_end
}

echo "== ranked acquire (suite_sem_acquire_ranked) =="
if _part a; then
rq_pass_row "SQ1 rank order: A before L, both ranked" sq1
rq_pass_row "SQ2a queue_order: rank, streak, stale oldest, equal ranks, no side effect" sq2a
rq_pass_row "SQ2b/SQ2c real aging: A1-A4, then L aged, then A5; streak 1..4 then 0 -" sq2c
rq_pass_row "SQ2d a stale order is rejected by the holder" sq2d
rq_control SQ2d decide-returns-0 sq2d "$MUT_DECIDE0"
rq_pass_row "SQ2e a stale streak is rejected by the holder" sq2e
rq_control SQ2e decide-returns-0 sq2e "$MUT_DECIDE0"
rq_pass_row "SQ2f-a a crashed sole holder is reclaimed and not counted" sq2fa
rq_pass_row "SQ2f-b a crashed holder is not counted" sq2fb
rq_control SQ2f commit-before-granted sq2fb "$MUT_EARLY"
rq_pass_row "SQ2g nobody decides while a live holder is paused" sq2g
rq_pass_row "SQ2h a slot lost to the inherited reclaim writes nothing" sq2h
rq_control SQ2h no-owner-recheck sq2h "$MUT_NOCHECK"
fi

if _part b; then
sq3c() { sq3_variant c; }
sq3d() { sq3_variant d; }
sq3a() { sq3_variant a; }
sq3b() { sq3_variant b; }
sq3e() { sq3_variant e; }
sq3m_held() { sq3m held; }
sq3m_release() { sq3m release; }
sq4p_a() { sq4p a; }
sq4p_b() { sq4p b; }
rq_pass_row "SQ3a pre-acquire fault, queue is a regular file: fallback" sq3a
rq_pass_row "SQ3b pre-acquire fault, queue is a symlink: fallback" sq3b
if [ "$SQ_ROOT" = 1 ]; then skip "SQ3c root"; else rq_pass_row "SQ3c pre-acquire fault, queue mode 000: fallback" sq3c; fi
rq_pass_row "SQ3d pre-acquire fault, seq.d is a regular file: fallback" sq3d
rq_pass_row "SQ3e pre-acquire fault, empty identity: fallback" sq3e
rq_pass_row "SQ3 held variant returns 75 by the original deadline + 1" sq3_held
rq_pass_row "SQ3 a regular-file lock dir returns 2, grant error, writes nothing" sq3_lockdir
rq_pass_row "SQ3m held: a mid-wait fault keeps the original deadline" sq3m_held
rq_pass_row "SQ3m release: a mid-wait fault falls back and acquires before the deadline" sq3m_release
rq_control SQ3m restart-budget sq3m_held "$MUT_RESTART"
if [ "$SQ_ROOT" = 1 ]; then skip "SQ3g root"; else rq_pass_row "SQ3g holding listing fault keeps the slot as degraded" sq3g; fi
rq_pass_row "SQ3p non-regular streak before the hold: degraded, streak untouched" sq3p
rq_pass_row "SQ3w commit fault after a real decision: degraded, streak untouched" sq3w
rq_control SQ3w plain-mv sq3w "$MUT_PLAINMV"
if [ "$SQ_ROOT" = 1 ]; then skip "SQ3k root"; else rq_pass_row "SQ3k cleanup fault after the commit keeps the counted grant" sq3k; fi
rq_pass_row "SQ3r malformed streak: one warning, reset, ranked grant" sq3r
rq_pass_row "SQ3x-a expired deadline falls back with exactly one slot try" sq3x_a
rq_pass_row "SQ3x-b a long barrier does not time out and an expired deadline gives 75" sq3x_b
rq_pass_row "SQ3e non-entitled holder yields and returns 75 after the deadline" sq3e_non
rq_pass_row "SQ3e entitled holder keeps its grant past the deadline" sq3e_ent
rq_pass_row "SQ4 a freshly dead ticket ahead is reaped" sq4
rq_pass_row "SQ4a a dead oldest is reaped before aging decides" sq4a
rq_pass_row "SQ4p-a tomb revalidation: the target vanishes" sq4p_a
rq_pass_row "SQ4p-b tomb revalidation: an in-place rewrite is restored" sq4p_b
rq_control SQ4p reap-without-reread sq4p_b "$MUT_REAPDEL"
rq_pass_row "SQ4r a reused pid is reaped" sq4r
if [ "$SQ_ROOT" = 1 ]; then skip "SQ4u root"; elif ! rq_unsignalable_pid >/dev/null; then skip "SQ4u no unsignalable process on this host"; else rq_pass_row "SQ4u an inconclusive probe keeps the ticket until the lease ends" sq4u; fi
rq_pass_row "SQ5 a stalled ticket is ignored, kept, and listed again once touched" sq5
rq_pass_row "SQ6 malformed tickets are ignored and kept" sq6
rq_pass_row "SQ7 the deadline gives 75, one busy report, one queue line" sq7
rq_pass_row "SQ8 outputs and contracts: waited, deadline, slots, subshell" sq8
rq_pass_row "SQ9 a plain acquire ignores the queue" sq9
rq_pass_row "SQ15 an old dead or ownerless ticket is reaped on enqueue, live and fresh ones are kept" sq15
rq_pass_row "SQ10 six ranked drivers are mutually exclusive" sq10
rq_pass_row "SQ14a two slots: two holders at once, a third queues and enters on a release" sq14a
rq_pass_row "SQ14b two slots: rank 1 beats rank 5 when one slot frees" sq14b
rq_pass_row "SQ14c two slots: aging still lets the oldest through after K passes" sq14c
rq_pass_row "SQ14d two slots: a dead ticket is reaped, no decision lock left" sq14d
rq_pass_row "SQ14e two slots: a stale decision lock is reclaimed" sq14e
rq_pass_row "SQ14f two slots: eight ranked drivers never exceed two inside" sq14f
rq_pass_row "SQ14g two slots: a live decision-lock holder is reclaimed only after ten minutes" sq14g
rq_pass_row "SQ11 a child of the holder is re-entrant and makes no ticket" sq11
rq_pass_row "SQ12a arrival numbers are distinct and increasing" sq12a
rq_pass_row "SQ12b a delayed claimant across a prune never reuses a number" sq12b
rq_pass_row "SQ13a a recreated queue falls back" sq13a
rq_pass_row "SQ13b a recreated queue never touches another attempt's ticket" sq13b
rq_pass_row "SQ13c a replaced queue while holding degrades and leaves the other ticket" sq13c
fi

if _part c; then
HR="$SCRATCH/hint replay"
mkdir -p "$HR"
HR_CMD=$(printf 'bash %q' "$HR/retry.sh")
printf '. %q\nsuite_sem_acquire suite %q || exit $?\nsuite_sem_release\n' "$SQ_LIB" "$HR_CMD" >"$HR/retry.sh"
new_sem
sleep 120 &
HR_OWNER=$!
BG_PIDS="$BG_PIDS $HR_OWNER"
mkdir -p "$SEM/slot-1"
printf 'pid=%s\nidentity=%s\nlabel=suite\nstarted=%s\n' \
    "$HR_OWNER" "$(rq_ident "$HR_OWNER")" "$(date +%s)" >"$SEM/slot-1/owner"
hr_env() {
    env -u HIMMEL_SUITE_SLOT_HELD -u SUITE_LOCK_WAIT \
        HIMMEL_SUITE_SEMAPHORE_DIR="$SEM" HIMMEL_SUITE_SLOTS=1 "$@"
}
ERR=$(hr_env bash "$HR/retry.sh" 2>&1); RC=$?
HINT_LINE=$(sed -n 's/^  \(SUITE_LOCK_WAIT=60 .*\)$/\1/p' <<<"$ERR")
if [ "$RC" = 75 ] && [ "$(grep -c 'SUITE_LOCK_WAIT' <<<"$ERR")" = 1 ] \
    && [ "$HINT_LINE" = "SUITE_LOCK_WAIT=60 $HR_CMD" ] \
    && ! grep -qF 'e.g. 1800' <<<"$ERR" \
    && grep -qF 'do not loop on rc 75' <<<"$ERR" \
    && grep -qF 'HIMMEL_SUITE_SLOTS (default 3)' <<<"$ERR"; then
    pass "busy hint: busy report emits exactly one SUITE_LOCK_WAIT=60 command without the old 1800 example"
else
    fail "busy hint: busy report -- expected rc 75 and one 60s command, got rc=$RC err: $ERR"
fi

START=$(date +%s)
ERR=$(hr_env SUITE_LOCK_WAIT=2 bash "$HR/retry.sh" 2>&1); RC=$?
ELAPSED=$(($(date +%s) - START))
if [ "$RC" = 75 ] && [ "$ELAPSED" -ge 2 ]; then
    pass "busy hint: a slot that stays busy past the deadline returns 75 (${ELAPSED}s)"
else
    fail "busy hint: deadline -- expected rc 75 after waiting, got rc=$RC in ${ELAPSED}s: $ERR"
fi

( sleep 2; rm -rf "$SEM/slot-1" ) &
BG_PIDS="$BG_PIDS $!"
if [ -n "$HINT_LINE" ]; then
    ERR=$(hr_env bash -c "$HINT_LINE" 2>&1); RC=$?
else
    RC=no-hint
fi
if [ "$RC" = 0 ] && [ ! -e "$SEM/slot-1" ]; then
    pass "busy hint: replaying the emitted command once acquires when the slot frees"
else
    fail "busy hint: replay -- expected rc 0 and a released slot, got rc=$RC: $ERR"
fi
kill "$HR_OWNER" 2>/dev/null || true

sq_hint() {
    rq_new SQ-HINT; rq_mut ''
    rq_hold
    rq_start E 0 SUITE_LOCK_WAIT=2
    rq_until rq_returned E
    rq_eq 'E rc' "$(rq_field E rc)" 75
    rq_check 'E left no ticket' rq_no_tickets
    rq_eq 'E hint lines' "$(rq_errcount E 'SUITE_LOCK_WAIT=60 hint E')" 1
    rq_eq 'E 1800 lines' "$(rq_errcount E 'e\.g\. 1800')" 0
    rq_enq L 9 ''
    rq_enq A 0 ''
    rq_release H
    rq_until rq_acquired A
    rq_release A
    rq_until rq_acquired L
    rq_eq 'order' "$(rq_order)" 'H A L'
    rq_check 'no ticket left' rq_no_tickets
    rq_end
}
rq_pass_row "busy hint: ranked wait: deadline 75, one hint, rank order, tickets cleaned" sq_hint

SEM_LIB="$REPO_ROOT/scripts/lib/suite-semaphore.sh"

orphan_reclaim_row() {
    local noop="$1" rc
    new_sem
    mkdir -p "$SEM/slot-1"
    sleep 60 &
    local live=$!
    BG_PIDS="$BG_PIDS $live"
    printf 'pid=%s\nidentity=\nlabel=suite\nstarted=%s\n' "$live" "$(date +%s)" > "$SEM/slot-1/owner"
    printf '%s\n' '#!/usr/bin/env bash' "rm -rf \"$SEM/slot-1\"" 'echo "reap-orphan-scopes: stopped himmel-batch-suite-1-1.scope (stub)"' >"$SCRATCH/reaper-live.sh"
    printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$SCRATCH/reaper-noop.sh"
    local reaper="$SCRATCH/reaper-live.sh"
    [ "$noop" = noop ] && reaper="$SCRATCH/reaper-noop.sh"
    env -u HIMMEL_SUITE_SLOT_HELD HIMMEL_SUITE_SEMAPHORE_DIR="$SEM" HIMMEL_SUITE_SLOTS=1 SUITE_LOCK_WAIT=0 \
        HIMMEL_REAP_ORPHAN_SCOPES="$reaper" bash -c ". '$SEM_LIB'; suite_sem_acquire suite hint" >/dev/null 2>&1
    rc=$?
    kill "$live" 2>/dev/null
    return "$rc"
}

if orphan_reclaim_row reap; then pass "orphan reclaim: a busy slot freed by the scope reaper is acquired instead of refused"; else fail "orphan reclaim: slot stayed busy"; fi
ORC=0
orphan_reclaim_row noop || ORC=$?
if [ "$ORC" = 75 ]; then pass "orphan reclaim control: with nothing reaped the busy slot still refuses (rc 75)"; else fail "orphan reclaim control: expected rc 75"; fi

post_deadline_row() {
    local out="$1" rc began
    new_sem
    mkdir -p "$SEM/slot-1"
    sleep 60 &
    local live=$!
    BG_PIDS="$BG_PIDS $live"
    printf 'pid=%s\nidentity=\nlabel=suite\nstarted=%s\n' "$live" "$(date +%s)" > "$SEM/slot-1/owner"
    printf '%s\n' '#!/usr/bin/env bash' "rm -rf \"$SEM/slot-1\"" 'sleep 10' "echo '$out'" > "$SCRATCH/reaper-late.sh"
    began=$SECONDS
    env -u HIMMEL_SUITE_SLOT_HELD HIMMEL_SUITE_SEMAPHORE_DIR="$SEM" HIMMEL_SUITE_SLOTS=1 SUITE_LOCK_WAIT=2 HIMMEL_SUITE_SLOT_POLL=1 \
        HIMMEL_REAP_ORPHAN_SCOPES="$SCRATCH/reaper-late.sh" bash -c ". '$SEM_LIB'; suite_sem_acquire suite hint" >/dev/null 2>&1
    rc=$?
    PD_SECS=$((SECONDS - began))
    kill "$live" 2>/dev/null
    return "$rc"
}

PRC=0
post_deadline_row 'reap-orphan-scopes: stopped 1' || PRC=$?
if [ "$PRC" = 0 ] && [ "$PD_SECS" -ge 10 ]; then pass "post-reap grant: a slot freed after the deadline is still granted"; else fail "post-reap grant: rc=$PRC after ${PD_SECS}s"; fi
PRC=0
post_deadline_row '' || PRC=$?
if [ "$PRC" = 75 ]; then pass "post-reap expiry: a reaper that reports no stop still expires (rc 75)"; else fail "post-reap expiry: expected rc 75, got $PRC"; fi

heavy_holder() {
    local sem="$1" tag="$2"
    env -u HIMMEL_SUITE_SLOT_HELD -u HIMMEL_HEAVY_LINT_HELD HIMMEL_SUITE_SEMAPHORE_DIR="$sem" HIMMEL_HEAVY_LINT_SLOTS=2 \
        bash -c ". '$SEM_LIB'; suite_sem_heavy_acquire heavy-lint hint && : > '$SCRATCH/heavy-$tag.up'; while [ ! -e '$SCRATCH/heavy-stop' ]; do sleep 0.2; done" >/dev/null 2>&1 &
    BG_PIDS="$BG_PIDS $!"
}

new_sem
rm -f "$SCRATCH"/heavy-*
heavy_holder "$SEM" a
heavy_holder "$SEM" b
HWAIT=0
wait_file "$SCRATCH/heavy-a.up" || HWAIT=1
wait_file "$SCRATCH/heavy-b.up" || HWAIT=1
env -u HIMMEL_SUITE_SLOT_HELD -u HIMMEL_HEAVY_LINT_HELD HIMMEL_SUITE_SEMAPHORE_DIR="$SEM" HIMMEL_HEAVY_LINT_SLOTS=2 HIMMEL_HEAVY_LINT_WAIT=1 \
    bash -c ". '$SEM_LIB'; suite_sem_heavy_acquire heavy-lint hint" >/dev/null 2>"$SCRATCH/heavy-note"
HRC=$?
env -u HIMMEL_SUITE_SLOT_HELD -u HIMMEL_HEAVY_LINT_HELD -u HIMMEL_HEAVY_LINT_WAIT HIMMEL_SUITE_SEMAPHORE_DIR="$SEM" HIMMEL_HEAVY_LINT_SLOTS=2 \
    bash -c "date() { echo \$((SECONDS * 2000)); }; . '$SEM_LIB'; suite_sem_heavy_acquire heavy-lint hint && : > '$SCRATCH/heavy-long.up'" >/dev/null 2>"$SCRATCH/heavy-long.err" &
LONG=$!
BG_PIDS="$BG_PIDS $LONG"
LN=0
while [ "$LN" -lt 600 ] && kill -0 "$LONG" 2>/dev/null && [ "$(grep -c 'busy; waiting' "$SCRATCH/heavy-long.err")" -lt 2 ]; do sleep 0.1; LN=$((LN + 1)); done
LONG_STATE=gone
if kill -0 "$LONG" 2>/dev/null && [ ! -e "$SCRATCH/heavy-long.up" ]; then LONG_STATE=waits; fi
env -u HIMMEL_SUITE_SLOT_HELD HIMMEL_SUITE_SEMAPHORE_DIR="$SEM" HIMMEL_SUITE_SLOTS=1 SUITE_LOCK_WAIT=0 \
    bash -c ". '$SEM_LIB'; suite_sem_acquire suite hint" >/dev/null 2>&1
FRC=$?
: > "$SCRATCH/heavy-stop"
if [ "$LONG_STATE" = waits ] && wait_file "$SCRATCH/heavy-long.up" && [ "$(grep -c 'busy; waiting' "$SCRATCH/heavy-long.err")" -ge 2 ] && grep -q 'busy; waiting (0s so far)' "$SCRATCH/heavy-note"; then
    pass "heavy-lint: a run that waited over an hour still waits, says so again, and starts when a slot is free"
else
    fail "heavy-lint long wait: state=$LONG_STATE (want waits), notes: $(cat "$SCRATCH/heavy-long.err")"
fi
if [ "$HWAIT" = 0 ] && [ "$HRC" = 75 ] && [ "$FRC" = 0 ]; then
    pass "heavy-lint: HIMMEL_HEAVY_LINT_SLOTS=2 refuses a third heavy run while a normal fast suite still gets a slot"
else
    fail "heavy-lint cap: holders timed out=$HWAIT (want 0), third heavy rc=$HRC (want 75), fast suite rc=$FRC (want 0)"
fi

SEM_LIB_DEF="$REPO_ROOT/scripts/lib/suite-semaphore.sh"
DH="$SCRATCH/dflt"
mkdir -p "$DH"

def_env() {
    local tag="$1"; shift
    env -u HIMMEL_SUITE_SEMAPHORE_DIR -u HIMMEL_SUITE_SLOT_HELD -u SUITE_LOCK_WAIT HOME="$DH/$tag/home" HIMMEL_SUITE_SLOTS=1 \
        LIB="$SEM_LIB_DEF" LEGACY="$DH/$tag/old" bash -c '. "$LIB"; _suite_sem_legacy_dir() { printf "%s\n" "$LEGACY"; }; eval "$1"' _ "$1"
}
mode_of() { ls -ld "$1" 2>/dev/null | cut -c1-10; }

OLD_LIB="$SCRATCH/old-copy.sh"
cat >"$OLD_LIB" <<'EOS'
suite_sem_dir() {
    printf '%s\n' "${HIMMEL_SUITE_SEMAPHORE_DIR:?}"
}

_suite_sem_uint() {
    case "$1" in
        ''|*[!0-9]*) printf '%s\n' "$2" ;;
        *) if [ "$((10#$1))" -gt 0 ]; then printf '%s\n' "$((10#$1))"; else printf '%s\n' "$2"; fi ;;
    esac
}

_suite_sem_ppid() {
    local pid="$1" line
    line=$(ps -o ppid= -p "$pid" 2>/dev/null) || line=''
    printf '%s\n' "${line//[!0-9]/}"
}

_suite_sem_is_ancestor() {
    local want="$1" cur="$$" hops=0
    while [ -n "$cur" ] && [ "$cur" != "0" ] && [ "$hops" -lt 64 ]; do
        [ "$cur" = "$want" ] && return 0
        [ "$cur" = "1" ] && return 1
        cur=$(_suite_sem_ppid "$cur")
        hops=$((hops + 1))
    done
    return 1
}

_suite_sem_read_owner() {
    local line
    SO_PID=''; SO_ID=''; SO_LABEL=''; SO_STARTED=''; SO_DETAIL=''
    [ -f "$1/owner" ] || return 1
    while IFS= read -r line; do
        case "$line" in
            pid=*)     SO_PID=${line#pid=} ;;
            identity=*) SO_ID=${line#identity=} ;;
            label=*)   SO_LABEL=${line#label=} ;;
            started=*) SO_STARTED=${line#started=} ;;
            detail=*)  SO_DETAIL=${line#detail=} ;;
        esac
    done <"$1/owner"
    return 0
}

_suite_sem_stale() {
    local slot="$1" ttl now rc=0
    SUITE_SEM_STALE_WHY=''
    if ! _suite_sem_read_owner "$slot"; then
        if [ -n "$(find "$slot" -maxdepth 0 -mmin +1 2>/dev/null)" ]; then  # gnu-ok: -maxdepth/-mmin are BSD find too; bash has no mtime-age test
            SUITE_SEM_STALE_WHY='no owner record for over a minute'
            return 0
        fi
        return 1
    fi
    case "$SO_PID" in
        ''|*[!0-9]*) SUITE_SEM_STALE_WHY='owner record has no valid pid'; return 0 ;;
    esac
    proc_tree_liveness_matches "$SO_PID" "$SO_ID" || rc=$?
    if [ "$rc" -eq 1 ]; then
        SUITE_SEM_STALE_WHY="owner pid $SO_PID is gone or now names another process"
        return 0
    fi
    ttl=$(_suite_sem_uint "${HIMMEL_SUITE_SLOT_TTL:-}" 14400)
    now=$(date +%s)
    case "$SO_STARTED" in ''|*[!0-9]*) SO_STARTED=0 ;; esac
    if [ $((now - SO_STARTED)) -gt "$ttl" ]; then
        SUITE_SEM_STALE_WHY="older than HIMMEL_SUITE_SLOT_TTL=${ttl}s"
        return 0
    fi
    return 1
}

_suite_sem_reclaim() {
    local slot="$1" guard="$1.reclaim" tomb
    if ! mkdir "$guard" 2>/dev/null; then
        if [ -d "$guard" ]; then
            [ -n "$(find "$guard" -maxdepth 0 -mmin +1 2>/dev/null)" ] && rmdir "$guard" 2>/dev/null  # gnu-ok: -maxdepth/-mmin are BSD find too
            return 1
        fi
        if ! mkdir "$guard" 2>/dev/null; then
            [ -d "$guard" ] && return 1
            return 3
        fi
    fi
    if _suite_sem_stale "$slot"; then
        tomb="$slot.tomb.$$.$RANDOM"
        if mv "$slot" "$tomb" 2>/dev/null; then
            rm -rf "$tomb"
            printf 'suite-semaphore: reclaimed %s (%s; label %s)\n' \
                "${slot##*/}" "$SUITE_SEM_STALE_WHY" "${SO_LABEL:-?}" >&2
        fi
    fi
    rmdir "$guard" 2>/dev/null
    return 0
}

_suite_sem_held_ok() {
    local held="${HIMMEL_SUITE_SLOT_HELD:-}" dir
    [ -n "$held" ] || return 1
    dir=$(suite_sem_dir)
    case "$held" in "$dir"/slot-*) ;; *) return 1 ;; esac
    case "${held#"$dir"/slot-}" in ''|*[!0-9]*) return 1 ;; esac
    _suite_sem_read_owner "$held" || return 1
    case "$SO_PID" in ''|*[!0-9]*) return 1 ;; esac
    _suite_sem_is_ancestor "$SO_PID" || return 1
    proc_tree_liveness_matches "$SO_PID" "$SO_ID"
}

_suite_sem_try() {
    local slot="$1" label="$2" id detail
    mkdir "$slot" 2>/dev/null || return 1
    id=$(proc_tree_process_identity "$$") || id=''
    detail=$(printf '%s' "${HIMMEL_SUITE_SLOT_DETAIL:-}" | LC_ALL=C tr -d '[:cntrl:]')
    detail=${detail:0:200}
    [ -z "$detail" ] || detail="detail=$detail"$'\n'
    if ! { printf 'pid=%s\nidentity=%s\nlabel=%s\nstarted=%s\n%s' \
        "$$" "$id" "$label" "$(date +%s)" "$detail" >"$slot/owner.tmp" \
        && mv "$slot/owner.tmp" "$slot/owner"; }; then
        rmdir "$slot" 2>/dev/null || rm -rf "$slot" 2>/dev/null
        return 1
    fi
    SUITE_SEM_SLOT="$slot"
    SUITE_SEM_OWNER_PID="$$"
    export HIMMEL_SUITE_SLOT_HELD="$slot"
    return 0
}

_suite_sem_try_all() {
    local dir="$1" n="$2" label="$3" i=1 rc
    while [ "$i" -le "$n" ]; do
        _suite_sem_try "$dir/slot-$i" "$label" && return 0
        if _suite_sem_stale "$dir/slot-$i"; then
            if _suite_sem_reclaim "$dir/slot-$i"; then rc=0; else rc=$?; fi
            if [ "$rc" -eq 3 ]; then
                printf 'ERR suite-semaphore: cannot create the reclaim guard %s.reclaim (permission or IO failure, not contention)\n' "$dir/slot-$i" >&2
                return 2
            fi
            _suite_sem_try "$dir/slot-$i" "$label" && return 0
        fi
        i=$((i + 1))
    done
    return 1
}

suite_sem_release() {
    [ -n "$SUITE_SEM_SLOT" ] || return 0
    if _suite_sem_read_owner "$SUITE_SEM_SLOT" && [ "$SO_PID" = "$SUITE_SEM_OWNER_PID" ]; then
        rm -rf "$SUITE_SEM_SLOT"
    fi
    SUITE_SEM_SLOT=''
    return 0
}

old_take() { mkdir -p "$1" && _suite_sem_try_all "$1" "$2" suite; }
suite_sem_heavy_release() { return 0; }
EOS

unset HIMMEL_SUITE_SLOT_TTL

old_env() {
    local tag="$1"; shift
    env -u HIMMEL_SUITE_SLOT_HELD HIMMEL_SUITE_SEMAPHORE_DIR="$DH/$tag/old" LEGACY="$DH/$tag/old" OLD_LIB="$OLD_LIB" \
        PROC_LIB="$REPO_ROOT/scripts/lib/proc-tree.sh" bash -c '. "$PROC_LIB"; . "$OLD_LIB"; eval "$1"' _ "$1"
}

HOLD_ON='; : > "$LEGACY.up"; while [ ! -e "$LEGACY.stop" ]; do sleep 0.1; done'
hold_with() {
    local env_fn="$1" tag="$2" body="$3"
    rm -f "$DH/$tag/old.up" "$DH/$tag/old.stop"
    "$env_fn" "$tag" "{ $body; } || exit 9$HOLD_ON; suite_sem_release; suite_sem_heavy_release 2>/dev/null" >/dev/null 2>&1 &
    HOLD_PID=$!
    BG_PIDS="$BG_PIDS $HOLD_PID"
    wait_file "$DH/$tag/old.up"
}
hold_end() { : > "$DH/$1/old.stop"; wait "$HOLD_PID" 2>/dev/null || fail "the holder for $1 did not end cleanly"; }
rc_of() { local rc=0; "$@" >/dev/null 2>&1 || rc=$?; printf '%s' "$rc"; }
new_place() { printf '%s\n' "$DH/$1/home/.himmel/state/suite-semaphore"; }
dead_slot() {
    mkdir -p "$1"
    printf 'pid=%s\nidentity=posix:not-this-process\nlabel=suite\nstarted=%s\n' "$$" "$(date +%s)" > "$1/owner"
}

got=$(HIMMEL_SUITE_SEMAPHORE_DIR="$DH/switch" bash -c '. "$1"; suite_sem_dir' _ "$SEM_LIB_DEF")
if [ "$got" = "$DH/switch" ]; then pass "the switch folder is used when set"; else fail "switch: got $got"; fi

if grep -q '^_suite_sem_legacy_dir()' "$SEM_LIB_DEF"; then
mkdir -p "$DH/fresh/home"
got=$(def_env fresh 'suite_sem_dir')
if [ "$got" = "$DH/fresh/home/.himmel/state/suite-semaphore" ]; then
    pass "no switch and no old folder: the slots live below the state folder"
    FRC=0; def_env fresh 'suite_sem_acquire suite hint && suite_sem_release' >/dev/null 2>&1 || FRC=$?
    if [ "$FRC" = 0 ] && [ "$(mode_of "$got")" = "drwx------" ] && [ "$(mode_of "$DH/fresh/old")" = "drwx------" ] \
        && [ ! -e "$got/slot-1" ] && [ ! -e "$DH/fresh/old/slot-1" ]; then
        pass "both folders are created for the owner only and a release leaves no slot in either"
    else
        fail "both folders: rc=$FRC new=$(mode_of "$got") old=$(mode_of "$DH/fresh/old") left=$(ls -A "$got" "$DH/fresh/old" 2>&1 | tr '\n' ' ')"
    fi
else
    fail "no switch and no old folder: expected the state folder, got $got"
fi

mkdir -p "$DH/shared/home" "$DH/shared/old"
if [ "$(def_env shared 'suite_sem_dir')" = "$DH/shared/old" ]; then
    pass "readers get the old folder while it exists, because every holder has a slot there"
else
    fail "readers get the old folder while it exists: got $(def_env shared 'suite_sem_dir')"
fi

hold_with old_env shared 'old_take "$LEGACY" 1' || fail "the old copy did not take its slot"
NEWP=$(new_place shared)
ERR=$(def_env shared 'suite_sem_acquire suite hint' 2>&1 >/dev/null); ORC=$?
HELD_PID=$(sed -n 's/^pid=//p' "$DH/shared/old/slot-1/owner")
two=$(def_env shared 'HIMMEL_SUITE_SLOTS=2; suite_sem_acquire suite hint >/dev/null 2>&1 && ls -d "$SUITE_SEM_SLOT" "$LEGACY"/slot-* "${SUITE_SEM_SLOT%/*}"/slot-* | sort -u | tr "\n" " "; suite_sem_release')
if [ "$ORC" = 75 ] && [ -d "$NEWP" ] && [ ! -e "$NEWP/slot-1" ]; then
    pass "a run that finds the old half taken gives back its new half"
else
    fail "old half taken: rc=$ORC (want 75), new place: $(ls -A "$NEWP" 2>&1 | tr '\n' ' ')"
fi
if [ -n "$HELD_PID" ] && grep -q "slot-1: pid $HELD_PID, label suite" <<<"$ERR"; then
    pass "the busy report names an old copy's holder"
else
    fail "the busy report does not name pid ${HELD_PID:-none}: $ERR"
fi
if [ "$two" = "$(printf '%s\n' "$DH/shared/old/slot-1" "$DH/shared/old/slot-2" "$NEWP/slot-2" | sort -u | tr '\n' ' ')" ]; then
    pass "beside an old copy's slot 1 a new run holds slot 2 in both places"
else
    fail "slot 2 beside an old copy: held $two"
fi

if ! mkdir "$NEWP/slot-1.reclaim" || [ ! -d "$NEWP/slot-1.reclaim" ]; then
    fail "could not create a fresh reclaim guard for slot 1"
else
    ORC=$(rc_of def_env shared 'suite_sem_acquire suite hint')
    if [ "$ORC" = 75 ] && [ ! -e "$NEWP/slot-1" ] && [ -d "$NEWP/slot-1.reclaim" ] \
        && grep -Fxq "pid=$HELD_PID" "$DH/shared/old/slot-1/owner"; then
        pass "a refused run gives back its new half and leaves the guard and old holder in place"
    else
        fail "old half taken with a reclaim guard: rc=$ORC (want 75), new place: $(ls -A "$NEWP" 2>&1 | tr '\n' ' ')"
    fi
fi
hold_end shared

mkdir -p "$DH/pair/home"
hold_with def_env pair 'suite_sem_acquire suite hint' || fail "the new run did not take its slot"
P1=$(rc_of old_env pair 'old_take "$LEGACY" 1; rc=$?; suite_sem_release; exit "$rc"')
P2=$(rc_of def_env pair 'suite_sem_acquire suite hint')
hold_end pair
P3=$(rc_of old_env pair 'old_take "$LEGACY" 1; rc=$?; suite_sem_release; exit "$rc"')
if [ "$P1 $P2 $P3" = "1 75 0" ]; then
    pass "a new run holds the only slot: neither an old copy nor a third run gets it, and its end frees it for the old copy"
else
    fail "a new run holds the only slot: old copy rc=$P1 (want 1), third run rc=$P2 (want 75), old copy after the end rc=$P3 (want 0)"
fi

for tag in deadnew deadold deadboth; do
    mkdir -p "$DH/$tag/home"
    NEWP=$(new_place "$tag")
    [ "$tag" = deadold ] || dead_slot "$NEWP/slot-1"
    [ "$tag" = deadnew ] || dead_slot "$DH/$tag/old/slot-1"
    got=$(def_env "$tag" 'suite_sem_acquire suite hint 2>/dev/null || exit $?
        for f in "$HOME/.himmel/state/suite-semaphore" "$LEGACY"; do grep -cx "pid=$$" "$f/slot-1/owner" 2>&1; done | tr "\n" " "')
    if [ "$got" = "1 1 " ]; then
        pass "a dead holder's slot is reclaimed in both places ($tag)"
    else
        fail "dead holder $tag: owner records of the new run: $got"
    fi
done

mkdir -p "$DH/heavy/home"
def_heavy() { HIMMEL_HEAVY_LINT_SLOTS=1 HIMMEL_HEAVY_LINT_WAIT=1 HIMMEL_HEAVY_LINT_HELD='' def_env "$@"; }
hold_with def_heavy heavy 'suite_sem_heavy_acquire heavy-lint hint' || fail "the new run did not take the heavy-lint slot"
P1=$(rc_of old_env heavy 'old_take "$LEGACY/heavy-lint" 1; rc=$?; suite_sem_release; exit "$rc"')
P2=$(rc_of def_heavy heavy 'suite_sem_heavy_acquire heavy-lint hint')
hold_end heavy
hold_with old_env heavy 'old_take "$LEGACY/heavy-lint" 1' || fail "the old copy did not take the heavy-lint slot"
P3=$(rc_of def_heavy heavy 'suite_sem_heavy_acquire heavy-lint hint')
hold_end heavy
P4=$(rc_of def_heavy heavy 'suite_sem_heavy_acquire heavy-lint hint && suite_sem_heavy_release && [ ! -e "$LEGACY/heavy-lint/slot-1" ]')
if [ "$P1 $P2 $P3 $P4" = "1 75 75 0" ]; then
    pass "heavy-lint: an old and a new run never hold the only slot together"
else
    fail "heavy-lint: old beside new rc=$P1 (want 1), third rc=$P2 (want 75), new beside old rc=$P3 (want 75), after both rc=$P4 (want 0)"
fi

mkdir -p "$DH/ranked/home"
hold_with def_env ranked 'suite_sem_acquire_ranked suite hint 5' || fail "the ranked run did not take its slot"
P1=$(rc_of old_env ranked 'old_take "$LEGACY" 1; rc=$?; suite_sem_release; exit "$rc"')
hold_end ranked
hold_with old_env ranked 'old_take "$LEGACY" 1' || fail "the old copy did not take its slot after the ranked run"
P2=$(rc_of def_env ranked 'suite_sem_acquire_ranked suite hint 5')
hold_end ranked
P3=$(rc_of def_env ranked 'suite_sem_acquire_ranked suite hint 5 && suite_sem_release && [ ! -e "$LEGACY/slot-1" ]')
if [ "$P1 $P2 $P3" = "1 75 0" ]; then
    pass "ranked: an old and a new run never hold the only slot together"
else
    fail "ranked: old beside new rc=$P1 (want 1), new beside old rc=$P2 (want 75), after both rc=$P3 (want 0)"
fi

mkdir -p "$DH/lost/home"
got=$(def_env lost '_suite_sem_note_seen() { rm -rf "$HOME/.himmel/state/suite-semaphore/slot-1"; }
    suite_sem_acquire_ranked suite hint 5 2>/dev/null; echo "rc=$?"; ls -d "$LEGACY/slot-1" 2>/dev/null')
if [ "$got" = "rc=75" ]; then
    pass "ranked: a run that lost its new half gives back the old one"
else
    fail "ranked: after the new half was lost: $got"
fi

mkdir -p "$DH/child/home" "$DH/child/other"
got=$(def_env child 'suite_sem_acquire suite hint || exit 9
    HOME="$LEGACY/../other" LIB="$LIB" LEGACY="$LEGACY" bash -c ". \"\$LIB\"; _suite_sem_legacy_dir() { printf \"%s\\n\" \"\$LEGACY\"; }; _suite_sem_held_ok" && echo new
    HIMMEL_SUITE_SEMAPHORE_DIR="$LEGACY" bash -c ". \"\$1\"; . \"\$2\"; _suite_sem_held_ok" _ "${LIB%/*}/proc-tree.sh" "'"$OLD_LIB"'" && echo old')
if [ "$got" = "$(printf 'new\nold')" ]; then
    pass "a child of a new run counts as holding, with another HOME and as an old copy too"
else
    fail "children of a new run that count as holding: ${got:-none}"
fi
got=$(old_env child 'old_take "$LEGACY" 1 || exit 9
    env -u HIMMEL_SUITE_SEMAPHORE_DIR HOME="$LEGACY/../home" LIB="'"$SEM_LIB_DEF"'" bash -c ". \"\$LIB\"; _suite_sem_legacy_dir() { printf \"%s\\n\" \"\$LEGACY\"; }; _suite_sem_held_ok" && echo held')
if [ "$got" = held ]; then
    pass "a new copy started by an old one counts as holding"
else
    fail "a new copy started by an old one does not count as holding"
fi

mkdir -p "$DH/one/home"
got=$(def_env one 'export HIMMEL_SUITE_SEMAPHORE_DIR="$LEGACY.switch"; suite_sem_acquire suite hint && printf "%s" "$HIMMEL_SUITE_SLOT_HELD"')
if [ "$got" = "$DH/one/old.switch/slot-1" ] && [ ! -e "$DH/one/old" ] && [ ! -e "$DH/one/home/.himmel" ]; then
    pass "with the switch set a run uses that one place only"
else
    fail "with the switch set: held $got, also there: $(ls -A "$DH/one" "$DH/one/home" | tr '\n' ' ')"
fi

mkdir -p "$DH/nested/home"
got=$(def_env nested 'suite_sem_acquire suite hint || exit 9; mkdir -p "$LEGACY"; _suite_sem_held_ok && echo held')
if [ "$got" = held ]; then
    pass "a slot taken below the state folder stays held when the old folder appears"
else
    fail "held slot after the old folder appeared: $got"
fi

mkdir -p "$DH/link/home" "$DH/link/target"
ln -s "$DH/link/target" "$DH/link/old"
mkdir -p "$DH/slink/home/.himmel/state" "$DH/slink/target"
ln -s "$DH/slink/target" "$DH/slink/home/.himmel/state/suite-semaphore"
for tag in link slink; do
    ERR=$(def_env "$tag" 'suite_sem_acquire suite hint' 2>&1 >/dev/null); RC=$?
    if [ "$RC" = 2 ] && grep -q 'symbolic link' <<<"$ERR" && [ -z "$(ls -A "$DH/$tag/target")" ]; then
        pass "a default folder that is a symbolic link is refused ($tag)"
    else
        fail "symlink $tag: rc=$RC err=$ERR"
    fi
done
if [ -O /usr ]; then
    echo "SKIP: running as the owner of /usr, the foreign-owner row cannot run"
else
    mkdir -p "$DH/foreign/home"
    ERR=$(env -u HIMMEL_SUITE_SEMAPHORE_DIR -u HIMMEL_SUITE_SLOT_HELD HOME="$DH/foreign/home" LIB="$SEM_LIB_DEF" \
        bash -c '. "$LIB"; _suite_sem_legacy_dir() { echo /usr; }; suite_sem_acquire suite hint' 2>&1); RC=$?
    if [ "$RC" = 2 ] && grep -q 'not owned' <<<"$ERR"; then
        pass "a default folder owned by somebody else is refused"
    else
        fail "foreign owner: rc=$RC err=$ERR"
    fi
fi

mkdir -p "$DH/rank/home"
if def_env rank 'suite_sem_acquire_ranked suite hint 5 >/dev/null 2>&1 &&
    [ -d "$LEGACY/queue/seq.d" ] && [ ! -e "$HOME/.himmel/state/suite-semaphore/queue" ]
    rc=$?
    suite_sem_release
    exit "$rc"'; then
    pass "a ranked run waits in the queue that older copies use"
else
    fail "ranked run did not acquire a slot through the shared queue (rc=$?)"
fi

mkdir -p "$DH/guard/home"
got=$(def_env guard 'suite_sem_acquire suite hint || exit 9; slot=$SUITE_SEM_SLOT; mkdir "$slot.reclaim"; suite_sem_release; [ -d "$slot" ] && echo kept')
if [ "$got" = kept ]; then
    pass "a release does not delete a slot while a reclaim holds its guard"
else
    fail "release under a reclaim guard deleted the slot (got '$got')"
fi

mkdir -p "$DH/lost/home"
got=$(def_env lost 'suite_sem_acquire suite hint || exit 9; slot=$SUITE_SEM_SLOT; printf "pid=%s\nidentity=posix:somebody-else\n" "$$" > "$slot/owner"; _SQ_QUEUE=$HOME; _SQ_ID=mine; _suite_sem_note_grant 2>/dev/null; [ -d "$slot" ] && echo kept')
if [ "$got" = kept ]; then
    pass "a lost grant leaves a slot with another identity alone"
else
    fail "lost grant deleted a slot that failed the identity check (got '$got')"
fi
else
    fail "no switch and no old folder: the default does not move below the state folder (no _suite_sem_legacy_dir in the lib)"
fi

RS_FIX="$SCRATCH/rs-fixture"
mkdir -p "$RS_FIX"
printf '#!/usr/bin/env bash\nsleep 2\n' >"$RS_FIX/test-slow.sh"
rs_run() {
    env -u HIMMEL_SUITE_SLOT_HELD -u HIMMEL_SUITE_LOCK_HELD -u SUITE_LOCK -u HIMMEL_SUITE_SLOT_TTL -u SUITE_FINAL_CHECK \
        HIMMEL_SUITE_SEMAPHORE_DIR="$SEM" HIMMEL_SUITE_SLOTS=1 SUITE_LOCK_DIR="$RB/lock" \
        TMPDIR="$SCRATCH" HIMMEL_RUNTIME_PREFLIGHT=0 "$@" \
        bash "$RUNNER" "$RS_FIX" </dev/null >"$RB/rs.out" 2>&1
}
rs_two_queued() { [ "$(rq_ticket_names | grep -c .)" -ge 2 ]; }
rs_has_ticket() { compgen -G "$QD/t.$1.*" >/dev/null; }

rs_order_row() {
    local rs fix="$RS_FIX"
    rq_new "runner order"
    RS_FIX="$RB/fixture"
    mkdir -p "$RS_FIX"
    printf "echo 'runner 0 acquired' >>'%s'\n" "$LOG" >"$RS_FIX/test-order.sh"
    rq_hold
    rq_enq W 5 ''
    rq_release W
    rs_run SUITE_FINAL_CHECK=1 SUITE_LOCK_WAIT=60 &
    rs=$!
    RS_FIX="$fix"
    BG_PIDS="$BG_PIDS $rs"
    rq_until rs_two_queued
    rq_check 'the final check queued at rank 4' rs_has_ticket 4
    rq_release H
    wait "$rs"
    rq_eq 'runner exit' "$?" 0
    rq_until rq_acquired W
    rq_eq 'grant order' "$(rq_order)" 'H runner W'
    rq_end
}
rq_pass_row "run-shell-tests.sh as the final check takes the freed slot ahead of a queued rank 5 waiter" rs_order_row

rs_rank_row() {
    local rs value
    for value in '' yes; do
        rq_new "runner rank [$value]"
        rq_hold
        rs_run SUITE_FINAL_CHECK="$value" SUITE_LOCK_WAIT=60 &
        rs=$!
        BG_PIDS="$BG_PIDS $rs"
        rq_until rs_has_ticket '[0-9]'
        rq_check "SUITE_FINAL_CHECK=[$value] queued at rank 5" rs_has_ticket 5
        rq_release H
        wait "$rs"
        rq_eq 'runner exit' "$?" 0
        rq_end || return 1
    done
}
rq_pass_row "run-shell-tests.sh with only a wait budget queues at rank 5" rs_rank_row

rs_env_row() {
    local rc fix="$RS_FIX"
    rq_new "runner env"
    RS_FIX="$RB/fixture"
    mkdir -p "$RS_FIX"
    # shellcheck disable=SC2016  # expands in the fixture suite
    printf 'echo "seen=${SUITE_FINAL_CHECK-unset}"; exit 1\n' >"$RS_FIX/test-env.sh"
    rs_run SUITE_FINAL_CHECK=1; rc=$?
    RS_FIX="$fix"
    rq_eq 'runner exit' "$rc" 1
    rq_check 'the suite saw no SUITE_FINAL_CHECK' grep -q 'seen=unset' "$RB/rs.out"
    rq_end
}
rq_pass_row "run-shell-tests.sh does not pass SUITE_FINAL_CHECK on to a suite" rs_env_row

rs_aging_row() {
    local i pos
    rq_new "rank 5 aging"
    rq_hold
    rq_mut ''
    rq_enq W 5 ''
    for i in 1 2 3 4 5 6; do rq_enq "F$i" 4 ''; done
    rq_release H
    rq_drain 8
    pos=$(rq_order | tr ' ' '\n' | sed -n '/^W$/=')
    rq_eq 'rank 4 grants before the oldest rank 5 waiter' "$((pos - 2))" 4
    rq_end
}
MUT_NOAGE="$MUT_DIR/no-aging.sh"
printf 'SUITE_SEM_QUEUE_K=1000\n' >"$MUT_NOAGE"
rq_pass_row "a rank 5 waiter is granted after 4 rank 4 final checks overtook it" rs_aging_row
rq_control "rank 5 aging" "without aging" rs_aging_row "$MUT_NOAGE"

rs_expiry_row() {
    local rs
    rq_new "runner expiry"
    rq_hold
    rs_run SUITE_LOCK_WAIT=10 &
    rs=$!
    BG_PIDS="$BG_PIDS $rs"
    rq_until rs_has_ticket 5
    wait "$rs"
    rq_eq 'runner exit' "$?" 75
    rq_check 'no queue ticket left' rq_no_tickets
    rq_end
}
rq_pass_row "run-shell-tests.sh whose wait budget is spent exits 75 and leaves no queue ticket" rs_expiry_row

# shellcheck source=testlib-late-mkdir.sh
. "$REPO_ROOT/scripts/lib/testlib-late-mkdir.sh"
race_row() {
    local name="$1" folder="$2" body="$3" mode d got pids
    for mode in once late; do
        d="$SCRATCH/race-$name-$mode" pids=''
        mkdir -p "$d/sem/slot-1"
        cat >"$d/body.sh" <<RACER
D='$d'
. "\$1" || exit 9
trap ': >"\$D/done"' EXIT
hold() {
    echo in >>"\$D/in"
    for _ in \$(seq 300); do
        [ ! -e "\$D/done" ] && [ "\$(wc -l <"\$D/in")" -lt 2 ] || break
        sleep 0.1
    done
}
$body
RACER
        if ! late_mkdir "$d/bin" "$folder" "$mode"; then fail "race: $name, $mode: fixture"; continue; fi
        for _ in 1 2; do
            env -u HIMMEL_SUITE_SLOT_HELD HIMMEL_SUITE_SEMAPHORE_DIR="$d/sem" PATH="$d/bin:$PATH" \
                bash "$d/body.sh" "$REPO_ROOT/scripts/lib/suite-semaphore.sh" >>"$d/log" 2>&1 &
            pids="$pids $!"
        done
        # shellcheck disable=SC2086  # a list of process ids
        wait $pids
        got=$(wc -l 2>/dev/null <"$d/in" | tr -d ' ')
        if [ "$got" = 1 ] && [ "$(find "$d/bin" -name 'looked.*' | wc -l)" -ge 2 ]; then
            pass "race: $name, $mode: one of two gets in"
        else
            fail "race: $name, $mode: ${got:-none} of two got in, want 1: $(tail -n 3 "$d/log")"
        fi
        if [ -e "$d/sem/$folder" ]; then fail "race: $name, $mode: $folder is left behind"; else pass "race: $name, $mode: $folder is gone"; fi
    done
}
race_row slot slot-2 '_suite_sem_try "$D/sem/slot-2" race || exit 0
hold
grep -qx "pid=$$" "$D/sem/slot-2/owner" || echo "lost its slot" >>"$D/in"
_suite_sem_drop "$D/sem/slot-2" "$$"'
race_row "reclaim guard" slot-1.reclaim '_suite_sem_stale() { hold; return 1; }
_suite_sem_reclaim "$D/sem/slot-1"'
race_row "release guard" slot-1.reclaim '_suite_sem_read_owner() { hold; return 1; }
_suite_sem_drop "$D/sem/slot-1" "$$"'
race_row "decision lock" .decide.lock '_SQ_QUEUE="$D/sem" _SQ_ID=$(proc_tree_process_identity "$$")
_suite_sem_decide_lock || exit 0
hold
_suite_sem_decide_unlock'
race_row "decision reclaim guard" .decide.lock.reclaim '_SQ_QUEUE="$D/sem" _SQ_ID=$(proc_tree_process_identity "$$")
mkdir -p "$D/sem/.decide.lock"
: >"$D/sem/.decide.lock/old"
_suite_sem_decide_stale() { [ -e "$1/old" ]; }
mv() { hold; command mv "$@"; }
_suite_sem_decide_lock && _suite_sem_decide_unlock'
race_row "long-held log guard" long-held.lock 'SO_PID=1 SO_LABEL=race SO_STARTED=1 SO_DETAIL=""
grep() { hold; command grep "$@"; }
_suite_sem_log_long_held "$D" 1 2 3 "$D/sem"'

d="$SCRATCH/race-left-guard"
mkdir -p "$d/slot-1"
cat >"$d/body.sh" <<'RACER'
. "$1" || exit 9
D=$2 MODE=$3
find() {
    local out
    out=$(command find "$@")
    if [ "$MODE" = replaced ] && [ "${2:-}" = -maxdepth ]; then
        rm -rf "$1"
        mkdir "$1"
        echo new >"$1/claim"
    fi
    [ -z "$out" ] || printf '%s\n' "$out"
}
_suite_sem_stale() { echo in >>"$D/in"; [ "$MODE" = stay ] || exit 0; return 1; }
_suite_sem_reclaim "$2/slot-1"
RACER
left_guard() { HIMMEL_SUITE_SEMAPHORE_DIR="$d" bash "$d/body.sh" "$REPO_ROOT/scripts/lib/suite-semaphore.sh" "$d" "$1" >/dev/null 2>&1; }
left_guard killed
left_guard stay
got=$(wc -l <"$d/in" | tr -d ' ')
if [ -d "$d/slot-1.reclaim" ] && [ "$got" = 1 ]; then pass "left guard: a fresh one keeps others out"; else fail "left guard: a fresh one keeps others out (got in: $got)"; fi
find "$d/slot-1.reclaim" -exec touch -t 202001010000 {} +
left_guard stay
left_guard stay
got=$(wc -l <"$d/in" | tr -d ' ')
if [ ! -e "$d/slot-1.reclaim" ] && [ "$got" = 2 ]; then pass "left guard: an old one is cleared"; else fail "left guard: an old one is cleared (got in: $got)"; fi
left_guard killed
find "$d/slot-1.reclaim" -exec touch -t 202001010000 {} +
left_guard replaced
if grep -qx new "$d/slot-1.reclaim/claim"; then pass "left guard: a new one in its place stays"; else fail "left guard: a new one in its place stays"; fi
fi

if [ "$FAILED" -eq 0 ]; then
    echo "OK: all $CASES cases passed"
    exit 0
fi
echo "FAILED: $FAILED of $CASES cases failed"
exit 1
