#!/usr/bin/env bash
# transcript-archive-cadence.sh - the daily session-history copy, opt-in. Usage: run --dest <dir> [--source <dir>] [--older-than <days>] [--budget-seconds <n>] | arm --dest <dir> [--older-than <days>] [--budget-seconds <n>] [--time HH:MM] [--force] [--dry-run] | status | disarm [--dry-run]
# OFF until `arm`. `run` calls transcript-archive.sh, which only copies: nothing in the source is deleted or moved and no harness setting is read or written. It writes one status line and one job-status file (history-archive) per run, and records the time, store, folder and copy age of the last good copy in one file, the schedule in another, and a pending mark while a schedule change is unconfirmed; the doctor's C149 reads those. While a schedule is armed, a run of another store or folder is not recorded.
# Exit: run passes through transcript-archive.sh (0 done, 1 failed check, 2 refused, 3 budget spent, run again) and exits 1 on its own usage errors. arm: 0 ok, 1 usage, 2 environment, 3 already armed (no --force), 4 crontab, runner or record write failed, 77 test-run guard. status: 0 ok, 1 usage or unreadable crontab. disarm: 0 ok or nothing armed, 1 usage, 2 the test-run guard failed, 4 crontab or record write failed, 77 test-run guard. Platform: cron (Linux/macOS).
set -uo pipefail
umask 077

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
# shellcheck source=../lib/claude-config-dir.sh
. "$SCRIPT_DIR/../lib/claude-config-dir.sh" || exit 2

err() { echo "ERR transcript-archive-cadence: $1" >&2; }
is_pos_int() { case "$1" in ''|*[!0-9]*|0*) return 1 ;; esac; }
needs_value() { [ "$1" -ge 2 ] && case "$2" in ''|-*) return 1 ;; esac; }

resolve_primary() {
    local common
    common="$(git -C "$SCRIPT_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1
    [ -n "$common" ] || return 1
    (cd "$(dirname "$common")" 2>/dev/null && pwd)
}

write_record() {
    local name="$1"
    shift
    mkdir -p "$STATE_DIR" || return 1
    printf '%s\n' "$@" > "$STATE_DIR/$name.$$" && mv -f "$STATE_DIR/$name.$$" "$STATE_DIR/$name"
}

record_field() { sed -n "s/^$2=//p" "$STATE_DIR/$1" 2>/dev/null | head -n 1; }
real_dir() { (cd -P "$1" 2>/dev/null && pwd) || printf '%s\n' "$1"; }

guard() {
    local rc=0
    bash "$SCRIPT_DIR/../lib/test-run-guard" check --tool "$CRONTAB_BIN" "transcript-archive-cadence-$1" "$RUNNER_DIR" || rc=$?
    case "$rc" in
        0|77) return "$rc" ;;
        *) err "the test-run guard failed (exit $rc); nothing was changed"; return 2 ;;
    esac
}

cmd_run() {
    local dest="" src="" days="$DEFAULT_DAYS" budget="" rc status code="" args plan_src plan_dest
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
    src="$(real_dir "${src:-$(claude_config_dir)/projects}")"
    dest="$(real_dir "$dest")"
    if [ -e "$STATE_DIR/armed" ]; then
        plan_src="$(record_field armed source)"
        plan_dest="$(record_field armed dest)"
        if [ "$src" != "$(real_dir "$plan_src")" ] || [ "$dest" != "$(real_dir "$plan_dest")" ]; then
            echo "transcript-archive-cadence: $status rc=$rc older-than=$days (not counted: the schedule copies $plan_src to $plan_dest)"
            return "$rc"
        fi
        src="$plan_src"; dest="$plan_dest"
    fi
    [ "$rc" -ne 0 ] || write_record config "ok_ts=$(date +%s)" "older_than=$days" "source=$src" "dest=$dest" || err "could not record this copy under $STATE_DIR"
    job_status_write "$JOB" "$rc" "$status" "$code" || err "could not write the status file of this run"
    echo "transcript-archive-cadence: $status rc=$rc older-than=$days"
    return "$rc"
}

cron_read() {
    local e
    CRON_TAB=""
    command -v "$CRONTAB_BIN" >/dev/null 2>&1 || { err "'$CRONTAB_BIN' not on PATH, so the crontab cannot be read"; return 1; }
    if CRON_TAB="$(export LC_ALL=C; "$CRONTAB_BIN" -l 2>&1)"; then return 0; fi
    e="$CRON_TAB"; CRON_TAB=""
    case "$e" in
        *"no crontab"*) return 0 ;;
        *) err "cannot read the crontab: $e"; return 1 ;;
    esac
}
cron_rows() {
    printf '%s\n' "$CRON_TAB" | ROW_HEAD="\"${RUNNER_DIR//%/\\%}/transcript-archive-cadence." ROW_TAIL="\" # $TASK_NAME" awk -v want="$1" '{
        head = ENVIRON["ROW_HEAD"]; tail = ENVIRON["ROW_TAIL"]; ours = 0
        at = index($0, head)
        if (at) {
            n = split(substr($0, 1, at - 1), when, " ")
            rest = substr($0, at + length(head))
            id = length(rest) - length(tail)
            ours = (n == 5 && when[1] !~ /^#/ || n == 1 && when[1] ~ /^@/) && id > 0 && substr(rest, id + 1) == tail && substr(rest, 1, id) ~ /^[A-Za-z0-9]+$/
        }
        if (ours == want) print
    }'
}
cron_entry() { cron_rows 1; }
drop_runner() {
    local old
    old="$(printf '%s\n' "$1" | head -n 1 | sed -n 's/^[^"]*"\([^"]*\)".*/\1/p' | sed 's/\\%/%/g')"
    case "$old" in "$RUNNER_DIR"/transcript-archive-cadence.*) [ "$old" = "${2:-}" ] || rm -f "$old" ;; esac
}

ARM_FORCE=0
ARM_ENTRY=""
ARM_RECORD=()
arm_edit() {
    [ -z "$(cron_entry)" ] || [ "$ARM_FORCE" -eq 1 ] || return 3
    disarm_edit && printf '%s\n' "$ARM_ENTRY"
}
disarm_edit() {
    write_record pending "pending_ts=$(date +%s)" || return 13
    [ -z "$CRON_TAB" ] || cron_rows 0
}
note_armed() {
    if ! printf '%s\n' "$CRON_TAB" | grep -xF "$ARM_ENTRY" >/dev/null; then
        [ -n "$(cron_entry)" ] || rm -f "$STATE_DIR/armed"
        return 12
    fi
    write_record armed "armed_ts=$(date +%s)" "${ARM_RECORD[@]}" || return 11
    rm -f "$STATE_DIR/disarmed" "$STATE_DIR/pending"
    return 10
}
note_disarmed() {
    [ -n "$(cron_entry)" ] || { write_record disarmed "disarmed_ts=$(date +%s)" && rm -f "$STATE_DIR/armed" "$STATE_DIR/pending"; } || return 11
    return 10
}
forget_schedule() {
    crontab_locked_rmw "$CRONTAB_BIN" note_disarmed
    [ $? -eq 10 ] || { err "the schedule's record under $STATE_DIR could not be removed, so the doctor still watches it"; return 4; }
}

cmd_arm() {
    local time="03:30" dest="" days="$DEFAULT_DAYS" budget="" force=0 dry=0 root runner bash_bin entry rc old v conf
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
    conf="$(claude_config_dir)"
    case "$conf" in /*) ;; *) conf="$PWD/$conf" ;; esac
    root="$(resolve_primary)" || { err "cannot resolve the primary checkout"; return 2; }
    bash_bin="$(command -v bash)"
    cron_read || return 4
    old="$(cron_entry)"
    if [ -n "$old" ] && [ "$force" -eq 0 ]; then
        err "already armed: $TASK_NAME (use --force to replace)"
        return 3
    fi
    if [ "$dry" -eq 1 ]; then
        echo "DRY transcript-archive-cadence: would write a runner under $RUNNER_DIR and install: ${time#*:} ${time%:*} * * * <runner> # $TASK_NAME"
        return 0
    fi
    guard arm || return
    mkdir -p "$RUNNER_DIR" || return 4
    runner="$(mktemp "$RUNNER_DIR/transcript-archive-cadence.XXXXXX")" || return 4
    entry="${time#*:} ${time%:*} * * * \"${runner//%/\\%}\" # $TASK_NAME"
    ARM_FORCE="$force"; ARM_ENTRY="$entry"; ARM_RECORD=("older_than=$days" "source=$(real_dir "$conf/projects")" "dest=$dest" "config_dir=$conf")
    # shellcheck disable=SC2016  # the runner's own $log and $rc must stay literal
    {
        printf '#!/usr/bin/env bash\n# transcript-archive-cadence runner - generated by transcript-archive-cadence.sh arm\n'
        printf 'umask 077\n'
        printf 'export PATH=%q\n' "$PATH"
        printf 'export CLAUDE_CONFIG_DIR=%q\n' "$conf"
        for v in HIMMEL_STATE_DIR HIMMEL_JOBS_DIR; do
            [ -z "${!v:-}" ] || printf 'export %s=%q\n' "$v" "${!v}"
        done
        printf 'log=%q\n' "$LOG"
        printf '[ -f "$log" ] && mv -f "$log" "$log.prev"\n'
        printf 'echo "[fired $(date "+%%F %%T")]" >> "$log"\n'
        printf '%q %q run --dest %q --older-than %s' "$bash_bin" "$root/scripts/history/transcript-archive-cadence.sh" "$dest" "$days"
        [ -z "$budget" ] || printf ' --budget-seconds %s' "$budget"
        printf ' >> "$log" 2>&1\n'
        printf 'rc=$?\necho "[exit rc=$rc]" >> "$log"\nexit "$rc"\n'
    } > "$runner" || { rm -f "$runner"; err "cannot write the runner $runner"; return 4; }
    chmod 700 "$runner" || { rm -f "$runner"; err "cannot chmod the runner $runner"; return 4; }
    crontab_locked_rmw "$CRONTAB_BIN" arm_edit || {
        rc=$?
        rm -f "$runner"
        case "$rc" in
            3) err "already armed: $TASK_NAME (use --force to replace)" ;;
            13) err "the change could not be recorded under $STATE_DIR, so the crontab was not touched"; rc=4 ;;
            *) err "crontab install failed"; rc=4 ;;
        esac
        return "$rc"
    }
    crontab_locked_rmw "$CRONTAB_BIN" note_armed
    case "$?" in
        10) drop_runner "$old" "$runner" ;;
        11) drop_runner "$old" "$runner"; err "armed, but the schedule could not be recorded under $STATE_DIR, so the doctor cannot watch it"; return 4 ;;
        12) rm -f "$runner"; err "the crontab entry was removed or replaced while it was being armed"; return 4 ;;
        *) err "the entry was written, but the crontab could not be read back, so the schedule is not confirmed; run status"; return 4 ;;
    esac
    echo "transcript-archive-cadence ARMED: daily at $time, copying transcripts older than $days days to $dest - $runner"
}

cmd_status() {
    [ $# -eq 0 ] || { err "unknown arg: $1"; return 1; }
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
    local dry=0 old
    case "$#:${1:-}" in 0:) ;; 1:--dry-run) dry=1 ;; *) err "disarm takes only --dry-run, got: $*"; return 1 ;; esac
    cron_read || return 4
    old="$(cron_entry)"
    if [ -z "$old" ]; then
        if [ "$dry" -eq 0 ] && { [ -e "$STATE_DIR/armed" ] || [ -e "$STATE_DIR/pending" ]; }; then guard disarm || return; forget_schedule || return; fi
        echo "transcript-archive-cadence: nothing armed - no crontab entry to remove"
        return 0
    fi
    if [ "$dry" -eq 1 ]; then echo "DRY transcript-archive-cadence: would remove the $TASK_NAME crontab entry"; return 0; fi
    guard disarm || return
    crontab_locked_rmw "$CRONTAB_BIN" disarm_edit || { err "crontab write failed"; return 4; }
    forget_schedule || return
    drop_runner "$old"
    echo "transcript-archive-cadence: disarmed (the copy already made stays where it is)"
}

sub="${1:-}"; [ $# -gt 0 ] && shift
case "$sub" in
    run) cmd_run "$@" ;;
    arm) cmd_arm "$@" ;;
    status) cmd_status "$@" ;;
    disarm) cmd_disarm "$@" ;;
    *) echo "Usage: transcript-archive-cadence.sh <run|arm|status|disarm>" >&2; exit 1 ;;
esac
