#!/usr/bin/env bash
# standalone-cli: operator — armed manually via cron to publish weekly read-only backlog reconciliation reports
set -uo pipefail

TASK_NAME="HIMMEL-BacklogReconcile"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CRONTAB_BIN="${RECONCILE_CRONTAB:-crontab}"
RUNNER_DIR="${RECONCILE_RUNNER_DIR:-${HOME:-}/.claude/reconcile-backlog-cadence}"
OUT_DIR_DEFAULT="${RECONCILE_OUT_DIR:-${HOME:-}/.himmel/state/reconcile-backlog}"
RECONCILE_MJS="${RECONCILE_MJS:-$SCRIPT_DIR/reconcile-backlog.mjs}"
NODE_BIN="${RECONCILE_NODE_BIN:-node}"
LOG="$RUNNER_DIR/reconcile-backlog-cadence.log"

# shellcheck source=../lib/crontab-locked-rmw.sh
. "$SCRIPT_DIR/../lib/crontab-locked-rmw.sh" || exit 2
# shellcheck source=../lib/prim.sh
. "$SCRIPT_DIR/../lib/prim.sh" || exit 2

resolve_primary() {
    local common
    common="$(git -C "$SCRIPT_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1
    [ -n "$common" ] || return 1
    (cd "$(dirname "$common")" 2>/dev/null && pwd)
}

publish_report() {
    local tmp="$1" out="$2" latest="$3"
    atomic_write "$out" <"$tmp" || return 2  # read-sink-ok: mktemp scratch file created in cmd_run
    atomic_write "$latest" <"$tmp" || return 2  # read-sink-ok: mktemp scratch file created in cmd_run
}

cmd_run() {
    local project="${JIRA_PROJECT_KEY:-}" out_dir="$OUT_DIR_DEFAULT" limit="10000" day out rc summary tmp total="" trunc=""
    while [ $# -gt 0 ]; do
        case "$1" in
            --project|--out-dir|--limit)
                [ $# -ge 2 ] && [ "${2#-}" = "$2" ] || { echo "ERR reconcile-backlog-cadence: $1 needs a value" >&2; return 1; }
                case "$1" in --project) project="$2" ;; --out-dir) out_dir="$2" ;; --limit) limit="$2" ;; esac
                shift 2 ;;
            *) echo "ERR reconcile-backlog-cadence: unknown arg: $1" >&2; return 1 ;;
        esac
    done
    [ -n "$project" ] || { echo "ERR reconcile-backlog-cadence: --project or JIRA_PROJECT_KEY is required" >&2; return 1; }
    case "$project" in *[!A-Za-z0-9_-]*) echo "ERR reconcile-backlog-cadence: invalid project key: $project" >&2; return 1 ;; esac
    case "$limit" in ''|0*|*[!0-9]*) echo "ERR reconcile-backlog-cadence: --limit must be a positive integer" >&2; return 1 ;; esac
    mkdir -p "$out_dir" || { echo "ERR reconcile-backlog-cadence: cannot create output dir $out_dir" >&2; return 2; }
    day="$(date -u +%Y-%m-%d)"
    out="$out_dir/reconcile-$day.jsonl"
    tmp="$(mktemp "$out_dir/.reconcile-$day.XXXXXX")" || { echo "ERR reconcile-backlog-cadence: mktemp failed" >&2; return 2; }
    "$NODE_BIN" "$RECONCILE_MJS" --dry-run --project "$project" --limit "$limit" >"$tmp"
    rc=$?
    if [ "$rc" -ne 0 ]; then
        rm -f "$tmp"
        echo "ERR reconcile-backlog-cadence: read-only backlog reconcile failed (exit $rc)" >&2
        return "$rc"
    fi
    if ! with_lock "$out_dir/.reconcile.lock" publish_report "$tmp" "$out" "$out_dir/latest.jsonl"; then
        rm -f "$tmp"
        echo "ERR reconcile-backlog-cadence: cannot publish report $out" >&2
        return 2
    fi
    summary="$(tail -n 1 "$tmp" 2>/dev/null || true)"
    rm -f "$tmp"
    if command -v jq >/dev/null 2>&1 && [ -n "$summary" ]; then
        total="$(printf '%s\n' "$summary" | jq -r 'select(.summary == true) | .total // empty' 2>/dev/null || true)"
    fi
    case "$total" in
        ''|*[!0-9]*)
            echo "WARN reconcile-backlog-cadence: cannot read summary total for truncation check (jq missing or summary unreadable)" >&2 ;;
        *)
            if [ "$total" -ge "$limit" ]; then
                echo "WARN reconcile-backlog-cadence: read $total tickets == limit $limit; newest tickets may be truncated — raise --limit" >&2
                trunc=" truncated=true"
            fi ;;
    esac
    echo "reconcile-backlog-cadence OK: report=$out${trunc} summary=${summary:-none}"
    return 0
}

cron_read() {
    local err
    CRON_TAB=""
    command -v "$CRONTAB_BIN" >/dev/null 2>&1 || { echo "ERR reconcile-backlog-cadence: '$CRONTAB_BIN' not on PATH" >&2; return 2; }
    if CRON_TAB="$(LC_ALL=C "$CRONTAB_BIN" -l 2>&1)"; then return 0; fi
    err="$CRON_TAB"; CRON_TAB=""
    case "$err" in
        *"no crontab"*) return 0 ;;
        *) echo "ERR reconcile-backlog-cadence: cannot read the crontab: $err" >&2; return 1 ;;
    esac
}
cron_entry() { printf '%s\n' "$CRON_TAB" | grep -E "[[:space:]]# ${TASK_NAME}[[:space:]]*$" || true; }

ARM_FORCE=0
ARM_ENTRY=""
arm_edit() {
    local filtered
    [ -z "$(cron_entry)" ] || [ "$ARM_FORCE" -eq 1 ] || return 3
    filtered="$(disarm_edit)" || return 1
    [ -z "$filtered" ] || printf '%s\n' "$filtered"
    printf '%s\n' "$ARM_ENTRY"
}
disarm_edit() {
    printf '%s\n' "$CRON_TAB" | awk -v m="# $TASK_NAME" '{ s = $0; sub(/[[:space:]]+$/, "", s); if (!(length(s) >= length(m) + 1 && substr(s, length(s) - length(m) + 1) == m && substr(s, length(s) - length(m), 1) ~ /[[:space:]]/)) print }'
}

cron_single_quote() {
    local q="${1//\'/\'\\\'\'}"
    q="${q//%/\\%}"
    printf "'%s'" "$q"
}

arm_locked() {
    local runner="$1" root="$2" bash_bin="$3" project="$4" force="$5" entry="$6" limit="$7" was_armed=0 rc=0 had_bak=0
    cron_read || return 4
    if [ -n "$(cron_entry)" ]; then
        was_armed=1
        if [ "$force" -eq 0 ]; then
            echo "ERR reconcile-backlog-cadence: already armed: $TASK_NAME (use --force to replace)" >&2
            return 3
        fi
    fi
    ARM_FORCE="$force"; ARM_ENTRY="$entry"
    mkdir -p "$RUNNER_DIR" || return 4
    if [ -f "$runner" ]; then
        if [ -d "$runner.bak" ] || ! cp -p "$runner" "$runner.bak"; then
            echo "ERR reconcile-backlog-cadence: cannot back up the runner $runner" >&2
            return 4
        fi
        had_bak=1
    fi
    # shellcheck disable=SC2016  # the runner's own $log and $rc must stay literal
    {
        printf '#!/usr/bin/env bash\n'
        printf 'PATH=%q\nexport PATH\n' "$PATH"
        [ -z "${RECONCILE_OUT_DIR:-}" ] || printf 'RECONCILE_OUT_DIR=%q\nexport RECONCILE_OUT_DIR\n' "$RECONCILE_OUT_DIR"
        printf 'log=%q\n' "$LOG"
        printf '[ -f "$log" ] && mv -f "$log" "$log.prev"\n'
        printf 'echo "[fired $(date "+%%F %%T")]" >> "$log"\n'
        printf '%q %q run --project %q --limit %q >> "$log" 2>&1\n' "$bash_bin" "$root/scripts/jira/reconcile-backlog-cadence.sh" "$project" "$limit"
        printf 'rc=$?\necho "[exit rc=$rc]" >> "$log"\nexit "$rc"\n'
    } > "$runner.new" || { rm -f "$runner.new" "$runner.bak"; echo "ERR reconcile-backlog-cadence: cannot write the runner $runner.new" >&2; return 4; }
    chmod +x "$runner.new" || { rm -f "$runner.new" "$runner.bak"; echo "ERR reconcile-backlog-cadence: cannot chmod the runner $runner.new" >&2; return 4; }
    mv -f "$runner.new" "$runner" || { rm -f "$runner.new" "$runner.bak"; echo "ERR reconcile-backlog-cadence: cannot install the runner $runner" >&2; return 4; }
    rc=0
    crontab_locked_rmw "$CRONTAB_BIN" arm_edit || rc=$?
    if [ "$rc" -ne 0 ]; then
        if [ "$had_bak" -eq 1 ]; then
            mv -f "$runner.bak" "$runner"
        elif [ "$was_armed" -eq 0 ] && [ "$rc" -ne 3 ]; then
            rm -f "$runner"
        fi
        case "$rc" in
            3) echo "ERR reconcile-backlog-cadence: already armed: $TASK_NAME (use --force to replace)" >&2 ;;
            *) echo "ERR reconcile-backlog-cadence: crontab install failed" >&2; rc=4 ;;
        esac
        return "$rc"
    fi
    rm -f "$runner.bak"
    return 0
}

disarm_locked() {
    cron_read || return 4
    if [ -z "$(cron_entry)" ]; then echo "reconcile-backlog-cadence: nothing armed — disarm is a no-op"; return 0; fi
    crontab_locked_rmw "$CRONTAB_BIN" disarm_edit || { echo "ERR reconcile-backlog-cadence: crontab write failed" >&2; return 4; }
    rm -f "$RUNNER_DIR/reconcile-backlog-cadence.sh"
    echo "reconcile-backlog-cadence: disarmed"
}

cmd_arm() {
    local time="07:00" day=1 project="${JIRA_PROJECT_KEY:-}" limit="10000" force=0 dry=0 root runner bash_bin entry guard_rc=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --time|--day|--project|--limit)
                [ $# -ge 2 ] && [ "${2#-}" = "$2" ] || { echo "ERR reconcile-backlog-cadence: $1 needs a value" >&2; return 1; }
                case "$1" in --time) time="$2" ;; --day) day="$2" ;; --project) project="$2" ;; --limit) limit="$2" ;; esac
                shift 2 ;;
            --force) force=1; shift ;;
            --dry-run) dry=1; shift ;;
            *) echo "ERR reconcile-backlog-cadence: unknown arg: $1" >&2; return 1 ;;
        esac
    done
    [[ "$time" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || { echo "ERR reconcile-backlog-cadence: --time must be HH:MM, got: $time" >&2; return 1; }
    [[ "$day" =~ ^[0-6]$ ]] || { echo "ERR reconcile-backlog-cadence: --day must be 0-6, got: $day" >&2; return 1; }
    [ -n "$project" ] || { echo "ERR reconcile-backlog-cadence: --project or JIRA_PROJECT_KEY is required to arm" >&2; return 1; }
    case "$project" in *[!A-Za-z0-9_-]*) echo "ERR reconcile-backlog-cadence: invalid project key: $project" >&2; return 1 ;; esac
    case "$limit" in ''|0*|*[!0-9]*) echo "ERR reconcile-backlog-cadence: --limit must be a positive integer" >&2; return 1 ;; esac
    command -v "$CRONTAB_BIN" >/dev/null 2>&1 || { echo "ERR reconcile-backlog-cadence: '$CRONTAB_BIN' not on PATH" >&2; return 2; }
    root="$(resolve_primary)" || { echo "ERR reconcile-backlog-cadence: cannot resolve the primary checkout" >&2; return 2; }
    [ -f "$root/scripts/jira/reconcile-backlog-cadence.sh" ] || [ -n "${RECONCILE_ALLOW_MISSING_PRIMARY_SCRIPT:-}" ] || { echo "ERR reconcile-backlog-cadence: primary checkout lacks scripts/jira/reconcile-backlog-cadence.sh" >&2; return 2; }
    bash_bin="$(command -v bash)"
    runner="$RUNNER_DIR/reconcile-backlog-cadence.sh"
    entry="${time#*:} ${time%:*} * * $day $(cron_single_quote "$runner") # $TASK_NAME"
    if [ "$dry" -eq 1 ]; then
        cron_read || return 4
        if [ -n "$(cron_entry)" ] && [ "$force" -eq 0 ]; then
            echo "ERR reconcile-backlog-cadence: already armed: $TASK_NAME (use --force to replace)" >&2
            return 3
        fi
        echo "DRY reconcile-backlog-cadence: would write $runner and install: $entry"
        return 0
    fi
    bash "$SCRIPT_DIR/../lib/test-run-guard" check --tool "$CRONTAB_BIN" reconcile-backlog-cadence-arm "$RUNNER_DIR" || guard_rc=$?
    [ "$guard_rc" -eq 0 ] || return "$guard_rc"
    mkdir -p "$RUNNER_DIR" || return 4
    with_lock "$RUNNER_DIR/.arm.lock" arm_locked "$runner" "$root" "$bash_bin" "$project" "$force" "$entry" "$limit" || return $?
    echo "reconcile-backlog-cadence ARMED: weekly day $day at $time — $runner"
}

cmd_status() {
    [ $# -eq 0 ] || { echo "ERR reconcile-backlog-cadence: status takes no arguments" >&2; return 1; }
    cron_read || return $?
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
    while [ $# -gt 0 ]; do
        case "$1" in
            --dry-run) dry=1; shift ;;
            *) echo "ERR reconcile-backlog-cadence: unknown arg: $1" >&2; return 1 ;;
        esac
    done
    command -v "$CRONTAB_BIN" >/dev/null 2>&1 || { echo "ERR reconcile-backlog-cadence: '$CRONTAB_BIN' not on PATH" >&2; return 2; }
    if [ "$dry" -eq 1 ]; then
        cron_read || return 4
        if [ -z "$(cron_entry)" ]; then echo "reconcile-backlog-cadence: nothing armed — disarm is a no-op"; return 0; fi
        echo "DRY reconcile-backlog-cadence: would remove the $TASK_NAME crontab entry"
        return 0
    fi
    bash "$SCRIPT_DIR/../lib/test-run-guard" check --tool "$CRONTAB_BIN" reconcile-backlog-cadence-disarm "$RUNNER_DIR" || guard_rc=$?
    [ "$guard_rc" -eq 0 ] || return "$guard_rc"
    mkdir -p "$RUNNER_DIR" || return 4
    with_lock "$RUNNER_DIR/.arm.lock" disarm_locked
}

sub="${1:-}"; [ $# -gt 0 ] && shift
case "$sub" in
    run) cmd_run "$@" ;;
    arm) cmd_arm "$@" ;;
    status) cmd_status "$@" ;;
    disarm) cmd_disarm "$@" ;;
    *) echo "Usage: reconcile-backlog-cadence.sh <run|arm|status|disarm>" >&2; exit 1 ;;
esac
