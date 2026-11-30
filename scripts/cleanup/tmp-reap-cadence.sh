#!/usr/bin/env bash
# tmp-reap-cadence.sh — run the disk temp root reaper every hour.
#
# WHY: scripts/tmp-reap.sh removes unused run.*, quiet-run-*.log and stale session.*
# entries under the disk temp root, but nothing ran it on a schedule, so leftovers
# piled up on every himmel machine. himmel-update arms this cadence.
#
#   tmp-reap-cadence.sh run
#   tmp-reap-cadence.sh arm [--force] [--dry-run] [--auto]
#   tmp-reap-cadence.sh status
#   tmp-reap-cadence.sh disarm [--dry-run]
#
# `run` calls `bash scripts/tmp-reap.sh --apply` in the primary checkout. It starts no
# Claude session, so a run costs 0 Claude tokens. A cron job has not the shell's PATH,
# so `arm` bakes PATH (and HIMMEL_TMP_ROOT when set) into the runner.
#
# `disarm` leaves a marker; `arm --auto` (what himmel-update runs) is a quiet no-op
# when already armed or when the operator disarmed, so an update never re-arms what
# the operator turned off. A plain `arm` clears the marker.
#
# Exit: 0 ok (arm --auto also 0 when already armed or operator-disarmed);
# 1 usage (status: the crontab could not be read); 2 no cron / no checkout / no /proc to arm on;
# 3 arm: already armed (use --force); 4 crontab or runner write failed, or disarm could not
# read the crontab; 77 test-run guard refusal. Any other exit of the test-run guard (a crash, a
# usage error) is passed back unchanged and stops arm and disarm before they write.
# `arm --auto` also exits 0 when this platform has no /proc.
# `run` exits with the reaper's own code: 0 ok, 1 a dir it could not reap, 2 it refused
# --apply (no readable /proc census) or no checkout was found.
#
# Seams (tests): TMPREAP_CRONTAB, TMPREAP_RUNNER_DIR, TMPREAP_PROC_SELF.
# Platform: cron on Linux. The reaper refuses --apply without a readable /proc, so a platform
# without one (macOS) is never armed: `arm --auto` skips it quietly, a plain `arm` exits 2.
set -uo pipefail

TASK_NAME="HIMMEL-TmpReap"
TAG_RE="[[:space:]]# ${TASK_NAME}\$"
MINUTE=25
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CRONTAB_BIN="${TMPREAP_CRONTAB:-crontab}"
PROC_SELF="${TMPREAP_PROC_SELF:-/proc/self/stat}"
RUNNER_DIR="${TMPREAP_RUNNER_DIR:-${HOME:-}/.claude/tmp-reap-cadence}"
# shellcheck source=../lib/git-clean.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/git-clean.sh"
git_env_scrub
# shellcheck source=../lib/cadence-format.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/cadence-format.sh"
# shellcheck source=../lib/crontab-locked-rmw.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/../lib/crontab-locked-rmw.sh"

resolve_primary() {
    local common
    common="$(git -C "$SCRIPT_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1 # swallow-ok: failure returns 1 on this line
    [ -n "$common" ] || return 1
    (cd "$(dirname "$common")" 2>/dev/null && pwd) # swallow-ok: caller checks for an empty result
}

cmd_run() {
    local root
    root="$(resolve_primary)" || { echo "ERR tmp-reap-cadence: cannot resolve the primary checkout" >&2; return 2; }
    cd "$root" || return 2
    bash "$root/scripts/tmp-reap.sh" --apply </dev/null
}

cron_read() {
    local err
    CRON_TAB=""
    command -v "$CRONTAB_BIN" >/dev/null 2>&1 || return 0
    if CRON_TAB="$(LC_ALL=C "$CRONTAB_BIN" -l 2>&1)"; then return 0; fi
    err="$CRON_TAB"; CRON_TAB=""
    case "$err" in
        *"no crontab"*) return 0 ;;
        *) echo "ERR tmp-reap-cadence: cannot read the crontab: $err" >&2; return 1 ;;
    esac
}
cron_entry() { printf '%s\n' "$CRON_TAB" | grep -v '^[[:space:]]*#' | grep -E "$TAG_RE" || true; }

arm_edit() {
    if [ "$auto" -eq 1 ] && [ -f "$RUNNER_DIR/.operator-disarmed" ]; then return 6; fi
    if [ -n "$(cron_entry)" ] && [ "$auto" -eq 1 ]; then return 7; fi
    if [ -n "$(cron_entry)" ] && [ "$force" -eq 0 ]; then
        echo "ERR tmp-reap-cadence: already armed: $TASK_NAME (use --force to replace)" >&2
        return 3
    fi
    { printf '%s\n' "$CRON_TAB" | { grep -vE "$TAG_RE" || true; } | sed '/^$/d'; printf '%s\n' "$entry"; }
}
disarm_edit() {
    : > "$RUNNER_DIR/.operator-disarmed" || { echo "ERR tmp-reap-cadence: cannot write the disarm marker in $RUNNER_DIR" >&2; return 4; }
    { printf '%s\n' "$CRON_TAB" | grep -vE "$TAG_RE" || true; }
}

cmd_arm() {
    local force=0 dry=0 auto=0 root runner entry
    while [ $# -gt 0 ]; do
        case "$1" in
            --force) force=1; shift ;;
            --dry-run) dry=1; shift ;;
            --auto) auto=1; shift ;;
            *) echo "ERR tmp-reap-cadence: unknown arg: $1" >&2; return 1 ;;
        esac
    done
    if [ ! -r "$PROC_SELF" ]; then
        [ "$auto" -eq 1 ] && { echo "tmp-reap-cadence: skipped, the reaper needs /proc and this platform has none"; return 0; }
        echo "ERR tmp-reap-cadence: the reaper needs a readable /proc and this platform has none; not armed" >&2
        return 2
    fi
    command -v "$CRONTAB_BIN" >/dev/null 2>&1 || { echo "ERR tmp-reap-cadence: '$CRONTAB_BIN' not on PATH" >&2; return 2; }
    root="$(resolve_primary)" || { echo "ERR tmp-reap-cadence: cannot resolve the primary checkout" >&2; return 2; }
    cron_read || return 4
    if [ "$auto" -eq 1 ]; then
        [ -z "$(cron_entry)" ] || { echo "tmp-reap-cadence: already armed"; return 0; }
        [ ! -f "$RUNNER_DIR/.operator-disarmed" ] || { echo "tmp-reap-cadence: operator disarmed it; not re-arming"; return 0; }
    fi
    if [ -n "$(cron_entry)" ] && [ "$force" -eq 0 ]; then
        echo "ERR tmp-reap-cadence: already armed: $TASK_NAME (use --force to replace)" >&2
        return 3
    fi
    runner="$RUNNER_DIR/tmp-reap-cadence.sh"
    entry="$MINUTE * * * * \"${runner//%/\\%}\" # $TASK_NAME"
    if [ "$dry" -eq 1 ]; then
        echo "DRY tmp-reap-cadence: would write $runner and install: $entry"
        return 0
    fi
    local guard_rc=0
    bash "$SCRIPT_DIR/../lib/test-run-guard" check --tool "$CRONTAB_BIN" tmp-reap-cadence-arm "$RUNNER_DIR" || guard_rc=$?
    [ "$guard_rc" -eq 0 ] || return "$guard_rc"
    mkdir -p "$RUNNER_DIR" || return 4
    local staged="$runner.new.$$"
    # shellcheck disable=SC2016  # the runner's own $log and $_rc must stay literal
    {
        printf '#!/usr/bin/env bash\n# tmp-reap-cadence runner — generated by tmp-reap-cadence.sh arm\n'
        printf '# %s %s\n' "$CADENCE_FORMAT_MARKER" "$CADENCE_RUNNER_FORMAT_VERSION"
        printf 'PATH=%q\nexport PATH\n' "$PATH"
        [ -z "${HIMMEL_TMP_ROOT:-}" ] || printf 'HIMMEL_TMP_ROOT=%q\nexport HIMMEL_TMP_ROOT\n' "$HIMMEL_TMP_ROOT"
        printf 'log=%q\n' "$RUNNER_DIR/tmp-reap-cadence.log"
        printf '[ -f "$log" ] && mv -f "$log" "$log.prev"\n'
        printf '%q %q run >> "$log" 2>&1\n' "$(command -v bash)" "$root/scripts/cleanup/tmp-reap-cadence.sh"
        printf '_rc=$?\necho "[exit rc=$_rc]" >> "$log"\nexit "$_rc"\n'
    } > "$staged" || { rm -f "$staged"; echo "ERR tmp-reap-cadence: cannot write the runner $runner" >&2; return 4; }
    chmod 700 "$staged" || { rm -f "$staged"; return 4; }
    local rmw_rc=0
    crontab_locked_rmw "$CRONTAB_BIN" arm_edit || rmw_rc=$?
    case "$rmw_rc" in
        0) mv -f "$staged" "$runner" || { rm -f "$staged"; return 4; } ;;
        6) rm -f "$staged"; echo "tmp-reap-cadence: operator disarmed it; not re-arming"; return 0 ;;
        7) rm -f "$staged"; echo "tmp-reap-cadence: already armed"; return 0 ;;
        *) rm -f "$staged"; return "$rmw_rc" ;;
    esac
    rm -f "$RUNNER_DIR/.operator-disarmed"
    echo "tmp-reap-cadence ARMED: hourly at :$MINUTE — $runner (status: bash scripts/cleanup/tmp-reap-cadence.sh status)"
}

cmd_status() {
    local entry n dup="" log mtime last
    cron_read || return 1
    entry="$(cron_entry | head -1)"
    if [ -n "$entry" ]; then
        n="$(cron_entry | grep -c . || true)" # swallow-ok: no match means zero entries
        [ "$n" -gt 1 ] && dup=" [DUPLICATE: $n cron entries]"
        echo "ARMED      $TASK_NAME ($(printf '%s' "$entry" | awk '{print $1, $2, $3, $4, $5}'))$dup"
        log="$RUNNER_DIR/tmp-reap-cadence.log"
        if [ -f "$log" ]; then
            mtime=$(date -r "$log" '+%Y-%m-%d %H:%M' 2>/dev/null || echo '?') # swallow-ok: an unreadable mtime prints ?
            last=$(tail -n 1 "$log" 2>/dev/null | tr -d '\r') # read-sink-ok: this cadence runner's own log # swallow-ok: a missing last line prints nothing
            echo "  run log    $log (last write: $mtime)"
            [ -z "$last" ] || echo "             last line: $last"
        else echo "  run log    $log (absent — task has not fired yet)"; fi
    else echo "not armed  $TASK_NAME"; fi
    return 0
}

cmd_disarm() {
    local dry=0
    if [ $# -gt 1 ]; then echo "ERR tmp-reap-cadence: unexpected arg: $2" >&2; return 1; fi
    if [ $# -eq 1 ]; then
        [ "$1" = "--dry-run" ] || { echo "ERR tmp-reap-cadence: unknown arg: $1" >&2; return 1; }
        dry=1
    fi
    cron_read || return 4
    if [ "$dry" -eq 1 ]; then echo "DRY tmp-reap-cadence: would remove the $TASK_NAME crontab entry and keep it off"; return 0; fi
    local guard_rc=0
    bash "$SCRIPT_DIR/../lib/test-run-guard" check --tool "$CRONTAB_BIN" tmp-reap-cadence-disarm "$RUNNER_DIR" || guard_rc=$?
    [ "$guard_rc" -eq 0 ] || return "$guard_rc"
    if [ -z "$(cron_entry)" ]; then
        mkdir -p "$RUNNER_DIR" || return 4
        : > "$RUNNER_DIR/.operator-disarmed" || { echo "ERR tmp-reap-cadence: cannot write the disarm marker in $RUNNER_DIR" >&2; return 4; }
        echo "tmp-reap-cadence: nothing armed; it stays off until you run arm"
        return 0
    fi
    mkdir -p "$RUNNER_DIR" || return 4
    crontab_locked_rmw "$CRONTAB_BIN" disarm_edit || return $?
    rm -f "$RUNNER_DIR/tmp-reap-cadence.sh"
    echo "tmp-reap-cadence: disarmed"
}

sub="${1:-}"; [ $# -gt 0 ] && shift
case "$sub" in
    run) cmd_run ;;
    arm) cmd_arm "$@" ;;
    status) cmd_status ;;
    disarm) cmd_disarm "$@" ;;
    *) echo "Usage: tmp-reap-cadence.sh <run|arm|status|disarm>" >&2; exit 1 ;;
esac
