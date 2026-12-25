#!/usr/bin/env bash
# state-feed-cadence.sh — the state-database feed every 5 minutes and the hourly chores the old tick did, without a chief tick.
# run: open PRs -> observe.sh --ingest-now, hold-auto-release.sh, codex-reset-alert.ts. run-hourly: worktree prune, plan index, once a day the worktree report.
# Replaces the station's himmel-state-soak timer. Linux only (observe.sh needs flock and /proc).
set -uo pipefail

FEED_TASK="HIMMEL-StateFeed"
CHORES_TASK="HIMMEL-StateChores"
CHECKS_TASK="HIMMEL-StateChecks"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
CRONTAB_BIN="${STATE_FEED_CRONTAB:-crontab}"
RUNNER_DIR="${STATE_FEED_RUNNER_DIR:-${HOME:-}/.claude/state-feed-cadence}"
STATE_DIR="${STATE_FEED_STATE_DIR:-${HOME:-}/.himmel/state/state-feed}"
LOG="$RUNNER_DIR/state-feed-cadence.log"
OBSERVE="${STATE_FEED_OBSERVE:-$SCRIPT_DIR/observe.sh}"
HOLD_RELEASE="${STATE_FEED_HOLD_RELEASE:-$ROOT/scripts/handover/chief-kit/hold-auto-release.sh}"
RESET_ALERT="${STATE_FEED_RESET_ALERT:-$ROOT/scripts/telegram/codex-reset-alert.ts}"
GH_READ="${STATE_FEED_GH_READ:-$ROOT/scripts/lib/gh-read.sh}"
WORKTREE="${STATE_FEED_WORKTREE:-$ROOT/scripts/worktree.sh}"
PLAN_INDEX="${STATE_FEED_PLAN_INDEX:-$ROOT/scripts/roadmap/plan-index.sh}"
CHECKS="${STATE_FEED_CHECKS:-$SCRIPT_DIR/station-checks.sh}"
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

alert_fail() {
    bash "$ROOT/scripts/luna/cadence-alert.sh" fail "$1" "$2" "$LOG" "$3" "read the log, then run the cadence's $4 verb by hand"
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
        alert_fail state-feed "the state database feed failed (see the log)" "the Status page shows data that is minutes to hours old" run
        return "$rc"
    fi
    bash "$ROOT/scripts/luna/cadence-alert.sh" clear state-feed
}

plan_args() {
    local plan="${STATE_FEED_PLAN_DIR:-}" mirror="${STATE_FEED_MIRROR_DIR:-}" repo_name d
    if [ -z "$plan" ]; then
        . "$ROOT/scripts/lib/load-dotenv.sh" 2>/dev/null && load_dotenv HANDOVER_DIR USER_SLUG 2>/dev/null
        . "$ROOT/scripts/lib/handover-path.sh" 2>/dev/null
        repo_name="$(basename "$1")"
        for d in "$(handover_root 2>/dev/null)/${USER_SLUG:-}/$repo_name"/specs/plan/*-3882; do [ -d "$d" ] && plan="$d"; done
    fi
    if [ -z "$mirror" ]; then
        . "$ROOT/scripts/lib/jira-project.sh" 2>/dev/null && mirror="$(jira_mirror_dir 2>/dev/null)"
    fi
    [ -d "$plan" ] || return 1
    PLAN_ARGS=(--plan-dir "$plan")
    [ -z "$mirror" ] || PLAN_ARGS+=(--watch "$mirror")
}

daily_report() {
    local repo="$1" prs="$2" now="$3" stamp="$STATE_DIR/report-last" count="$STATE_DIR/report-timeouts" rrc=0 n=0
    [ -z "$(find "$stamp" -mmin -1435 2>/dev/null)" ] || return 0
    touch -d "@$now" "$stamp" || return 1
    (cd "$repo" && timeout -k 5 1800 bash "$WORKTREE" prune --accounting-only --pr-cache "$prs" </dev/null) || rrc=$?
    case "$rrc" in
        0) rm -f "$count"; bash "$ROOT/scripts/luna/cadence-alert.sh" clear state-chores-report ;;
        124|137)
            [ ! -r "$count" ] || n="$(cat "$count")"
            case "$n" in ''|*[!0-9]*) n=0 ;; esac
            n=$((n + 1)); echo "$n" >"$count"
            echo "WARN state-feed: the daily worktree report ran out of time ($n in a row); the cleanup is not affected"
            [ "$n" -lt 3 ] || alert_fail state-chores-report "the daily worktree report ran out of time three days in a row" "nobody sees which work folders are kept or which branches never landed" run-hourly ;;
        *) rm -f "$count"; echo "ERR state-feed: worktree prune failed (step: report, rc=$rrc)"; return 1 ;;
    esac
}

cmd_run_hourly() {
    local repo="" rc=0 prs ttl=1800 now prc=0 why failed=""
    now="$(date +%s)"
    while [ $# -gt 0 ]; do
        case "$1" in
            --repo) [ $# -ge 2 ] || { echo "ERR state-feed: $1 needs a value" >&2; return 1; }; repo="$2"; shift 2 ;;
            *) echo "ERR state-feed: unknown arg: $1" >&2; return 1 ;;
        esac
    done
    [ -n "$repo" ] || repo="$(resolve_primary)" || { echo "ERR state-feed: cannot resolve the repo" >&2; return 1; }
    mkdir -p "$STATE_DIR" || return 1
    prs="$STATE_DIR/wt-prs"
    if [ -z "$(find "$prs" -size +0 -mmin -$((ttl / 60)) 2>/dev/null)" ]; then
        if (cd "$repo" && timeout -k 5 900 bash "$WORKTREE" pr-cache >"$prs.tmp.$$" 2>/dev/null) && mv -f "$prs.tmp.$$" "$prs"; then
            :
        else
            rm -f "$prs.tmp.$$"; echo "ERR state-feed: worktree pr-cache failed; no prune this hour"; rc=1; prs=""; failed="$failed pr-cache"
        fi
    fi
    if [ -s "$prs" ]; then
        (cd "$repo" && timeout -k 5 600 bash "$WORKTREE" prune --time-budget 240 --no-accounting --pr-cache "$prs" </dev/null) || prc=$?
        if [ "$prc" -ne 0 ]; then
            case "$prc" in 124|137) why="cut off after 600s" ;; *) why="rc=$prc" ;; esac
            echo "ERR state-feed: worktree prune failed (step: cleanup, $why)"; rc=1; failed="$failed cleanup"
        fi
    fi

    if plan_args "$repo"; then
        if ! bash "$PLAN_INDEX" --check "${PLAN_ARGS[@]}" >/dev/null 2>&1; then
            timeout -k 5 600 bash "$PLAN_INDEX" --refresh "${PLAN_ARGS[@]}" || { echo "ERR state-feed: plan index refresh failed"; rc=1; failed="$failed plan-index"; }
        fi
    else
        echo "WARN state-feed: no roadmap plan directory; plan index skipped"
    fi
    if [ -s "$prs" ]; then
        daily_report "$repo" "$prs" "$now" || { rc=1; failed="$failed report"; }
    fi
    if [ "$rc" -ne 0 ]; then
        alert_fail state-chores "the hourly state chores failed at:$failed (see the log)" "old worktrees or the roadmap-plan search index go stale" run-hourly
        return "$rc"
    fi
    bash "$ROOT/scripts/luna/cadence-alert.sh" clear state-chores
}

cmd_run_checks() {
    [ "${1:-}" = --repo ] && [ $# -eq 2 ] || { echo "ERR state-feed: run-checks needs --repo DIR" >&2; return 1; }
    if ! bash "$CHECKS" run --repo "$2"; then
        alert_fail state-checks "the station checks failed (see the log)" "red main, stuck pull requests and forgotten machines go unreported" run-checks
        return 1
    fi
    bash "$ROOT/scripts/luna/cadence-alert.sh" clear state-checks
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
cron_entry() { printf '%s\n' "$CRON_TAB" | grep -F "# $1" | grep -v '^[[:space:]]*#' || true; }

ARM_FORCE=0
ARM_ENTRY=""
ARM_TASK=""
arm_edit() {
    [ -z "$(cron_entry "$ARM_TASK")" ] || [ "$ARM_FORCE" -eq 1 ] || return 3
    { printf '%s\n' "$CRON_TAB" | { grep -vF "# $ARM_TASK" || true; } | sed '/^$/d'; printf '%s\n' "$ARM_ENTRY"; }
}
disarm_edit() { { printf '%s\n' "$CRON_TAB" | grep -vF "# $ARM_TASK" || true; }; }

install_job() {
    local task="$1" sched="$2" verb="$3" file="$4" root="$5" doc="$6" runner bash_bin rc v
    runner="$RUNNER_DIR/$file"
    bash_bin="$(command -v bash)"
    ARM_TASK="$task"
    ARM_ENTRY="$sched \"${runner//%/\\%}\" # $task"
    # shellcheck disable=SC2016
    {
        printf '#!/usr/bin/env bash\n# state-feed-cadence runner — generated by state-feed-cadence.sh arm\n'
        printf 'PATH=%q\nexport PATH\n' "$PATH"
        for v in GCP_WORKER_PROJECT GCP_RUNNERS_PROJECT GCP_RUNNERS_SA; do
            [ -z "${!v:-}" ] || printf '%s=%q\nexport %s\n' "$v" "${!v}" "$v"
        done
        printf 'log=%q\n' "$LOG"
        printf '[ -n "$(find "$log" -size +1024k 2>/dev/null)" ] && mv -f "$log" "$log.prev"\n'
        printf 'echo "[fired $(date "+%%F %%T") %s]" >> "$log"\n' "$verb"
        printf 'nice -n 15 ionice -c3 flock -n %q ' "$RUNNER_DIR/$verb.lock"
        printf '%q %q %s --repo %q' "$bash_bin" "$root/scripts/state/state-feed-cadence.sh" "$verb" "$root"
        [ -z "$doc" ] || printf ' --doc %q' "$doc"
        printf ' >> "$log" 2>&1\n'
        printf 'rc=$?\necho "[exit rc=$rc]" >> "$log"\nexit "$rc"\n'
    } > "$runner.new" || { rm -f "$runner.new"; echo "ERR state-feed: cannot write the runner $runner.new" >&2; return 4; }
    chmod +x "$runner.new" || { rm -f "$runner.new"; echo "ERR state-feed: cannot chmod the runner $runner.new" >&2; return 4; }
    crontab_locked_rmw "$CRONTAB_BIN" arm_edit || {
        rc=$?
        rm -f "$runner.new"
        case "$rc" in
            3) echo "ERR state-feed: already armed: $task (use --force to replace)" >&2 ;;
            *) echo "ERR state-feed: crontab install failed" >&2; rc=4 ;;
        esac
        return "$rc"
    }
    mv -f "$runner.new" "$runner" || { rm -f "$runner.new"; echo "ERR state-feed: cannot install the runner $runner" >&2; return 4; }
}

cmd_arm() {
    local every=5 force=0 dry=0 doc="" root guard_rc=0 rc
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
    cron_read || return 4
    if [ "$force" -eq 0 ] && { [ -n "$(cron_entry "$FEED_TASK")" ] || [ -n "$(cron_entry "$CHORES_TASK")" ] || [ -n "$(cron_entry "$CHECKS_TASK")" ]; }; then
        echo "ERR state-feed: already armed: $FEED_TASK, $CHORES_TASK or $CHECKS_TASK (use --force to replace)" >&2
        return 3
    fi
    if [ "$dry" -eq 1 ]; then
        echo "DRY state-feed: would install $FEED_TASK (*/$every * * * *), $CHORES_TASK (17 * * * *) and $CHECKS_TASK (*/15 * * * *) under $RUNNER_DIR"
        return 0
    fi
    [ -f "$root/scripts/state/state-feed-cadence.sh" ] || { echo "ERR state-feed: $root has no scripts/state/state-feed-cadence.sh yet; arm from a checkout that has it" >&2; return 2; }
    [ "$(timeout -k 5 30 bash "$root/scripts/state/state-feed-cadence.sh" knows run-checks 2>/dev/null </dev/null)" = yes ] || { echo "ERR state-feed: the script in $root does not know run-checks yet; update that checkout, then arm" >&2; return 2; }
    bash "$SCRIPT_DIR/../lib/test-run-guard" check --tool "$CRONTAB_BIN" state-feed-arm "$RUNNER_DIR" || guard_rc=$?
    [ "$guard_rc" -ne 77 ] || return 77
    mkdir -p "$RUNNER_DIR" || return 4
    ARM_FORCE="$force"
    install_job "$FEED_TASK" "*/$every * * * *" run state-feed-cadence.sh "$root" "$doc" || return $?
    install_job "$CHORES_TASK" "17 * * * *" run-hourly state-chores-cadence.sh "$root" "" || { rc=$?; echo "ERR state-feed: the feed is armed but the hourly chores are not" >&2; return "$rc"; }
    install_job "$CHECKS_TASK" "*/15 * * * *" run-checks state-checks-cadence.sh "$root" "" || { rc=$?; echo "ERR state-feed: the feed and chores are armed but the station checks are not" >&2; return "$rc"; }
    echo "state-feed ARMED: feed every $every min, chores hourly at :17, station checks every 15 min — $RUNNER_DIR"
}

cmd_status() {
    local task
    cron_read || return 1
    for task in "$FEED_TASK" "$CHORES_TASK" "$CHECKS_TASK"; do
        if [ -n "$(cron_entry "$task")" ]; then echo "ARMED      $task ($(cron_entry "$task" | awk '{print $1, $2, $3, $4, $5}'))"
        else echo "not armed  $task"; fi
    done
    if [ -f "$LOG" ]; then
        echo "  run log    $LOG (last write: $(date -r "$LOG" '+%F %H:%M'))"
        echo "             last line: $(tail -n 1 "$LOG")"
    fi
    return 0
}

cmd_disarm() {
    local dry=0 guard_rc=0 task
    case "${1:-}" in
        '') ;;
        --dry-run) dry=1 ;;
        *) echo "ERR state-feed: unknown arg: $1" >&2; return 1 ;;
    esac
    cron_read || return 4
    if [ -z "$(cron_entry "$FEED_TASK")" ] && [ -z "$(cron_entry "$CHORES_TASK")" ] && [ -z "$(cron_entry "$CHECKS_TASK")" ]; then echo "state-feed: nothing armed — disarm is a no-op"; return 0; fi
    if [ "$dry" -eq 1 ]; then echo "DRY state-feed: would remove the $FEED_TASK, $CHORES_TASK and $CHECKS_TASK crontab entries"; return 0; fi
    bash "$SCRIPT_DIR/../lib/test-run-guard" check --tool "$CRONTAB_BIN" state-feed-disarm "$RUNNER_DIR" || guard_rc=$?
    [ "$guard_rc" -ne 77 ] || return 77
    for task in "$FEED_TASK" "$CHORES_TASK" "$CHECKS_TASK"; do
        ARM_TASK="$task"
        crontab_locked_rmw "$CRONTAB_BIN" disarm_edit || { echo "ERR state-feed: crontab write failed" >&2; return 4; }
    done
    cron_read || return 4
    [ -n "$(cron_entry "$FEED_TASK")" ] || rm -f "$RUNNER_DIR/state-feed-cadence.sh"
    [ -n "$(cron_entry "$CHORES_TASK")" ] || rm -f "$RUNNER_DIR/state-chores-cadence.sh"
    [ -n "$(cron_entry "$CHECKS_TASK")" ] || rm -f "$RUNNER_DIR/state-checks-cadence.sh"
    echo "state-feed: disarmed"
}

sub="${1:-}"; [ $# -gt 0 ] && shift
case "$sub" in
    run) cmd_run "$@" ;;
    run-hourly) cmd_run_hourly "$@" ;;
    run-checks) cmd_run_checks "$@" ;;
    arm) cmd_arm "$@" ;;
    status) cmd_status ;;
    knows) [ "${1:-}" = run-checks ] && echo yes ;;
    disarm) cmd_disarm "$@" ;;
    *) echo "Usage: state-feed-cadence.sh <run|run-hourly|run-checks|arm|status|disarm>" >&2; exit 1 ;;
esac
