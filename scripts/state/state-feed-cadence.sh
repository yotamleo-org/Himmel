#!/usr/bin/env bash
# state-feed-cadence.sh — the 5-minute state-database feed, and two chores that never needed a chief tick.
# One pass (`run`): open PRs -> observe.sh --ingest-now, hold-auto-release.sh, codex-reset-alert.ts.
# Replaces the station's himmel-state-soak timer. Linux only (observe.sh needs flock and /proc).
set -uo pipefail

TASK_NAME="HIMMEL-StateFeed"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
CRONTAB_BIN="${STATE_FEED_CRONTAB:-crontab}"
RUNNER_DIR="${STATE_FEED_RUNNER_DIR:-${HOME:-}/.claude/state-feed-cadence}"
LOG="$RUNNER_DIR/state-feed-cadence.log"
OBSERVE="${STATE_FEED_OBSERVE:-$SCRIPT_DIR/observe.sh}"
HOLD_RELEASE="${STATE_FEED_HOLD_RELEASE:-$ROOT/scripts/handover/chief-kit/hold-auto-release.sh}"
RESET_ALERT="${STATE_FEED_RESET_ALERT:-$ROOT/scripts/telegram/codex-reset-alert.ts}"
GH_READ="${STATE_FEED_GH_READ:-$ROOT/scripts/lib/gh-read.sh}"
PR_JQ='.[] | [.number, .headRefName, .isDraft, .author.login, .isCrossRepository, .updatedAt, (([.statusCheckRollup[]? | select((.conclusion // .state) | IN("FAILURE","ERROR","TIMED_OUT","STARTUP_FAILURE"))] | length) + (if .mergeable == "CONFLICTING" then 1 else 0 end)), (.headRefOid // ""), .createdAt, ([.labels[]?.name] | join(","))] | @tsv'

# shellcheck source=../lib/crontab-locked-rmw.sh
. "$SCRIPT_DIR/../lib/crontab-locked-rmw.sh" || exit 2

resolve_primary() {
    local common
    [ -z "${STATE_FEED_ROOT:-}" ] || { printf '%s\n' "$STATE_FEED_ROOT"; return 0; }
    common="$(git -C "$SCRIPT_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1
    [ -n "$common" ] || return 1
    (cd "$(dirname "$common")" 2>/dev/null && pwd)
}

cmd_run() {
    local repo="" doc="${STATE_FEED_DOC:-}" rc=0 t0 mono0 prs prc=0 step
    while [ $# -gt 0 ]; do
        case "$1" in
            --repo|--doc) [ $# -ge 2 ] || { echo "ERR state-feed: $1 needs a value" >&2; return 1; }
                    case "$1" in --repo) repo="$2" ;; *) doc="$2" ;; esac; shift 2 ;;
            *) echo "ERR state-feed: unknown arg: $1" >&2; return 1 ;;
        esac
    done
    [ -n "$repo" ] || repo="$(resolve_primary)" || { echo "ERR state-feed: cannot resolve the repo" >&2; return 1; }
    t0=$SECONDS
    { read -r mono0 _ </proc/uptime; } 2>/dev/null || mono0=""

    prs="$(cd "$repo" && GH_READ_NO_MAIN_FALLBACK=1 timeout -k 2 60 "$GH_READ" pr list --limit 200 \
        --json number,headRefName,isDraft,author,isCrossRepository,updatedAt,statusCheckRollup,headRefOid,createdAt,labels,mergeable \
        --jq "$PR_JQ")" || prc=$?
    [ "$prc" -eq 0 ] || { prs=""; rc=1; echo "ERR state-feed: the PR list read failed (rc=$prc); feeding read-ok=0"; }
    step=(--repo-dir "$repo" --read-ok "$((prc == 0))" --limit 200 --tick-elapsed "$((SECONDS - t0))" --mono0 "$mono0" --ingest-now)
    [ -z "$doc" ] || step+=(--doc "$doc")
    printf '%s\n' "$prs" | timeout -k 10 360 bash "$OBSERVE" "${step[@]}" || { echo "ERR state-feed: observe/ingest failed"; rc=1; }

    timeout -k 2 120 bash "$HOLD_RELEASE" || { echo "ERR state-feed: hold-auto-release failed"; rc=1; }
    timeout -k 2 30 bun "$RESET_ALERT" </dev/null || echo "WARN state-feed: codex-reset-alert did not finish"
    if [ "$rc" -ne 0 ]; then
        bash "$ROOT/scripts/luna/cadence-alert.sh" fail state-feed "the state database feed failed (see the log)" "$LOG" \
            "the Status page shows data that is minutes to hours old" "read the log, then run the cadence's run verb by hand"
        return "$rc"
    fi
    bash "$ROOT/scripts/luna/cadence-alert.sh" clear state-feed
}

cron_read() {
    local err
    CRON_TAB=""
    command -v "$CRONTAB_BIN" >/dev/null 2>&1 || return 0
    if CRON_TAB="$(LC_ALL=C "$CRONTAB_BIN" -l 2>&1)"; then return 0; fi
    err="$CRON_TAB"; CRON_TAB=""
    case "$err" in
        *"no crontab"*) return 0 ;;
        *) echo "ERR state-feed: cannot read the crontab: $err" >&2; return 1 ;;
    esac
}
cron_entry() { printf '%s\n' "$CRON_TAB" | grep -F "# $TASK_NAME" | grep -v '^[[:space:]]*#' || true; }

ARM_FORCE=0
ARM_ENTRY=""
arm_edit() {
    [ -z "$(cron_entry)" ] || [ "$ARM_FORCE" -eq 1 ] || return 3
    { printf '%s\n' "$CRON_TAB" | { grep -vF "# $TASK_NAME" || true; } | sed '/^$/d'; printf '%s\n' "$ARM_ENTRY"; }
}
disarm_edit() { { printf '%s\n' "$CRON_TAB" | grep -vF "# $TASK_NAME" || true; }; }

cmd_arm() {
    local every=5 force=0 dry=0 doc="" root runner bash_bin entry guard_rc=0 rc
    while [ $# -gt 0 ]; do
        case "$1" in
            --every-min|--doc) [ $# -ge 2 ] || { echo "ERR state-feed: $1 needs a value" >&2; return 1; }
                    case "$1" in --every-min) every="$2" ;; *) doc="$2" ;; esac; shift 2 ;;
            --force) force=1; shift ;;
            --dry-run) dry=1; shift ;;
            *) echo "ERR state-feed: unknown arg: $1" >&2; return 1 ;;
        esac
    done
    [[ "$every" =~ ^([1-9]|[1-5][0-9])$ ]] || { echo "ERR state-feed: --every-min must be 1-59, got: $every" >&2; return 1; }
    [ -z "$doc" ] || [[ "$doc" == /* ]] || { echo "ERR state-feed: --doc must be an absolute path" >&2; return 1; }
    command -v "$CRONTAB_BIN" >/dev/null 2>&1 || { echo "ERR state-feed: '$CRONTAB_BIN' not on PATH" >&2; return 2; }
    root="$(resolve_primary)" || { echo "ERR state-feed: cannot resolve the primary checkout" >&2; return 2; }
    bash_bin="$(command -v bash)"
    cron_read || return 4
    if [ -n "$(cron_entry)" ] && [ "$force" -eq 0 ]; then
        echo "ERR state-feed: already armed: $TASK_NAME (use --force to replace)" >&2
        return 3
    fi
    runner="$RUNNER_DIR/state-feed-cadence.sh"
    entry="*/$every * * * * \"${runner//%/\\%}\" # $TASK_NAME"
    ARM_FORCE="$force"; ARM_ENTRY="$entry"
    if [ "$dry" -eq 1 ]; then
        echo "DRY state-feed: would write $runner and install: $entry"
        return 0
    fi
    bash "$SCRIPT_DIR/../lib/test-run-guard" check --tool "$CRONTAB_BIN" state-feed-arm "$RUNNER_DIR" || guard_rc=$?
    [ "$guard_rc" -ne 77 ] || return 77
    mkdir -p "$RUNNER_DIR" || return 4
    # shellcheck disable=SC2016  # the runner's own $log and $rc must stay literal
    {
        printf '#!/usr/bin/env bash\n# state-feed-cadence runner — generated by state-feed-cadence.sh arm\n'
        printf 'PATH=%q\nexport PATH\n' "$PATH"
        printf 'log=%q\n' "$LOG"
        printf '[ -n "$(find "$log" -size +1024k 2>/dev/null)" ] && mv -f "$log" "$log.prev"\n'
        printf 'echo "[fired $(date "+%%F %%T")]" >> "$log"\n'
        printf 'nice -n 15 ionice -c3 flock -n %q ' "$RUNNER_DIR/run.lock"
        printf '%q %q run --repo %q' "$bash_bin" "$root/scripts/state/state-feed-cadence.sh" "$root"
        [ -z "$doc" ] || printf ' --doc %q' "$doc"
        printf ' >> "$log" 2>&1\n'
        printf 'rc=$?\necho "[exit rc=$rc]" >> "$log"\nexit "$rc"\n'
    } > "$runner.new" || { rm -f "$runner.new"; echo "ERR state-feed: cannot write the runner $runner.new" >&2; return 4; }
    chmod +x "$runner.new" || { rm -f "$runner.new"; echo "ERR state-feed: cannot chmod the runner $runner.new" >&2; return 4; }
    [ -f "$root/scripts/state/state-feed-cadence.sh" ] || { rm -f "$runner.new"; echo "ERR state-feed: $root has no scripts/state/state-feed-cadence.sh yet; arm from a checkout that has it" >&2; return 2; }
    crontab_locked_rmw "$CRONTAB_BIN" arm_edit || {
        rc=$?
        rm -f "$runner.new"
        case "$rc" in
            3) echo "ERR state-feed: already armed: $TASK_NAME (use --force to replace)" >&2 ;;
            *) echo "ERR state-feed: crontab install failed" >&2; rc=4 ;;
        esac
        return "$rc"
    }
    mv -f "$runner.new" "$runner" || { rm -f "$runner.new"; echo "ERR state-feed: cannot install the runner $runner" >&2; return 4; }
    echo "state-feed ARMED: every $every min — $runner"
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
    case "${1:-}" in
        '') ;;
        --dry-run) dry=1 ;;
        *) echo "ERR state-feed: unknown arg: $1" >&2; return 1 ;;
    esac
    cron_read || return 4
    if [ -z "$(cron_entry)" ]; then echo "state-feed: nothing armed — disarm is a no-op"; return 0; fi
    if [ "$dry" -eq 1 ]; then echo "DRY state-feed: would remove the $TASK_NAME crontab entry"; return 0; fi
    bash "$SCRIPT_DIR/../lib/test-run-guard" check --tool "$CRONTAB_BIN" state-feed-disarm "$RUNNER_DIR" || guard_rc=$?
    [ "$guard_rc" -ne 77 ] || return 77
    crontab_locked_rmw "$CRONTAB_BIN" disarm_edit || { echo "ERR state-feed: crontab write failed" >&2; return 4; }
    cron_read || return 4
    [ -n "$(cron_entry)" ] || rm -f "$RUNNER_DIR/state-feed-cadence.sh"
    echo "state-feed: disarmed"
}

sub="${1:-}"; [ $# -gt 0 ] && shift
case "$sub" in
    run) cmd_run "$@" ;;
    arm) cmd_arm "$@" ;;
    status) cmd_status ;;
    disarm) cmd_disarm "$@" ;;
    *) echo "Usage: state-feed-cadence.sh <run|arm|status|disarm>" >&2; exit 1 ;;
esac
