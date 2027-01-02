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
case "$ROW" in
    *"tmp-reap-cadence.sh lock -- "*"tmp-reap-cadence.sh log $TMP_REAP_CADENCE_LOG "*) pass "row logs inside the lock" ;;
    *) fail "row logs inside the lock" "$ROW" ;;
esac
assert_contains "row caps each run at 5000 dirs" "tmp-reap.sh --apply --max-reap 5000 #" "$ROW"
assert_contains "row takes the non-blocking lock through this script" "tmp-reap-cadence.sh lock -- " "$ROW"
assert_contains "row runs at idle I/O and lowest CPU priority on Linux" "$STUBS/ionice -c3 $STUBS/nice -n 19 " "$ROW"
assert_contains "the Linux row searches the same folders as before" ":/usr/bin:/bin $(command -v bash) " "$ROW"
TMP_REAP_CADENCE_UNAME=Darwin run arm --dry-run
assert_contains "the macOS row finds lsof and mount" ":/usr/bin:/bin:/usr/sbin:/sbin $(command -v bash) " "$OUT"
assert_contains "the macOS row uses taskpolicy -b" "$STUBS/taskpolicy -b $STUBS/nice -n 19 " "$OUT"
case "$OUT" in *ionice*) fail "the macOS row has no ionice" "$OUT" ;; *) pass "the macOS row has no ionice" ;; esac
assert_contains "other cron rows survive" "# HIMMEL-Other" "$(cat "$CSTATE/crontab")"
[ -d "$HOME/.himmel" ] && pass "the log directory exists" || fail "the log directory exists"
if grep -q HIMMEL-TmpReap "$HOME/.himmel"/*.jsonl 2>/dev/null || grep -rq HIMMEL-TmpReap "$HOME/.himmel" 2>/dev/null; then
    pass "arm records provenance so uninstall can strip the row"
else
    fail "arm records provenance so uninstall can strip the row" "$(ls -R "$HOME/.himmel" 2>&1 | head)"
fi

echo "== hourly runs keep recent logs and prune only expired archives =="
history="$TMP_REAP_CADENCE_LOG.d"
mkdir -p "$history" || exit 1
printf '#!/bin/sh\necho "$TICK" >&2\nexit "$RESULT"\n' > "$STUBS/ionice" || exit 1
prepare_tick() {
    tick=${1#"17 * * * * "}
    tick=${tick/"$HIMMEL_ROOT/scripts/tmp-reap.sh"/"/dev/null"}
    case "$tick" in *tmp-reap.sh*) fail "real reaper still in test command"; exit 1 ;; esac
    case "$tick" in *" $STUBS/ionice -c3 "*) ;; *) fail "missing fake priority command"; exit 1 ;; esac
}
prepare_tick "$ROW"
TICK=first RESULT=0 sh -c "$tick"
assert_rc "first tick succeeds" 0 "$?"
perl -e 'my $young = time - 6*86400; utime($young, $young, @ARGV) == 1 or die $!' "$TMP_REAP_CADENCE_LOG" || exit 1
TICK=second RESULT=7 sh -c "$tick"
assert_rc "a failed tick returns its status" 7 "$?"
[ "$(cat "$TMP_REAP_CADENCE_LOG")" = second ] && pass "latest log stays readable" || fail "latest log stays readable"
first=$(gzip -dc "$history"/run.????????.gz) && [ "$first" = first ] && pass "six-day-old log is readable" || fail "six-day-old log is readable"
first_archive=$(find "$history" -name 'run.????????.gz' -mtime +4)
[ -n "$first_archive" ] && pass "an archive keeps its run's time" || fail "an archive keeps its run's time"
touch "$history/run.aB123456.gz" "$history/run.my-notes.gz" "$history/other.gz" || exit 1
perl -e 'my $old = time - 8*86400; utime($old, $old, @ARGV) == 3 or die $!' \
    "$history/run.aB123456.gz" "$history/run.my-notes.gz" "$history/other.gz" || exit 1
TICK=third RESULT=0 sh -c "$tick"
assert_rc "third tick succeeds" 0 "$?"
[ ! -e "$history/run.aB123456.gz" ] && pass "expired archive is gone" || fail "expired archive is gone"
[ -f "$history/run.my-notes.gz" ] && pass "pruning keeps the user's old file" || fail "pruning keeps the user's old file"
[ -f "$history/other.gz" ] && pass "unrelated old file stays" || fail "unrelated old file stays"
[ -f "$first_archive" ] && pass "pruning keeps the six-day-old archive" || fail "pruning keeps the six-day-old archive"
rm -rf "$history" && : > "$history" || exit 1
TICK=fourth RESULT=0 sh -c "$tick" 2>/dev/null
assert_rc "a run whose log cannot be rotated still happens" 0 "$?"
[ "$(cat "$TMP_REAP_CADENCE_LOG")" = "$(printf 'third\nfourth')" ] && pass "an unrotated log is kept" || fail "an unrotated log is kept" "$(cat "$TMP_REAP_CADENCE_LOG")"
rm -f "$history"

echo "== rotation follows the armed log and a symlinked log directory =="
override="$TMP_ROOT/reap.log"
TMP_REAP_CADENCE_LOG="$override" run arm
assert_rc "arm with a log override" 0 "$RC"
prepare_tick "$(grep '# HIMMEL-TmpReap$' "$CSTATE/crontab")"
printf 'before\n' >"$override" || exit 1
(unset TMP_REAP_CADENCE_LOG; TICK=after RESULT=7 sh -c "$tick")
assert_rc "the armed override runs without the arming environment" 7 "$?"
[ "$(cat "$override")" = after ] && [ "$(gzip -dc "$override.d"/run.????????.gz)" = before ] &&
    pass "the override rotates" || fail "the override rotates"
run arm
assert_rc "restore the default row" 0 "$RC"

linked_home="$TMP_ROOT/linked-home"
mkdir -p "$linked_home" "$TMP_ROOT/logs" && ln -s "$TMP_ROOT/logs" "$linked_home/.himmel" || exit 1
linked_log="$linked_home/.himmel/tmp-reap.log"
printf 'before\n' >"$linked_log" || exit 1
HOME="$linked_home" TMP_REAP_CADENCE_LOG="" run log "$linked_log" echo after
assert_rc "a symlinked .himmel permits the run" 0 "$RC"
[ "$(cat "$linked_log")" = after ] && [ "$(gzip -dc "$linked_log.d"/run.????????.gz)" = before ] &&
    pass "the log in a symlinked .himmel rotates" || fail "the log in a symlinked .himmel rotates"
ln -s "$linked_log" "$TMP_ROOT/link.log" || exit 1
TMP_REAP_CADENCE_LOG="$TMP_ROOT/link.log" run log "$TMP_ROOT/link.log" sh -c 'echo ran; exit 7'
assert_rc "a symlink at the log file still permits the run" 7 "$RC"
[ "$OUT" = ran ] && [ "$(cat "$linked_log")" = after ] &&
    pass "logging leaves the symlink target intact" || fail "logging leaves the symlink target intact"

echo "== a user without a crontab gets one with this row alone =="
mv "$CSTATE/crontab" "$CSTATE/kept"
run arm
[ "$(rows)" = 1 ] && [ "$(wc -l <"$CSTATE/crontab")" -eq 1 ] && pass "the row is the only line of a new crontab" || fail "the row is the only line of a new crontab" "$(cat "$CSTATE/crontab")"
mv "$CSTATE/kept" "$CSTATE/crontab"

echo "== a second arm is a no-op, a moved path is replaced =="
cp "$CSTATE/crontab" "$CSTATE/before"
run arm
assert_rc "re-arm exits 0" 0 "$RC"
assert_contains "re-arm says already armed" "already armed" "$OUT"
assert_contains "an armed job that nobody allowed says how to start it" "tmp-reap.sh --allow" "$OUT"
export TMP_REAP_GO_FILE="$CSTATE/tmp-reap.go" TMP_REAP_MACHINE_ID=test-machine
echo test-machine > "$TMP_REAP_GO_FILE"
run arm
case "$OUT" in *"tmp-reap.sh --allow"*) fail "an allowed computer gets no hint" "$OUT" ;; *) pass "an allowed computer gets no hint" ;; esac
cmp -s "$CSTATE/crontab" "$CSTATE/before" && pass "re-arm leaves the crontab byte-identical" || fail "re-arm leaves the crontab byte-identical"
sed 's#^17 \* \* \* \* #5 * * * * #' "$CSTATE/crontab" >"$CSTATE/drifted" && cp "$CSTATE/drifted" "$CSTATE/crontab"
run arm
assert_contains "a drifted row is re-armed" "armed HIMMEL-TmpReap" "$OUT"
[ "$(rows)" = 1 ] && pass "still one row after a replace" || fail "still one row after a replace"
assert_contains "the drifted row is rewritten" "17 * * * * " "$(grep '# HIMMEL-TmpReap$' "$CSTATE/crontab")"
EXACT_ROW="$(grep '# HIMMEL-TmpReap$' "$CSTATE/crontab")"
printf '%s\n%s\n' "$EXACT_ROW" "$EXACT_ROW" >"$CSTATE/crontab"
run arm
assert_rc "exact row followed by duplicate live row re-arms, rc 0" 0 "$RC"
assert_contains "exact row followed by duplicate live row is re-armed" "armed HIMMEL-TmpReap" "$OUT"
[ "$(rows)" = 1 ] && pass "duplicate live row below exact row is collapsed to one" || fail "duplicate live row below exact row is collapsed to one" "$(cat "$CSTATE/crontab")"
printf '%s\n#%s\n' "$EXACT_ROW" "$EXACT_ROW" >"$CSTATE/crontab"
run arm
assert_rc "exact row followed by commented row re-arms, rc 0" 0 "$RC"
assert_contains "exact row followed by commented row is re-armed" "armed HIMMEL-TmpReap" "$OUT"
[ "$(rows)" = 1 ] && pass "commented row below exact row is collapsed to one" || fail "commented row below exact row is collapsed to one" "$(cat "$CSTATE/crontab")"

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

echo "== a paused row stays paused =="
ROW_TAIL="17 * * * * PATH=/usr/bin bash /old/tmp-reap.sh --apply # HIMMEL-TmpReap"
PAUSED_MSG="tmp-reap-cadence: HIMMEL-TmpReap is paused in the crontab, left alone; to switch it on again: disarm, then arm"
for mark in "#2520# " "#" "  # "; do
    printf '0 3 * * * echo keep-me # HIMMEL-Other\n%s%s\n\n5 * * * * echo mine\n' "$mark" "$ROW_TAIL" >"$CSTATE/crontab"
    cp "$CSTATE/crontab" "$CSTATE/before"
    run arm
    assert_rc "arm on a row paused with '$mark' exits 2" 2 "$RC"
    cmp -s "$CSTATE/crontab" "$CSTATE/before" && pass "arm leaves a crontab paused with '$mark' byte-identical" || fail "arm leaves a crontab paused with '$mark' byte-identical" "$(cat "$CSTATE/crontab")"
    [ "$OUT" = "$PAUSED_MSG" ] && pass "arm says in one line that '$mark' is paused" || fail "arm says in one line that '$mark' is paused" "$OUT"
    run arm --dry-run
    assert_rc "arm --dry-run on a row paused with '$mark' exits 2" 2 "$RC"
    run status
    assert_contains "status shows a row paused with '$mark' as paused" "paused     HIMMEL-TmpReap" "$OUT"
    case "$OUT" in *ARMED*) fail "status does not call a row paused with '$mark' armed" "$OUT" ;; *) pass "status does not call a row paused with '$mark' armed" ;; esac
done
run disarm
assert_rc "disarm of a paused row exits 0" 0 "$RC"
run arm
assert_rc "arm after disarm exits 0" 0 "$RC"
[ "$(rows)" = 1 ] && pass "disarm then arm leaves one row" || fail "disarm then arm leaves one row" "$(cat "$CSTATE/crontab")"
assert_contains "that row is live" "17 * * * * " "$(grep '^17 .*# HIMMEL-TmpReap$' "$CSTATE/crontab")"
printf '#%s\n%s\n' "$ROW_TAIL" "$ROW_TAIL" >"$CSTATE/crontab"
run status
assert_contains "a live row beside a paused one reads as armed" "ARMED      HIMMEL-TmpReap (cron: 17 " "$OUT"
run arm
assert_contains "a live row beside a paused one is re-armed" "armed HIMMEL-TmpReap hourly" "$OUT"
[ "$(rows)" = 1 ] && pass "one row after that arm" || fail "one row after that arm" "$(cat "$CSTATE/crontab")"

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
    pass "(no flock on this host: the flock path is skipped, the perl fallback below covers it)"
fi
mkdir -p "$TMP_ROOT/badlock"; printf '#!/bin/sh\nexit 65\n' > "$TMP_ROOT/badlock/flock"; chmod +x "$TMP_ROOT/badlock/flock"
BASE_RAN="$(wc -l <"$RAN" | tr -d ' ')"
PATH="$TMP_ROOT/badlock:$PATH" run lock -- sh -c 'echo ran >>"$1"' _ "$RAN"
assert_rc "a lock call that fails exits 1" 1 "$RC"
assert_contains "the failed lock call is reported" "cannot take $TMP_REAP_CADENCE_LOCK (lock call exit 65)" "$OUT"
[ "$(wc -l <"$RAN" | tr -d ' ')" = "$BASE_RAN" ] && pass "a failed lock call runs no command" || fail "a failed lock call runs no command" "$(cat "$RAN")"
export TMP_REAP_CADENCE_NO_FLOCK=1
READY="$TMP_ROOT/holder-ready"
rm -f "$READY"
bash "$SCRIPT" lock -- sh -c 'echo up >"$1"; exec sleep 20' _ "$READY" &
LIVE_PID=$!
i=0
while [ "$i" -lt 50 ] && [ ! -e "$READY" ]; do sleep 0.1; i=$((i+1)); done
BASE_RAN="$(wc -l <"$RAN" | tr -d ' ')"
run lock -- sh -c 'echo ran >>"$1"' _ "$RAN"
assert_rc "no flock: a live holder skips the run, rc 0" 0 "$RC"
assert_contains "no flock: the skip is reported" "skipping this run" "$OUT"
run lock -- sh -c 'echo ran >>"$1"' _ "$RAN"
[ "$(wc -l <"$RAN" | tr -d ' ')" = "$BASE_RAN" ] && pass "no flock: the skipped run did not execute" || fail "no flock: the skipped run did not execute" "$(cat "$RAN")"
kill "$LIVE_PID" 2>/dev/null
wait "$LIVE_PID" 2>/dev/null
run lock -- sh -c 'echo ran >>"$1"' _ "$RAN"
assert_rc "no flock: the lock frees when its holder ends" 0 "$RC"
[ "$(wc -l <"$RAN" | tr -d ' ')" = "$((BASE_RAN + 1))" ] && pass "no flock: the freed lock ran the command" || fail "no flock: the freed lock ran the command" "$(cat "$RAN")"
run lock -- sh -c 'exit 7'
assert_rc "no flock: the command's exit code passes through" 7 "$RC"
run lock -- /nonexistent/tmp-reap-cmd
assert_rc "no flock: a command that cannot start exits 126" 126 "$RC"
printf 'package BadLock; BEGIN { *CORE::GLOBAL::flock = sub { $! = 9; 0 } } 1;\n' >"$TMP_ROOT/badlock/BadLock.pm"
PERL5OPT="-I$TMP_ROOT/badlock -MBadLock" run lock -- true
assert_rc "no flock: a lock call that fails exits 1" 1 "$RC"
assert_contains "no flock: the failed lock call is reported" "cannot take the lock" "$OUT"
TMP_REAP_CADENCE_LOCK="$TMP_ROOT/badlock" run lock -- true
assert_rc "no flock: an unopenable lock exits 1" 1 "$RC"
assert_contains "no flock: report the broken lock path" "cannot open $TMP_ROOT/badlock" "$OUT"
unset TMP_REAP_CADENCE_NO_FLOCK

echo "== failure paths =="
OUT="$(cd "$TMP_ROOT" && bash "$SCRIPT" log "" true 2>&1)"
assert_rc "log rejects an empty path" 1 "$?"
assert_contains "an empty log path reports usage" "usage: tmp-reap-cadence.sh log" "$OUT"
[ ! -e "$TMP_ROOT/.d" ] && pass "an empty path creates no history" || fail "an empty path creates no history"
for other in "$HOME/.himmel/other.log" "$HOME/.himmel/../tmp-reap.log"; do
    printf 'untouched\n' >"$other" || exit 1
    run log "$other" sh -c 'echo ran; exit 7'
    assert_rc "skipping rotation of $other preserves command status" 7 "$RC"
    [ "$(cat "$other")" = "$(printf 'untouched\nran')" ] && pass "unrotated log keeps both runs" || fail "unrotated log keeps both runs"
    if compgen -G "$other.d/run.*.gz" >/dev/null; then fail "rejected log has an archive"; else pass "rejected log has no archive"; fi
done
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
