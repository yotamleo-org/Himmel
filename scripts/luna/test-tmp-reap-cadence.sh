#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2012,SC2016
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$SCRIPT_DIR/tmp-reap-cadence.sh"
HIMMEL_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

PASS=0
FAIL=0
TMP_ROOT=""
# shellcheck disable=SC2329,SC2317
cleanup() { [ -z "$TMP_ROOT" ] || [ ! -d "$TMP_ROOT" ] || rm -rf "$TMP_ROOT" 2>/dev/null || true; }
trap cleanup EXIT

pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; [ $# -lt 2 ] || printf '    %s\n' "$2"; FAIL=$((FAIL+1)); }
assert_contains() {
    if grep -qF -- "$2" <<<"$3"; then pass "$1"; else fail "$1" "missing: $2 in: $3"; fi
}
assert_rc() {
    if [ "$3" = "$2" ]; then pass "$1"; else fail "$1" "expected rc=$2, got rc=$3"; fi
}

# shellcheck source=../lib/himmel-tmp.sh
. "$HIMMEL_ROOT/scripts/lib/himmel-tmp.sh"
TMP_ROOT=$(himmel_tmp_mkdir tmp-reap-cadence-test) || exit 1
TMP_ROOT=$(cd "$TMP_ROOT" && pwd -P)

export HOME="$TMP_ROOT/home"
mkdir -p "$HOME"
export HIMMEL_PROVENANCE_DIR="$HOME/.himmel"
export CADENCE_ALERT_SEND_CMD=/bin/true

CSTATE="$TMP_ROOT/cron-state"
mkdir -p "$CSTATE"
FAKE_CRONTAB="$TMP_ROOT/crontab-fake.sh"
{
    printf '#!/bin/sh\nCSTATE="%s"\n' "$CSTATE"
    cat <<'FAKE'
case "${1:-}" in
    -l)
        [ ! -e "$CSTATE/fail-list" ] || { echo "crontab: must be privileged to use -l" >&2; exit 1; }
        [ ! -e "$CSTATE/fail-silent" ] || exit 1
        [ -f "$CSTATE/crontab" ] || { echo "no crontab for fakeuser" >&2; exit 1; }
        cat "$CSTATE/crontab" ;;
    -)
        [ ! -e "$CSTATE/fail-write" ] || { echo "crontab: error writing new crontab" >&2; exit 1; }
        cat > "$CSTATE/crontab" ;;
    *) exit 64 ;;
esac
FAKE
} >"$FAKE_CRONTAB"
chmod +x "$FAKE_CRONTAB"

export TMP_REAP_CADENCE_CRONTAB="$FAKE_CRONTAB"
export TMP_REAP_CADENCE_LOG="$HOME/.himmel/tmp-reap.log"
export TMP_REAP_CADENCE_LOCK="$TMP_ROOT/locks/tmp-reap-cadence.lock"
STUBS="$TMP_ROOT/bin"
mkdir -p "$STUBS"
for t in nice ionice taskpolicy; do printf '#!/bin/sh\nexit 0\n' >"$STUBS/$t"; chmod +x "$STUBS/$t"; done
export PATH="$STUBS:$PATH"
export TMP_REAP_CADENCE_UNAME=Linux

run() { OUT="$(bash "$SCRIPT" "$@" 2>&1)"; RC=$?; }
rows() { local n; n="$(grep -c "# HIMMEL-TmpReap$" "$CSTATE/crontab" 2>/dev/null)"; echo "${n:-0}"; }

echo "== arm installs one hourly row that runs the reaper with --apply =="
printf '0 3 * * * echo keep-me # HIMMEL-Other\n' >"$CSTATE/crontab"
run arm
assert_rc "arm exits 0" 0 "$RC"
assert_contains "arm reports armed" "armed HIMMEL-TmpReap hourly" "$OUT"
[ "$(rows)" = 1 ] && pass "one HIMMEL-TmpReap row" || fail "one HIMMEL-TmpReap row" "$(cat "$CSTATE/crontab")"
ROW="$(grep '# HIMMEL-TmpReap$' "$CSTATE/crontab")"
assert_contains "row is hourly" "17 * * * * " "$ROW"
assert_contains "row runs tmp-reap.sh --apply" "$HIMMEL_ROOT/scripts/tmp-reap.sh --apply" "$ROW"
assert_contains "row writes its output to the log" ">$TMP_REAP_CADENCE_LOG 2>&1" "$ROW"
assert_contains "row caps each run at 5000 dirs" "tmp-reap.sh --apply --max-reap 5000 >" "$ROW"
assert_contains "row takes the non-blocking lock through this script" "tmp-reap-cadence.sh lock -- " "$ROW"
assert_contains "row runs at idle I/O and lowest CPU priority on Linux" "$STUBS/ionice -c3 $STUBS/nice -n 19 " "$ROW"
TMP_REAP_CADENCE_UNAME=Darwin run arm --dry-run
assert_contains "the macOS row uses taskpolicy -b" "$STUBS/taskpolicy -b $STUBS/nice -n 19 " "$OUT"
case "$OUT" in *ionice*) fail "the macOS row has no ionice" "$OUT" ;; *) pass "the macOS row has no ionice" ;; esac
assert_contains "other cron rows survive" "# HIMMEL-Other" "$(cat "$CSTATE/crontab")"
[ -d "$HOME/.himmel" ] && pass "the log directory exists" || fail "the log directory exists"
if grep -q HIMMEL-TmpReap "$HOME/.himmel"/*.jsonl 2>/dev/null || grep -rq HIMMEL-TmpReap "$HOME/.himmel" 2>/dev/null; then
    pass "arm records provenance so uninstall can strip the row"
else
    fail "arm records provenance so uninstall can strip the row" "$(ls -R "$HOME/.himmel" 2>&1 | head)"
fi

echo "== a second arm is a no-op, a moved path is replaced =="
cp "$CSTATE/crontab" "$CSTATE/before"
run arm
assert_rc "re-arm exits 0" 0 "$RC"
assert_contains "re-arm says already armed" "already armed" "$OUT"
cmp -s "$CSTATE/crontab" "$CSTATE/before" && pass "re-arm leaves the crontab byte-identical" || fail "re-arm leaves the crontab byte-identical"
sed 's#^17 \* \* \* \* #5 * * * * #' "$CSTATE/crontab" >"$CSTATE/drifted" && cp "$CSTATE/drifted" "$CSTATE/crontab"
run arm
assert_contains "a drifted row is re-armed" "armed HIMMEL-TmpReap" "$OUT"
[ "$(rows)" = 1 ] && pass "still one row after a replace" || fail "still one row after a replace"
assert_contains "the drifted row is rewritten" "17 * * * * " "$(grep '# HIMMEL-TmpReap$' "$CSTATE/crontab")"

echo "== status =="
printf '[reap] tmp-reap: reaped 3 dir(s), 0 skipped, 12K considered\n' >"$TMP_REAP_CADENCE_LOG"
run status
assert_contains "status shows ARMED" "ARMED      HIMMEL-TmpReap" "$OUT"
assert_contains "status shows the last log line" "reaped 3 dir(s)" "$OUT"

echo "== dry run writes nothing =="
cp "$CSTATE/crontab" "$CSTATE/before"
run disarm --dry-run
assert_contains "disarm dry run names the row" "would remove the cron row" "$OUT"
cmp -s "$CSTATE/crontab" "$CSTATE/before" && pass "disarm --dry-run leaves the crontab" || fail "disarm --dry-run leaves the crontab"
: >"$CSTATE/crontab"
run arm --dry-run
assert_contains "arm dry run prints the row" "would install the cron row" "$OUT"
[ ! -s "$CSTATE/crontab" ] && pass "arm --dry-run installs nothing" || fail "arm --dry-run installs nothing"

echo "== disarm removes only its row =="
printf '0 3 * * * echo keep-me # HIMMEL-Other\n' >"$CSTATE/crontab"
run arm
assert_rc "the arm before the disarm exits 0" 0 "$RC"
[ "$(rows)" = 1 ] && pass "the row is armed before the disarm" || fail "the row is armed before the disarm"
run disarm
assert_rc "disarm exits 0" 0 "$RC"
[ "$(rows)" = 0 ] && pass "the row is gone" || fail "the row is gone"
assert_contains "other cron rows survive disarm" "# HIMMEL-Other" "$(cat "$CSTATE/crontab")"
run disarm
assert_contains "disarm when unarmed is a no-op" "not armed" "$OUT"
: >"$CSTATE/crontab"
run arm
assert_rc "the arm into an empty crontab exits 0" 0 "$RC"
[ "$(rows)" = 1 ] && pass "the sole row is installed before the disarm" || fail "the sole row is installed before the disarm"
run disarm
assert_rc "disarm of a crontab holding only its row exits 0" 0 "$RC"
[ "$(rows)" = 0 ] && pass "the sole row is removed" || fail "the sole row is removed"

echo "== lock: one run at a time, a busy lock skips the tick =="
RAN="$TMP_ROOT/ran"
: >"$RAN"
run lock -- sh -c 'echo ran >>"$1"' _ "$RAN"
assert_rc "an uncontended lock runs the command, rc 0" 0 "$RC"
[ "$(wc -l <"$RAN" | tr -d ' ')" = 1 ] && pass "the command ran once" || fail "the command ran once" "$(cat "$RAN")"
run lock -- sh -c 'exit 7'
assert_rc "the command's exit code passes through" 7 "$RC"
run lock
assert_rc "lock without a command exits 1" 1 "$RC"
if command -v flock >/dev/null 2>&1; then
    flock -x "$TMP_REAP_CADENCE_LOCK" sleep 20 &
    HOLDER=$!
    i=0
    while [ "$i" -lt 50 ] && flock -n "$TMP_REAP_CADENCE_LOCK" true 2>/dev/null; do sleep 0.1; i=$((i+1)); done
    run lock -- sh -c 'echo ran >>"$1"' _ "$RAN"
    assert_rc "a held lock skips the run, rc 0" 0 "$RC"
    assert_contains "the skip is reported" "skipping this run" "$OUT"
    [ "$(wc -l <"$RAN" | tr -d ' ')" = 1 ] && pass "the skipped run did not execute the command" || fail "the skipped run did not execute the command" "$(cat "$RAN")"
    pkill -P "$HOLDER" 2>/dev/null
    kill "$HOLDER" 2>/dev/null
    wait "$HOLDER" 2>/dev/null
    run lock -- sh -c 'echo ran >>"$1"' _ "$RAN"
    [ "$(wc -l <"$RAN" | tr -d ' ')" = 2 ] && pass "the lock frees when its holder ends" || fail "the lock frees when its holder ends" "$(cat "$RAN")"
else
    pass "(no flock on this host: the flock path is skipped, the mkdir fallback below covers it)"
fi
export TMP_REAP_CADENCE_NO_FLOCK=1
BASE_RAN="$(wc -l <"$RAN" | tr -d ' ')"
LOCKD="$TMP_REAP_CADENCE_LOCK.d"
mkdir -p "$LOCKD"
sleep 20 &
LIVE_PID=$!
printf '%s\n' "$LIVE_PID" >"$LOCKD/pid"
run lock -- sh -c 'echo ran >>"$1"' _ "$RAN"
assert_rc "no flock: a live holder skips the run, rc 0" 0 "$RC"
assert_contains "no flock: the skip names the holder" "pid $LIVE_PID" "$OUT"
[ "$(wc -l <"$RAN" | tr -d ' ')" = "$BASE_RAN" ] && pass "no flock: the skipped run did not execute" || fail "no flock: the skipped run did not execute" "$(cat "$RAN")"
kill "$LIVE_PID" 2>/dev/null
wait "$LIVE_PID" 2>/dev/null
run lock -- sh -c 'echo ran >>"$1"' _ "$RAN"
assert_rc "no flock: a dead holder's lock is taken over" 0 "$RC"
[ "$(wc -l <"$RAN" | tr -d ' ')" = "$((BASE_RAN + 1))" ] && pass "no flock: the stale lock did not block the run" || fail "no flock: the stale lock did not block the run" "$(cat "$RAN")"
[ ! -e "$LOCKD" ] && pass "no flock: the lock dir is released on exit" || fail "no flock: the lock dir is released on exit"
mkdir -p "$LOCKD"
run lock -- sh -c 'echo ran >>"$1"' _ "$RAN"
assert_contains "no flock: a fresh lock dir with no pid yet is not stolen" "skipping this run" "$OUT"
rm -rf "$LOCKD"
mkdir -p "$LOCKD" "$LOCKD.rec"
printf '999999\n' >"$LOCKD/pid"
BASE_RAN="$(wc -l <"$RAN" | tr -d ' ')"
run lock -- sh -c 'echo ran >>"$1"' _ "$RAN"
assert_contains "no flock: a stale lock another run is recovering is left alone" "is recovering" "$OUT"
[ "$(wc -l <"$RAN" | tr -d ' ')" = "$BASE_RAN" ] && pass "no flock: the contended recovery did not execute" || fail "no flock: the contended recovery did not execute" "$(cat "$RAN")"
rm -rf "$LOCKD" "$LOCKD.rec"
unset TMP_REAP_CADENCE_NO_FLOCK

echo "== failure paths =="
touch "$CSTATE/fail-list"
run arm
assert_rc "an unreadable crontab refuses arm" 3 "$RC"
rm -f "$CSTATE/fail-list"
printf '0 3 * * * echo keep-me # HIMMEL-Other\n' >"$CSTATE/crontab"
cp "$CSTATE/crontab" "$CSTATE/before"
touch "$CSTATE/fail-silent"
run arm
assert_rc "a silent crontab -l failure refuses arm, never reads as empty" 3 "$RC"
cmp -s "$CSTATE/crontab" "$CSTATE/before" && pass "a silent -l failure leaves the crontab alone" || fail "a silent -l failure leaves the crontab alone"
rm -f "$CSTATE/fail-silent"
touch "$CSTATE/fail-write"
run arm
assert_rc "a rejected install exits 4" 4 "$RC"
assert_contains "a rejected tab is left under the himmel temp root" "left at $(himmel_tmp_root)/" "$OUT"
rm -f "$CSTATE/fail-write"
run bogus
assert_rc "an unknown subcommand exits 1" 1 "$RC"
run arm --nope
assert_rc "an unknown flag exits 1" 1 "$RC"
TMP_REAP_CADENCE_CRONTAB="$TMP_ROOT/no-such-crontab" run arm
assert_rc "no crontab binary refuses arm" 2 "$RC"
assert_contains "the error names the missing crontab" "crontab is not on PATH" "$OUT"

echo
echo "===================================="
echo "test summary: $PASS passed, $FAIL failed"
echo "===================================="
[ "$FAIL" -eq 0 ]
