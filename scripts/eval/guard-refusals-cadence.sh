#!/usr/bin/env bash
set -uo pipefail

TASK_NAME="HIMMEL-GuardRefusals"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CRONTAB_BIN="${GUARDREF_CRONTAB:-crontab}"
LOG="${HOME:-}/.claude/guard-refusals.log"

# shellcheck source=../lib/crontab-locked-rmw.sh
. "$SCRIPT_DIR/../lib/crontab-locked-rmw.sh" || exit 2

fail() { echo "ERR guard-refusals-cadence: $1" >&2; exit "${2:-1}"; }

primary() {
    local common
    common="$(git -C "$SCRIPT_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1
    (cd "$(dirname "$common")" && pwd)
}

read_tab() {
    CRON_TAB=""
    command -v "$CRONTAB_BIN" >/dev/null 2>&1 || fail "'$CRONTAB_BIN' not on PATH" 2
    if CRON_TAB="$(export LC_ALL=C; "$CRONTAB_BIN" -l 2>&1)"; then return 0; fi
    case "$CRON_TAB" in *"no crontab"*) CRON_TAB="" ;; *) fail "cannot read the crontab: $CRON_TAB" 4 ;; esac
}
others() { printf '%s\n' "$CRON_TAB" | { grep -vF "# $TASK_NAME" || true; } | sed '/^$/d'; }
ENTRY=""
arm_edit() { others; printf '%s\n' "$ENTRY"; }
disarm_edit() { others; }

guarded() {
    local rc=0
    bash "$SCRIPT_DIR/../lib/test-run-guard" check --tool "$CRONTAB_BIN" "$1" "${HOME:-}/.claude" || rc=$?
    [ "$rc" -ne 77 ] || exit 77
    [ "$rc" -eq 0 ] || fail "test-run-guard could not be asked (exit $rc); nothing was changed" 2
}

sub="${1:-}"; [ $# -gt 0 ] && shift
time="08:30" day=1 dry=0
while [ $# -gt 0 ]; do
    case "$sub $1" in
        "arm --time") [ $# -ge 2 ] || fail "--time needs a value"; time="$2"; shift 2 ;;
        "arm --day") [ $# -ge 2 ] || fail "--day needs a value"; day="$2"; shift 2 ;;
        "arm --dry-run"|"disarm --dry-run") dry=1; shift ;;
        *) fail "unknown arg: $1" ;;
    esac
done

case "$sub" in
    run)
        root="$(primary)" || fail "cannot resolve the primary checkout" 2
        exec node "$SCRIPT_DIR/guard-replay.mjs" weekly --repo "$root" ;;
    arm)
        [[ "$time" =~ ^([01][0-9]|2[0-3]):[0-5][0-9]$ ]] || fail "--time must be HH:MM, got: $time"
        [[ "$day" =~ ^[0-6]$ ]] || fail "--day must be 0-6, got: $day"
        root="$(primary)" || fail "cannot resolve the primary checkout" 2
        node_bin="$(command -v node)" || fail "node not on PATH" 2
        ENTRY="${time#*:} ${time%:*} * * $day ${RUN_HOOK_CHAIN_RUN_LOG:+RUN_HOOK_CHAIN_RUN_LOG=\"$RUN_HOOK_CHAIN_RUN_LOG\" }\"$node_bin\" \"$root/scripts/eval/guard-replay.mjs\" weekly --repo \"$root\" >\"$LOG\" 2>&1 # $TASK_NAME"
        case "$node_bin$root$LOG${RUN_HOOK_CHAIN_RUN_LOG:-}" in *%*|*\"*|*\$*|*\`*|*\\*|*$'\n'*) fail "a path with %, a quote, a dollar sign, a backtick, a backslash or a newline cannot go into a crontab line" ;; esac
        if [ "$dry" -eq 1 ]; then echo "DRY guard-refusals-cadence: would install: $ENTRY"; exit 0; fi
        read_tab
        guarded guard-refusals-arm
        mkdir -p "${LOG%/*}" || fail "cannot create ${LOG%/*}" 4
        crontab_locked_rmw "$CRONTAB_BIN" arm_edit || fail "crontab install failed" 4
        echo "guard-refusals-cadence ARMED: weekly day $day at $time, table in $LOG" ;;
    status)
        read_tab
        if grep -qF "# $TASK_NAME" <<< "$CRON_TAB"; then echo "ARMED      $TASK_NAME"; else echo "not armed  $TASK_NAME"; fi ;;
    disarm)
        read_tab
        if ! grep -qF "# $TASK_NAME" <<< "$CRON_TAB"; then echo "guard-refusals-cadence: nothing armed"; exit 0; fi
        if [ "$dry" -eq 1 ]; then echo "DRY guard-refusals-cadence: would remove the $TASK_NAME entry"; exit 0; fi
        guarded guard-refusals-disarm
        crontab_locked_rmw "$CRONTAB_BIN" disarm_edit || fail "crontab write failed" 4
        echo "guard-refusals-cadence: disarmed" ;;
    *) fail "usage: guard-refusals-cadence.sh run|arm [--day 0-6] [--time HH:MM] [--dry-run]|status|disarm [--dry-run]" ;;
esac
