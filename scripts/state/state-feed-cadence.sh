#!/usr/bin/env bash
# state-feed-cadence.sh — the state-database feed every 5 minutes and the hourly chores the old tick did, without a chief tick.
# run: threads that stand still -> lost-runs.sh --wake, open PRs -> observe.sh --ingest-now, merged PRs -> merge records and their tickets set to Done, hold-auto-release.sh, codex-reset-alert.ts, red-main.sh look, phase-watch.sh look, one version count an hour. run-hourly: test run import, worktree inventory and prune, plan index, daily worktree report.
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
DIGEST="${STATE_FEED_DIGEST:-$ROOT/scripts/telegram/operator-digest.ts}"
GH_READ="${STATE_FEED_GH_READ:-$ROOT/scripts/lib/gh-read.sh}"
WORKTREE="${STATE_FEED_WORKTREE:-$ROOT/scripts/worktree.sh}"
PLAN_INDEX="${STATE_FEED_PLAN_INDEX:-$ROOT/scripts/roadmap/plan-index.sh}"
CHECKS="${STATE_FEED_CHECKS:-$SCRIPT_DIR/station-checks.sh}"
IMPORT_WORK="${STATE_FEED_IMPORT_WORK:-$SCRIPT_DIR/import-work.mjs}"
IMPORT_RUNS="${STATE_FEED_IMPORT_RUNS:-$SCRIPT_DIR/import-runs.mjs}"
TREE_ROWS="${STATE_FEED_TREE_ROWS:-$SCRIPT_DIR/tree-rows.mjs}"
LINE_PASS="${STATE_FEED_LINE_PASS:-$ROOT/scripts/handover/line-pass.sh}"
RED_MAIN="${STATE_FEED_RED_MAIN:-$ROOT/scripts/handover/red-main.sh}"
PHASE_WATCH="${STATE_FEED_PHASE_WATCH:-$ROOT/scripts/himmel/phase-watch.sh}"
LOST_RUNS="${STATE_FEED_LOST_RUNS:-$ROOT/scripts/t3/lost-runs.sh}"
PR_JQ='.[] | [.number, .headRefName, .isDraft, .author.login, .isCrossRepository, .updatedAt, 0, (.headRefOid // ""), .createdAt, ""] | @tsv'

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

read_prs() {
    local repo="$1" errf="$2" try
    PR_TIMEOUT="${STATE_FEED_READ_TIMEOUT:-30}"
    case "$PR_TIMEOUT" in ''|*[!0-9]*|0) PR_TIMEOUT=30 ;; esac
    for try in 1 2; do
        PR_RC=0
        PR_ROWS="$(cd "$repo" && GH_READ_NO_MAIN_FALLBACK=1 timeout -k 2 "$PR_TIMEOUT" "$GH_READ" pr list --limit 200 \
            --json number,headRefName,isDraft,author,isCrossRepository,updatedAt,headRefOid,createdAt \
            --jq "$PR_JQ" 2>"$errf")" || PR_RC=$?
        cat "$errf" >&2
        [ "$PR_RC" -ne 0 ] || return 0
        echo "WARN state-feed: PR list read $try of 2 failed (rc=$PR_RC)"
    done
    PR_ROWS=""
    PR_CAUSE="$(tail -n 1 "$errf")"
    case "$PR_RC" in 124|137) PR_CAUSE="no answer within ${PR_TIMEOUT}s" ;; esac
}

read_alarm() {
    local after="${STATE_FEED_ALARM_AFTER:-3}" n now good age="no good answer yet"
    case "$after" in ''|*[!0-9]*|0) after=3 ;; esac
    now="$(date +%s)"
    if [ "$PR_RC" -eq 0 ]; then
        rm -f "$STATE_DIR/read-misses"
        printf '%s\n' "$now" >"$STATE_DIR/read-good"
        bash "$ROOT/scripts/luna/cadence-alert.sh" clear state-feed-read
        return 0
    fi
    n="$(cat "$STATE_DIR/read-misses" 2>/dev/null)"
    case "$n" in ''|*[!0-9]*) n=0 ;; esac
    n=$((n + 1))
    printf '%s\n' "$n" >"$STATE_DIR/read-misses" || n="$after"
    [ "$n" -ge "$after" ] || return 0
    good="$(cat "$STATE_DIR/read-good" 2>/dev/null)"
    case "$good" in ''|*[!0-9]*) ;; *) age="last good answer $(( (now - good) / 60 )) min ago" ;; esac
    CADENCE_ALERT_KIND=cadence:state-feed alert_fail state-feed-read "GitHub gave no pull request list" "$n runs in a row without one, $age; last error: ${PR_CAUSE:-none printed}" run
}

work_dir() {
    [ -z "${STATE_FEED_WORK_DIR:-}" ] || { printf '%s\n' "$STATE_FEED_WORK_DIR"; return 0; }
    (
        . "$ROOT/scripts/lib/load-dotenv.sh" 2>/dev/null && load_dotenv HANDOVER_DIR USER_SLUG 2>/dev/null
        . "$ROOT/scripts/lib/handover-path.sh" 2>/dev/null
        printf '%s\n' "$(handover_root 2>/dev/null)/${USER_SLUG:-}/$(basename "$1")/specs/status"
    )
}

stuck_threads() {
    local nwo db="${T3_SEND_DB:-${T3CODE_HOME:-${HOME:-}/.t3}/userdata/statev2.sqlite}" cp="${CP_STATE_DIR:-${HOME:-}/.himmel/state/cp}" chief args
    args=(--report "$STATE_DIR/waiting-threads.json")
    [ -e "$cp/off.wake-threads" ] || args+=(--wake --off-file "$cp/off.wake-threads")
    [ -e "$db" ] || { rm -f "$STATE_DIR/waiting-threads.json"; return 0; }
    nwo="$(git -C "$1" remote get-url origin 2>/dev/null | sed -E 's#\.git$##; s#.*[:/]([^/:]+/[^/]+)$#\1#')"
    chief="$(jq -r --arg n "$nwo" '[.chiefs[] | select(.state == "active" and .mode == "t3" and .primary == true and ((.nwo // "") | ascii_downcase) == ($n | ascii_downcase))] | max_by(.registered_epoch) | .threadId // empty' \
        "$cp/chief-target.json" 2>/dev/null)" || chief=""
    [ -z "$chief" ] || args+=(--chief-thread "$chief")
    HIMMEL_CHIEF_THREAD_ID="" T3_SEND_PROJECT="$1" timeout -k 5 60 bash "$LOST_RUNS" "${args[@]}" </dev/null || echo "WARN state-feed: the look for threads that stand still did not finish"
}

version_count() (
    local cli="$SCRIPT_DIR/himmel-state.mjs" due counted version came_in finished left mirror project
    export NODE_NO_WARNINGS=1
    due="$(timeout -k 2 30 node "$cli" version-count due)" || return 1
    [ "$due" = yes ] || return 0
    # shellcheck source=../lib/jira-project.sh
    . "$ROOT/scripts/lib/jira-project.sh" || return 1
    project="$(jira_project_key)"
    mirror="${STATE_FEED_MIRROR_DIR:-$(jira_mirror_dir)}"
    counted="$(timeout -k 5 120 bun "$SCRIPT_DIR/version-count.ts" "$mirror" "$project" </dev/null)" || return 1
    [ -n "$counted" ] || return 0
    IFS=$'\t' read -r version came_in finished left <<<"$counted"
    timeout -k 5 60 node "$cli" version-count record "$version" "$came_in" "$finished" "$left" >/dev/null
)

version_count_step() {
    local said="$STATE_DIR/version-count.said" msg
    msg="$(version_count 2>&1)" || msg="${msg:+$msg$'\n'}WARN state-feed: the version count was not recorded"
    [ -z "$msg" ] || [ "$msg" = "$(cat "$said" 2>/dev/null)" ] || printf '%s\n' "$msg"
    { mkdir -p "$STATE_DIR" && printf '%s\n' "$msg" >"$said"; } || true
}

cmd_run() {
    local repo="" doc="${STATE_FEED_DOC:-}" rc=0 t0 mono0 errf step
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

    errf="$STATE_DIR/read.err"
    mkdir -p "$STATE_DIR" && [ -w "$STATE_DIR" ] || errf=/dev/null
    read_prs "$repo" "$errf"
    [ "$PR_RC" -eq 0 ] || echo "ERR state-feed: the PR list read failed (rc=$PR_RC); feeding read-ok=0"
    read_alarm
    stuck_threads "$repo"
    [ ! -e "${STATE_FEED_MIGRATE_SWITCH:-${HOME:-}/.himmel/state/cp/on.state-migrate}" ] \
        || timeout -k 5 120 node "${STATE_FEED_STATE_CLI:-$SCRIPT_DIR/himmel-state.mjs}" migrate pending || { echo "ERR state-feed: the schema migration failed"; rc=1; }
    step=(--repo-dir "$repo" --read-ok "$((PR_RC == 0))" --limit 200 --tick-elapsed "$((SECONDS - t0))" --mono0 "$mono0" --ingest-now)
    [ -z "$doc" ] || step+=(--doc "$doc")
    printf '%s\n' "$PR_ROWS" | timeout -k 10 360 bash "$OBSERVE" "${step[@]}" || { echo "ERR state-feed: observe/ingest failed"; rc=1; }
    local key
    # shellcheck source=../lib/jira-project.sh
    key="$(. "$ROOT/scripts/lib/jira-project.sh" && jira_project_configured && jira_project_key)"
    env ${key:+"JIRA_PROJECT_KEY=$key"} timeout -k 5 150 node "${STATE_FEED_STATE_CLI:-$SCRIPT_DIR/himmel-state.mjs}" import github-merges "$repo" "$STATE_DIR/merged-cursor.json" \
        || echo "WARN state-feed: merged pull requests were not recorded or their tickets not set; the next run asks again"
    timeout -k 5 120 node "${STATE_FEED_STATE_CLI:-$SCRIPT_DIR/himmel-state.mjs}" import github-pulls "$repo" \
        || echo "WARN state-feed: pull request rows were not updated; the next run asks again"
    local work
    work="$(work_dir "$repo")"
    timeout -k 5 120 node "$IMPORT_WORK" "$work" || { echo "ERR state-feed: the work lists were not imported whole"; rc=1; }
    timeout -k 5 120 node "$TREE_ROWS" sync --repo "$repo" --kept || echo "WARN state-feed: the branch rows were not brought up to date"
    timeout -k 2 60 bash "$LINE_PASS" || echo "WARN state-feed: line-pass failed"
    timeout -k 5 120 bash "$RED_MAIN" look || echo "WARN state-feed: the look for a red main failed"
    timeout -k 2 20 bash "$PHASE_WATCH" look || echo "WARN state-feed: the look at the safety program failed"

    timeout -k 2 120 bash "$HOLD_RELEASE" || { echo "ERR state-feed: hold-auto-release failed"; rc=1; }
    timeout -k 2 30 bun "$RESET_ALERT" </dev/null || echo "WARN state-feed: codex-reset-alert did not finish"
    work="${work%/}"
    timeout -k 2 30 bun "$DIGEST" "${work%/specs/status}" </dev/null || echo "WARN state-feed: operator digest pending"
    version_count_step
    [ "$rc" -ne 0 ] || [ "$PR_RC" -eq 0 ] || return 1
    if [ "$rc" -ne 0 ]; then
        alert_fail state-feed "the state database feed failed (see the log)" "the Status page shows data that is minutes to hours old" run
        return "$rc"
    fi
    bash "$ROOT/scripts/luna/cadence-alert.sh" clear state-feed
}

runs_dir() {
    [ -z "${STATE_FEED_RUNS_DIR:-}" ] || { printf '%s\n' "$STATE_FEED_RUNS_DIR"; return 0; }
    (
        . "$ROOT/scripts/lib/load-dotenv.sh" 2>/dev/null && load_dotenv STATE_FEED_RUNS_DIR 2>/dev/null
        printf '%s\n' "${STATE_FEED_RUNS_DIR:-}"
    )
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

check_worktree_growth() {
    local repo="$1" report="$2" count alarm last file key field
    grep -q '^clean-garden: prune summary — ' <<<"$report" || return 0
    key=$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir | git -C "$repo" hash-object --stdin) || return 1
    file="$STATE_DIR/wt-count-$key"
    count=$(git -C "$repo" worktree list --porcelain -z | {
        n=0
        while IFS= read -r -d '' field; do
            case "$field" in ("worktree "*) n=$((n + 1)) ;; esac
        done
        [ "$n" -gt 0 ] && printf '%s' "$((n - 1))"
    }) || return 1
    alarm=$(bash "$ROOT/scripts/lib/worktree-ceiling.sh" alarm) || return 1
    last="$count"
    if [ -f "$file" ]; then
        IFS= read -r last <"$file" || return 1
        case "$last" in ''|*[!0-9]*) return 1 ;; esac
    fi
    printf '%s\n' "$count" >"$file.$$" && mv -f "$file.$$" "$file" || return 1
    if [ "$count" -gt "$alarm" ] && [ "$count" -gt "$last" ] &&
        ! grep -Eq '^clean-garden: prune summary — ([1-9][0-9]* pruned|0 pruned, [1-9][0-9]* partial)' <<<"$report"; then
        echo "ERR state-feed: worktrees grew from $last to $count with no removal (alarm $alarm)"
        CADENCE_ALERT_KIND=cadence:state-chores alert_fail state-chores-pile "worktree count grew without a removal" "$last to $count linked worktrees, above the alarm of $alarm" run-hourly
        return 2
    fi
    bash "$ROOT/scripts/luna/cadence-alert.sh" clear state-chores-pile
}

daily_report() {
    local repo="$1" prs="$2" now="$3" stamp="$STATE_DIR/report-last" count="$STATE_DIR/report-timeouts" rrc=0 n=0
    [ -z "$(find "$stamp" -mmin -1435 2>/dev/null)" ] || return 0
    local stamp_time
    stamp_time=$(date -u -d "@$now" +%Y%m%d%H%M.%S 2>/dev/null || date -u -r "$now" +%Y%m%d%H%M.%S) || return 1
    TZ=UTC0 touch -t "$stamp_time" "$stamp" || return 1
    (cd "$repo" && timeout -k 5 1800 bash "$WORKTREE" prune --accounting-only --pr-cache "$prs" </dev/null) || rrc=$?
    case "$rrc" in
        0) rm -f "$count"; bash "$ROOT/scripts/luna/cadence-alert.sh" clear state-chores-report ;;
        124|137)
            [ ! -r "$count" ] || n="$(cat "$count")"
            case "$n" in ''|*[!0-9]*) n=0 ;; esac
            n=$((n + 1)); echo "$n" >"$count"
            echo "WARN state-feed: the daily worktree report ran out of time ($n in a row); the cleanup is not affected"
            [ "$n" -lt 3 ] || alert_fail state-chores-report "the daily worktree report ran out of time three days in a row" "nobody sees which work folders are kept or which branches never landed" run-hourly
            return 0 ;;
        *) rm -f "$count"; echo "ERR state-feed: worktree prune failed (step: report, rc=$rrc)"; return 1 ;;
    esac
}

cmd_run_hourly() {
    local repo="" rc=0 prs ttl=1800 report pile=0 runs now prc=0 why failed=""
    now="$(date +%s)"
    while [ $# -gt 0 ]; do
        case "$1" in
            --repo) [ $# -ge 2 ] || { echo "ERR state-feed: $1 needs a value" >&2; return 1; }; repo="$2"; shift 2 ;;
            *) echo "ERR state-feed: unknown arg: $1" >&2; return 1 ;;
        esac
    done
    [ -n "$repo" ] || repo="$(resolve_primary)" || { echo "ERR state-feed: cannot resolve the repo" >&2; return 1; }
    mkdir -p "$STATE_DIR" || return 1
    runs="$(runs_dir)"
    [ -z "$runs" ] || timeout -k 5 600 node "$IMPORT_RUNS" "$runs" || echo "WARN state-feed: test runs were not imported whole"
    prs="$STATE_DIR/wt-prs"
    if [ -z "$(find "$prs" -size +0 -mmin -$((ttl / 60)) 2>/dev/null)" ]; then
        if (cd "$repo" && timeout -k 5 900 bash "$WORKTREE" pr-cache >"$prs.tmp.$$" 2>/dev/null) && mv -f "$prs.tmp.$$" "$prs"; then
            :
        else
            rm -f "$prs.tmp.$$"; echo "ERR state-feed: worktree pr-cache failed; no prune this hour"; rc=1; prs=""; failed="$failed pr-cache"
        fi
    fi
    if [ -s "$prs" ] && ! timeout -k 5 600 node "$IMPORT_WORK" "$(work_dir "$repo")" "$repo" "$prs"; then
        echo "ERR state-feed: worktree inventory failed; no prune this hour"; rc=1; prs=""; failed="$failed inventory"
    fi
    if ! bash "$ROOT/scripts/lib/worktree-ceiling.sh" prune-allowed; then
        echo "state-feed: worktree clean-up is off (DOCTORCAD_WORKTREE_PRUNE); no prune this hour"
        prs=""
    elif [ -s "$prs" ]; then
        if report=$(cd "$repo" && timeout -k 5 600 bash "$WORKTREE" prune --time-budget 240 --no-accounting --pr-cache "$prs" </dev/null); then
            printf '%s\n' "$report"
            check_worktree_growth "$repo" "$report" || case "$?" in
                2) pile=1 ;;
                *) echo "ERR state-feed: could not check worktree growth"; rc=1; failed="$failed growth" ;;
            esac
        else
            prc=$?
            printf '%s\n' "$report"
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
    bash "$ROOT/scripts/luna/cadence-alert.sh" clear state-chores || return 1
    return "$pile"
}

room() {
    if [ "$2" = '?' ]; then echo "WARN state-feed: $1 could not be read, left as it was"
    elif [ -n "$2" ]; then bash "$ROOT/scripts/luna/cadence-alert.sh" fail "$1" "$2" "$LOG" "$3" "$4"
    else bash "$ROOT/scripts/luna/cadence-alert.sh" clear "$1"; fi
}

check_room() {
    local dir used disk="" unread="" scratch memory units unit list="$STATE_DIR/failed-backups"
    scratch="$(node -p 'require("os").tmpdir()')" || unread='?'
    for dir in / "$HOME" ${scratch:+"$scratch"}; do
        used="$(df -P "$dir" 2>/dev/null | awk 'NR == 2 { sub(/%/, "", $5); print $5 }')"
        case "$used" in '' | *[!0-9]*) unread='?'; continue ;; esac
        [ "$used" -lt "${STATE_FEED_DISK_LIMIT:-95}" ] || disk="${disk:+$disk, }$dir is $used % full"
    done
    memory="$(awk '/^MemTotal:/ { t = $2 } /^MemAvailable:/ { a = $2 } END { if (!t || a == "") printf "?"; else if (a * 100 < 5 * t) printf "only %d %% of the memory is free", a * 100 / t }' "${STATE_FEED_MEMINFO:-/proc/meminfo}" 2>/dev/null)" || memory='?'
    room disk-full "${disk:-$unread}" "new files cannot be written once it is full" "make room on it"
    room memory-full "$memory" "programs are ended when none is left" "end what uses the most"
    if ! units="$(systemctl --user list-units --failed --plain --no-legend '*backup*' 2>/dev/null)"; then
        room backup-failed '?'
        return 0
    fi
    units="$(printf '%s\n' "$units" | awk 'NF { print $1 }')"
    mkdir -p "$STATE_DIR" 2>/dev/null
    for unit in $units; do
        printf 'FAIL %s: the backup job %s failed, there is no new copy since then\n  → systemctl --user status %s\n' "$(printf '%s' "$unit" | tr -c 'A-Za-z0-9_-' '_')" "$unit" "$unit"
    done >"$list"
    if [ -z "$units" ] || ! bash "$ROOT/scripts/luna/cadence-alert.sh" findings backup-failed "$list"; then
        # shellcheck disable=SC2086 # unit names hold no space
        room backup-failed "${units:+a backup job failed: $(printf '%s ' $units)}" "there is no new copy since then" "read its status with systemctl --user status, then start it again"
    fi
}

cmd_run_checks() {
    [ "${1:-}" = --repo ] && [ $# -eq 2 ] || { echo "ERR state-feed: run-checks needs --repo DIR" >&2; return 1; }
    if [ "$2" -ef "$ROOT" ] && [ -f "$ROOT/scripts/audits/nightly.py" ]; then
        timeout -k 5 180 python3 "$ROOT/scripts/audits/nightly.py" --watch </dev/null || echo "WARN station audit delivery pending" >&2
    fi
    check_room
    if ! bash "$CHECKS" run --repo "$2"; then
        alert_fail state-checks "the station checks failed (see the log)" "red main, stuck pull requests and forgotten machines go unreported" run-checks
        return 1
    fi
    bash "$ROOT/scripts/luna/cadence-alert.sh" clear state-checks
}

cron_read() {
    CRON_TAB=""
    command -v "$CRONTAB_BIN" >/dev/null 2>&1 || return 0
    CRON_TAB="$(export LC_ALL=C; "$CRONTAB_BIN" -l 2>&1)" && return 0
    crontab_is_empty "$?" "$CRON_TAB" && { CRON_TAB=""; return 0; }
    echo "ERR state-feed: cannot read the crontab: $CRON_TAB" >&2; CRON_TAB=""; return 1
}
cron_entry() { printf '%s\n' "$CRON_TAB" | grep -F "# $1" | grep -v '^[[:space:]]*#' || true; }
cron_paused() { [ -z "$(cron_entry "$1")" ] && grep -qE "^[[:space:]]*#+([0-9]+#)?[[:space:]]*(@[a-z]+|[0-9*/,~-]+([[:space:]]+[0-9A-Za-z*/,~-]+){4})[[:space:]].*[[:space:]]# $1([[:space:]].*)?\$" <<<"$CRON_TAB"; }

ARM_FORCE=0
ARM_ENTRY=""
ARM_TASK=""
ARM_KEPT=""
ARM_KEPT_NAMES=""
RUNNER_VARS="GCP_WORKER_PROJECT GCP_RUNNERS_PROJECT GCP_RUNNERS_SA STATE_FEED_ALARM_AFTER HIMMEL_MERGE_QUEUE_DIR"
keep_runner_values() {
    local v line
    local -a files=()
    cron_paused "$FEED_TASK" || files+=("$RUNNER_DIR/state-feed-cadence.sh")
    cron_paused "$CHECKS_TASK" || files+=("$RUNNER_DIR/state-checks-cadence.sh")
    cron_paused "$CHORES_TASK" || files+=("$RUNNER_DIR/state-chores-cadence.sh")
    [ "${#files[@]}" -gt 0 ] || return 0
    for v in $RUNNER_VARS; do
        [ -z "${!v+set}" ] || continue
        line="$(grep -shm1 "^$v=" "${files[@]}")"
        [ -n "$line" ] || continue
        ARM_KEPT+="${line%%$'\n'*}"$'\n'"export $v"$'\n'
        ARM_KEPT_NAMES+=" $v"
    done
}
arm_edit() {
    [ -z "$(cron_entry "$ARM_TASK")" ] || [ "$ARM_FORCE" -eq 1 ] || return 3
    { printf '%s\n' "$CRON_TAB" | { grep -vF "# $ARM_TASK" || true; } | sed '/^$/d'; printf '%s\n' "$ARM_ENTRY"; }
}
disarm_edit() { { printf '%s\n' "$CRON_TAB" | grep -vF "# $ARM_TASK" || true; }; }

install_job() {
    local task="$1" sched="$2" verb="$3" file="$4" root="$5" doc="$6" runner bash_bin rc v
    if cron_paused "$task"; then
        echo "state-feed: $task is paused in the crontab, left as it is"
        return 0
    fi
    runner="$RUNNER_DIR/$file"
    bash_bin="$(command -v bash)"
    ARM_TASK="$task"
    ARM_ENTRY="$sched \"${runner//%/\\%}\" # $task"
    # shellcheck disable=SC2016
    {
        printf '#!/usr/bin/env bash\n# state-feed-cadence runner — generated by state-feed-cadence.sh arm\n'
        printf 'PATH=%q\nexport PATH\n' "$PATH"
        for v in $RUNNER_VARS; do
            [ -z "${!v:-}" ] || printf '%s=%q\nexport %s\n' "$v" "${!v}" "$v"
        done
        printf '%s' "$ARM_KEPT"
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
    [ "$force" -eq 0 ] || keep_runner_values
    if [ "$dry" -eq 1 ]; then
        echo "DRY state-feed: would install $FEED_TASK (*/$every * * * *), $CHORES_TASK (17 * * * *) and $CHECKS_TASK (*/15 * * * *) under $RUNNER_DIR"
        [ -z "$ARM_KEPT_NAMES" ] || echo "DRY state-feed: would keep from the runner before:$ARM_KEPT_NAMES"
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
    [ -z "$ARM_KEPT_NAMES" ] || echo "state-feed: kept from the runner before:$ARM_KEPT_NAMES"
}

cmd_status() {
    local task
    cron_read || return 1
    for task in "$FEED_TASK" "$CHORES_TASK" "$CHECKS_TASK"; do
        if [ -n "$(cron_entry "$task")" ]; then echo "ARMED      $task ($(cron_entry "$task" | awk '{print $1, $2, $3, $4, $5}'))"
        elif cron_paused "$task"; then echo "paused     $task"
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
