#!/usr/bin/env bash
set -uo pipefail

TASK_NAME="HIMMEL-GuardFpEval"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
CRONTAB_BIN="${GUARDFP_CRONTAB:-crontab}"
RUNNER_DIR="${GUARDFP_RUNNER_DIR:-${HOME:-}/.claude/guard-fp-cadence}"
EVAL_MJS="${GUARDFP_EVAL_MJS:-$SCRIPT_DIR/guard-fp-eval.mjs}"
LOG="$RUNNER_DIR/guard-fp-cadence.log"

# shellcheck source=../lib/crontab-locked-rmw.sh
. "$SCRIPT_DIR/../lib/crontab-locked-rmw.sh" || exit 2
# shellcheck source=../cadence-cron.sh
. "$SCRIPT_DIR/../cadence-cron.sh" || exit 2

resolve_primary() {
    local common
    common="$(git -C "$SCRIPT_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1
    [ -n "$common" ] || return 1
    (cd "$(dirname "$common")" 2>/dev/null && pwd)
}

cmd_run() {
    local repo="" rc extra=()
    while [ $# -gt 0 ]; do
        case "$1" in
            --repo) [ $# -ge 2 ] || { echo "ERR guard-fp-cadence: --repo needs a value" >&2; return 1; }; repo="$2"; shift 2 ;;
            --dry-run) extra+=(--dry-run); shift ;;
            *) echo "ERR guard-fp-cadence: unknown arg: $1" >&2; return 1 ;;
        esac
    done
    [ -n "$repo" ] || repo="$(resolve_primary)" || { echo "ERR guard-fp-cadence: cannot resolve the repo" >&2; return 1; }
    local out why
    out="$(node "$EVAL_MJS" --repo "$repo" ${extra[@]+"${extra[@]}"})"
    rc=$?
    printf '%s\n' "$out"
    [ "${#extra[@]}" -eq 0 ] || return "$rc"
    if [ "$rc" -ne 0 ]; then
        why="$(printf '%s\n' "$out" | sed -n 's/^ *FAIL //p' | tail -n 1)"
        bash "$ROOT/scripts/luna/cadence-alert.sh" fail guard-fp-eval "the weekly guard false-positive eval failed (exit $rc)${why:+: $why}" "$LOG" \
            "some tuning tickets may not have been filed or updated this week" "read the log for the error, then rerun the cadence runner by hand"
        return "$rc"
    fi
    bash "$ROOT/scripts/luna/cadence-alert.sh" clear guard-fp-eval
}

cron_read() {
    local err
    CRON_TAB=""
    command -v "$CRONTAB_BIN" >/dev/null 2>&1 || return 0
    if CRON_TAB="$(export LC_ALL=C; "$CRONTAB_BIN" -l 2>&1)"; then return 0; fi
    err="$CRON_TAB"; CRON_TAB=""
    case "$err" in
        *"no crontab"*) return 0 ;;
        *) echo "ERR guard-fp-cadence: cannot read the crontab: $err" >&2; return 1 ;;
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
    local time="08:00" day=1 epic="" force=0 dry=0 root runner bash_bin entry guard_rc=0 rc was_armed=0
    while [ $# -gt 0 ]; do
        case "$1" in
            --time|--day|--epic) [ $# -ge 2 ] || { echo "ERR guard-fp-cadence: $1 needs a value" >&2; return 1; }
                    case "$1" in --time) time="$2" ;; --epic) epic="$2" ;; *) day="$2" ;; esac; shift 2 ;;
            --force) force=1; shift ;;
            --dry-run) dry=1; shift ;;
            *) echo "ERR guard-fp-cadence: unknown arg: $1" >&2; return 1 ;;
        esac
    done
    [[ "$time" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || { echo "ERR guard-fp-cadence: --time must be HH:MM, got: $time" >&2; return 1; }
    [[ "$day" =~ ^[0-6]$ ]] || { echo "ERR guard-fp-cadence: --day must be 0-6, got: $day" >&2; return 1; }
    [[ "${JIRA_PROJECT_KEY:-}" =~ ^[A-Z][A-Z0-9]+$ ]] || { echo "ERR guard-fp-cadence: arm needs JIRA_PROJECT_KEY set to a project key (got: ${JIRA_PROJECT_KEY:-<unset>})" >&2; return 2; }
    [ -z "$epic" ] || [[ "$epic" =~ ^[A-Z][A-Z0-9]+-[0-9]+$ ]] || { echo "ERR guard-fp-cadence: --epic must be a ticket key, got: $epic" >&2; return 1; }
    command -v "$CRONTAB_BIN" >/dev/null 2>&1 || { echo "ERR guard-fp-cadence: '$CRONTAB_BIN' not on PATH" >&2; return 2; }
    root="$(resolve_primary)" || { echo "ERR guard-fp-cadence: cannot resolve the primary checkout" >&2; return 2; }
    bash_bin="$(command -v bash)"
    cron_read || return 4
    if [ -n "$(cron_entry)" ]; then
        was_armed=1
        if [ "$force" -eq 0 ]; then
            echo "ERR guard-fp-cadence: already armed: $TASK_NAME (use --force to replace)" >&2
            return 3
        fi
    fi
    runner="$RUNNER_DIR/guard-fp-cadence.sh"
    entry="${time#*:} ${time%:*} * * $day \"${runner//%/\\%}\" # $TASK_NAME"
    ARM_FORCE="$force"; ARM_ENTRY="$entry"
    if [ "$dry" -eq 1 ]; then
        echo "DRY guard-fp-cadence: would write $runner and install: $entry"
        return 0
    fi
    bash "$SCRIPT_DIR/../lib/test-run-guard" check --tool "$CRONTAB_BIN" guard-fp-cadence-arm "$RUNNER_DIR" || guard_rc=$?
    [ "$guard_rc" -ne 77 ] || return 77
    mkdir -p "$RUNNER_DIR" || return 4
    # shellcheck disable=SC2016  # the runner's own $log and $rc must stay literal
    {
        printf '#!/usr/bin/env bash\n# guard-fp-cadence runner — generated by guard-fp-cadence.sh arm\n'
        printf 'PATH=%q\nexport PATH\n' "$PATH"
        [ -z "${JIRA_PROJECT_KEY:-}" ] || printf 'JIRA_PROJECT_KEY=%q\nexport JIRA_PROJECT_KEY\n' "$JIRA_PROJECT_KEY"
        [ -z "$epic" ] || printf 'GUARD_FP_EPIC=%q\nexport GUARD_FP_EPIC\n' "$epic"
        [ -z "${CLAUDE_CONFIG_DIR:-}" ] || printf 'CLAUDE_CONFIG_DIR=%q\nexport CLAUDE_CONFIG_DIR\n' "$CLAUDE_CONFIG_DIR"
        printf 'log=%q\n' "$LOG"
        printf '[ -f "$log" ] && mv -f "$log" "$log.prev"\n'
        printf 'echo "[fired $(date "+%%F %%T")]" >> "$log"\n'
        printf '%q %q run --repo %q >> "$log" 2>&1\n' "$bash_bin" "$root/scripts/eval/guard-fp-cadence.sh" "$root"
        printf 'rc=$?\necho "[exit rc=$rc]" >> "$log"\nexit "$rc"\n'
    } > "$runner.new" || { rm -f "$runner.new"; echo "ERR guard-fp-cadence: cannot write the runner $runner.new" >&2; return 4; }
    chmod +x "$runner.new" || { rm -f "$runner.new"; echo "ERR guard-fp-cadence: cannot chmod the runner $runner.new" >&2; return 4; }
    mv -f "$runner.new" "$runner" || { rm -f "$runner.new"; echo "ERR guard-fp-cadence: cannot install the runner $runner" >&2; return 4; }
    crontab_locked_rmw "$CRONTAB_BIN" arm_edit || {
        rc=$?
        [ "$was_armed" -eq 1 ] || [ "$rc" -eq 3 ] || rm -f "$runner"
        case "$rc" in
            3) echo "ERR guard-fp-cadence: already armed: $TASK_NAME (use --force to replace)" >&2 ;;
            *) echo "ERR guard-fp-cadence: crontab install failed" >&2; rc=4 ;;
        esac
        return "$rc"
    }
    echo "guard-fp-cadence ARMED: weekly day $day at $time — $runner"
}

cmd_status() {
    local entries entry
    cron_read || return 1
    entries="$(printf '%s\n' "$CRON_TAB" | cadence_live_entries "# $TASK_NAME")"
    entry=${entries%%$'\n'*}
    if [ -n "$entry" ]; then echo "ARMED      $TASK_NAME ($(printf '%s' "$entry" | awk '{print $1, $2, $3, $4, $5}'))"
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
    if [ -z "$(cron_entry)" ]; then echo "guard-fp-cadence: nothing armed — disarm is a no-op"; return 0; fi
    if [ "$dry" -eq 1 ]; then echo "DRY guard-fp-cadence: would remove the $TASK_NAME crontab entry"; return 0; fi
    bash "$SCRIPT_DIR/../lib/test-run-guard" check --tool "$CRONTAB_BIN" guard-fp-cadence-disarm "$RUNNER_DIR" || guard_rc=$?
    [ "$guard_rc" -ne 77 ] || return 77
    crontab_locked_rmw "$CRONTAB_BIN" disarm_edit || { echo "ERR guard-fp-cadence: crontab write failed" >&2; return 4; }
    rm -f "$RUNNER_DIR/guard-fp-cadence.sh"
    echo "guard-fp-cadence: disarmed"
}

sub="${1:-}"; [ $# -gt 0 ] && shift
case "$sub" in
    run) cmd_run "$@" ;;
    arm) cmd_arm "$@" ;;
    status) cmd_status ;;
    disarm) cmd_disarm "$@" ;;
    *) echo "Usage: guard-fp-cadence.sh <run|arm|status|disarm>" >&2; exit 1 ;;
esac
