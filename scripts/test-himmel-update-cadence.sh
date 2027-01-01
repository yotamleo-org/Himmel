#!/usr/bin/env bash
# Hermetic cases for himmel-update-cadence.sh: stub systemctl, launchctl and crontab, a sandboxed HOME, a fixture primary checkout.
# Usage: bash scripts/test-himmel-update-cadence.sh
# Promise: arm/disarm/status/run leave the scheduler and files consistent on every platform failure, and refuse bad platform input.
set -uo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
REAL_ROOT="$(cd "$DIR/.." && pwd)"
FAILED=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2', got '$3')"; fi; }
has() { if grep -qF -- "$2" "$3" 2>/dev/null; then pass "$1"; else fail "$1 (no '$2' in $3)"; fi; }
lacks() { if grep -qF -- "$2" "$3" 2>/dev/null; then fail "$1 ('$2' found in $3)"; else pass "$1"; fi; }

# shellcheck source=lib/himmel-tmp.sh
W="$(. "$(dirname "$0")/lib/himmel-tmp.sh" && himmel_tmp_mkdir himmel-update-cadence)" || exit 1
W="$(cd "$W" && pwd -P)" || exit 1
trap 'rm -rf "$W"' EXIT
export HOME="$W/home"; mkdir -p "$HOME"
unset CLAUDE_CONFIG_DIR XDG_CONFIG_HOME XDG_STATE_HOME HIMMEL_UPDATE_CADENCE_STATE_DIR HIMMELCTL_SYSTEMD_USER_UNIT_DIR \
    AUTOUPD_PLATFORM AUTOUPD_PROC_VERSION AUTOUPD_RUNNER_DIR CADENCE_ALERT_FILE CADENCE_ALERT_DEDUPE_DIR CADENCE_ALERT_SEND_CMD \
    STUB_SYSTEMCTL_FAIL STUB_LAUNCHCTL_FAIL STUB_CRON_READ_FAIL STUB_CRON_WRITE_FAIL STUB_GUARD_RC STUB_UPD_RC STUB_GATE

P="$W/primary"; WT="$W/wt"
mkdir -p "$P/scripts/luna" "$P/scripts/lib"
git init -q "$P"
cp "$REAL_ROOT/scripts/lib/prim.sh" "$REAL_ROOT/scripts/lib/canon-path.sh" "$REAL_ROOT/scripts/lib/crontab-locked-rmw.sh" "$P/scripts/lib/"
cp "$DIR/himmel-update-cadence.sh" "$P/scripts/himmel-update-cadence.sh"
cat > "$P/scripts/himmel-update.sh" <<'SH'
#!/usr/bin/env bash
printf '%s|%s\n' "$PWD" "$*" >> "$STUB_UPD_LOG"
if [ -n "${STUB_GATE:-}" ]; then
    i=0
    while [ ! -f "$STUB_GATE" ] && [ "$i" -lt 100 ]; do sleep 0.05; i=$((i + 1)); done
fi
echo "stub update output"
exit "${STUB_UPD_RC:-0}"
SH
cat > "$P/scripts/luna/cadence-alert.sh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_ALERT_LOG"
SH
cat > "$P/scripts/lib/test-run-guard" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_GUARD_LOG"
exit "${STUB_GUARD_RC:-0}"
SH
git -C "$P" add -A
git -C "$P" -c user.name=t -c user.email=t@t commit -q -m fixture
git -C "$P" worktree add -q "$WT" -b wt-branch

mkdir -p "$W/bin"
cat > "$W/bin/systemctl" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "$STUB_SYSTEMCTL_LOG"
case "$*" in
    "--user daemon-reload"|"--user enable --now $STUB_UNIT"|"--user restart $STUB_UNIT"|"--user disable --now $STUB_UNIT"|"--user is-enabled $STUB_UNIT"|"--user is-active $STUB_UNIT") ;;
    *) echo "systemctl stub: unexpected command: $*" >&2; exit 64 ;;
esac
case "$*" in *is-enabled*) echo enabled ;; *is-active*) echo active ;; esac
[ -z "${STUB_SYSTEMCTL_FAIL:-}" ] || case "$*" in *"$STUB_SYSTEMCTL_FAIL"*) exit 1 ;; esac
exit 0
SH
cat > "$W/bin/launchctl" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "$STUB_LAUNCHCTL_LOG"
case "$*" in
    "bootout gui/$STUB_UID/$STUB_LABEL"|"print gui/$STUB_UID/$STUB_LABEL"|"bootstrap gui/$STUB_UID $STUB_PLIST") ;;
    *) echo "launchctl stub: unexpected command: $*" >&2; exit 64 ;;
esac
for f in ${STUB_LAUNCHCTL_FAIL:-}; do case "$*" in *"$f"*) exit 1 ;; esac; done
exit 0
SH
cat > "$W/bin/crontab" <<'SH'
#!/bin/sh
if [ "${1:-}" = "-l" ]; then [ -z "${STUB_CRON_READ_FAIL:-}" ] || { echo "crontab: permission denied" >&2; exit 1; }; cat "$FAKE_CRON" 2>/dev/null || { echo "no crontab for test" >&2; exit 1; }; exit 0; fi
[ -z "${STUB_CRON_WRITE_FAIL:-}" ] || { echo "crontab: cannot write" >&2; exit 1; }
[ "${1:-}" = "-" ] || { echo "crontab: the stub installs from stdin only" >&2; exit 1; }
cat > "$FAKE_CRON"
SH
chmod +x "$W/bin"/*

STUB_UID="$(id -u)" || exit 1
export STUB_UNIT="himmel-update-cadence.timer" STUB_LABEL="com.himmel.update-cadence" STUB_UID STUB_PLIST="$W/agents/com.himmel.update-cadence.plist" \
    STUB_UPD_LOG="$W/upd.log" STUB_ALERT_LOG="$W/alert.log" STUB_GUARD_LOG="$W/guard.log" \
    STUB_SYSTEMCTL_LOG="$W/systemctl.log" STUB_LAUNCHCTL_LOG="$W/launchctl.log" FAKE_CRON="$W/cron.tab" \
    AUTOUPD_SYSTEMCTL="$W/bin/systemctl" AUTOUPD_LAUNCHCTL="$W/bin/launchctl" AUTOUPD_CRONTAB="$W/bin/crontab" \
    AUTOUPD_SYSTEMD_DIR="$W/units" AUTOUPD_LAUNCHAGENT_DIR="$W/agents"
: > "$STUB_UPD_LOG"; : > "$STUB_ALERT_LOG"; : > "$STUB_GUARD_LOG"; : > "$STUB_SYSTEMCTL_LOG"; : > "$STUB_LAUNCHCTL_LOG"
CAD="$P/scripts/himmel-update-cadence.sh"
STATE="$HOME/.himmel/state/himmel-update-cadence"
RUNNER="$STATE/himmel-update-cadence-runner.sh"
cad() { rc=0; out="$(bash "$CAD" "$@" 2>&1)" || rc=$?; }

echo "== the scheduler stubs refuse a command the cadence never sends"
rc=0; "$W/bin/systemctl" --user enable --now "$STUB_UNIT" --bogus >/dev/null 2>&1 || rc=$?
check "systemctl stub: an extra argument is refused" 64 "$rc"
rc=0; "$W/bin/systemctl" --user enable --now other.timer >/dev/null 2>&1 || rc=$?
check "systemctl stub: another unit is refused" 64 "$rc"
rc=0; "$W/bin/launchctl" bootstrap "gui/$STUB_UID" "$W/other.plist" >/dev/null 2>&1 || rc=$?
check "launchctl stub: another plist is refused" 64 "$rc"
rc=0; "$W/bin/launchctl" bootout "gui/$STUB_UID/$STUB_LABEL" --bogus >/dev/null 2>&1 || rc=$?
check "launchctl stub: an extra argument is refused" 64 "$rc"
: > "$STUB_SYSTEMCTL_LOG"; : > "$STUB_LAUNCHCTL_LOG"

echo "== systemd user timer"; export AUTOUPD_PLATFORM=systemd
cad arm --platform systemd
check "arm exits 0" 0 "$rc"
has "the service unit runs the runner" "ExecStart=\"$RUNNER\"" "$W/units/himmel-update-cadence.service"
has "the timer fires hourly at :17" "OnCalendar=*-*-* *:17:00" "$W/units/himmel-update-cadence.timer"
has "the timer catches up after a missed run" "Persistent=true" "$W/units/himmel-update-cadence.timer"
has "the units are reloaded" "--user daemon-reload" "$STUB_SYSTEMCTL_LOG"
has "the timer is enabled and started" "--user enable --now himmel-update-cadence.timer" "$STUB_SYSTEMCTL_LOG"
check "the runner is executable" yes "$([ -x "$RUNNER" ] && echo yes || echo no)"
has "the runner calls the primary checkout's cadence script" "$P/scripts/himmel-update-cadence.sh run" "$RUNNER"
has "the runner bakes in PATH" "PATH=" "$RUNNER"
has "arm asked the test guard first" "himmel-update-cadence-arm" "$STUB_GUARD_LOG"
cad status
has "status says armed" "ARMED" <(printf '%s\n' "$out")
cad arm --platform systemd
check "a second arm is refused" 3 "$rc"
cad arm --platform systemd --force --minute 5
check "arm --force replaces it" 0 "$rc"
has "--minute 5 moves the timer" "OnCalendar=*-*-* *:05:00" "$W/units/himmel-update-cadence.timer"
cad arm --platform systemd --force --dry-run --minute 40
has "--dry-run writes nothing new" "OnCalendar=*-*-* *:05:00" "$W/units/himmel-update-cadence.timer"
cad disarm --dry-run
check "disarm --dry-run exits 0" 0 "$rc"
check "disarm --dry-run removes nothing" yes "$([ -f "$W/units/himmel-update-cadence.timer" ] && echo yes || echo no)"
cad disarm
check "disarm exits 0" 0 "$rc"
check "disarm removes the timer" no "$([ -f "$W/units/himmel-update-cadence.timer" ] && echo yes || echo no)"
check "disarm removes the service" no "$([ -f "$W/units/himmel-update-cadence.service" ] && echo yes || echo no)"
check "disarm removes the runner" no "$([ -f "$RUNNER" ] && echo yes || echo no)"
has "disarm stops the timer" "--user disable --now himmel-update-cadence.timer" "$STUB_SYSTEMCTL_LOG"
cad disarm
check "disarming twice is a no-op" 0 "$rc"
AUTOUPD_PLATFORM=systemd cad status
has "status says not armed after disarm" "not armed" <(printf '%s\n' "$out")
STUB_SYSTEMCTL_FAIL="enable" cad arm --platform systemd
check "a failing systemctl enable exits 4" 4 "$rc"
has "the failure names the command" "enable --now himmel-update-cadence.timer failed" <(printf '%s\n' "$out")
rm -f "$W/units"/* "$RUNNER"

echo "== launchd LaunchAgent"; export AUTOUPD_PLATFORM=launchd
: > "$STUB_LAUNCHCTL_LOG"
cad arm --platform launchd --minute 30
check "arm exits 0" 0 "$rc"
PL="$W/agents/com.himmel.update-cadence.plist"
has "the plist carries the label" "<string>com.himmel.update-cadence</string>" "$PL"
has "the plist runs the runner" "<string>$RUNNER</string>" "$PL"
has "the plist fires hourly at :30" "<integer>30</integer>" "$PL"
has "launchctl bootstraps it into the user domain" "bootstrap gui/$(id -u) $PL" "$STUB_LAUNCHCTL_LOG"
if command -v xmllint >/dev/null 2>&1; then
    if xmllint --noout "$PL" 2>/dev/null; then pass "the plist is well-formed XML"; else fail "the plist is not well-formed XML"; fi
fi
cad arm --platform launchd
check "a second arm is refused" 3 "$rc"
cad disarm --dry-run
cad disarm
rm -f "$PL"
AUTOUPD_PLATFORM=launchd cad disarm
check "disarm on nothing is a no-op" 0 "$rc"
cad arm --platform launchd
AUTOUPD_PLATFORM=launchd cad disarm
check "disarm exits 0" 0 "$rc"
check "disarm removes the plist" no "$([ -f "$PL" ] && echo yes || echo no)"
has "disarm boots the agent out" "bootout gui/$(id -u)/com.himmel.update-cadence" "$STUB_LAUNCHCTL_LOG"
AUTOUPD_RUNNER_DIR="$W/a&b" cad arm --platform launchd
has "an ampersand in the runner path is XML-escaped" "a&amp;b" "$PL"
AUTOUPD_PLATFORM=launchd cad disarm
rm -f "$PL"

echo "== cron (WSL, or where systemd is absent)"; export AUTOUPD_PLATFORM=cron
printf '0 3 * * * keepme\n' > "$FAKE_CRON"
cad arm --platform cron
check "arm exits 0" 0 "$rc"
check "one HIMMEL-Update crontab line" 1 "$(grep -c '# HIMMEL-Update' "$FAKE_CRON")"
has "the line fires at :17 every hour" "17 * * * * \"$RUNNER\" # HIMMEL-Update" "$FAKE_CRON"
has "an unrelated crontab line survives arm" "0 3 * * * keepme" "$FAKE_CRON"
cad arm --platform cron
check "a second arm is refused" 3 "$rc"
cad arm --platform cron --force --minute 45
check "arm --force replaces the line" 0 "$rc"
check "still one HIMMEL-Update line" 1 "$(grep -c '# HIMMEL-Update' "$FAKE_CRON")"
has "the line moved to :45" "45 * * * * " "$FAKE_CRON"
AUTOUPD_PLATFORM=cron cad status
has "status says armed" "ARMED      HIMMEL-Update (cron)" <(printf '%s\n' "$out")
cat > "$W/switch-locale" <<'SH'
x=$(LC_ALL=C true)
SH
if env LC_ALL=xx_NONE bash "$W/switch-locale" 2>&1 | grep 'switch-locale: .*setlocale' >/dev/null; then
    rc=0; out="$(env LC_ALL=xx_NONE bash "$CAD" status --platform cron 2>&1)" || rc=$?
    check "status with an unknown locale exits 0" 0 "$rc"
    check "the status read never switches the locale of bash itself" 0 \
        "$(printf '%s\n' "$out" | grep -c 'himmel-update-cadence.sh: .*setlocale')"
else
    echo "SKIP locale switch: this bash does not report it"
fi
if [ "$(uname -s)" = Darwin ]; then
    for ((attempt = 1; attempt <= 64; attempt++)); do
        rc=0; out="$(env -u LC_ALL -u LANG bash "$CAD" status --platform cron 2>&1)" || rc=$?
        if [ "$rc" -ne 0 ]; then
            fail "repeated cron status read $attempt exited $rc: $out"
            break
        fi
    done
    [ "$attempt" -le 64 ] || pass "64 repeated cron status reads succeed on macOS"
fi
printf '5 * * * * again # HIMMEL-Update\n' >> "$FAKE_CRON"
AUTOUPD_PLATFORM=cron cad status
has "status flags a doubled entry" "[DUPLICATE: 2 cron entries]" <(printf '%s\n' "$out")
printf '# 6 * * * * old # HIMMEL-Update\n' >> "$FAKE_CRON"
AUTOUPD_PLATFORM=cron cad status
has "status does not count a commented-out copy" "[DUPLICATE: 2 cron entries]" <(printf '%s\n' "$out")
cp "$FAKE_CRON" "$W/cron.keep"
printf '# 6 * * * * old # HIMMEL-Update\n' > "$FAKE_CRON"
AUTOUPD_PLATFORM=cron cad status
has "a commented-out line alone is not armed" "not armed" <(printf '%s\n' "$out")
AUTOUPD_PLATFORM=cron cad disarm
lacks "disarm removes a commented-out line left alone" "HIMMEL-Update" "$FAKE_CRON"
cp "$W/cron.keep" "$FAKE_CRON"
AUTOUPD_PLATFORM=cron cad disarm
check "disarm exits 0" 0 "$rc"
lacks "disarm removes the line" "HIMMEL-Update" "$FAKE_CRON"
has "an unrelated crontab line survives disarm" "0 3 * * * keepme" "$FAKE_CRON"

echo "== platform choice and arguments"; unset AUTOUPD_PLATFORM
cad arm --platform bogus
check "an unknown platform exits 2" 2 "$rc"
cad arm --platform cron --minute 60
check "minute 60 exits 1" 1 "$rc"
cad arm --platform cron --minute x
check "a non-numeric minute exits 1" 1 "$rc"
cad arm --nope
check "an unknown option exits 1" 1 "$rc"
check "no sub-command exits 1" 1 "$(bash "$CAD" >/dev/null 2>&1; echo $?)"
case "$(uname -s)" in
    Darwin) cad status; has "macOS picks launchd" "(launchd)" <(printf '%s\n' "$out") ;;
    Linux)
        printf 'Linux version 5.15.153.1-microsoft-standard-WSL2\n' > "$W/proc-wsl"
        printf 'Linux version 6.8.0-generic\n' > "$W/proc-plain"
        AUTOUPD_PROC_VERSION="$W/proc-wsl" cad status
        has "WSL picks cron" "(cron)" <(printf '%s\n' "$out")
        AUTOUPD_PROC_VERSION="$W/proc-plain" cad status
        has "Linux with systemctl picks the systemd user timer" "(systemd)" <(printf '%s\n' "$out")
        AUTOUPD_PROC_VERSION="$W/proc-plain" AUTOUPD_SYSTEMCTL="$W/bin/no-such-systemctl" cad status
        has "Linux without systemctl falls back to cron" "(cron)" <(printf '%s\n' "$out") ;;
esac

echo "== status and disarm honour --platform"
rm -f "$FAKE_CRON"
cad arm --platform cron
check "arm on cron exits 0" 0 "$rc"
cad status --platform cron
has "status --platform cron sees the cron entry" "ARMED      HIMMEL-Update (cron)" <(printf '%s\n' "$out")
cad disarm --platform cron --dry-run
has "disarm --platform cron --dry-run names cron" "would disarm the cron schedule" <(printf '%s\n' "$out")
cad disarm --platform cron
check "disarm --platform cron exits 0" 0 "$rc"
lacks "disarm --platform cron removes the line" "HIMMEL-Update" "$FAKE_CRON"
cad status --platform
check "status --platform without a value exits 1" 1 "$rc"
cad disarm --nope
check "disarm with an unknown option exits 1" 1 "$rc"

echo "== a failed arm leaves nothing armed"
rm -f "$W/units"/* "$RUNNER"
STUB_SYSTEMCTL_FAIL="enable" cad arm --platform systemd
check "systemd: a failed enable exits 4" 4 "$rc"
check "systemd: no timer unit is left" no "$([ -f "$W/units/himmel-update-cadence.timer" ] && echo yes || echo no)"
check "systemd: no service unit is left" no "$([ -f "$W/units/himmel-update-cadence.service" ] && echo yes || echo no)"
check "systemd: no runner is left" no "$([ -f "$RUNNER" ] && echo yes || echo no)"
cad status --platform systemd
has "systemd: status says not armed" "not armed" <(printf '%s\n' "$out")
cad arm --platform systemd
check "systemd: a retry needs no --force" 0 "$rc"
cad disarm --platform systemd
rm -f "$PL"
STUB_LAUNCHCTL_FAIL="bootstrap print" cad arm --platform launchd
check "launchd: a failed bootstrap exits 4" 4 "$rc"
check "launchd: no plist is left" no "$([ -f "$PL" ] && echo yes || echo no)"
check "launchd: no runner is left" no "$([ -f "$RUNNER" ] && echo yes || echo no)"
cad arm --platform launchd
STUB_LAUNCHCTL_FAIL="bootout bootstrap" cad arm --platform launchd --force --minute 5
check "launchd: a failed forced re-arm exits 4" 4 "$rc"
has "launchd: it says the earlier agent is still armed" "still loaded" <(printf '%s\n' "$out")
check "launchd: the plist of the still-loaded agent is kept" yes "$([ -f "$PL" ] && echo yes || echo no)"
check "launchd: the runner of the still-loaded agent is kept" yes "$([ -f "$RUNNER" ] && echo yes || echo no)"
cad disarm --platform launchd
check "launchd: disarm still reaches the kept agent" 0 "$rc"
check "launchd: and removes the plist" no "$([ -f "$PL" ] && echo yes || echo no)"
echo "== an enabled-but-not-started timer is rolled back"
: > "$STUB_SYSTEMCTL_LOG"
STUB_SYSTEMCTL_FAIL="restart" cad arm --platform systemd
check "systemd: a failed restart exits 4" 4 "$rc"
has "systemd: the timer is disabled again" "--user disable --now himmel-update-cadence.timer" "$STUB_SYSTEMCTL_LOG"
check "systemd: no timer unit is left after a failed restart" no "$([ -f "$W/units/himmel-update-cadence.timer" ] && echo yes || echo no)"
: > "$STUB_SYSTEMCTL_LOG"
STUB_SYSTEMCTL_FAIL="enable" cad arm --platform systemd
has "systemd: a failed enable also disables whatever got linked" "--user disable --now himmel-update-cadence.timer" "$STUB_SYSTEMCTL_LOG"
cad arm --platform systemd
: > "$STUB_SYSTEMCTL_LOG"
cad arm --platform systemd --force --minute 40
has "systemd: a forced re-arm restarts the timer so the new minute takes effect" "--user restart himmel-update-cadence.timer" "$STUB_SYSTEMCTL_LOG"
cad disarm --platform systemd
echo "== a failed cron re-arm keeps the working schedule and its runner"
rm -f "$FAKE_CRON"
cad arm --platform cron
STUB_CRON_WRITE_FAIL=1 cad arm --platform cron --force --minute 40
check "cron: a failed forced re-arm exits non-zero" yes "$([ "$rc" -ne 0 ] && echo yes || echo no)"
check "cron: the runner the old line points at is kept" yes "$([ -f "$RUNNER" ] && echo yes || echo no)"
has "cron: the old line is still there" "17 * * * * " "$FAKE_CRON"
STUB_CRON_READ_FAIL=1 cad arm --platform cron --force
check "cron: arm with an unreadable crontab exits 1" 1 "$rc"
STUB_CRON_READ_FAIL=1 cad status --platform cron
check "cron: status with an unreadable crontab exits 1" 1 "$rc"
cad disarm --platform cron
echo "== an explicit bad platform fails everywhere"
cad arm --platform cron
for sub in status disarm "arm --force"; do
    # shellcheck disable=SC2086
    cad $sub --platform crno
    check "$sub --platform crno exits 2" 2 "$rc"
done
has "the cron line survives a mistyped disarm" "HIMMEL-Update" "$FAKE_CRON"
AUTOUPD_PLATFORM=crno cad disarm
check "an invalid AUTOUPD_PLATFORM makes disarm exit 2" 2 "$rc"
cad disarm --platform cron

echo "== a failed disarm says so"
cad arm --platform systemd
STUB_SYSTEMCTL_FAIL="disable" cad disarm --platform systemd
check "systemd: a failed disable exits 4" 4 "$rc"
has "systemd: the failure says the timer is still armed" "still armed" <(printf '%s\n' "$out")
lacks "systemd: no disarmed message" "disarmed (" <(printf '%s\n' "$out")
check "systemd: the timer unit is kept" yes "$([ -f "$W/units/himmel-update-cadence.timer" ] && echo yes || echo no)"
cad disarm --platform systemd
check "systemd: the retry disarms" 0 "$rc"
cad arm --platform launchd
STUB_LAUNCHCTL_FAIL="bootout" cad disarm --platform launchd
check "launchd: a failed bootout of a loaded agent exits 4" 4 "$rc"
check "launchd: the plist is kept" yes "$([ -f "$PL" ] && echo yes || echo no)"
STUB_LAUNCHCTL_FAIL="bootout print" cad disarm --platform launchd
check "launchd: bootout failing on an agent that is not loaded still disarms" 0 "$rc"
check "launchd: the plist is gone" no "$([ -f "$PL" ] && echo yes || echo no)"
cad arm --platform cron
STUB_CRON_READ_FAIL=1 cad disarm --platform cron
check "cron: an unreadable crontab makes disarm exit 1" 1 "$rc"
has "cron: the failure names the crontab" "cannot read the crontab" <(printf '%s\n' "$out")
has "cron: the entry is left alone" "HIMMEL-Update" "$FAKE_CRON"
cad disarm --platform cron
rm -f "$RUNNER"

echo "== two schedulers share one runner"
runner_there() { [ -x "$RUNNER" ] && echo yes || echo no; }
cad arm --platform systemd
cad arm --platform cron
cad disarm --platform cron
check "disarming cron exits 0" 0 "$rc"
check "disarming cron keeps the runner the systemd timer still uses" yes "$(runner_there)"
cad disarm --platform systemd
check "disarming the last scheduler removes the runner" no "$(runner_there)"
cad arm --platform cron
cad arm --platform systemd
cad disarm --platform systemd
check "disarming systemd keeps the runner the cron line still uses" yes "$(runner_there)"
cad disarm --platform cron
check "disarming the cron line, the last one, removes the runner" no "$(runner_there)"
cad arm --platform systemd
STUB_CRON_WRITE_FAIL=1 cad arm --platform cron
check "a failed cron arm exits 4" 4 "$rc"
check "a failed arm keeps the runner another scheduler uses" yes "$(runner_there)"
cad disarm --platform systemd
rm -f "$RUNNER"

echo "== test guard"
: > "$STUB_SYSTEMCTL_LOG"
STUB_GUARD_RC=77 cad arm --platform systemd
check "a refusing guard exits 77" 77 "$rc"
check "a refused arm writes no unit" no "$([ -f "$W/units/himmel-update-cadence.timer" ] && echo yes || echo no)"
check "a refused arm calls no systemctl" "" "$(cat "$STUB_SYSTEMCTL_LOG")"

echo "== run"
: > "$STUB_UPD_LOG"; : > "$STUB_ALERT_LOG"
cad run
check "run exits 0" 0 "$rc"
check "run calls the primary checkout's updater with --rebuild-stale" "$P|--rebuild-stale --no-color" "$(cat "$STUB_UPD_LOG")"
has "run records the result" "rc=0" "$STATE/last"
has "run keeps the updater's output" "stub update output" "$STATE/last-run.log"
has "a clean run clears the alert" "clear himmel-update" "$STUB_ALERT_LOG"
lacks "a clean run raises no alert" "fail himmel-update" "$STUB_ALERT_LOG"
: > "$STUB_UPD_LOG"
rc=0; bash "$WT/scripts/himmel-update-cadence.sh" run >/dev/null 2>&1 || rc=$?
check "run from a worktree exits 0" 0 "$rc"
check "run from a worktree still updates the primary checkout" "$P|--rebuild-stale --no-color" "$(cat "$STUB_UPD_LOG")"
: > "$STUB_ALERT_LOG"
STUB_UPD_RC=3 cad run
check "a failing updater makes run exit 1" 1 "$rc"
has "the failure is recorded" "rc=3" "$STATE/last"
has "the failure raises an alert naming the log" "fail himmel-update himmel-update.sh --rebuild-stale exited 3 $STATE/last-run.log" "$STUB_ALERT_LOG"

echo "== a second run while one is running"
: > "$STUB_UPD_LOG"
GATE="$W/gate"; rm -f "$GATE"
STUB_GATE="$GATE" bash "$CAD" run >/dev/null 2>&1 &
first=$!
i=0; while [ ! -s "$STUB_UPD_LOG" ] && [ "$i" -lt 100 ]; do sleep 0.05; i=$((i + 1)); done
cad run
check "the overlapping run exits 0" 0 "$rc"
touch "$GATE"; wait "$first"
check "only one updater ran" 1 "$(grep -c . "$STUB_UPD_LOG")"

echo "== status prints the run log lines the health probe reads"
STUB_UPD_RC=3 cad run
AUTOUPD_PLATFORM=cron cad status
has "status names the run log and its last write" "run log    $STATE/last-run.log (last write: $(date -r "$STATE/last" '+%Y-%m-%d %H:%M'))" <(printf '%s\n' "$out")
has "status carries the run's exit code" "last line: [exit rc=3]" <(printf '%s\n' "$out")

echo
if [ "$FAILED" -eq 0 ]; then echo "ALL PASS"; exit 0; fi
echo "$FAILED FAILED"; exit 1
