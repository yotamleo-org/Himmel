#!/usr/bin/env bash
# Promise: the pulse runs every step once, says nothing when all pass, raises a CRITICAL alert and exits 1 when any fails, never overlaps itself, and arms and disarms a timer or a cron line.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/station-state-pulse.sh"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
# shellcheck source=../lib/himmel-tmp.sh
. "$REPO_ROOT/scripts/lib/himmel-tmp.sh"
TMP_ROOT="$(himmel_tmp_root)" || exit 1
mkdir -p "$TMP_ROOT"
W="$(mktemp -d "$TMP_ROOT/pulse-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$W"' EXIT
export HOME="$W/home"; mkdir -p "$HOME"
export HIMMEL_STATE_HEALTH_ALLOW_DIR="$W" HIMMEL_TEST_FIXTURE=1
fails=0
check()    { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); fi; }
contains() { case "$2" in *"$3"*) echo "ok - $1" ;; *) echo "FAIL - $1: [$2] does not contain [$3]"; fails=$((fails+1)) ;; esac; }
lacks()    { case "$2" in *"$3"*) echo "FAIL - $1: [$2] contains [$3]"; fails=$((fails+1)) ;; *) echo "ok - $1" ;; esac; }

export PULSE_STATE_DIR="$W/state" PULSE_REPO="$REPO_ROOT" PULSE_UNIT_DIR="$W/units" PULSE_CALLS="$W/calls"
mkdir -p "$PULSE_STATE_DIR/cp" "$W/bucket"
: > "$W/bucket/chief-a.md"
printf '{"chiefs":{"chief-a":{"state":"active","doc":"%s"},"gone":{"state":"retired","doc":"%s/none.md"}},"epochs":{},"v":1}\n' "$W/bucket/chief-a.md" "$W" > "$PULSE_STATE_DIR/cp/chief-target.json"
H="$PULSE_STATE_DIR/health"

stub() {
    # shellcheck disable=SC2016
    printf '#!/usr/bin/env bash\necho "%s $*" >> "$PULSE_CALLS"\n[ -z "${%s:-}" ] || exit "$%s"\nexit 0\n' "$1" "$2" "$2" > "$W/$1"
    chmod +x "$W/$1"
}
stub sync SYNC_RC; stub owed OWED_RC; stub sweep SWEEP_RC; stub usage USAGE_RC; stub chiefload CL_RC; stub focus FOCUS_RC; stub board BOARD_RC
cat > "$W/alert" <<'EOF'
#!/usr/bin/env bash
echo "alert $*" >> "$PULSE_CALLS"
EOF
cat > "$W/git" <<'EOF'
#!/usr/bin/env bash
echo "git $*" >> "$PULSE_CALLS"
case "$3" in
    fetch) exit "${FETCH_RC:-0}" ;;
    rev-parse) cat "$PULSE_HEAD_FILE"; exit 0 ;;
    diff) cat "$PULSE_DIFF_FILE"; exit 0 ;;
esac
exit 0
EOF
chmod +x "$W/alert" "$W/git"
export PULSE_SYNC="$W/sync" PULSE_OWED="$W/owed" PULSE_SWEEP="$W/sweep" PULSE_USAGE="$W/usage" PULSE_CHIEF_LOAD="$W/chiefload" PULSE_FOCUS="$W/focus" PULSE_BOARD="$W/board" PULSE_ALERT="$W/alert" PULSE_GIT="$W/git"
export PULSE_HEAD_FILE="$W/head" PULSE_DIFF_FILE="$W/difflist"
echo aaa > "$W/head"; : > "$W/difflist"

fresh() { rm -rf "$PULSE_STATE_DIR/health" "$PULSE_STATE_DIR/state-pulse-head" "$PULSE_STATE_DIR/station-sync.state" "$PULSE_STATE_DIR/state-pulse.lock"; : > "$PULSE_CALLS"; unset SYNC_RC OWED_RC SWEEP_RC USAGE_RC CL_RC FOCUS_RC BOARD_RC FETCH_RC; }
run_pulse() { out="$(bash "$SCRIPT" run 2>&1)"; rc=$?; calls="$(cat "$PULSE_CALLS")"; }

fresh; run_pulse
check "1 a first run exits 0" "$rc" 0
check "1 and prints nothing" "$out" ""
contains "1 the usage build is called with its budget" "$calls" "usage --budget-seconds 90"
contains "1 the checkpoint gets the chief's bucket" "$calls" "chiefload --bucket $W/bucket --live-checkpoint"
contains "1 the focus page gets the newest active chief doc" "$calls" "focus --doc $W/bucket/chief-a.md"
contains "1 the board gets it too" "$calls" "board --doc $W/bucket/chief-a.md"
contains "1 the owed events read the spool beside the state" "$calls" "--spool $PULSE_STATE_DIR/owe-spool.jsonl"
contains "1 the close sweep drains" "$calls" "sweep"
lacks "1 a quiet pass sends no failure alert" "$calls" "alert fail"
for id in station_sync owe_spool usage chief_load focus_state board_json; do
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

fresh; run_pulse
contains "3 with no chief doc the focus step records a skip, not a failure" "$(cat "$H/focus_state.json")" "skipped:no-chief-doc"
check "3 and the pulse still exits 0" "$rc" 0
mv "$W/ct.bak" "$PULSE_STATE_DIR/cp/chief-target.json"

fresh; USAGE_RC=3 run_pulse
check "4 a failing step makes the run exit 1" "$rc" 1
contains "4 it says which step on stderr" "$out" "usage rc=3"
contains "4 the CRITICAL alert names the step and rc" "$calls" "alert fail station-pulse usage rc=3"
contains "4 the failed step's record keeps rc 3" "$(cat "$H/usage.json")" '"last_rc":3'
contains "4 the steps after it still ran" "$calls" "board --doc"
fresh; run_pulse
contains "4 a clean run clears the alert" "$calls" "alert clear station-pulse"
fresh; OWED_RC=5 run_pulse
contains "4 a failing owed-events read is a failure of the spool step" "$out" "owe_spool rc=5"
lacks "4 and the sweep is not run after it" "$calls" "sweep"
fresh; BOARD_RC=1 FOCUS_RC=1 run_pulse
contains "4 two failures are both named" "$out" "focus_state rc=1; board_json rc=1"

fresh; mkdir -p "$PULSE_STATE_DIR/usage/.lock"; run_pulse
check "5 a locked usage store is a skip, not a failure" "$rc" 0
contains "5 and the skip is counted" "$(cat "$H/usage.json")" '"consecutive_skips":1'
lacks "5 and no build ran" "$calls" "usage --budget"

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
now_s="$(date +%s)"
printf '{"id":"usage","last_rc":0,"last_ts":%s,"last_ok_ts":%s,"consecutive_skips":0,"note":""}\n' "$now_s" "$now_s" > "$H/usage.json"
contains "7 a recorded run gives the run log its last write" "$(bash "$SCRIPT" status)" "run log    "
contains "7 and a clean last line" "$(bash "$SCRIPT" status)" "last line: [exit rc=0]"
printf '{"id":"usage","last_rc":3,"last_ts":%s,"last_ok_ts":0,"consecutive_skips":0,"note":"x"}\n' "$now_s" > "$H/usage.json"
contains "7 a failed step gives a failing last line" "$(bash "$SCRIPT" status)" "last line: [exit rc=1]"
rm -f "$H/usage.json"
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

contains "15 the service timeout covers the summed step budgets" "$(cat "$REPO_ROOT/scripts/station-ops/units/himmel-station-pulse.service")" "TimeoutStartSec=2100"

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

mkdir -p "$W/noflock"
for f in /usr/bin/*; do [ "${f##*/}" = flock ] || ln -sf "$f" "$W/noflock/${f##*/}"; done
fresh; out="$(PATH="$W/noflock" bash "$SCRIPT" run 2>&1)"; rc=$?; calls="$(cat "$PULSE_CALLS")"
check "19 a missing flock fails the run" "$rc" 1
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

fresh; echo aaa > "$PULSE_STATE_DIR/state-pulse-head"; echo bbb > "$W/head"; printf 'scripts/jira/x.ts\n' > "$W/difflist"; echo "BEHIND:bypass_daemon-inactive" > "$PULSE_STATE_DIR/station-sync.state"; run_pulse
contains "21 a marker the heal cannot clear is healed" "$calls" "sync --heal --bucket $W/bucket"
contains "21 and the moved files are still synced in the same run" "$calls" "sync --files $PULSE_STATE_DIR/state-pulse-files.txt"
check "21 and the head advances" "$(cat "$PULSE_STATE_DIR/state-pulse-head")" bbb
fresh; echo aaa > "$PULSE_STATE_DIR/state-pulse-head"; echo bbb > "$W/head"; printf 'scripts/jira/x.ts\n' > "$W/difflist"; echo "BEHIND:plugins" > "$PULSE_STATE_DIR/station-sync.state"; mv "$PULSE_STATE_DIR/cp/chief-target.json" "$W/ct.bak"; run_pulse
mv "$W/ct.bak" "$PULSE_STATE_DIR/cp/chief-target.json"
lacks "21 with no chief doc nothing is healed" "$calls" "--heal"
contains "21 but the moved files are still synced" "$calls" "sync --files"
check "21 and the head advances" "$(cat "$PULSE_STATE_DIR/state-pulse-head")" bbb
lacks "21 and the sync is not recorded as a skip" "$(cat "$H/station_sync.json")" "skipped"
fresh; echo aaa > "$PULSE_STATE_DIR/state-pulse-head"; echo bbb > "$W/head"; echo "BEHIND:bypass_daemon-inactive" > "$PULSE_STATE_DIR/station-sync.state"; SYNC_RC=1 run_pulse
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

if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
