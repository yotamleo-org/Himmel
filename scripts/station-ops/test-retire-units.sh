#!/usr/bin/env bash
# Promise: retire-units.sh stops, disables and removes the station PR-poller user units (himmel-pr-poll and himmel-pr-poll-watchdog, service and timer) that an already-armed station still carries after their source files were deleted, clears their failed state, leaves every other unit alone, and is a no-op once they are gone.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/retire-units.sh"
W="$(mktemp -d "${TMPDIR:?}/retire-units.XXXXXX")" || { echo "FAIL: mktemp" >&2; exit 1; }
trap 'rm -rf "$W"' EXIT
export HOME="$W/home"; mkdir -p "$HOME"; unset PR_POLL_STATE_DIR
fails=0
check()    { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2] != [$3]"; fails=$((fails + 1)); fi; }
contains() { case "$2" in *"$3"*) echo "ok - $1" ;; *) echo "FAIL - $1: [$2] lacks [$3]"; fails=$((fails + 1)) ;; esac; }
lacks()    { case "$2" in *"$3"*) echo "FAIL - $1: [$2] has [$3]"; fails=$((fails + 1)) ;; *) echo "ok - $1" ;; esac; }

CALLS="$W/calls"; : > "$CALLS"
cat > "$W/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "systemctl $*" >> "$RU_T_CALLS"
if [ "$2" = stop ]; then
    for u in "${@:3}"; do [ ! -e "$PS_UNIT_DIR/$u" ] || echo "stop-with-file $u" >> "$RU_T_CALLS"; done
fi
exit "${RU_T_RC:-0}"
EOF
chmod +x "$W/systemctl"
export RU_T_CALLS="$CALLS" HIMMEL_TEST_FIXTURE=1 PS_UNIT_DIR="$W/units" PS_SYSTEMCTL="$W/systemctl" PS_OS=Linux
UD="$W/units"
run() { : > "$CALLS"; out="$(bash "$SCRIPT" "$@" 2>&1)"; rc=$?; calls="$(cat "$CALLS")"; }

arm_legacy() {
    rm -rf "$UD"; mkdir -p "$UD/timers.target.wants"
    local u
    for u in himmel-pr-poll.service himmel-pr-poll.timer himmel-pr-poll-watchdog.service himmel-pr-poll-watchdog.timer himmel-station-periodic.service himmel-station-periodic.timer; do
        printf '[Unit]\nDescription=%s\n' "$u" > "$UD/$u"
    done
    ln -s "$UD/himmel-pr-poll.timer" "$UD/timers.target.wants/himmel-pr-poll.timer"
    ln -s "$UD/himmel-pr-poll-watchdog.timer" "$UD/timers.target.wants/himmel-pr-poll-watchdog.timer"
    ln -s "$UD/himmel-station-periodic.timer" "$UD/timers.target.wants/himmel-station-periodic.timer"
}

arm_legacy
run
check "1 retire rc" "$rc" 0
for u in himmel-pr-poll.service himmel-pr-poll.timer himmel-pr-poll-watchdog.service himmel-pr-poll-watchdog.timer; do
    check "1 $u file removed" "$([ -e "$UD/$u" ] && echo present || echo gone)" gone
done
check "1 poller timer wants link removed" "$([ -L "$UD/timers.target.wants/himmel-pr-poll.timer" ] && echo present || echo gone)" gone
check "1 watchdog timer wants link removed" "$([ -L "$UD/timers.target.wants/himmel-pr-poll-watchdog.timer" ] && echo present || echo gone)" gone
contains "1 poller timer disabled and stopped" "$calls" "systemctl --user disable --now himmel-pr-poll.timer"
contains "1 watchdog timer disabled and stopped" "$calls" "systemctl --user disable --now himmel-pr-poll-watchdog.timer"
contains "1 the poller service is stopped while its unit file still exists" "$calls" "stop-with-file himmel-pr-poll.service"
contains "1 the watchdog service is stopped while its unit file still exists" "$calls" "stop-with-file himmel-pr-poll-watchdog.service"
contains "1 failed state cleared" "$calls" "systemctl --user reset-failed himmel-pr-poll.service himmel-pr-poll-watchdog.service"
contains "1 manager reloaded" "$calls" "systemctl --user daemon-reload"
lacks "1 the periodic cadence is not touched" "$calls" "himmel-station-periodic"
check "1 the periodic service is kept" "$([ -f "$UD/himmel-station-periodic.service" ] && echo kept || echo lost)" kept
check "1 the periodic timer is kept" "$([ -f "$UD/himmel-station-periodic.timer" ] && echo kept || echo lost)" kept
check "1 the periodic wants link is kept" "$([ -L "$UD/timers.target.wants/himmel-station-periodic.timer" ] && echo kept || echo lost)" kept
contains "1 the retirement is reported" "$out" "retired"

run
check "2 second run rc" "$rc" 0
check "2 second run is a no-op: no systemctl call" "$calls" ""
contains "2 second run says nothing to retire" "$out" "nothing to retire"

arm_legacy; rm -f "$UD/himmel-pr-poll-watchdog.service" "$UD/himmel-pr-poll-watchdog.timer"
run
check "3 a half-removed install rc" "$rc" 0
contains "3 the dangling watchdog wants link still triggers a disable" "$calls" "systemctl --user disable --now himmel-pr-poll-watchdog.timer"
check "3 the dangling watchdog wants link is gone" "$([ -L "$UD/timers.target.wants/himmel-pr-poll-watchdog.timer" ] && echo present || echo gone)" gone

arm_legacy
RU_T_RC=1 run
check "4 a failing systemctl (no user manager) does not fail the retirement" "$rc" 0
check "4 the poller timer file is still removed" "$([ -e "$UD/himmel-pr-poll.timer" ] && echo present || echo gone)" gone
check "4 the watchdog timer file is still removed" "$([ -e "$UD/himmel-pr-poll-watchdog.timer" ] && echo present || echo gone)" gone

arm_legacy
run --dry-run
check "5 dry-run rc" "$rc" 0
contains "5 dry-run names what it would do" "$out" "DRY retire-units: would"
check "5 dry-run runs no systemctl" "$calls" ""
check "5 dry-run removes nothing" "$([ -f "$UD/himmel-pr-poll.timer" ] && echo kept || echo lost)" kept

arm_legacy
PS_OS=Darwin run
check "6 macOS rc" "$rc" 0
check "6 macOS never ran systemctl" "$calls" ""
check "6 macOS leaves a user-dir unit alone" "$([ -f "$UD/himmel-pr-poll.timer" ] && echo kept || echo lost)" kept

PS_DIR="$W/pr-poll-state"
arm_stale_state() { rm -rf "$PS_DIR"; mkdir -p "$PS_DIR"; printf '1\n' > "$PS_DIR/enabled"; printf 'pollerdown last_ok=100\n' > "$PS_DIR/watchdog.P0.flag"; printf '{}\n' > "$PS_DIR/state.json"; }
state_of() { [ -e "$PS_DIR/$1" ] && echo present || echo gone; }

arm_legacy; arm_stale_state
PR_POLL_STATE_DIR="$PS_DIR" run
check "9 stale state rc" "$rc" 0
check "9 the leftover enabled file is removed" "$(state_of enabled)" gone
check "9 the leftover watchdog P0 flag is removed" "$(state_of watchdog.P0.flag)" gone
check "9 other state files are left alone" "$(state_of state.json)" present
contains "9 the state cleanup is reported" "$out" "removed stale enabled watchdog.P0.flag"
PR_POLL_STATE_DIR="$PS_DIR" run
check "9 second run rc" "$rc" 0
check "9 second run is a no-op: no systemctl call" "$calls" ""
contains "9 second run says nothing to retire" "$out" "nothing to retire"
lacks "9 second run reports no state removal" "$out" "removed stale"

arm_legacy; arm_stale_state
PR_POLL_STATE_DIR="$PS_DIR" run --dry-run
check "10 dry-run with stale state rc" "$rc" 0
check "10 dry-run keeps the enabled file" "$(state_of enabled)" present
check "10 dry-run keeps the watchdog P0 flag" "$(state_of watchdog.P0.flag)" present
contains "10 dry-run names the stale state" "$out" "DRY retire-units: would remove stale enabled watchdog.P0.flag"

arm_legacy; arm_stale_state
PS_OS=Darwin PR_POLL_STATE_DIR="$PS_DIR" run
check "11 macOS clears stale state rc" "$rc" 0
check "11 macOS clears the leftover enabled file" "$(state_of enabled)" gone
check "11 macOS clears the leftover watchdog P0 flag" "$(state_of watchdog.P0.flag)" gone

arm_legacy; mkdir -p "$HOME/.himmel/state/pr-poll"; printf '1\n' > "$HOME/.himmel/state/pr-poll/enabled"
run
check "12 the default state dir under HOME is cleaned" "$([ -e "$HOME/.himmel/state/pr-poll/enabled" ] && echo present || echo gone)" gone

out="$(env -i PATH="$PATH" HOME="$HOME" PS_UNIT_DIR=x bash "$SCRIPT" 2>&1)"; rc=$?
check "7 a seam outside fixture mode is refused rc" "$rc" 2
contains "7 the refusal names the seam" "$out" "PS_UNIT_DIR is honoured only under HIMMEL_TEST_FIXTURE=1"

out="$(bash "$SCRIPT" --bogus 2>&1)"; rc=$?
check "8 an unknown argument rc" "$rc" 1

[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
echo "all passed"
