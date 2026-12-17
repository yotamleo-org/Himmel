#!/usr/bin/env bash
# transcript-archive-cadence.sh - the daily session-history copy, opt-in. Usage: run --dest <dir> [--source <dir>] [--older-than <days>] [--budget-seconds <n>] | arm --dest <dir> [--older-than <days>] [--budget-seconds <n>] [--time HH:MM] [--force] [--dry-run] | status | disarm [--dry-run]
# OFF until `arm`. `run` calls transcript-archive.sh, which only copies: nothing in the source is deleted or moved and no harness setting is read or written. It writes one status line and one job-status file (history-archive) per run; the doctor's C140 reads that file.
# Exit: run passes through transcript-archive.sh (0 done, 1 failed check, 2 refused, 3 budget spent, run again) and exits 1 on its own usage errors. arm: 0 ok, 1 usage, 2 environment, 3 already armed (no --force), 4 crontab or runner write failed, 77 test-run guard. Platform: cron (Linux/macOS).
set -uo pipefail

TASK_NAME="HIMMEL-HistoryArchive"
JOB="history-archive"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOL="$SCRIPT_DIR/transcript-archive.sh"
CRONTAB_BIN="${HISTORY_ARCHIVE_CRONTAB:-crontab}"
RUNNER_DIR="${HISTORY_ARCHIVE_RUNNER_DIR:-${HOME:-}/.claude/transcript-archive-cadence}"
LOG="$RUNNER_DIR/transcript-archive-cadence.log"
STATE_DIR="${HIMMEL_STATE_DIR:-${HOME:-}/.himmel/state}/history-archive"
DEFAULT_DAYS=20

# shellcheck source=../lib/crontab-locked-rmw.sh
. "$SCRIPT_DIR/../lib/crontab-locked-rmw.sh" || exit 2
# shellcheck source=../lib/job-status.sh
. "$SCRIPT_DIR/../lib/job-status.sh" || exit 2

err() { echo "ERR transcript-archive-cadence: $1" >&2; }
is_pos_int() { case "$1" in ''|*[!0-9]*|0*) return 1 ;; esac; }
needs_value() { [ "$1" -ge 2 ] && case "$2" in ''|-*) return 1 ;; esac; }

resolve_primary() {
    local common
    common="$(git -C "$SCRIPT_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1
    [ -n "$common" ] || return 1
    (cd "$(dirname "$common")" 2>/dev/null && pwd)
}

write_config() {
    local days="$1" dest="$2"
    mkdir -p "$STATE_DIR" || return 1
    printf 'older_than=%s\ndest=%s\n' "$days" "$dest" > "$STATE_DIR/config.new" && mv -f "$STATE_DIR/config.new" "$STATE_DIR/config"
}

cmd_run() {
    local dest="" src="" days="$DEFAULT_DAYS" budget="" rc status code="" args
    while [ $# -gt 0 ]; do
        case "$1" in
            --dest|--source|--older-than|--budget-seconds)
                needs_value $# "${2:-}" || { err "$1 needs a value"; return 1; }
                case "$1" in --dest) dest="$2" ;; --source) src="$2" ;; --older-than) days="$2" ;; --budget-seconds) budget="$2" ;; esac
                shift 2 ;;
            *) err "unknown arg: $1"; return 1 ;;
        esac
    done
    [ -n "$dest" ] || { err "run needs --dest"; return 1; }
    is_pos_int "$days" || { err "--older-than needs a whole number of days, 1 or more"; return 1; }
    [ -z "$budget" ] || is_pos_int "$budget" || { err "--budget-seconds needs a whole number, 1 or more"; return 1; }
    args=(--dest "$dest" --older-than "$days")
    [ -z "$src" ] || args+=(--source "$src")
    [ -z "$budget" ] || args+=(--budget-seconds "$budget")
    bash "$TOOL" "${args[@]}"
    rc=$?
    case "$rc" in
        0) status=ok ;;
        3) status=partial ;;
        *) status=failed; code="rc-$rc" ;;
    esac
    job_status_write "$JOB" "$rc" "$status" "$code"
    write_config "$days" "$dest" || err "could not record the copy age under $STATE_DIR"
    echo "transcript-archive-cadence: $status rc=$rc older-than=$days"
    return "$rc"
}

cron_read() {
    local e
    CRON_TAB=""
    command -v "$CRONTAB_BIN" >/dev/null 2>&1 || return 0
    if CRON_TAB="$(LC_ALL=C "$CRONTAB_BIN" -l 2>&1)"; then return 0; fi
    e="$CRON_TAB"; CRON_TAB=""
    case "$e" in
        *"no crontab"*) return 0 ;;
        *) err "cannot read the crontab: $e"; return 1 ;;
    esac
}
cron_entry() { printf '%s\n' "$CRON_TAB" | grep -F "# $TASK_NAME" || true; }

ARM_FORCE=0
ARM_ENTRY=""
arm_edit() {
    [ -z "$(cron_entry)" ] || [ "$ARM_FORCE" -eq 1 ] || return 3
    { printf '%s\n' "$CRON_TAB" | { grep -vF "# $TASK_NAME" || true; } | sed '/^$/d'; printf '%s\n' "$ARM_ENTRY"; }
}
disarm_edit() { { printf '%s\n' "$CRON_TAB" | grep -vF "# $TASK_NAME" || true; }; }

cmd_arm() {
    local time="03:30" dest="" days="$DEFAULT_DAYS" budget="" force=0 dry=0 root runner bash_bin entry guard_rc=0 rc was_armed=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --dest|--older-than|--budget-seconds|--time)
                needs_value $# "${2:-}" || { err "$1 needs a value"; return 1; }
                case "$1" in --dest) dest="$2" ;; --older-than) days="$2" ;; --budget-seconds) budget="$2" ;; --time) time="$2" ;; esac
                shift 2 ;;
            --force) force=1; shift ;;
            --dry-run) dry=1; shift ;;
            *) err "unknown arg: $1"; return 1 ;;
        esac
    done
    [ -n "$dest" ] || { err "arm needs --dest, the folder that holds the copy"; return 1; }
    case "$dest" in /*) ;; *) dest="$PWD/$dest" ;; esac
    case "/$dest/" in */../*) err "--dest must not contain .."; return 1 ;; esac
    is_pos_int "$days" || { err "--older-than needs a whole number of days, 1 or more"; return 1; }
    [ -z "$budget" ] || is_pos_int "$budget" || { err "--budget-seconds needs a whole number, 1 or more"; return 1; }
    [[ "$time" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || { err "--time must be HH:MM, got: $time"; return 1; }
    command -v "$CRONTAB_BIN" >/dev/null 2>&1 || { err "'$CRONTAB_BIN' not on PATH"; return 2; }
    command -v zstd >/dev/null 2>&1 || { err "zstd is missing; install it first"; return 2; }
    root="$(resolve_primary)" || { err "cannot resolve the primary checkout"; return 2; }
    bash_bin="$(command -v bash)"
    cron_read || return 4
    if [ -n "$(cron_entry)" ]; then
        was_armed=1
        if [ "$force" -eq 0 ]; then
            err "already armed: $TASK_NAME (use --force to replace)"
            return 3
        fi
    fi
    runner="$RUNNER_DIR/transcript-archive-cadence.sh"
    entry="${time#*:} ${time%:*} * * * \"${runner//%/\\%}\" # $TASK_NAME"
    ARM_FORCE="$force"; ARM_ENTRY="$entry"
    if [ "$dry" -eq 1 ]; then
        echo "DRY transcript-archive-cadence: would write $runner and install: $entry"
        return 0
    fi
    bash "$SCRIPT_DIR/../lib/test-run-guard" check --tool "$CRONTAB_BIN" transcript-archive-cadence-arm "$RUNNER_DIR" || guard_rc=$?
    [ "$guard_rc" -ne 77 ] || return 77
    mkdir -p "$RUNNER_DIR" || return 4
    # shellcheck disable=SC2016  # the runner's own $log and $rc must stay literal
    {
        printf '#!/usr/bin/env bash\n# transcript-archive-cadence runner - generated by transcript-archive-cadence.sh arm\n'
        printf 'PATH=%q\nexport PATH\n' "$PATH"
        printf 'log=%q\n' "$LOG"
        printf '[ -f "$log" ] && mv -f "$log" "$log.prev"\n'
        printf 'echo "[fired $(date "+%%F %%T")]" >> "$log"\n'
        printf '%q %q run --dest %q --older-than %s' "$bash_bin" "$root/scripts/history/transcript-archive-cadence.sh" "$dest" "$days"
        [ -z "$budget" ] || printf ' --budget-seconds %s' "$budget"
        printf ' >> "$log" 2>&1\n'
        printf 'rc=$?\necho "[exit rc=$rc]" >> "$log"\nexit "$rc"\n'
    } > "$runner.new" || { rm -f "$runner.new"; err "cannot write the runner $runner.new"; return 4; }
    chmod +x "$runner.new" || { rm -f "$runner.new"; err "cannot chmod the runner $runner.new"; return 4; }
    mv -f "$runner.new" "$runner" || { rm -f "$runner.new"; err "cannot install the runner $runner"; return 4; }
    crontab_locked_rmw "$CRONTAB_BIN" arm_edit || {
        rc=$?
        [ "$was_armed" -eq 1 ] || [ "$rc" -eq 3 ] || rm -f "$runner"
        case "$rc" in
            3) err "already armed: $TASK_NAME (use --force to replace)" ;;
            *) err "crontab install failed"; rc=4 ;;
        esac
        return "$rc"
    }
    echo "transcript-archive-cadence ARMED: daily at $time, copying transcripts older than $days days to $dest - $runner"
}

cmd_status() {
    cron_read || return 1
    if [ -n "$(cron_entry)" ]; then echo "ARMED      $TASK_NAME ($(cron_entry | awk '{print $1, $2, $3, $4, $5}'))"
    else echo "not armed  $TASK_NAME"; fi
    if [ -f "$LOG" ]; then
        echo "  run log    $LOG (last write: $(date -r "$LOG" '+%F %H:%M'))"
        echo "             last line: $(tail -n 1 "$LOG")"
    fi
    return 0
}

cmd_disarm() {
    local dry=0 guard_rc=0
    [ "${1:-}" = "--dry-run" ] && dry=1
    cron_read || return 4
    if [ -z "$(cron_entry)" ]; then echo "transcript-archive-cadence: nothing armed - disarm is a no-op"; return 0; fi
    if [ "$dry" -eq 1 ]; then echo "DRY transcript-archive-cadence: would remove the $TASK_NAME crontab entry"; return 0; fi
    bash "$SCRIPT_DIR/../lib/test-run-guard" check --tool "$CRONTAB_BIN" transcript-archive-cadence-disarm "$RUNNER_DIR" || guard_rc=$?
    [ "$guard_rc" -ne 77 ] || return 77
    crontab_locked_rmw "$CRONTAB_BIN" disarm_edit || { err "crontab write failed"; return 4; }
    rm -f "$RUNNER_DIR/transcript-archive-cadence.sh"
    echo "transcript-archive-cadence: disarmed (the copy already made stays where it is)"
}

sub="${1:-}"; [ $# -gt 0 ] && shift
case "$sub" in
    run) cmd_run "$@" ;;
    arm) cmd_arm "$@" ;;
    status) cmd_status ;;
    disarm) cmd_disarm "$@" ;;
    *) echo "Usage: transcript-archive-cadence.sh <run|arm|status|disarm>" >&2; exit 1 ;;
esac
