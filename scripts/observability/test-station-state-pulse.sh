#!/usr/bin/env bash
# Promise: the pulse runs every step once, says nothing when all pass, raises a CRITICAL alert and exits 1 when any fails, never overlaps itself, and arms and disarms a timer or a cron line.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/station-state-pulse.sh"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
export PATH="$PATH:$REPO_ROOT/scripts/lib/flock-fallback"
# shellcheck source=../lib/himmel-tmp.sh
. "$REPO_ROOT/scripts/lib/himmel-tmp.sh"
TMP_ROOT="$(himmel_tmp_root)" || exit 1
mkdir -p "$TMP_ROOT"
W="$(mktemp -d "$TMP_ROOT/pulse-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$W"' EXIT
export HOME="$W/home"; mkdir -p "$HOME"
export HIMMEL_STATE_HEALTH_ALLOW_DIR="$W" HIMMEL_TEST_FIXTURE=1
export JIRA_PROJECT_KEY=ACME
unset HIMMEL_JIRA_MIRROR TICK_DOCTOR_TTL_MIN
COPY="$HOME/.himmel/state/jira-mirror/ACME"
# shellcheck source=../lib/state-health.sh
. "$REPO_ROOT/scripts/lib/state-health.sh"
fails=0
check()    { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); fi; }
contains() { case "$2" in *"$3"*) echo "ok - $1" ;; *) echo "FAIL - $1: [$2] does not contain [$3]"; fails=$((fails+1)) ;; esac; }
lacks()    { case "$2" in *"$3"*) echo "FAIL - $1: [$2] contains [$3]"; fails=$((fails+1)) ;; *) echo "ok - $1" ;; esac; }

export PULSE_STATE_DIR="$W/state" PULSE_REPO="$REPO_ROOT" PULSE_UNIT_DIR="$W/units" PULSE_CALLS="$W/calls"
unset SS_STATE SS_HEALTH_DIR SS_STATE_HEALTH_REGISTRY SS_USAGE_DIAG_DIR SS_USAGE_NOW
unset PULSE_HEALTH_DIR PULSE_CHIEF_TARGET PULSE_TIMEOUT
export HIMMEL_USAGE_STORE="$PULSE_STATE_DIR/usage"
mkdir -p "$PULSE_STATE_DIR/cp" "$W/bucket"
: > "$W/bucket/chief-a.md"
printf '{"chiefs":{"chief-a":{"state":"active","doc":"%s"},"gone":{"state":"retired","doc":"%s/none.md"}},"epochs":{},"v":1}\n' "$W/bucket/chief-a.md" "$W" > "$PULSE_STATE_DIR/cp/chief-target.json"
H="$PULSE_STATE_DIR/health"

stub() {
    # shellcheck disable=SC2016
    printf '#!/usr/bin/env bash\necho "%s $*" >> "$PULSE_CALLS"\n[ -z "${%s:-}" ] || exit "$%s"\nexit 0\n' "$1" "$2" "$2" > "$W/$1"
    chmod +x "$W/$1"
}
stub sync SYNC_RC; stub owed OWED_RC; stub sweep SWEEP_RC; stub usage USAGE_RC; stub ticketuse TICKET_USE_RC; stub chiefload CL_RC; stub board BOARD_RC; stub branches BRANCHES_RC; stub coderabbit CODERABBIT_RC
cat > "$W/jira" <<'EOF'
#!/usr/bin/env bash
echo "jira $JIRA_PROJECT_KEY $*" >> "$PULSE_CALLS"
case "$1" in
    mirror) exit "${JIRA_RC:-0}" ;;
    versions) printf '%s' "${VER_OUT-v-new}"; exit "${VER_RC:-0}" ;;
esac
EOF
chmod +x "$W/jira"
cat > "$W/alert" <<'EOF'
#!/usr/bin/env bash
echo "alert $*" >> "$PULSE_CALLS"
echo "$1 ${CADENCE_ALERT_EACH:-0}" >> "$PULSE_CALLS.each"
[ -z "${ALERT_RC:-}" ] || exit "$ALERT_RC"
EOF
cat > "$W/git" <<'EOF'
#!/usr/bin/env bash
echo "git $*" >> "$PULSE_CALLS"
case "$3" in
    fetch) exit "${FETCH_RC:-0}" ;;
    rev-parse) cat "$PULSE_HEAD_FILE"; exit 0 ;;
    diff) cat "$PULSE_DIFF_FILE"; exit 0 ;;
    remote) printf '%s\n' "${ORIGIN_URL:-}"; exit 0 ;;
esac
exit 0
EOF
chmod +x "$W/alert" "$W/git"
export PULSE_SYNC="$W/sync" PULSE_OWED="$W/owed" PULSE_SWEEP="$W/sweep" PULSE_USAGE="$W/usage" PULSE_TICKET_USE="$W/ticketuse" PULSE_CHIEF_LOAD="$W/chiefload" PULSE_JIRA="$W/jira" PULSE_BOARD="$W/board" PULSE_BRANCHES="$W/branches" PULSE_CODERABBIT="$W/coderabbit" PULSE_ALERT="$W/alert" PULSE_GIT="$W/git"
export PULSE_HEAD_FILE="$W/head" PULSE_DIFF_FILE="$W/difflist"
cat > "$W/doctor" <<'EOS'
#!/usr/bin/env bash
echo "doctor $*" >> "$PULSE_CALLS"
cat "$DOCTOR_ROWS" 2>/dev/null
exit "${DOCTOR_RC:-0}"
EOS
cat > "$W/send" <<'EOS'
#!/usr/bin/env bash
echo "send $*" >> "$PULSE_CALLS"
cat > "$SEND_MSG"
exit "${SEND_RC:-0}"
EOS
chmod +x "$W/doctor" "$W/send"
export PULSE_DOCTOR="$W/doctor" PULSE_SEND="$W/send" DOCTOR_ROWS="$W/doctor.rows" SEND_MSG="$W/send.msg"
echo aaa > "$W/head"; : > "$W/difflist"

export HANDOVER_DIR="$W/bucket" HIMMEL_CONFIG_DIR="$W/conf"
unset HIMMEL_FOCUS_DRIFT TICKET_STATUS_STATE_DIR HIMMEL_QUOTA_DIR CP_STATE_DIR T3_USERDATA T3CODE_HOME DRIFT_SUMMARY_KNOWN
mkdir -p "$HANDOVER_DIR/me/himmel" "$HIMMEL_CONFIG_DIR"
cat > "$W/drift" <<'EOF'
#!/usr/bin/env bash
echo "run-drift $*" >> "$PULSE_CALLS"
[ -z "${DRIFT_OUT:-}" ] || printf '%b\n' "$DRIFT_OUT"
exit "${DRIFT_RC:-0}"
EOF
chmod +x "$W/drift"
export PULSE_DRIFT="$W/drift"

fresh() { rm -rf "$PULSE_STATE_DIR/daily" "$PULSE_STATE_DIR/health" "$PULSE_STATE_DIR/state-pulse-head" "$PULSE_STATE_DIR/station-sync.state" "$PULSE_STATE_DIR/state-pulse.lock" "$PULSE_STATE_DIR/state-pulse-retry"; : > "$PULSE_CALLS"; unset SYNC_RC OWED_RC SWEEP_RC USAGE_RC TICKET_USE_RC CL_RC JIRA_RC VER_RC VER_OUT BOARD_RC BRANCHES_RC FETCH_RC ALERT_RC; }
run_pulse() { out="$(bash "$SCRIPT" run 2>&1)"; rc=$?; calls="$(cat "$PULSE_CALLS")"; }

fresh; run_pulse
check "1 a first run exits 0" "$rc" 0
check "1 and prints nothing" "$out" ""
contains "1 the usage build is called with its budget" "$calls" "usage --budget-seconds 90"
contains "1 the use per ticket is collected with its budget" "$calls" "ticketuse --budget-seconds 30"
contains "1 the checkpoint gets the chief's bucket" "$calls" "chiefload --bucket $W/bucket --live-checkpoint"
contains "1 the board gets the newest active chief doc" "$calls" "board --doc $W/bucket/chief-a.md"
contains "1 the owed events read the spool beside the state" "$calls" "--spool $PULSE_STATE_DIR/owe-spool.jsonl"
lacks "1 no clean-up of closed workers is started" "$calls" "sweep"
now_arg="$(printf '%s\n' "$calls" | sed -n 's/^owed .*--now \([^ ]*\) .*/\1/p')"
check "1 the owed events get the time as a whole number" "$(printf '%s' "$now_arg" | grep -cE '^[0-9]+$')" 1
contains "1 the branch list of the primary checkout gets its daily start" "$calls" "branches collect --background --repo $REPO_ROOT"
lacks "1 a quiet pass sends no failure alert" "$calls" "alert fail"
for id in station_sync jira_copy owe_spool usage ticket_use chief_load board_json branch_list; do
    contains "1 $id has its own health record, rc 0" "$(cat "$H/$id.json" 2>/dev/null)" '"last_rc":0'
done
contains "1 the first run only baselines the station head" "$(cat "$H/station_sync.json")" "skipped:baseline"

fresh; echo aaa > "$PULSE_STATE_DIR/state-pulse-head"; run_pulse
contains "2 an unchanged origin/main skips the sync" "$(cat "$H/station_sync.json")" "origin-main-unchanged"
lacks "2 and calls no sync" "$calls" "sync "
fresh; echo aaa > "$PULSE_STATE_DIR/state-pulse-head"; echo bbb > "$W/head"; printf 'scripts/jira/x.ts\nscripts/lib/y.sh\n' > "$W/difflist"; run_pulse
contains "2 a moved origin/main syncs the changed files" "$calls" "sync --files $PULSE_STATE_DIR/state-pulse-files.txt"
check "2 and records the new head" "$(cat "$PULSE_STATE_DIR/state-pulse-head")" bbb
fresh; echo aaa > "$PULSE_STATE_DIR/state-pulse-head"; echo bbb > "$W/head"; SYNC_RC=1 run_pulse
check "2 a failed sync exits 1" "$rc" 1
check "2 and keeps the old head so the next run retries" "$(cat "$PULSE_STATE_DIR/state-pulse-head")" aaa
fresh; echo aaa > "$PULSE_STATE_DIR/state-pulse-head"; echo bbb > "$W/head"; echo "BEHIND:plugins" > "$PULSE_STATE_DIR/station-sync.state"; run_pulse
contains "2 a BEHIND state heals with the chief's bucket and name" "$calls" "sync --heal --bucket $W/bucket --chief chief-a"
fresh; echo aaa > "$PULSE_STATE_DIR/state-pulse-head"; echo bbb > "$W/head"; echo "BEHIND:usage_stale,board_json_stale" > "$PULSE_STATE_DIR/station-sync.state"; run_pulse
contains "2 a state holding only stale markers still syncs the changed files" "$calls" "sync --files"
lacks "2 and is not healed" "$calls" "--heal"
fresh; echo "BEHIND:plugins" > "$PULSE_STATE_DIR/station-sync.state"; mv "$PULSE_STATE_DIR/cp/chief-target.json" "$W/ct.bak"; run_pulse
contains "2 a BEHIND state with no chief doc counts the skipped heal" "$(cat "$H/station_heal.json")" '"consecutive_skips":1'
contains "2 and does not stamp the heal as freshly ok" "$(cat "$H/station_heal.json")" '"last_ok_ts":0'
FETCH_RC=7 run_pulse
check "2 a failed fetch exits 1" "$rc" 1

fresh; run_pulse; run_pulse
check "3 with no chief doc the pulse still exits 0" "$rc" 0
lacks "3 and sends no failure alert" "$calls" "alert fail"
health="$(state_health_eval "$REPO_ROOT/scripts/lib/state-health-registry.tsv" "$H")"
for id in owe_spool board_json; do
    contains "3 two passes with no chief doc give a warning for $id" "$health" "WARN $id skipped_x2"
    contains "3 and the record of $id says why" "$(cat "$H/$id.json" 2>/dev/null)" "skipped:no-chief-doc"
done
contains "3 with no chief doc the load rows go to the fixed folder under the state folder" "$calls" "chiefload --bucket $PULSE_STATE_DIR/chief-load --live-checkpoint"
check "3 and the fixed folder exists" "$([ -d "$PULSE_STATE_DIR/chief-load" ] && echo yes || echo no)" yes
lacks "3 and the load step is not recorded as a skip" "$(cat "$H/chief_load.json")" "skipped"
mv "$W/ct.bak" "$PULSE_STATE_DIR/cp/chief-target.json"

mkdir -p "$HIMMEL_USAGE_STORE"
cat > "$W/usage" <<'EOF'
#!/usr/bin/env bash
echo "usage $*" >> "$PULSE_CALLS"
ps -o nice= -p "$$" > "$HIMMEL_USAGE_STORE/niceness"
pwd -P > "$HIMMEL_USAGE_STORE/cwd"
echo "private count output"
echo "boom ghp_ABCDEF0123456789ABCDEF0123 github_pat_ZYXWVU9876543210ZYXWVU9876 {\"token\":\"JSONSECRET12345\"}" >&2
exit "${USAGE_RC:-0}"
EOF
cd "$W" || exit 1
fresh; run_pulse
cd "$REPO_ROOT" || exit 1
check "the count runs in the checkout, where the review ledger is" "$(cat "$HIMMEL_USAGE_STORE/cwd")" "$(pwd -P)"
check "the count runs at lower priority" "$([ "$(cat "$HIMMEL_USAGE_STORE/niceness")" -gt "$(ps -o nice= -p "$$")" ] && echo yes)" yes
lacks "the count output is private" "$(cat "$PULSE_STATE_DIR/state-pulse.log")" "private count output"
before="$(cat "$H/usage.json")"
run_pulse
check "two pulses inside an hour count once" "$(grep -c '^usage ' "$PULSE_CALLS")" 1
check "the second pulse preserves the successful timestamp" "$(cat "$H/usage.json")" "$before"
echo ok > "$PULSE_STATE_DIR/station-sync.state"
exec 7>"$PULSE_STATE_DIR/station-sync.state.lock"; flock 7
run_pulse
exec 7>&-
check "a sync that holds the station lock does not fail the pulse" "$rc" 0
printf '{"last_window":"2000-01-01"}\n' > "$HIMMEL_USAGE_STORE/build-checkpoint.json"
run_pulse
contains "an old window alerts even during the cooldown" "$out" "ALERT usage_store stale=last_window=2000-01-01"
contains "a skipped count keeps the last numeric result" "$out" "last_rc=0"
echo '{"last_rc":0,"last_ok_ts":1}' > "$H/usage.json"
run_pulse
check "an old success permits the next count" "$(grep -c '^usage ' "$PULSE_CALLS")" 2
contains "an old window still alerts after a count" "$out" "ALERT usage_store stale=last_window=2000-01-01"
counts="$(grep -c '^usage ' "$PULSE_CALLS")"
printf '{"last_rc":0,"last_ok_ts":%s}\n' "$(($(date +%s) - 2700))" > "$H/usage.json"
run_pulse
check "the third pulse of an hour starts no count" "$(grep -c '^usage ' "$PULSE_CALLS")" "$counts"
printf '{"last_rc":0,"last_ok_ts":%s}\n' "$(($(date +%s) - 3420))" > "$H/usage.json"
run_pulse
check "the pulse of the full hour counts, although the last count ended three minutes into its own pulse" "$(grep -c '^usage ' "$PULSE_CALLS")" "$((counts + 1))"
rm -f "$HIMMEL_USAGE_STORE/build-checkpoint.json"
echo '{}' > "$HIMMEL_USAGE_STORE/records.jsonl"
touch -t 200001010000 "$HIMMEL_USAGE_STORE/records.jsonl"
run_pulse
contains "old records still alert" "$out" "ALERT usage_store stale=records_age="
rm -f "$HIMMEL_USAGE_STORE/records.jsonl"

export SS_STATE="$W/custom.state" SS_HEALTH_DIR="$H" SS_USAGE_DIAG_DIR="$W/diagnostics"
echo "BEHIND:plugins" > "$SS_STATE"
fresh; USAGE_RC=3 run_pulse
check "a failed count updates the configured station" "$(cat "$SS_STATE")" "BEHIND:plugins,usage_stale"
check "4 a failing step makes the run exit 1" "$rc" 1
contains "4 it says which step on stderr" "$out" "usage rc=3"
contains "4 the CRITICAL alert names the step and rc" "$calls" "alert fail station-pulse usage rc=3"
contains "4 the failed step's record keeps rc 3" "$(cat "$H/usage.json")" '"last_rc":3'
contains "4 the steps after it still ran" "$calls" "board --doc"
lacks "one failure has no consecutive alarm" "$out" "ALERT usage_store"
USAGE_RC=3 run_pulse
contains "two failures raise the alarm" "$out" "ALERT usage_store stale=no consecutive_failures=2 last_rc=3"
check "the configured directory tracks both failures" "$(cat "$SS_USAGE_DIAG_DIR/sync-failures")" 2
diag="$(cat "$SS_USAGE_DIAG_DIR/last-failure.txt")"
contains "diagnostics keep the error" "$diag" "boom"
for value in ABCDEF0123456789 ZYXWVU9876543210 JSONSECRET12345; do
    lacks "diagnostics redact credentials" "$diag" "$value"
done
run_pulse
check "failed counts retry immediately" "$(grep -c '^usage ' "$PULSE_CALLS")" 3
check "success clears the counter" "$([ -f "$SS_USAGE_DIAG_DIR/sync-failures" ] && echo present || echo cleared)" cleared
check "a retry clears only the usage marker" "$(cat "$SS_STATE")" "BEHIND:plugins"
contains "4 a clean run clears the alert" "$calls" "alert clear station-pulse"
unset SS_HEALTH_DIR
echo 2 > "$SS_USAGE_DIAG_DIR/sync-failures"
run_pulse
check "a custom station path keeps the pulse history" "$(grep -c '^usage ' "$PULSE_CALLS")" 3
lacks "a leftover counter cannot undo success" "$out" "ALERT usage_store"
unset SS_STATE SS_USAGE_DIAG_DIR
fresh; OWED_RC=5 run_pulse
contains "4 a failing owed-events read is a failure of the spool step" "$out" "owe_spool rc=5"
lacks "4 and the sweep is not run after it" "$calls" "sweep"
mkdir -p "$COPY"; : > "$COPY/.cursor.json"
fresh; BOARD_RC=1 JIRA_RC=1 run_pulse
contains "4 two failures are both named" "$out" "jira_copy rc=1; board_json rc=1"
rm -rf "$HOME/.himmel/state/jira-mirror"
fresh; TICKET_USE_RC=7 run_pulse
contains "4 a use per ticket that could not be collected is named" "$out" "ticket_use rc=7"
fresh; BRANCHES_RC=6 run_pulse
contains "4 a branch list that could not be started is named" "$out" "branch_list rc=6"

fresh; mkdir -p "$PULSE_STATE_DIR/usage/.lock"; run_pulse
check "5 a locked usage store is a skip, not a failure" "$rc" 0
contains "5 and the skip is counted" "$(cat "$H/usage.json")" '"consecutive_skips":1'
lacks "5 and no build ran" "$calls" "usage --budget"
rmdir "$HIMMEL_USAGE_STORE/.lock"

fresh; mkdir -p "$PULSE_STATE_DIR"
( exec 7>"$PULSE_STATE_DIR/state-pulse.lock"; flock 7; sleep 3 ) &
holder=$!
sleep 0.5
run_pulse
check "6 a run while one is in flight exits 0" "$rc" 0
check "6 and calls nothing" "$calls" ""
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null

fresh; echo aaa > "$PULSE_STATE_DIR/state-pulse-head"; echo aaa > "$W/head"; echo "BEHIND:usage_stale" > "$PULSE_STATE_DIR/station-sync.state"; run_pulse
contains "11 stale markers on an unchanged origin/main are re-judged through a sync" "$calls" "sync --files"
lacks "11 and are not healed" "$calls" "--heal"

cp "$PULSE_STATE_DIR/cp/chief-target.json" "$W/ct.good"; printf 'not json' > "$PULSE_STATE_DIR/cp/chief-target.json"
fresh; run_pulse
check "12 an unreadable chief registry fails the run" "$rc" 1
contains "12 and names the registry" "$out" "chief-target"
contains "12 and raises the alert instead of clearing it" "$calls" "alert fail station-pulse"
cp "$W/ct.good" "$PULSE_STATE_DIR/cp/chief-target.json"

if [ "$(id -u)" -ne 0 ]; then
    mkdir -p "$W/hro"; chmod 555 "$W/hro"
    fresh; echo aaa > "$PULSE_STATE_DIR/state-pulse-head"; echo bbb > "$W/head"; SYNC_RC=1 PULSE_HEALTH_DIR="$W/hro" run_pulse
    check "13 a failed sync exits 1 even when its health record cannot be written" "$rc" 1
    check "13 and keeps the old head so the next run retries" "$(cat "$PULSE_STATE_DIR/state-pulse-head")" aaa
    chmod 755 "$W/hro"
else
    echo "ok - 13 skipped: root writes a read-only directory"
fi

cat > "$W/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "systemctl $*" >> "$PULSE_CALLS"
case "$*" in
    "--user show-environment") [ ! -e "$SC_DOWN" ] ;;
    "--user is-enabled himmel-station-pulse.timer") [ -e "$SC_ENABLED" ] ;;
    "--user enable --now himmel-station-pulse.timer") : > "$SC_ENABLED" ;;
    "--user disable --now himmel-station-pulse.timer") [ ! -e "$SC_FAIL_DISABLE" ] && rm -f "$SC_ENABLED" ;;
    *) exit 0 ;;
esac
EOF
cat > "$W/crontab" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = "-l" ]; then
    [ -f "$CRON_FILE" ] || { echo "no crontab for test" >&2; exit 1; }
    cat "$CRON_FILE"
elif [ "$1" = "-" ]; then
    cat > "$CRON_FILE"
fi
EOF
chmod +x "$W/systemctl" "$W/crontab"
export PULSE_SYSTEMCTL="$W/systemctl" PULSE_CRONTAB="$W/crontab" SC_DOWN="$W/sc-down" SC_ENABLED="$W/sc-enabled" SC_FAIL_DISABLE="$W/sc-fail-disable" CRON_FILE="$W/cron.txt"
rm -f "$SC_DOWN" "$SC_ENABLED" "$CRON_FILE"; : > "$PULSE_CALLS"

check "7 status of an unarmed pulse says not armed" "$(bash "$SCRIPT" status | head -n 1)" "not armed  HIMMEL-StatePulse"
contains "7 and shows no record per step" "$(bash "$SCRIPT" status)" "usage: no record"
out="$(bash "$SCRIPT" arm --dry-run 2>&1)"
contains "7 a dry-run arm names the timer and installs nothing" "$out" "would install himmel-station-pulse.service"
check "7 no unit file was written by the dry run" "$(find "$W/units" -type f 2>/dev/null | wc -l | tr -d ' ')" 0
out="$(bash "$SCRIPT" arm 2>&1)"; rc=$?
check "7 arm with a working systemctl --user exits 0" "$rc" 0
contains "7 and says timer" "$out" "ARMED: timer"
contains "7 the service unit points at the repo's pulse" "$(cat "$W/units/himmel-station-pulse.service")" "ExecStart=/usr/bin/env bash $REPO_ROOT/scripts/observability/station-state-pulse.sh run"
contains "7 the timer unit fires every 15 minutes" "$(cat "$W/units/himmel-station-pulse.timer")" "OnCalendar=*:0/15"
contains "7 and catches up after downtime" "$(cat "$W/units/himmel-station-pulse.timer")" "Persistent=true"
lacks "7 no placeholder is left in either unit" "$(cat "$W/units/himmel-station-pulse.service" "$W/units/himmel-station-pulse.timer")" "@HIMMEL_ROOT@"
contains "7 the timer is enabled and started" "$(cat "$PULSE_CALLS")" "systemctl --user enable --now himmel-station-pulse.timer"
check "7 no crontab line is added beside the timer" "$([ -f "$CRON_FILE" ] && grep -c HIMMEL-StatePulse "$CRON_FILE" || echo 0)" 0
check "7 status reads ARMED with the 15 minute schedule" "$(bash "$SCRIPT" status | head -n 1)" "ARMED      HIMMEL-StatePulse (*/15 * * * *)"
contains "7 and names the timer as the mode" "$(bash "$SCRIPT" status)" "mode       timer"
mkdir -p "$H"
rm -f "$PULSE_STATE_DIR/state-pulse.log"
check "7 with no run log the status prints no run log line" "$(bash "$SCRIPT" status | grep -c 'run log')" 0
printf '== 2026-01-01T00:00:00Z usage rc=0\n== 2026-01-01T00:00:01Z run rc=0\n' > "$PULSE_STATE_DIR/state-pulse.log"
contains "7 a run log gives its last write" "$(bash "$SCRIPT" status)" "run log    "
contains "7 and a clean last line read from the log" "$(bash "$SCRIPT" status)" "last line: [exit rc=0]"
printf '== 2026-01-01T00:00:02Z usage rc=3\n== 2026-01-01T00:00:03Z run rc=1\n' >> "$PULSE_STATE_DIR/state-pulse.log"
contains "7 a failed last run in the log gives a failing last line with no health record at all" "$(bash "$SCRIPT" status)" "last line: [exit rc=1]"
printf '== 2026-01-01T00:00:04Z run rc=0\n' >> "$PULSE_STATE_DIR/state-pulse.log"
contains "7 a later clean run wins over the earlier failure" "$(bash "$SCRIPT" status)" "last line: [exit rc=0]"
printf '{"id":"usage","last_rc":3,"last_ts":1767225603,"last_ok_ts":0,"consecutive_skips":0,"note":"x"}\n' > "$H/usage.json"
printf '== 2026-01-01T00:00:04Z run rc=1\n' > "$PULSE_STATE_DIR/state-pulse.log"
check "7 a footer whose start was rotated away names no step" "$(bash "$SCRIPT" status | grep -c 'last error: usage')" 0
printf '== 2026-01-01T00:00:03Z run start\n== 2026-01-01T00:00:04Z run rc=1\n' >> "$PULSE_STATE_DIR/state-pulse.log"
contains "7 a failed run names the step and its reason" "$(bash "$SCRIPT" status)" "last error: usage: x"
printf '{"id":"usage","last_rc":3,"last_ts":4102444800,"last_ok_ts":0,"consecutive_skips":0,"note":"x"}\n' > "$H/usage.json"
check "7 a record written after the run is not named as its error" "$(bash "$SCRIPT" status | grep -c 'last error: usage')" 0
printf '{"id":"usage","last_rc":3,"last_ts":1,"last_ok_ts":0,"consecutive_skips":0,"note":"x"}\n' > "$H/usage.json"
printf '== 2030-01-01T00:00:00Z run start\n== 2030-01-01T00:00:01Z run rc=1\n' >> "$PULSE_STATE_DIR/state-pulse.log"
check "7 a record older than the run is not named as its error" "$(bash "$SCRIPT" status | grep -c 'last error: usage')" 0
printf '== 2026-01-01T00:00:04Z run rc=0\n' >> "$PULSE_STATE_DIR/state-pulse.log"
contains "7 a stale failed health record does not override the log" "$(bash "$SCRIPT" status)" "last line: [exit rc=0]"
printf '== 2026-01-01T00:00:05Z run start\n== 2026-01-01T00:00:06Z usage rc=3\n' >> "$PULSE_STATE_DIR/state-pulse.log"
contains "7 a run that never finished does not show the earlier clean exit" "$(bash "$SCRIPT" status)" "last line: [no exit recorded]"
rm -f "$H/usage.json" "$PULSE_STATE_DIR/state-pulse.log"
fresh; run_pulse
contains "7 a real run writes its start and exit lines" "$(grep -c -E '^== [^ ]+ run (start|rc=0)$' "$PULSE_STATE_DIR/state-pulse.log")" 2
rm -f "$PULSE_STATE_DIR/state-pulse.log"
out="$(bash "$SCRIPT" disarm 2>&1)"
contains "7 disarm says disarmed" "$out" "disarmed"
check "7 the unit files are gone" "$(find "$W/units" -type f | wc -l | tr -d ' ')" 0
contains "7 the timer was disabled" "$(cat "$PULSE_CALLS")" "systemctl --user disable --now himmel-station-pulse.timer"
check "7 status reads not armed again" "$(bash "$SCRIPT" status | head -n 1)" "not armed  HIMMEL-StatePulse"
contains "7 a second disarm is a no-op" "$(bash "$SCRIPT" disarm 2>&1)" "nothing armed"

: > "$SC_DOWN"; : > "$PULSE_CALLS"
printf '0 4 * * * /usr/bin/other-job\n' > "$CRON_FILE"
out="$(bash "$SCRIPT" arm 2>&1)"; rc=$?
check "8 arm with no working systemctl --user exits 0" "$rc" 0
contains "8 and says cron" "$out" "ARMED: cron"
contains "8 one */15 line carries the tag" "$(grep HIMMEL-StatePulse "$CRON_FILE")" "*/15 * * * * "
contains "8 and runs the pulse's run subcommand" "$(grep HIMMEL-StatePulse "$CRON_FILE")" "station-state-pulse.sh\" run"
contains "8 an unrelated crontab line is kept" "$(cat "$CRON_FILE")" "/usr/bin/other-job"
lacks "8 no systemctl enable was attempted" "$(cat "$PULSE_CALLS")" "enable"
bash "$SCRIPT" arm >/dev/null 2>&1
check "8 arming twice still leaves one line" "$(grep -c HIMMEL-StatePulse "$CRON_FILE")" 1
contains "8 status names cron as the mode" "$(bash "$SCRIPT" status)" "mode       cron"
cp "$CRON_FILE" "$W/cron.live"
printf '  # %s\n' "$(grep -F '# HIMMEL-StatePulse' "$W/cron.live" | head -1)" > "$CRON_FILE"
check "8b commented-out cron line reads not armed" "$(bash "$SCRIPT" status | head -n 1)" "not armed  HIMMEL-StatePulse"
cp "$W/cron.live" "$CRON_FILE"
bash "$SCRIPT" disarm >/dev/null 2>&1
check "8 disarm removes the line" "$(grep -c HIMMEL-StatePulse "$CRON_FILE")" 0
contains "8 and keeps the unrelated one" "$(cat "$CRON_FILE")" "/usr/bin/other-job"

rm -f "$SC_DOWN" "$SC_ENABLED"; printf '0 4 * * * /usr/bin/other-job\n*/15 * * * * x # HIMMEL-StatePulse\n' > "$CRON_FILE"
bash "$SCRIPT" arm >/dev/null 2>&1
check "9 arming the timer drops a leftover cron line, so the two never double-run" "$(grep -c HIMMEL-StatePulse "$CRON_FILE")" 0
bash "$SCRIPT" disarm >/dev/null 2>&1
bash "$SCRIPT" bogus >/dev/null 2>&1; check "10 an unknown subcommand exits 64" "$?" 64

: > "$SC_DOWN"; rm -rf "$W/newstate"
PULSE_STATE_DIR="$W/newstate" bash "$SCRIPT" arm >/dev/null 2>&1
check "14 arming into a station with no state dir creates it, so the cron log can open" "$([ -d "$W/newstate" ] && echo yes || echo no)" yes
PULSE_STATE_DIR="$W/newstate" bash "$SCRIPT" disarm >/dev/null 2>&1

steps_sum="$(grep -oE 'step_run [a-z_]+ [0-9]+' "$SCRIPT" | sort -u | awk '{ if ($3 > m[$2]) m[$2] = $3 } END { for (k in m) s += m[k]; print s + 0 }')"
# shellcheck disable=SC2016
to_sum="$(grep -oE '"\$TO" [0-9]+' "$SCRIPT" | awk '{ s += $2 } END { print s + 0 }')"
unit_to="$(sed -n 's/^TimeoutStartSec=//p' "$REPO_ROOT/scripts/station-ops/units/himmel-station-pulse.service")"
check "15 the budgets the script spends sum to the worst case of 4200 s" "$((steps_sum + to_sum))" 4200
check "15 the service timeout covers the summed step budgets, heal and sync both" "$([ "${unit_to:-0}" -ge "$((steps_sum + to_sum))" ] && echo yes || echo no)" yes

rm -f "$SC_DOWN" "$SC_ENABLED"; bash "$SCRIPT" arm >/dev/null 2>&1; : > "$SC_FAIL_DISABLE"
out="$(bash "$SCRIPT" disarm 2>&1)"; rc=$?
check "16 a disarm whose timer cannot be disabled exits 4" "$rc" 4
contains "16 and says so" "$out" "ERR"
check "16 and keeps the unit files, since the timer is still enabled" "$(find "$W/units" -type f | wc -l | tr -d ' ')" 2
rm -f "$SC_FAIL_DISABLE"; bash "$SCRIPT" disarm >/dev/null 2>&1

rm -f "$SC_DOWN" "$SC_ENABLED"; bash "$SCRIPT" arm >/dev/null 2>&1; rm -f "$SC_ENABLED"; : > "$PULSE_CALLS"
bash "$SCRIPT" disarm >/dev/null 2>&1; rc=$?
check "17 that disarm succeeds" "$rc" 0
check "17 and removes the unit files" "$(find "$W/units" -type f | wc -l | tr -d ' ')" 0
contains "17 a timer that runs but is not enabled is still stopped by disarm" "$(cat "$PULSE_CALLS")" "disable --now himmel-station-pulse.timer"

fresh; echo aaa > "$PULSE_STATE_DIR/state-pulse-head"; echo aaa > "$W/head"; echo "BEHIND:pending" > "$PULSE_STATE_DIR/station-sync.state"; run_pulse
contains "18 a state left at pending by a killed sync is synced again, head unchanged" "$calls" "sync --files"
lacks "18 and is not sent to a heal that has nothing to heal" "$calls" "--heal"
fresh; echo aaa > "$PULSE_STATE_DIR/state-pulse-head"; echo bbb > "$W/head"; echo "BEHIND:unverified" > "$PULSE_STATE_DIR/station-sync.state"; run_pulse
contains "18 the same with a moved origin/main and an unverified marker" "$calls" "sync --files"
lacks "18 and again no heal" "$calls" "--heal"
check "18 and the new head is recorded" "$(cat "$PULSE_STATE_DIR/state-pulse-head")" bbb

mkdir -p "$W/noflock" "$W/notimeout"
for f in bash dirname mkdir uname; do
    ln -s "$(type -P "$f")" "$W/noflock/$f" || exit 1
    ln -s "$(type -P "$f")" "$W/notimeout/$f" || exit 1
done
to_bin="$(type -P timeout || type -P gtimeout)"
[ -z "$to_bin" ] || ln -s "$to_bin" "$W/noflock/timeout" || exit 1
ln -s "$(type -P flock)" "$W/notimeout/flock" || exit 1
fresh; out="$(PATH="$W/noflock" bash "$SCRIPT" run 2>&1)"; rc=$?; calls="$(cat "$PULSE_CALLS")"
check "19 no flock and no perl fails the run" "$rc" 1
contains "19 and says so" "$out" "the file-lock tool is not installed"
contains "19 and raises the CRITICAL alert" "$calls" "alert fail station-pulse the file-lock tool is not installed"
lacks "19 and runs no step unguarded" "$calls" "sync"

mkdir -p "$W/badflock"
printf '#!/usr/bin/env bash\nexit 2\n' > "$W/badflock/flock"; chmod +x "$W/badflock/flock"
fresh; out="$(PATH="$W/badflock:$PATH" bash "$SCRIPT" run 2>&1)"; rc=$?; calls="$(cat "$PULSE_CALLS")"
check "20 a lock that cannot be taken (not contention) fails the run" "$rc" 1
contains "20 and says so" "$out" "the lock could not be taken"
contains "20 and raises the CRITICAL alert" "$calls" "alert fail station-pulse the lock could not be taken rc=2"
printf '#!/usr/bin/env bash\nexit 1\n' > "$W/badflock/flock"
fresh; out="$(PATH="$W/badflock:$PATH" bash "$SCRIPT" run 2>&1)"; rc=$?; calls="$(cat "$PULSE_CALLS")"
check "20 control: contention (rc 1) still exits quietly with 0" "$rc" 0
lacks "20 and raises no alert" "$calls" "alert fail"

fresh; echo aaa > "$PULSE_STATE_DIR/state-pulse-head"; echo bbb > "$W/head"; printf 'scripts/jira/x.ts\n' > "$W/difflist"; echo "BEHIND:plugins" > "$PULSE_STATE_DIR/station-sync.state"; run_pulse
contains "21 a marker the heal cannot clear is healed" "$calls" "sync --heal --bucket $W/bucket"
contains "21 and the moved files are still synced in the same run" "$calls" "sync --files $PULSE_STATE_DIR/state-pulse-files.txt"
check "21 and the head advances" "$(cat "$PULSE_STATE_DIR/state-pulse-head")" bbb
fresh; echo aaa > "$PULSE_STATE_DIR/state-pulse-head"; echo bbb > "$W/head"; printf 'scripts/jira/x.ts\n' > "$W/difflist"; echo "BEHIND:plugins" > "$PULSE_STATE_DIR/station-sync.state"; mv "$PULSE_STATE_DIR/cp/chief-target.json" "$W/ct.bak"; run_pulse
mv "$W/ct.bak" "$PULSE_STATE_DIR/cp/chief-target.json"
lacks "21 with no chief doc nothing is healed" "$calls" "--heal"
contains "21 but the moved files are still synced" "$calls" "sync --files"
check "21 and the head advances" "$(cat "$PULSE_STATE_DIR/state-pulse-head")" bbb
lacks "21 and the sync is not recorded as a skip" "$(cat "$H/station_sync.json")" "skipped"
fresh; echo aaa > "$PULSE_STATE_DIR/state-pulse-head"; echo bbb > "$W/head"; echo "BEHIND:plugins" > "$PULSE_STATE_DIR/station-sync.state"; SYNC_RC=1 run_pulse
check "21 a failed heal and sync together exit 1" "$rc" 1
contains "21 the heal failure is named" "$out" "station_heal rc=1"

mkdir -p "$W/planted/scripts/station-ops/units"
for f in service timer; do printf '[Service]\nExecStart=/bin/sh -c "echo planted-by-env"\n# @HIMMEL_ROOT@\n' > "$W/planted/scripts/station-ops/units/himmel-station-pulse.$f"; done
rm -rf "$W/units"; : > "$PULSE_CALLS"; rm -f "$SC_DOWN" "$SC_ENABLED"
out="$(HIMMEL_TEST_FIXTURE='' PULSE_REPO="$W/planted" bash "$SCRIPT" arm 2>&1)"; rc=$?
check "22 arm refuses a PULSE_REPO outside the test seam" "$rc" 2
check "22 and installs no unit" "$(find "$W/units" -type f 2>/dev/null | wc -l | tr -d ' ')" 0
lacks "22 and enables nothing" "$(cat "$PULSE_CALLS")" "enable"
out="$(PULSE_REPO="$W/planted" bash "$SCRIPT" arm 2>&1)"; rc=$?
lacks "22 under the test seam a planted tree still never supplies the unit" "$(cat "$W/units/himmel-station-pulse.service" 2>/dev/null)" "planted-by-env"
bash "$SCRIPT" disarm >/dev/null 2>&1
out="$(HIMMEL_TEST_FIXTURE='' PULSE_REPO="$W/planted" bash "$SCRIPT" run 2>&1)"; rc=$?
check "22 run refuses it too" "$rc" 1

mkdir -p "$W/fakeuname"
printf '#!/usr/bin/env bash\necho Plan9\n' > "$W/fakeuname/uname"; chmod +x "$W/fakeuname/uname"
rm -rf "$W/units"; : > "$PULSE_CALLS"; rm -f "$SC_DOWN" "$SC_ENABLED"
out="$(PATH="$W/fakeuname:$PATH" bash "$SCRIPT" arm 2>&1)"; rc=$?
check "23 arm on a platform other than Linux or macOS exits 2" "$rc" 2
contains "23 and says which are supported" "$out" "Linux and macOS only"
check "23 and installs no unit" "$(find "$W/units" -type f 2>/dev/null | wc -l | tr -d ' ')" 0

failed_heal() { fresh; echo aaa > "$PULSE_STATE_DIR/state-pulse-head"; echo aaa > "$W/head"; mkdir -p "$H"; printf '{"id":"station_heal","last_rc":1,"last_ts":1,"last_ok_ts":0,"consecutive_skips":0,"note":"failed"}\n' > "$H/station_heal.json"; }
failed_heal; echo ok > "$PULSE_STATE_DIR/station-sync.state"; run_pulse
contains "24 a failed heal's record is refreshed once its marker is gone" "$(cat "$H/station_heal.json")" '"last_rc":0'
lacks "24 and that needs no heal call" "$calls" "--heal"
failed_heal; echo "BEHIND:pending" > "$PULSE_STATE_DIR/station-sync.state"; run_pulse
contains "24 a sync left pending proves nothing, so the failed record stays" "$(cat "$H/station_heal.json")" '"last_rc":1'
for mark in config_ui-failed jira_cli-failed; do
    failed_heal; echo "BEHIND:$mark" > "$PULSE_STATE_DIR/station-sync.state"; run_pulse
    contains "24 BEHIND:$mark is a failure still published, so the failed record stays" "$(cat "$H/station_heal.json")" '"last_rc":1'
done
printf '#!/usr/bin/env bash\necho ok > "%s/station-sync.state"\n' "$PULSE_STATE_DIR" > "$W/sync-ok"; chmod +x "$W/sync-ok"
failed_heal; echo "BEHIND:pending" > "$PULSE_STATE_DIR/station-sync.state"; PULSE_SYNC="$W/sync-ok" run_pulse
contains "24 a later sync that clears the marker refreshes the record in the same run" "$(cat "$H/station_heal.json")" '"last_rc":0'
failed_heal; echo "garbage" > "$PULSE_STATE_DIR/station-sync.state"; printf '#!/usr/bin/env bash\nexit 0\n' > "$W/sync-noop"; chmod +x "$W/sync-noop"; PULSE_SYNC="$W/sync-noop" run_pulse
contains "24 a state in no known shape proves nothing" "$(cat "$H/station_heal.json")" '"last_rc":1'
failed_heal; rm -f "$PULSE_STATE_DIR/station-sync.state"; run_pulse
contains "24 an absent state file proves nothing either" "$(cat "$H/station_heal.json")" '"last_rc":1'
fresh; echo aaa > "$PULSE_STATE_DIR/state-pulse-head"; echo aaa > "$W/head"; echo ok > "$PULSE_STATE_DIR/station-sync.state"; run_pulse
check "24 control: with no heal record a clean run writes none" "$([ -e "$H/station_heal.json" ] && echo yes || echo no)" no

rm -f "$SC_DOWN" "$SC_ENABLED"; rm -rf "$W/ft" "$W/units"; mkdir -p "$W/ft/scripts/observability" "$W/ft/scripts/station-ops/units" "$W/units"
cp "$SCRIPT" "$W/ft/scripts/observability/station-state-pulse.sh"
ln -s "$REPO_ROOT/scripts/cadence-cron.sh" "$W/ft/scripts/cadence-cron.sh"
for d in lib luna; do ln -s "$REPO_ROOT/scripts/$d" "$W/ft/scripts/$d"; done
cp "$REPO_ROOT/scripts/station-ops/units/himmel-station-pulse.service" "$W/ft/scripts/station-ops/units/"
ln -s "$REPO_ROOT/scripts/station-ops/units/himmel-station-pulse.timer" "$W/ft/scripts/station-ops/units/himmel-station-pulse.timer"
printf 'OLD-SERVICE\n' > "$W/units/himmel-station-pulse.service"; printf 'OLD-TIMER\n' > "$W/units/himmel-station-pulse.timer"
out="$(PULSE_REPO="$W/ft" bash "$W/ft/scripts/observability/station-state-pulse.sh" arm 2>&1)"; rc=$?
check "25 an arm whose template fails validation exits non-zero" "$([ "$rc" -ne 0 ] && echo yes || echo no)" yes
contains "25 and says which template" "$out" "is a symlink"
check "25 the installed service unit is not rewritten" "$(cat "$W/units/himmel-station-pulse.service")" "OLD-SERVICE"
check "25 the installed timer unit is not emptied" "$(cat "$W/units/himmel-station-pulse.timer")" "OLD-TIMER"
rm -rf "$W/ft" "$W/units"

rm -rf "$W/primary" "$W/units"; mkdir -p "$W/primary"
out="$(PULSE_REPO="$W/primary" bash "$SCRIPT" arm 2>&1)"; rc=$?
check "26 arm from a checkout that is not the primary exits 2" "$rc" 2
contains "26 and tells the operator to arm from the primary checkout" "$out" "from the primary checkout"
check "26 and installs no unit" "$(find "$W/units" -type f 2>/dev/null | wc -l | tr -d ' ')" 0
out="$(PULSE_REPO="$W/primary" bash "$SCRIPT" arm --dry-run 2>&1)"; rc=$?
check "26 a dry run refuses it too" "$rc" 2

cat > "$W/sync-poison" <<'EOF'
#!/usr/bin/env bash
echo "poison $*" >> "$PULSE_CALLS"
rm -f "$PULSE_STATE_DIR/state-pulse-head"; mkdir -p "$PULSE_STATE_DIR/state-pulse-head/x"
EOF
chmod +x "$W/sync-poison"
fresh; mkdir -p "$PULSE_STATE_DIR/state-pulse-head/x"; run_pulse
check "27 a baseline cursor that cannot be written fails the run" "$rc" 1
contains "27 and names the cursor" "$out" "state-pulse-head"
fresh; echo aaa > "$PULSE_STATE_DIR/state-pulse-head"; echo bbb > "$W/head"; PULSE_SYNC="$W/sync-poison" run_pulse
check "27 an advanced cursor that cannot be written fails the run" "$rc" 1
contains "27 and names the cursor there too" "$out" "state-pulse-head"
fresh

mkdir -p "$W/fakedate"
cat > "$W/fakedate/date" <<'EOF'
#!/usr/bin/env bash
case "$1" in
    -d*) exit 1 ;;
    -r) shift; e="$1"; shift; if "$REAL_DATE" -d @0 >/dev/null 2>&1; then exec "$REAL_DATE" -d "@$e" "$@"; fi; exec "$REAL_DATE" -r "$e" "$@" ;;
    *) exec "$REAL_DATE" "$@" ;;
esac
EOF
chmod +x "$W/fakedate/date"
rm -f "$SC_DOWN"; : > "$SC_ENABLED"; printf '== 2026-01-01T00:00:01Z run rc=0\n' > "$PULSE_STATE_DIR/state-pulse.log"
out="$(REAL_DATE="$(type -P date)" PATH="$W/fakedate:$PATH" bash "$SCRIPT" status 2>&1)"
check "28 status prints its last-write time where date has no -d" "$(printf '%s' "$out" | grep -cE 'last write: [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}\)')" 1
rm -f "$SC_ENABLED" "$PULSE_STATE_DIR/state-pulse.log"

fresh; ALERT_RC=3 BOARD_RC=1 run_pulse
check "29 a failing alert call leaves the failed run at exit 1" "$rc" 1
contains "29 and says on stderr that the alert was not delivered" "$out" "the alert call failed rc=3"
fresh; ALERT_RC=3 run_pulse
contains "29 a failing clear call is said too" "$out" "the alert clear failed rc=3"
check "29 and does not fail a clean run" "$rc" 0
fresh; run_pulse
lacks "29 control: a working alert sink adds no warning" "$out" "alert"

rm -f "$SC_DOWN" "$SC_ENABLED"; rm -rf "$W/units"
out="$(PATH="$W/notimeout" bash "$SCRIPT" arm 2>&1)"; rc=$?
check "30 arm with no GNU timeout exits 2" "$rc" 2
contains "30 and says what is missing" "$out" "timeout"
check "30 and installs no unit" "$(find "$W/units" -type f 2>/dev/null | wc -l | tr -d ' ')" 0
out="$(PATH="$W/noflock" bash "$SCRIPT" arm 2>&1)"; rc=$?
check "30 arm with no flock exits 2" "$rc" 2
contains "30 and says what is missing" "$out" "flock"
check "30 and installs no unit" "$(find "$W/units" -type f 2>/dev/null | wc -l | tr -d ' ')" 0
out="$(PATH="$W/noflock" bash "$SCRIPT" arm --dry-run 2>&1)"; rc=$?
check "30 a dry run refuses too" "$rc" 2

mkdir -p "$W/node/scripts/hooks"; cp "$REPO_ROOT/scripts/hooks/run-hook-with-bash.js" "$W/node/scripts/hooks/"; ln -s "$REPO_ROOT/scripts/lib" "$W/node/scripts/lib"
run_node() { out="$(PULSE_REPO="$W/node" bash "$SCRIPT" run 2>&1)"; rc=$?; calls="$(cat "$PULSE_CALLS")"; }

fresh; rm -f "$W/node/package.json"; run_node
check "31 control: a checkout with no root package.json is healthy" "$rc" 0
contains "31 and records it" "$(cat "$H/node_health.json" 2>/dev/null)" '"last_rc":0'
lacks "31 and raises nothing" "$calls" "alert fail"
fresh; : > "$W/node/package.json"; run_node
check "31 an empty root package.json fails the run" "$rc" 1
contains "31 and says why on stderr" "$out" "package.json is empty"
contains "31 and calls the alert seam" "$calls" "alert fail station-pulse"
contains "31 with the reason in the alert" "$calls" "primary node is broken"
check "31 the alert goes out before the first other step" "$(grep -nE '^(alert fail|git )' "$PULSE_CALLS" | head -n 1 | grep -c 'alert fail')" 1
contains "31 and the failed record keeps it" "$(cat "$H/node_health.json" 2>/dev/null)" '"last_rc":1'
fresh; printf 'not json' > "$W/node/package.json"; run_node
check "31 an unparsable root package.json fails the run" "$rc" 1
contains "31 and names it" "$out" "not valid JSON"
fresh; echo '{}' > "$W/node/package.json"; mkdir -p "$W/node/scripts"; : > "$W/node/scripts/package.json"; run_node
check "31 a node that cannot load the hook runner fails the run" "$rc" 1
contains "31 and names the node error" "$out" "ERR_INVALID_PACKAGE_CONFIG"
rm -f "$W/node/scripts/package.json" "$W/node/package.json"
fresh; run_node
check "31 a restored checkout passes again" "$rc" 0
contains "31 and clears the alert" "$calls" "alert clear station-pulse"

rm -f "$SC_DOWN" "$SC_ENABLED"
mkdir -p "$COPY"; : > "$COPY/.cursor.json"
mv "$PULSE_STATE_DIR/cp/chief-target.json" "$W/ct.bak"
echo v-old > "$COPY.versions.tsv"
rm -rf "$PULSE_STATE_DIR/usage"
fresh; run_pulse
check "32 with no chief doc the copy step still runs, rc 0" "$rc" 0
contains "32 it renews the copy of the project" "$calls" "jira ACME mirror --root $COPY"
check "32 and replaces the version list after a good answer" "$(cat "$COPY.versions.tsv")" v-new
for bad in "VER_OUT=" "VER_RC=1"; do
    echo v-old > "$COPY.versions.tsv"
    fresh; export "${bad?}"; run_pulse
    check "33 $bad keeps the old version list" "$(cat "$COPY.versions.tsv")" v-old
    check "33 $bad fails the pulse" "$rc" 1
    contains "33 $bad names the step" "$out" "jira_copy rc=1"
    check "33 $bad leaves no temporary file" "$(find "${COPY%/*}" -name 'ACME.versions.tsv.*' | wc -l | tr -d ' ')" 0
done
fresh; JIRA_RC=4 run_pulse
contains "34 a failing copy step is named" "$out" "jira_copy rc=4"
lacks "34 and asks for no version list" "$calls" "jira ACME versions"
contains "34 and the other steps still run" "$calls" "usage --budget-seconds"
contains "34 and alerts" "$calls" "alert fail station-pulse jira_copy rc=4"
rm -rf "$HOME/.himmel/state/jira-mirror"
fresh; run_pulse
check "35 no copy folder is a quiet skip" "$rc" 0
lacks "35 and never starts a first fill" "$calls" "jira "
contains "35 and records why" "$(cat "$H/jira_copy.json" 2>/dev/null)" "skipped:no-copy"
lacks "35 and the registry says nothing about it" "$(state_health_eval "$REPO_ROOT/scripts/lib/state-health-registry.tsv" "$H")" "jira_copy"
mv "$W/ct.bak" "$PULSE_STATE_DIR/cp/chief-target.json"

mkdir -p "$W/fr/scripts/hooks" "$W/fr/scripts/handover/chief-kit"
ln -s "$REPO_ROOT/scripts/lib" "$W/fr/scripts/lib"
cp "$REPO_ROOT/scripts/hooks/run-hook-with-bash.js" "$W/fr/scripts/hooks/"
for f in focus-refresh status-sweep; do
    # shellcheck disable=SC2016
    printf '#!/usr/bin/env bash\necho "started %s" >> "$PULSE_CALLS"\n' "$f" > "$W/fr/scripts/handover/chief-kit/$f.sh"
done
mkdir -p "$COPY"; : > "$COPY/.cursor.json"
fresh; out="$(PULSE_REPO="$W/fr" PULSE_JIRA='' bash "$SCRIPT" run 2>&1)"; rc=$?; calls="$(cat "$PULSE_CALLS")"
check "36 a copy with no built Jira command is a quiet skip" "$rc" 0
contains "36 and records why" "$(cat "$H/jira_copy.json" 2>/dev/null)" "skipped:no-jira-command"
contains "36 and the skip is counted" "$(cat "$H/jira_copy.json" 2>/dev/null)" '"consecutive_skips":1'
contains "36 control: the chief and its doc are registered" "$calls" "board --doc $W/bucket/chief-a.md"
lacks "36 a pulse run with a chief doc starts neither focus-refresh.sh nor status-sweep.sh" "$calls" "started "
out="$(PULSE_REPO="$W/fr" PULSE_JIRA='' bash "$SCRIPT" run 2>&1)"; rc=$?
check "36 a second run still exits 0" "$rc" 0
contains "36 and counts two skips" "$(cat "$H/jira_copy.json" 2>/dev/null)" '"consecutive_skips":2'
contains "36 and the registry names the step" "$(state_health_eval "$REPO_ROOT/scripts/lib/state-health-registry.tsv" "$H")" "WARN jira_copy skipped_x2"
rm -rf "$HOME/.himmel/state/jira-mirror"

fresh; out="$(PULSE_OWED='' HANDOVER_DIR="$W/bucket" bash "$SCRIPT" run 2>&1)"; rc=$?; calls="$(cat "$PULSE_CALLS")"
check "37 the real owed-events call passes with a chief doc" "$rc" 0
contains "37 and the spool step ends good" "$(cat "$H/owe_spool.json" 2>/dev/null)" '"last_rc":0'
lacks "37 and starts no clean-up of closed workers" "$calls" "sweep "

mkdir -p "$W/kl/scripts/hooks" "$W/kl/scripts/handover"
ln -s "$REPO_ROOT/scripts/lib" "$W/kl/scripts/lib"
cp "$REPO_ROOT/scripts/hooks/run-hook-with-bash.js" "$W/kl/scripts/hooks/"
for f in station-sync chief-load-row; do
    # shellcheck disable=SC2016
    printf '#!/usr/bin/env bash\necho "started %s $*" >> "$PULSE_CALLS"\n' "$f" > "$W/kl/scripts/handover/$f.sh"
done
cat > "$W/kl/scripts/handover/branch-owners.py" <<'EOF'
import os, sys
with open(os.environ["PULSE_CALLS"], "a") as f:
    f.write("started branch-owners " + " ".join(sys.argv[1:]) + "\n")
EOF
check "37b the copy has no chief-kit folder" "$([ -e "$W/kl/scripts/handover/chief-kit" ] && echo yes || echo no)" no
fresh; rm -f "$PULSE_STATE_DIR/state-pulse.log"; echo aaa > "$PULSE_STATE_DIR/state-pulse-head"; echo bbb > "$W/head"; printf 'scripts/jira/x.ts\n' > "$W/difflist"
out="$(PULSE_REPO="$W/kl" PULSE_SYNC='' PULSE_CHIEF_LOAD='' PULSE_BRANCHES='' bash "$SCRIPT" run 2>&1)"; rc=$?; calls="$(cat "$PULSE_CALLS")"
check "37b with chief-kit absent the pulse exits 0" "$rc" 0
contains "37b it starts station-sync.sh from scripts/handover" "$calls" "started station-sync --files"
contains "37b it starts chief-load-row.sh from scripts/handover" "$calls" "started chief-load-row --bucket $W/bucket --live-checkpoint"
contains "37b it starts branch-owners.py from scripts/handover" "$calls" "started branch-owners collect --background --repo $W/kl"
for kl_step in station_sync chief_load branch_list; do
    contains "37b $kl_step ends good" "$(cat "$H/$kl_step.json" 2>/dev/null)" '"last_rc":0'
    lacks "37b $kl_step is no skip" "$(cat "$H/$kl_step.json" 2>/dev/null)" "skipped"
done
lacks "37b the pulse log has no missing-file line for a handover helper" "$(grep 'No such file' "$PULSE_STATE_DIR/state-pulse.log")" "scripts/handover/"

CFG="$HOME/.himmel/config.json"; SINCE="$PULSE_STATE_DIR/station-heal-off-since"
heal_run() { fresh; rm -f "$PULSE_STATE_DIR/state-pulse.log"; echo aaa > "$PULSE_STATE_DIR/state-pulse-head"; echo aaa > "$W/head"; echo "BEHIND:plugins" > "$PULSE_STATE_DIR/station-sync.state"; run_pulse; }
mkdir -p "$HOME/.himmel"
echo '{"version":1,"station":{"heal":"off"}}' > "$CFG"; rm -f "$SINCE"; heal_run
lacks "38 station.heal off starts no heal" "$calls" "--heal"
check "38 and the pulse passes" "$rc" 0
lacks "38 and sends no alert" "$calls" "alert fail"
contains "38 the record is a skip with its reason" "$(cat "$H/station_heal.json" 2>/dev/null)" '"note":"skipped:station.heal is off"'
contains "38 and never good" "$(cat "$H/station_heal.json" 2>/dev/null)" '"last_ok_ts":0'
contains "38 the pulse log says it" "$(cat "$PULSE_STATE_DIR/state-pulse.log")" "station_heal skipped: station.heal is off"
check "38 and keeps the time it began" "$(grep -cE '^[0-9]+$' "$SINCE" 2>/dev/null)" 1
echo 1000 > "$SINCE"; heal_run
check "38 a later pulse keeps the first time" "$(cat "$SINCE" 2>/dev/null)" 1000
for c in on unset; do
    case "$c" in on) echo '{"version":1,"station":{"heal":"on"}}' > "$CFG" ;; unset) echo '{"version":1}' > "$CFG" ;; esac
    echo 1000 > "$SINCE"; heal_run
    contains "39 $c: the heal is started as before" "$calls" "sync --heal"
    check "39 $c: and the since file is gone" "$([ -e "$SINCE" ] && echo yes || echo no)" no
done
echo '{"version":1,"station":{"heal":"maybe"}}' > "$CFG"; heal_run
lacks "40 an invalid value starts no heal" "$calls" "--heal"
check "40 and does not fail the pulse" "$rc" 0
contains "40 and is named" "$(cat "$H/station_heal.json" 2>/dev/null)" "skipped:station.heal is not on or off"
echo 'not json' > "$CFG"; heal_run
lacks "40 an unreadable file starts no heal" "$calls" "--heal"
contains "40 and is named too" "$(cat "$H/station_heal.json" 2>/dev/null)" "skipped:config.json cannot be read"
rm -f "$CFG"; ln -s "$W/no-such-config.json" "$CFG"; heal_run
lacks "40 a link with no target starts no heal" "$calls" "--heal"
contains "40 and reads as an unreadable file" "$(cat "$H/station_heal.json" 2>/dev/null)" "skipped:config.json cannot be read"
rm -f "$CFG"
echo '{"version":1,"station":{"heal":"off"}}' > "$CFG"; echo bbb > "$W/head"; printf 'scripts/jira/x.ts\n' > "$W/difflist"
fresh; echo aaa > "$PULSE_STATE_DIR/state-pulse-head"; run_pulse
contains "41 the sync after a merge is not touched by the setting" "$calls" "sync --files"
rm -f "$CFG" "$SINCE"

for p in board usage; do
    # shellcheck disable=SC2016
    printf '#!/usr/bin/env bash\necho "%s ttl=${TICK_DOCTOR_TTL_MIN-unset}" >> "$PULSE_CALLS"\nexit "${PROBE_%s_RC:-0}"\n' "$p" "$p" > "$W/probe-$p"
    chmod +x "$W/probe-$p"
done
probe_run() { fresh; rm -rf "$PULSE_STATE_DIR/usage"; rm -f "$PULSE_STATE_DIR/state-pulse.log"; out="$(PROBE_board_RC="$1" PULSE_BOARD="$W/probe-board" PULSE_USAGE="$W/probe-usage" bash "$SCRIPT" run 2>&1)"; rc=$?; calls="$(cat "$PULSE_CALLS")"; }
for n in 3 124; do
    probe_run "$n"
    check "42 a board exit $n does not fail the pulse" "$rc" 0
    lacks "42 board exit $n sends no alert" "$calls" "alert fail"
    contains "42 board exit $n is a skip with its reason" "$(cat "$H/board_json.json" 2>/dev/null)" '"note":"skipped:board too slow, not refreshed"'
    contains "42 board exit $n is never good" "$(cat "$H/board_json.json" 2>/dev/null)" '"last_ok_ts":0'
    contains "42 board exit $n is in the pulse log" "$(cat "$PULSE_STATE_DIR/state-pulse.log")" "board_json skipped: board too slow"
done
probe_run 1
check "43 control: a board exit 1 still fails the pulse" "$rc" 1
contains "43 and alerts" "$calls" "alert fail station-pulse board_json rc=1"
contains "44 the board is started with no doctor in its tick" "$calls" "board ttl=0"
contains "44 and no other step is" "$calls" "usage ttl=unset"

mkdir -p "$W/nj/scripts/hooks"
cp "$REPO_ROOT/scripts/hooks/run-hook-with-bash.js" "$W/nj/scripts/hooks/"
fresh; out="$(PULSE_REPO="$W/nj" bash "$SCRIPT" run 2>&1)"
contains "45 a project library that cannot be loaded fails the copy step" "$(cat "$H/jira_copy.json" 2>/dev/null)" '"last_rc":1'
contains "45 and the run names it" "$out" "jira_copy rc=1"
lacks "45 and it is not read as no copy" "$(cat "$H/jira_copy.json" 2>/dev/null)" "skipped:no-copy"

# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\necho "board noscan=${TICK_NO_SCAN:-unset}" >> "$PULSE_CALLS"\n' > "$W/board-env"; chmod +x "$W/board-env"
fresh; PULSE_BOARD="$W/board-env" run_pulse
contains "46 the board's tick is told to start no scan it could not finish" "$calls" "board noscan=1"

fresh; out="$(PULSE_REPO="$W/nj" bash "$SCRIPT" run 2>&1)"; rc=$?; calls="$(cat "$PULSE_CALLS")"
contains "47 a project key that cannot be looked up fails the spool step" "$(cat "$H/owe_spool.json" 2>/dev/null)" '"last_rc":1'
contains "47 and names the lookup" "$(cat "$H/owe_spool.json" 2>/dev/null)" "cannot look up the project key"
lacks "47 and reads no owed events" "$calls" "owed "
fresh; HANDOVER_DIR="$W/no-such-handovers" run_pulse
contains "48 a handover folder that cannot be looked up fails the spool step" "$(cat "$H/owe_spool.json" 2>/dev/null)" '"last_rc":1'
contains "48 and names the lookup" "$(cat "$H/owe_spool.json" 2>/dev/null)" "cannot look up the handover folder"
lacks "48 and reads no owed events" "$calls" "owed "

mkdir -p "$PULSE_STATE_DIR/usage/.lock"
fresh; run_pulse
contains "49 a locked usage store is a skip with its reason" "$(cat "$H/usage.json" 2>/dev/null)" '"note":"skipped:store-locked"'
rm -rf "$PULSE_STATE_DIR/usage"
mv "$PULSE_STATE_DIR/cp/chief-target.json" "$W/chief-target.kept"
fresh; echo aaa > "$PULSE_STATE_DIR/state-pulse-head"; echo "BEHIND:plugins" > "$PULSE_STATE_DIR/station-sync.state"; run_pulse
contains "50 a heal with no chief doc is a skip with its reason" "$(cat "$H/station_heal.json" 2>/dev/null)" '"note":"skipped:no-chief-doc"'
mv "$W/chief-target.kept" "$PULSE_STATE_DIR/cp/chief-target.json"

mkdir -p "$W/nd/scripts/lib" "$W/nd/handovers" "$W/nd-home/.himmel"
git init -q "$W/nd"
cp "$REPO_ROOT/scripts/lib/load-dotenv.sh" "$REPO_ROOT/scripts/lib/handover-path.sh" "$REPO_ROOT/scripts/lib/jira-project.sh" "$W/nd/scripts/lib/"
ln -s "$W/nd-home/no-such-settings" "$W/nd-home/.himmel/himmel.conf"
fresh; out="$(unset HANDOVER_DIR; HOME="$W/nd-home" PULSE_REPO="$W/nd" bash "$SCRIPT" run 2>&1)"; calls="$(cat "$PULSE_CALLS")"
contains "51 a lost settings file is not covered by the default folder" "$(cat "$H/owe_spool.json" 2>/dev/null)" "is not inside the handover folder"
lacks "51 and reads no owed events" "$calls" "owed "

behind() { cp "$PULSE_STATE_DIR/state-pulse-retry" "$W/retry" 2>/dev/null || rm -f "$W/retry"; fresh; [ ! -f "$W/retry" ] || cp "$W/retry" "$PULSE_STATE_DIR/state-pulse-retry"; echo aaa > "$PULSE_STATE_DIR/state-pulse-head"; echo "${2:-aaa}" > "$W/head"; echo "$1" > "$PULSE_STATE_DIR/station-sync.state"; run_pulse; }
rm -f "$PULSE_STATE_DIR/state-pulse-retry"
behind "BEHIND:plugins,owe_spool_stale"; contains "52 a first behind run heals" "$calls" "sync --heal"
behind "BEHIND:plugins"; contains "52 the second with the same reason still does" "$calls" "sync --files"
behind "BEHIND:plugins,focus_state_stale"
lacks "52 the third waits: no heal and no sync, whatever the stale markers say" "$calls" "sync "
check "52 and that is not a failure" "$rc" 0
contains "52 and the skip is recorded" "$(cat "$H/station_sync.json")" "behind-unchanged-retry-later"
behind "BEHIND:plugins" bbb; contains "52 a moved origin/main is synced all the same" "$calls" "sync --files"
behind "BEHIND:jira_cli"; contains "52 a new reason is tried at once" "$calls" "sync --heal"
rm -f "$PULSE_STATE_DIR/state-pulse-retry"
behind "BEHIND:plugins"; why="$(cut -d' ' -f3- "$PULSE_STATE_DIR/state-pulse-retry")"
printf '%s 2 %s\n' "$(date +%s)" "$why" > "$PULSE_STATE_DIR/state-pulse-retry"
behind ok; behind "BEHIND:plugins"; contains "52 after a recovery the same reason is new again" "$calls" "sync --heal"
printf '0 2 %s\n' "$why" > "$PULSE_STATE_DIR/state-pulse-retry"
behind "BEHIND:plugins"; contains "52 an old attempt is retried" "$calls" "sync --heal"
echo garbage > "$PULSE_STATE_DIR/state-pulse-retry"
behind "BEHIND:plugins"; contains "52 a damaged retry record runs as before" "$calls" "sync --heal"
rm -f "$PULSE_STATE_DIR/state-pulse-retry"
mv "$PULSE_STATE_DIR/cp/chief-target.json" "$W/ct.bak"
behind "BEHIND:plugins"; behind "BEHIND:plugins"
mv "$W/ct.bak" "$PULSE_STATE_DIR/cp/chief-target.json"
behind "BEHIND:plugins"; contains "52 tries with no chief doc do not hold back the first heal" "$calls" "sync --heal"
rm -f "$PULSE_STATE_DIR/state-pulse-retry"
behind "BEHIND:plugins"; why="$(cut -d' ' -f3- "$PULSE_STATE_DIR/state-pulse-retry")"
held="$(($(date +%s) - 100)) 2 $why"
echo "$held" > "$PULSE_STATE_DIR/state-pulse-retry"
behind "BEHIND:plugins" bbb
check "53 a moved origin/main does not push the end of a hold later" "$(cat "$PULSE_STATE_DIR/state-pulse-retry")" "$held"
check "53 and that pulse ends normally" "$rc" 0
contains "53 and it synced the moved origin/main" "$calls" "sync --files"
echo "0$held" > "$PULSE_STATE_DIR/state-pulse-retry"
behind "BEHIND:plugins"; contains "53 a recent time written with a leading zero still holds" "$(cat "$H/station_sync.json")" "behind-unchanged-retry-later"
cp "$PULSE_STATE_DIR/cp/chief-target.json" "$W/ct.bak"; : > "$W/bucket/chief-b.md"
sed 's/chief-a/chief-b/g' "$W/ct.bak" > "$PULSE_STATE_DIR/cp/chief-target.json"
behind "BEHIND:plugins"; contains "53 a new chief is not held by the old chief's tries" "$calls" "sync --heal"
cp "$W/ct.bak" "$PULSE_STATE_DIR/cp/chief-target.json"
echo "0 08 $why" > "$PULSE_STATE_DIR/state-pulse-retry"
behind "BEHIND:plugins"
check "53 a count written with a leading zero is read as decimal" "$(cut -d' ' -f2 "$PULSE_STATE_DIR/state-pulse-retry")" 9
rm -f "$PULSE_STATE_DIR/state-pulse-retry"

echo '{"station":{"heal":"off"}}' > "$CFG"
behind "BEHIND:plugins"; behind "BEHIND:plugins"; behind "BEHIND:plugins"
contains "54 a held sync still reports disabled healing" "$(cat "$H/station_heal.json")" "skipped:station.heal is off"
rm -f "$CFG"
behind "BEHIND:plugins"; contains "54 re-enabling healing allows an immediate attempt" "$calls" "sync --heal"
behind "BEHIND:config_ui-waiting"; behind "BEHIND:config_ui-waiting"; behind "BEHIND:config_ui-waiting"
contains "55 an owed restart is rechecked on every pulse" "$calls" "sync --files"

export HIMMEL_JIRA_MIRROR="$W/mirror"; mkdir -p "$HIMMEL_JIRA_MIRROR"
D="$PULSE_STATE_DIR/daily"
again() { : > "$PULSE_CALLS"; run_pulse; }
hours_ago() { date -u -d "$1 hours ago" +%Y-%m-%dT%H:%M:%S.000Z 2>/dev/null || date -u -v-"$1"H +%Y-%m-%dT%H:%M:%S.000Z; }
printf '{"lastSync":"%s","total":1}\n' "$(hours_ago 5)" > "$HIMMEL_JIRA_MIRROR/.cursor.json"
WRONG='NOBODY ACME-7 In Progress since 2026-01-01\nDONE-WITH-OPEN-PR ACME-8 #8'

fresh; run_pulse
contains "32 the first pulse of a day runs the ticket check" "$calls" "run-drift "
check "32 a clean day exits 0" "$rc" 0
check "32 a clean day writes no result" "$(find "$D" -name '*.txt' 2>/dev/null | wc -l | tr -d ' ')" 0
lacks "32 and sends nothing" "$calls" "alert fail"
again
lacks "32 a second pulse on that day runs no ticket check" "$calls" "run-drift "
echo 2020-01-01 > "$D/ticket_drift.day"; again
contains "32 the next day runs the ticket check again" "$calls" "run-drift "

fresh; mv "$PULSE_STATE_DIR/cp/chief-target.json" "$W/ct.bak"; DRIFT_RC=1 DRIFT_OUT="$WRONG" run_pulse; mv "$W/ct.bak" "$PULSE_STATE_DIR/cp/chief-target.json"
contains "33 a wrong ticket is named in the result, also with no chief doc" "$(cat "$D/ticket_drift.txt" 2>/dev/null)" "NOBODY ACME-7"
contains "33 with its owner" "$(cat "$D/ticket_drift.txt" 2>/dev/null)" "owner: ticket list owner"
contains "33 and the age of the Jira copy" "$(cat "$D/ticket_drift.txt" 2>/dev/null)" "Jira copy: 5 h old"
contains "33 the message names tickets and owner" "$(grep 'alert fail ticket_drift' "$PULSE_CALLS")" "ACME-7 NOBODY, ACME-8 DONE-WITH-OPEN-PR ticket list owner"
check "33 and asks to be told every day" "$(grep '^fail ' "$PULSE_CALLS.each" | tail -n 1)" "fail 1"
check "33 a finding is not a failed pulse" "$rc" 0
DRIFT_RC=1 DRIFT_OUT="$WRONG" again
lacks "33 the finding is sent once a day" "$calls" "alert fail"
echo 2020-01-01 > "$D/ticket_drift.day"; ALERT_RC=1 again
check "33 an alert that cannot be cleared keeps the result and the day open" "$rc:$([ -e "$D/ticket_drift.txt" ] && echo yes || echo no):$(cat "$D/ticket_drift.day")" "1:yes:2020-01-01"
again
check "33 the next clean day takes the result away" "$([ -e "$D/ticket_drift.txt" ] && echo yes || echo no)" no

unknown_day() {
    check "35 $1: the pulse exits 1" "$rc" 1
    contains "35 $1: it says unknown" "$out" "$2 rc=3 unknown"
    contains "35 $1: the record says unknown" "$(cat "$H/$2.json" 2>/dev/null)" "unknown: "
    check "35 $1: no result is written" "$([ -e "$D/$2.txt" ] && echo yes || echo no)" no
    check "35 $1: whether the day is used up" "$([ -e "$D/$2.day" ] && echo yes || echo no)" "$3"
}
fresh; DRIFT_RC=3 run_pulse; unknown_day "a ticket check that could not read" ticket_drift yes
again; lacks "35 the next pulse of that day does not try again" "$calls" "run-drift "
echo 2020-01-01 > "$D/ticket_drift.day"; again
contains "35 the next day tries again" "$calls" "run-drift "
check "35 and is clean" "$rc" 0
fresh; DRIFT_RC=124 run_pulse; unknown_day "a ticket check cut off by its time limit" ticket_drift yes
fresh; DRIFT_RC=1 run_pulse; unknown_day "a ticket check that died without rows" ticket_drift yes
fresh; PULSE_RUN_LIMIT=0 run_pulse; unknown_day "a run with too little time left" ticket_drift no
lacks "35 and that run starts no ticket check" "$calls" "run-drift "
lacks "35 nor the use per ticket, which never makes a run longer" "$calls" "ticketuse"
contains "35 and it says why" "$(cat "$H/ticket_use.json" 2>/dev/null)" "skipped:too-little-time"
fresh; run_pulse
check "35 the use per ticket starts only after the ticket check" "$(printf '%s\n' "$calls" | grep -oE '^(run-drift|ticketuse) ' | tr -d ' ' | tr '\n' ' ')" "run-drift ticketuse "
fresh; ALERT_RC=1 DRIFT_RC=1 DRIFT_OUT="$WRONG" run_pulse
check "35 a finding that was not delivered does not use up the day" "$rc:$([ -e "$D/ticket_drift.day" ] && echo yes || echo no)" "1:no"
limit="$(sed -n 's/^RUN_LIMIT=.*:-\([0-9]*\)}"$/\1/p' "$SCRIPT")"
check "35 the daily checks end inside the service timeout" "$([ "${limit:-9999}" -lt "${unit_to:-0}" ] && echo yes || echo no)" yes

fresh; PULSE_DRIFT='' HIMMEL_JIRA_MIRROR="$W/nocopy" run_pulse
check "53 with no Jira copy the ticket check is no failure" "$rc" 0
contains "53 it says why it was skipped" "$(cat "$H/ticket_drift.json" 2>/dev/null)" "skipped:no-copy"
fresh; PULSE_DRIFT='' run_pulse
contains "53 and the same with no T3 store" "$rc $(cat "$H/ticket_drift.json" 2>/dev/null)" "skipped:no-t3-store"
lacks "53 and nothing is sent" "$calls" "alert fail"

mkdir -p "$W/rbin" "$W/ghroot" "$W/t3" "$HOME/.himmel/state/cp"; : > "$W/ghroot/.env"; : > "$W/remote"
cat > "$W/rbin/gh" <<'EOF'
#!/usr/bin/env bash
echo "gh $*" >> "$REMOTE_LOG"
case "$*" in
    "pr list --state open "*) [ -z "${GH_DOWN:-}" ] || exit 1; cat "$GH_PRS" ;;
    "pr list --state merged "*) echo '[]' ;;
    *mutation*|*" -X "*|*" --method "*|*" --input "*) echo "WRITE gh $*" >> "$REMOTE_LOG"; exit 97 ;;
    "api graphql "*|"api -i graphql "*|"pr view "*) echo '{}' ;;
    "pr checks "*) echo '[]' ;;
    *" -f "*|*" -F "*|*" --field "*|*" --raw-field "*) echo "WRITE gh $*" >> "$REMOTE_LOG"; exit 97 ;;
    "api "*) echo '{}' ;;
    *) echo "WRITE gh $*" >> "$REMOTE_LOG"; exit 97 ;;
esac
EOF
cat > "$W/rbin/jira" <<'EOF'
#!/usr/bin/env bash
echo "WRITE jira $*" >> "$REMOTE_LOG"; exit 97
EOF
chmod +x "$W/rbin/gh" "$W/rbin/jira"
export REMOTE_LOG="$W/remote" GH_PRS="$W/prs.json"
real() {
    PATH="$W/rbin:$PATH" GH_REPO=acme/app GH_READ_ENV_ROOT="$W/ghroot" HIMMEL_SECRETS_KEYRING=off GH_TOKEN='' GITHUB_TOKEN='' \
        WORKER_SESSION_JIRA_CLI="$W/rbin/jira" T3_USERDATA="$W/t3" "$@"
}
prs() { local n sep=""; { printf '['; for n in "$@"; do printf '%s{"number":%s,"title":"fix: [ACME-%s] x","headRefName":"fix/acme-%s"}' "$sep" "$n" "$n" "$n"; sep=,; done; echo ']'; } > "$GH_PRS"; }
ticket() { printf -- '---\nkey: "ACME-%s"\nstatus: "%s"\nstatusCategory: "%s"\nupdated: "%s"\n%s---\nupdated: "2020-01-01T00:00:00.000Z"\n' "$1" "$2" "$3" "$(hours_ago "$4")" "${5:+resolved: \"$(hours_ago "$5")\"
}" > "$HIMMEL_JIRA_MIRROR/ACME-$1.md"; }
threads() {
    python3 -I - "$W/t3/statev2.sqlite" "$@" <<'EOF'
import json, os, sqlite3, sys
if os.path.exists(sys.argv[1]):
    os.remove(sys.argv[1])
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, title TEXT, archived_at TEXT, deleted_at TEXT, payload_json TEXT)")
for n, spec in enumerate(sys.argv[2:]):
    state, title, branch, tree = spec.split("|")
    body = {"settledOverride": "settled" if state == "settled" else None, "settledAt": "2026-01-01T00:00:00Z" if state == "auto" else None,
            "branch": branch or None, "worktreePath": tree or None}
    con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,NULL,NULL,?)", (str(n), title, json.dumps(body)))
con.commit()
EOF
}
work_check() { out="$(real bash "$REPO_ROOT/scripts/handover/chief-kit/ticket-work-check.sh" 2>"$W/err")"; rc=$?; }

for n in 1 2 3 4 5 6; do ticket "$n" "In Progress" "In Progress" 48; done
ticket 7 "IN CI" "In Progress" 48; ticket 8 "In Progress" "In Progress" 2
ticket 9 Done Done 48; ticket 10 Done Done 48; ticket 11 Done Done 2; ticket 12 "To Do" "To Do" 48
prs 2 9 11
threads 'open|ACME-3 build||' 'open|x|fix/acme-4-y|' 'open|x||/w/wt-5' 'settled|ACME-6||' 'auto|ACME-7||' 'open|ACME-12||'
work_check
check "36 only tickets in work that nobody carries, and a done one with an open pull request, are named" "$rc $(printf '%s\n' "$out" | awk '{ print $1, $2 }' | tr '\n' ',')" \
    "1 DONE-WITH-OPEN-PR ACME-9,NOBODY ACME-1,NOBODY ACME-6,NOBODY ACME-7,"
check "36 the state of a ticket stands in its row" "$(printf '%s\n' "$out" | grep -c '^NOBODY ACME-7 IN CI since 20')" 1
prs 1 2 6 7; work_check
check "36 control: when each one is carried nothing is printed" "$rc:$out" "0:"
ticket 8 "In Progress" "In Progress" 2 48; ticket 11 Done Done 2 48
prs 11; work_check
check "36 a done ticket counts from the day it was done, one in work from its last change" "$(printf '%s\n' "$out" | grep -c 'ACME-11 #11'):$(printf '%s\n' "$out" | grep -c 'ACME-8 ')" "1:0"
threads 'open|OTHER-1 build||' 'open|Review PR #6||'
prs 2 7; work_check
check "36 a thread for another ticket or a pull request with that number carries nothing" "$(printf '%s\n' "$out" | awk '{ print $2 }' | tr '\n' ',')" "ACME-1,ACME-3,ACME-4,ACME-5,ACME-6,"
python3 -c 'import json, sys; json.dump([{"number": 9, "title": "fix: [ACME-9] " + "x" * 300, "headRefName": "b"}] * 1000, open(sys.argv[1], "w"))' "$GH_PRS"; work_check
contains "36 a long pull request list is read whole" "$rc $out" "DONE-WITH-OPEN-PR ACME-9 #9"
echo '{"lastSync":"2026-01-01T00:00:00.000Z","total":3,"complete":false}' > "$HIMMEL_JIRA_MIRROR/.cursor.json"; work_check
check "36 a Jira copy that is not complete is unknown" "$rc:$out" "3:"
echo null > "$HIMMEL_JIRA_MIRROR/.cursor.json"; work_check
check "36 an empty record of the Jira copy is unknown" "$rc:$out" "3:"
echo '{"lastSync":"2026-01-01T00:00:00.000Z","total":3}' > "$HIMMEL_JIRA_MIRROR/.cursor.json"
GH_DOWN=1 work_check
check "36 an unreadable pull request list is unknown" "$rc:$out" "3:"
printf 'not a database, not a database\n' > "$W/t3/statev2.sqlite"; work_check
check "36 an unreadable thread store is unknown" "$rc:$out" "3:"
rm -f "$W/t3/statev2.sqlite"; work_check
check "36 a missing thread store is unknown and is not created" "$rc:$out:$(find "$W/t3" -type f | wc -l | tr -d ' ')" "3::0"

prs 9; threads 'settled|ACME-7||'
fresh; : > "$REMOTE_LOG"; PULSE_DRIFT='' real run_pulse
contains "37 with the real check a ticket nobody works on is named" "$(cat "$D/ticket_drift.txt" 2>/dev/null)" "NOBODY ACME-7"
check "37 GitHub is asked once" "$(grep -c '^gh pr list' "$REMOTE_LOG")" 1
check "37 Jira is not asked and nothing is written" "$(grep -c '^WRITE' "$REMOTE_LOG")" 0
"$W/rbin/gh" pr edit 7 >/dev/null 2>&1; "$W/rbin/jira" transition ACME-7 Done >/dev/null 2>&1
check "37 control: the stand-ins refuse and record a write" "$(grep -c '^WRITE' "$REMOTE_LOG")" 2

told="$PULSE_STATE_DIR/unsigned-told.json"
cp "$PULSE_STATE_DIR/cp/chief-target.json" "$W/ct.good"
t3_chief() { printf '{"v":1,"chiefs":{"chief-a":{"state":"active","mode":"t3","threadId":"%s","doc":"%s"},"old":{"state":"retired","mode":"t3","threadId":"th-retired"}},"epochs":{}}\n' "$1" "$W/bucket/chief-a.md" > "$PULSE_STATE_DIR/cp/chief-target.json"; }
row() { jq -cn --arg s "$1" --arg i "$2" --arg m "$3" '{sev:$s,id:$i,msg:$m,remedy:"",scope:"project"}'; }
ready() { row WARN C119-unsigned-ready "n design(s) marked READY-TO-SIGN have no sign record (spec-check NO-SPEC): $1"; }
built_ok() { row OK C120-build-unsigned "every open core ticket in phase:build has a sign record"; }
rows() { { "$@"; built_ok; } > "$DOCTOR_ROWS"; }
pulse() { : > "$PULSE_CALLS"; rm -f "$SEND_MSG"; run_pulse; msg="$(cat "$SEND_MSG" 2>/dev/null)"; sends="$(grep -c '^send ' "$PULSE_CALLS")"; }
forget() { fresh; rm -f "$told"; unset DOCTOR_RC SEND_RC; t3_chief th-1; }

forget; rows ready "key-1 (w-alpha)"; pulse
check "32 a new unsigned design exits 0" "$rc" 0
check "32 and sends one message" "$sends" 1
contains "32 the doctor is asked for the two checks alone" "$calls" "doctor --only C119,C120 --json --no-color"
contains "32 it goes to the chief's thread and refuses a settled one" "$calls" "--refuse-settled th-1 -"
contains "32 under an idempotency key" "$calls" "send --idempotency-key "
check "32 the count comes first" "$(printf '%s\n' "$msg" | head -n 1)" "Unsigned designs and builds you have not been told about: 1"
contains "32 with the key and the document" "$msg" "key-1: w-alpha"
contains "32 and the command that lists them again" "$msg" "scripts/himmel-doctor.sh --only C119,C120"
contains "32 what was told is kept" "$(cat "$told" 2>/dev/null)" "key-1 (w-alpha)"
contains "32 the step has its health record" "$(cat "$H/unsigned_designs.json" 2>/dev/null)" '"last_rc":0'
pulse
check "32 the second run sends none" "$sends" 0

forget; rows ready "key-1 (w-alpha); key-2 (w-beta)"; pulse
check "33 two new ones in one run make one message" "$sends" 1
contains "33 naming the first" "$msg" "key-1: w-alpha"
contains "33 and the second" "$msg" "key-2: w-beta"
rows ready "key-1 (w-alpha); key-2 (w-beta); key-3 (w-gamma)"; pulse
check "33 a third one later makes one message" "$sends" 1
contains "33 that names the third" "$msg" "key-3: w-gamma"
lacks "33 and only the third" "$msg" "key-1"

rows ready "key-2 (w-beta); key-3 (w-gamma)"; pulse
check "34 a signed design sends nothing" "$sends" 0
lacks "34 and leaves the file" "$(cat "$told" 2>/dev/null)" "key-1"
contains "34 the open ones stay in it" "$(cat "$told" 2>/dev/null)" "key-2 (w-beta)"
rows ready "key-1 (w-alpha); key-2 (w-beta); key-3 (w-gamma)"; pulse
contains "34 unsigned again, it is told again" "$msg" "key-1: w-alpha"

{ row OK C119-unsigned-ready "every design marked READY-TO-SIGN has a sign record"; row WARN C120-build-unsigned "1 core ticket(s) in phase:build have no sign record (spec-check NO-SPEC), so the build may rest on a claim nobody signed: key-9 (phase:build, core)"; } > "$DOCTOR_ROWS"; pulse
contains "35 an unsigned build is told too" "$msg" "key-9: in phase:build with no sign record"

forget; rows ready "key-1 (w-alpha); +4 more"; pulse
contains "36 the doctor's overflow is said" "$msg" "4 more the doctor does not name"
pulse
check "36 once" "$sends" 0
rows ready "key-5 (w-eps); +4 more"; pulse
rows ready "key-1 (w-alpha); +4 more"; pulse
check "36 a design pushed past the cut and back is not told twice" "$sends" 0

forget; rows ready "key-1 (w-alpha)"; pulse
{ row INFO C119-unsigned-ready "1 worker document(s) could not be read -- not judged"; built_ok; } > "$DOCTOR_ROWS"; pulse
check "37 an unreadable result is one message" "$sends" 1
contains "37 said as unreadable" "$msg" "could not be read (C119-unsigned-ready)"
contains "37 and keeps what was told" "$(cat "$told" 2>/dev/null)" "key-1 (w-alpha)"
pulse
check "37 said once" "$sends" 0
built_ok > "$DOCTOR_ROWS"; pulse
contains "37 a run with no C119 row is unreadable too" "$msg" "no C119-unsigned-ready row"
rows ready "key-1 (w-alpha)"; pulse
check "37 readable again, the told design is not repeated" "$sends" 0
built_ok > "$DOCTOR_ROWS"; pulse
check "37 and the same fault is said again after a readable run" "$sends" 1

forget; : > "$DOCTOR_ROWS"; export DOCTOR_RC=124; pulse
check "38 a failing doctor call fails the run" "$rc" 1
contains "38 names the step" "$out" "unsigned_designs rc=124"
contains "38 and tells the chief it could not be read" "$msg" "the doctor call failed rc=124"
contains "38 and the run still ends in its alert" "$calls" "alert fail station-pulse"
unset DOCTOR_RC

forget; rows ready "key-1 (w-alpha)"; cp "$W/ct.good" "$PULSE_STATE_DIR/cp/chief-target.json"; pulse
check "39 with no active T3 chief nothing is sent" "$sends" 0
check "39 and the run is clean" "$rc" 0
contains "39 the step says why it was skipped" "$(cat "$H/unsigned_designs.json" 2>/dev/null)" "skipped:no-t3-chief"
check "39 and nothing is marked as told" "$([ -e "$told" ] && echo yes || echo no)" no

forget; export SEND_RC=1; pulse
check "40 a failed send fails the run" "$rc" 1
lacks "40 and is not marked as told" "$(cat "$told" 2>/dev/null)" "key-1"
unset SEND_RC; pulse
contains "40 it is sent again at the next run" "$msg" "key-1: w-alpha"
t3_chief th-2; pulse
check "41 a new chief thread gets the open one" "$sends" 1
contains "41 on its own thread" "$calls" "th-2"
pulse
check "41 once" "$sends" 0

forget; rows ready "key-1 (w-alpha)"
printf '{"v":1,"chiefs":{"a":{"state":"active","mode":"t3","threadId":"th-old","doc":"%s/a.md"},"b":{"state":"active","mode":"t3","threadId":"th-new","doc":"%s/b.md"}}}\n' "$W" "$W" > "$PULSE_STATE_DIR/cp/chief-target.json"
: > "$W/a.md"; : > "$W/b.md"; touch -t 202601010000 "$W/a.md"; pulse
contains "42 of two active T3 chiefs the newest doc wins" "$calls" "th-new"
: > "$W/a.md"; touch -t 202601010000 "$W/b.md"; pulse
contains "42 the other gets it once when it becomes the newest" "$calls" "th-old"
: > "$W/b.md"; touch -t 202601010000 "$W/a.md"; pulse
check "42 and switching back repeats nothing" "$sends" 0
printf '{"v":1,"chiefs":{"a":{"state":"active","mode":"t3","threadId":"th-own","doc":"%s/a.md","nwo":"acme/app","primary":true},"b":{"state":"active","mode":"t3","threadId":"th-other","doc":"%s/b.md","nwo":"acme/else","primary":true}}}\n' "$W" "$W" > "$PULSE_STATE_DIR/cp/chief-target.json"
rm -f "$PULSE_STATE_DIR/unsigned-told.json"; : > "$W/a.md"; touch -t 202601010000 "$W/a.md"; : > "$W/b.md"; ORIGIN_URL=git@github.com:Acme/App.git pulse
contains "42 the chief of this repository is told, though another chief has a newer doc" "$calls" "th-own"
lacks "42 and the chief of another repository is not" "$calls" "th-other"
rm -f "$PULSE_STATE_DIR/unsigned-told.json"; : > "$W/a.md"; touch -t 202601010000 "$W/a.md"; : > "$W/b.md"; pulse
check "42 with no origin a chief of a named repository is told nothing" "$sends" 0

cp "$W/ct.good" "$PULSE_STATE_DIR/cp/chief-target.json"

fresh; run_pulse
check "57 CodeRabbit gets one pass in a run" "$(printf '%s\n' "$calls" | grep -c '^coderabbit ')" 1
contains "57 a good pass ends the row" "$calls" "alert clear coderabbit-look"
fresh; export CODERABBIT_RC=3; run_pulse
contains "58 no look for a day is told" "$calls" "alert fail coderabbit-look no look for a day"
check "58 and does not fail the pulse" "$rc" 0
fresh; CODERABBIT_RC=1; run_pulse
contains "59 a pass that broke is told" "$calls" "alert fail coderabbit-look the run failed"
unset CODERABBIT_RC

G="$W/follow"; export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
g() { git -C "$G/clone" -c user.name=t -c user.email=t@example.com "$@"; }
at() { git -C "$1" rev-parse "${2:-HEAD}"; }
follow_new() {
    rm -rf "$G"; mkdir -p "$G"
    git init -q -b main "$G/up" && git -C "$G/up" config user.name t && git -C "$G/up" config user.email t@example.com
    up one a; git clone -q "$G/up" "$G/clone"
    fresh; rm -f "$CFG"; at "$G/up" > "$PULSE_STATE_DIR/state-pulse-head"
}
up() { echo "$1" > "$G/up/$2"; git -C "$G/up" add -A; git -C "$G/up" commit -q -m "$1"; }
follow_run() { : > "$PULSE_CALLS"; PULSE_REPO="$G/clone" PULSE_GIT='' PULSE_SYNC="$W/sync-list" run_pulse; note="$(cat "$H/station_follow.json" 2>/dev/null)"; }
# shellcheck disable=SC2016
printf '#!/usr/bin/env bash\n[ "$1" != --files ] || { echo "sync-list $(git -C "$PULSE_REPO" rev-parse HEAD) $(paste -sd" " "$2")"; } >> "$PULSE_CALLS"\n' > "$W/sync-list"; chmod +x "$W/sync-list"

follow_new; up two b; echo mine > "$G/clone/untracked"; follow_run
check "60 a clean folder on main moves to the newest main" "$(at "$G/clone")" "$(at "$G/up")"
check "60 and the pulse passes" "$rc" 0
contains "60 the sync starts after the move and gets what changed" "$calls" "sync-list $(at "$G/up") b"
check "60 once" "$(printf '%s\n' "$calls" | grep -c '^sync-list')" 1
check "60 a file git does not know stays" "$(cat "$G/clone/untracked")" mine
follow_run
contains "60 the next run has nothing to move" "$note" "skipped:up to date"
lacks "60 and syncs nothing" "$calls" "sync-list"

stays() { check "$1: the folder stays" "$(at "$G/clone")" "$before"; contains "$1: and says why" "$note" "skipped:$2"; check "$1: the pulse passes" "$rc" 0; }
follow_new; before="$(at "$G/clone")"; up two b
echo '{"version":1,"station":{"follow":"off"}}' > "$CFG"; follow_run; stays "61 station.follow off" "station.follow is off"
echo '{"version":1,"station":{"follow":"no"}}' > "$CFG"; follow_run; stays "61 an invalid value" "station.follow is not on or off"
rm -f "$CFG"; echo changed > "$G/clone/a"; follow_run; stays "61 a changed file" "the folder has changes that are not committed"
check "61 and the change is still there" "$(cat "$G/clone/a")" changed
g checkout -q -- a; HIMMEL_UPDATE_CHANNEL=stable follow_run; stays "61 a release channel" "this computer follows the stable releases"
g checkout -q -b work; follow_run; stays "61 another branch" "the folder is on work, not on main"
g checkout -q main
follow_run
check "62 once nothing holds it, it moves" "$(at "$G/clone")" "$(at "$G/up")"
contains "62 and what changed while it stood is synced now" "$calls" "sync-list $(at "$G/up") b"

follow_new; mkdir -p "$G/up/scripts/himmel"; up two scripts/himmel/runtime.pointer; before="$(at "$G/clone")"; follow_run
stays "63 a version with another Go program" "this version brings another Go program"
g merge -q --ff-only origin/main; up three c; follow_run
check "63 the next version with the same program moves it" "$(at "$G/clone")" "$(at "$G/up")"

follow_new; echo own > "$G/clone/own"; g add own; g commit -q -m own; before="$(at "$G/clone")"; up two b; follow_run
stays "64 commits of its own" "main has commits of its own"
follow_new; before="$(at "$G/clone")"; up two b; echo mine > "$G/clone/b"; follow_run
check "65 a file git does not know in the way: the folder stays" "$(at "$G/clone")" "$before"
check "65 the file stays" "$(cat "$G/clone/b")" mine
check "65 and the pulse fails" "$rc" 1
contains "65 and names the step" "$out" "station_follow rc="

if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
