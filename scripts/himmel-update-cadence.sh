#!/usr/bin/env bash
# himmel-update-cadence.sh — hourly himmel-update.sh --rebuild-stale: rebuild and restart the built parts a moved checkout left behind.
# Usage: himmel-update-cadence.sh run | arm [--minute M] [--platform systemd|launchd|cron] [--force] [--dry-run] | status [--platform P] | disarm [--platform P] [--dry-run]
# standalone-cli: operator — armed/disarmed by the operator via its arm/disarm subcommands; offered by the install wizard
set -uo pipefail

TASK_NAME="HIMMEL-Update"
UNIT_NAME="himmel-update-cadence"
LAUNCHD_LABEL="com.himmel.update-cadence"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE_DIR="${HIMMEL_UPDATE_CADENCE_STATE_DIR:-${HOME:-}/.himmel/state/himmel-update-cadence}"
RUNNER_DIR="${AUTOUPD_RUNNER_DIR:-$STATE_DIR}"
RUNNER="$RUNNER_DIR/$UNIT_NAME-runner.sh"
CRONTAB_BIN="${AUTOUPD_CRONTAB:-crontab}"
SYSTEMCTL_BIN="${AUTOUPD_SYSTEMCTL:-systemctl}"
LAUNCHCTL_BIN="${AUTOUPD_LAUNCHCTL:-launchctl}"
SYSTEMD_DIR="${AUTOUPD_SYSTEMD_DIR:-${HIMMELCTL_SYSTEMD_USER_UNIT_DIR:-${HOME:-}/.config/systemd/user}}"
LAUNCHAGENT_DIR="${AUTOUPD_LAUNCHAGENT_DIR:-${HOME:-}/Library/LaunchAgents}"
PLIST="$LAUNCHAGENT_DIR/$LAUNCHD_LABEL.plist"
# shellcheck source=lib/crontab-locked-rmw.sh
. "$SCRIPT_DIR/lib/crontab-locked-rmw.sh"

auto_update_enabled() { return 0; }

resolve_primary() {
    local common
    common="$(git -C "$SCRIPT_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1
    [ -n "$common" ] || return 1
    (cd "$(dirname "$common")" 2>/dev/null && pwd)
}

pick_platform() {
    case "${AUTOUPD_PLATFORM:-}" in
        systemd|launchd|cron) echo "$AUTOUPD_PLATFORM"; return 0 ;;
        '') ;;
        *) return 1 ;;
    esac
    case "$(uname -s 2>/dev/null)" in
        Darwin) echo launchd ;;
        Linux)
            if grep -qi microsoft "${AUTOUPD_PROC_VERSION:-/proc/version}" 2>/dev/null; then echo cron
            elif command -v "$SYSTEMCTL_BIN" >/dev/null 2>&1; then echo systemd
            else echo cron; fi ;;
        *) return 1 ;;
    esac
}

cmd_run() (
    local root out rc=0 lock_rc
    root="$(resolve_primary)" || { echo "himmel-update-cadence: cannot resolve the primary checkout" >&2; return 2; }
    mkdir -p "$STATE_DIR" || return 2
    exec 9>"$STATE_DIR/.run-lock" || return 2
    if command -v flock >/dev/null 2>&1; then
        # prim-ok: a non-blocking try-lock held on fd 9 for the rest of cmd_run; with_lock blocks and wraps one command
        flock -n 9; lock_rc=$?
    else
        perl -MFcntl=LOCK_EX,LOCK_NB -e '
            open(my $lock, ">&=9") or exit 2;
            flock($lock, LOCK_EX | LOCK_NB) or exit(($!{EWOULDBLOCK} || $!{EAGAIN}) ? 1 : 2);
        '; lock_rc=$?
    fi
    [ "$lock_rc" -eq 1 ] && return 0
    [ "$lock_rc" -eq 0 ] || { echo "himmel-update-cadence: cannot acquire the run lock" >&2; return 2; }
    auto_update_enabled || { echo "himmel-update-cadence: automatic updates are off"; return 0; }
    out="$STATE_DIR/last-run.log"
    (cd "$root" && bash "$root/scripts/himmel-update.sh" --rebuild-stale --no-color </dev/null 9>&-) > "$out" 2>&1 || rc=$?
    printf '%s rc=%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$rc" > "$STATE_DIR/last"
    if [ "$rc" -ne 0 ]; then
        bash "$root/scripts/luna/cadence-alert.sh" fail himmel-update "himmel-update.sh --rebuild-stale exited $rc" "$out" \
            "a component's rebuild or restart failed, or the update script stopped" "read $out, then run bash scripts/himmel-update.sh --rebuild-stale by hand"
        return 1
    fi
    bash "$root/scripts/luna/cadence-alert.sh" clear himmel-update
    return 0
)

cron_read() {
    local err
    CRON_TAB=""
    command -v "$CRONTAB_BIN" >/dev/null 2>&1 || return 0
    # Set the child's locale without changing Bash's locale in the forked shell.
    if CRON_TAB="$(env LC_ALL=C "$CRONTAB_BIN" -l 2>&1)"; then return 0; fi
    err="$CRON_TAB"; CRON_TAB=""
    case "$err" in
        *"no crontab"*) return 0 ;;
        *) echo "ERR himmel-update-cadence: cannot read the crontab: $err" >&2; return 1 ;;
    esac
}
cron_entry() { printf '%s\n' "$CRON_TAB" | grep -F "# $TASK_NAME" | grep -v '^[[:space:]]*#' || true; }
cron_arm_edit() {
    { printf '%s\n' "$CRON_TAB" | { grep -vF "# $TASK_NAME" || true; } | sed '/^$/d'; printf '%s\n' "$entry"; }
}
cron_disarm_edit() { { printf '%s\n' "$CRON_TAB" | grep -vF "# $TASK_NAME" || true; }; }

armed_cron() { [ -n "$(cron_entry)" ]; }
load_state() { [ "$1" != cron ] || cron_read; }
check_platform_arg() {
    case "${AUTOUPD_PLATFORM:-}" in
        ''|systemd|launchd|cron) return 0 ;;
        *) echo "ERR himmel-update-cadence: unknown platform '$AUTOUPD_PLATFORM' (systemd, launchd or cron)" >&2; return 2 ;;
    esac
}
armed_systemd() { [ -f "$SYSTEMD_DIR/$UNIT_NAME.timer" ]; }
armed_launchd() { [ -f "$PLIST" ]; }

xml_escape() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }

arm_systemd() {
    local minute="$1" exec_path="${RUNNER//%/%%}"
    mkdir -p "$SYSTEMD_DIR" || return 4
    {
        printf '[Unit]\nDescription=Himmel auto-update: rebuild stale components\n\n'
        printf '[Service]\nType=oneshot\nExecStart="%s"\n' "$exec_path"
    } > "$SYSTEMD_DIR/$UNIT_NAME.service" || return 4
    {
        printf '[Unit]\nDescription=Himmel auto-update, hourly\n\n'
        printf '[Timer]\nOnCalendar=*-*-* *:%02d:00\nPersistent=true\nRandomizedDelaySec=120\nUnit=%s.service\n\n' "$((10#$minute))" "$UNIT_NAME"
        printf '[Install]\nWantedBy=timers.target\n'
    } > "$SYSTEMD_DIR/$UNIT_NAME.timer" || return 4
    "$SYSTEMCTL_BIN" --user daemon-reload || { echo "ERR himmel-update-cadence: systemctl --user daemon-reload failed" >&2; rollback_systemd; return 4; } # t13b-ok: reloads the user's own opt-in auto-update units, the cadence's whole purpose
    "$SYSTEMCTL_BIN" --user enable --now "$UNIT_NAME.timer" || { echo "ERR himmel-update-cadence: systemctl --user enable --now $UNIT_NAME.timer failed" >&2; rollback_systemd; return 4; } # t13b-ok: arms the user's own opt-in auto-update timer, the cadence's whole purpose
    "$SYSTEMCTL_BIN" --user restart "$UNIT_NAME.timer" || { echo "ERR himmel-update-cadence: systemctl --user restart $UNIT_NAME.timer failed" >&2; rollback_systemd; return 4; }
}
remove_systemd_units() { rm -f "$SYSTEMD_DIR/$UNIT_NAME.timer" "$SYSTEMD_DIR/$UNIT_NAME.service"; }
rollback_systemd() {
    "$SYSTEMCTL_BIN" --user disable --now "$UNIT_NAME.timer" >/dev/null 2>&1 || true
    remove_systemd_units
    "$SYSTEMCTL_BIN" --user daemon-reload >/dev/null 2>&1 || true # t13b-ok: reloads the user's units after rolling back a failed opt-in arm
}
rollback_launchd() {
    local target
    target="gui/$(id -u)/$LAUNCHD_LABEL"
    "$LAUNCHCTL_BIN" bootout "$target" >/dev/null 2>&1 || true
    if "$LAUNCHCTL_BIN" print "$target" >/dev/null 2>&1; then
        echo "ERR himmel-update-cadence: an earlier agent is still loaded and is left armed; run disarm to remove it" >&2
        return 0
    fi
    rm -f "$PLIST"
}

arm_launchd() {
    local minute="$1" uid
    uid="$(id -u)"
    mkdir -p "$LAUNCHAGENT_DIR" "$RUNNER_DIR" || return 4
    {
        printf '<?xml version="1.0" encoding="UTF-8"?>\n'
        printf '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
        printf '<plist version="1.0">\n<dict>\n'
        printf '  <key>Label</key>\n  <string>%s</string>\n' "$LAUNCHD_LABEL"
        printf '  <key>ProgramArguments</key>\n  <array>\n    <string>%s</string>\n  </array>\n' "$(xml_escape "$RUNNER")"
        printf '  <key>StartCalendarInterval</key>\n  <dict>\n    <key>Minute</key>\n    <integer>%d</integer>\n  </dict>\n' "$((10#$minute))"
        printf '  <key>StandardOutPath</key>\n  <string>%s</string>\n' "$(xml_escape "$RUNNER_DIR/launchd.out")"
        printf '  <key>StandardErrorPath</key>\n  <string>%s</string>\n' "$(xml_escape "$RUNNER_DIR/launchd.err")"
        printf '</dict>\n</plist>\n'
    } > "$PLIST" || return 4
    "$LAUNCHCTL_BIN" bootout "gui/$uid/$LAUNCHD_LABEL" >/dev/null 2>&1 || true
    "$LAUNCHCTL_BIN" bootstrap "gui/$uid" "$PLIST" || { echo "ERR himmel-update-cadence: launchctl bootstrap gui/$uid $PLIST failed" >&2; rollback_launchd; return 4; } # t13b-ok: loads the user's own opt-in auto-update LaunchAgent, the cadence's whole purpose
}

arm_cron() {
    local minute="$1" entry
    command -v "$CRONTAB_BIN" >/dev/null 2>&1 || { echo "ERR himmel-update-cadence: '$CRONTAB_BIN' not on PATH" >&2; return 2; }
    entry="$((10#$minute)) * * * * \"${RUNNER//%/\\%}\" # $TASK_NAME"
    crontab_locked_rmw "$CRONTAB_BIN" cron_arm_edit
}

disarm_systemd() {
    "$SYSTEMCTL_BIN" --user disable --now "$UNIT_NAME.timer" >/dev/null 2>&1 || { echo "ERR himmel-update-cadence: systemctl --user disable --now $UNIT_NAME.timer failed — the timer is still armed" >&2; return 4; }
    remove_systemd_units || { echo "ERR himmel-update-cadence: cannot remove the units under $SYSTEMD_DIR — still armed" >&2; return 4; }
    "$SYSTEMCTL_BIN" --user daemon-reload >/dev/null 2>&1 || true # t13b-ok: reloads the user's units after removing the opt-in auto-update timer
}
disarm_launchd() {
    local target
    target="gui/$(id -u)/$LAUNCHD_LABEL"
    if ! "$LAUNCHCTL_BIN" bootout "$target" >/dev/null 2>&1 && "$LAUNCHCTL_BIN" print "$target" >/dev/null 2>&1; then
        echo "ERR himmel-update-cadence: launchctl bootout $target failed — the agent is still loaded" >&2
        return 4
    fi
    rm -f "$PLIST" || { echo "ERR himmel-update-cadence: cannot remove $PLIST — still armed" >&2; return 4; }
}
disarm_cron() { crontab_locked_rmw "$CRONTAB_BIN" cron_disarm_edit; }

write_runner() {
    local root="$1" bash_bin new="$RUNNER.new.$$"
    bash_bin="$(command -v bash)"
    mkdir -p "$RUNNER_DIR" || return 4
    # shellcheck disable=SC2016  # the runner's own $log must stay literal
    {
        printf '#!/usr/bin/env bash\n'
        printf 'PATH=%q\nexport PATH\n' "$PATH"
        printf 'log=%q\n' "$RUNNER_DIR/runner.log"
        printf '[ -f "$log" ] && mv -f "$log" "$log.prev"\n'
        printf '%q %q run >> "$log" 2>&1\n' "$bash_bin" "$root/scripts/himmel-update-cadence.sh"
        printf '_rc=$?\necho "[exit rc=$_rc]" >> "$log"\nexit "$_rc"\n'
    } > "$new" || { rm -f "$new"; return 4; }
    { chmod +x "$new" && mv -f "$new" "$RUNNER"; } || { rm -f "$new"; return 4; }
}

runner_shared() {
    local p="$1"
    [ "$p" = systemd ] || ! armed_systemd || return 0
    [ "$p" = launchd ] || ! armed_launchd || return 0
    if [ "$p" != cron ]; then cron_read || return 0; ! armed_cron || return 0; fi
    return 1
}
drop_runner() { runner_shared "$1" || rm -f "$RUNNER"; }

cmd_arm() {
    local minute=17 force=0 dry=0 platform root guard_rc=0 tool rc=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --minute) [ $# -ge 2 ] || { echo "ERR himmel-update-cadence: --minute needs a value" >&2; return 1; }
                      minute="$2"; shift 2 ;;
            --platform) [ $# -ge 2 ] || { echo "ERR himmel-update-cadence: --platform needs a value" >&2; return 1; }
                        AUTOUPD_PLATFORM="$2"; shift 2 ;;
            --force) force=1; shift ;;
            --dry-run) dry=1; shift ;;
            *) echo "ERR himmel-update-cadence: unknown arg: $1" >&2; return 1 ;;
        esac
    done
    [[ "$minute" =~ ^[0-9]{1,2}$ ]] && [ "$((10#$minute))" -le 59 ] || { echo "ERR himmel-update-cadence: --minute must be 0-59, got: $minute" >&2; return 1; }
    check_platform_arg || return 2
    platform="$(pick_platform)" || { echo "ERR himmel-update-cadence: no supported scheduler here (systemd user timer, launchd or cron; --platform picks one)" >&2; return 2; }
    root="$(resolve_primary)" || { echo "ERR himmel-update-cadence: cannot resolve the primary checkout" >&2; return 2; }
    load_state "$platform" || return 1
    if armed_"$platform" && [ "$force" -eq 0 ]; then
        echo "ERR himmel-update-cadence: already armed ($platform): use --force to replace" >&2
        return 3
    fi
    if [ "$dry" -eq 1 ]; then
        echo "DRY himmel-update-cadence: would arm hourly at :$(printf '%02d' "$((10#$minute))") through $platform, runner $RUNNER"
        return 0
    fi
    case "$platform" in systemd) tool="$SYSTEMCTL_BIN" ;; launchd) tool="$LAUNCHCTL_BIN" ;; *) tool="$CRONTAB_BIN" ;; esac
    bash "$SCRIPT_DIR/lib/test-run-guard" check --tool "$tool" himmel-update-cadence-arm "$RUNNER_DIR" || guard_rc=$?
    [ "$guard_rc" -ne 77 ] || return 77
    write_runner "$root" || { echo "ERR himmel-update-cadence: cannot write the runner $RUNNER" >&2; return 4; }
    "arm_$platform" "$minute" || rc=$?
    [ "$rc" -eq 0 ] || { armed_"$platform" || drop_runner "$platform"; return "$rc"; }
    echo "himmel-update-cadence ARMED ($platform): hourly at :$(printf '%02d' "$((10#$minute))") — $RUNNER (status: bash scripts/himmel-update-cadence.sh status)"
}

cmd_status() {
    local platform
    while [ $# -gt 0 ]; do
        case "$1" in
            --platform) [ $# -ge 2 ] || { echo "ERR himmel-update-cadence: --platform needs a value" >&2; return 1; }
                        AUTOUPD_PLATFORM="$2"; shift 2 ;;
            *) echo "ERR himmel-update-cadence: unknown arg: $1" >&2; return 1 ;;
        esac
    done
    check_platform_arg || return 2
    platform="$(pick_platform)" || { echo "not armed  $TASK_NAME (no supported scheduler here)"; return 0; }
    load_state "$platform" || return 1
    if armed_"$platform"; then
        local dup="" n=0
        [ "$platform" != cron ] || n=$(cron_entry | grep -c .)
        [ "$n" -le 1 ] || dup=" [DUPLICATE: $n cron entries]"
        echo "ARMED      $TASK_NAME ($platform)$dup"
        if [ "$platform" = systemd ]; then
            echo "  timer      enabled: $("$SYSTEMCTL_BIN" --user is-enabled "$UNIT_NAME.timer" 2>/dev/null || echo unknown), active: $("$SYSTEMCTL_BIN" --user is-active "$UNIT_NAME.timer" 2>/dev/null || echo unknown)"
        fi
    else
        echo "not armed  $TASK_NAME ($platform)"
    fi
    if [ -f "$STATE_DIR/last" ]; then
        echo "  run log    $STATE_DIR/last-run.log (last write: $(date -r "$STATE_DIR/last" '+%Y-%m-%d %H:%M'))"
        echo "             last line: [exit $(sed -n 's/.* \(rc=[0-9]*\)$/\1/p' "$STATE_DIR/last")]"
    else
        echo "  last run   none recorded"
    fi
    return 0
}

cmd_disarm() {
    local platform dry=0 guard_rc=0 tool
    while [ $# -gt 0 ]; do
        case "$1" in
            --dry-run) dry=1; shift ;;
            --platform) [ $# -ge 2 ] || { echo "ERR himmel-update-cadence: --platform needs a value" >&2; return 1; }
                        AUTOUPD_PLATFORM="$2"; shift 2 ;;
            *) echo "ERR himmel-update-cadence: unknown arg: $1" >&2; return 1 ;;
        esac
    done
    check_platform_arg || return 2
    platform="$(pick_platform)" || { echo "himmel-update-cadence: no supported scheduler here — nothing to disarm"; return 0; }
    load_state "$platform" || return 1
    if ! armed_"$platform" && ! { [ "$platform" = cron ] && grep -qF "# $TASK_NAME" <<<"$CRON_TAB"; }; then echo "himmel-update-cadence: nothing armed — disarm is a no-op"; return 0; fi
    if [ "$dry" -eq 1 ]; then echo "DRY himmel-update-cadence: would disarm the $platform schedule"; return 0; fi
    case "$platform" in systemd) tool="$SYSTEMCTL_BIN" ;; launchd) tool="$LAUNCHCTL_BIN" ;; *) tool="$CRONTAB_BIN" ;; esac
    bash "$SCRIPT_DIR/lib/test-run-guard" check --tool "$tool" himmel-update-cadence-disarm "$RUNNER_DIR" || guard_rc=$?
    [ "$guard_rc" -ne 77 ] || return 77
    "disarm_$platform" || return $?
    drop_runner "$platform"
    echo "himmel-update-cadence: disarmed ($platform)"
}

sub="${1:-}"; [ $# -gt 0 ] && shift
case "$sub" in
    run) cmd_run ;;
    arm) cmd_arm "$@" ;;
    status) cmd_status "$@" ;;
    disarm) cmd_disarm "$@" ;;
    *) echo "Usage: himmel-update-cadence.sh <run|arm|status|disarm>" >&2; exit 1 ;;
esac
