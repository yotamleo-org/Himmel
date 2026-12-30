#!/usr/bin/env bash
# Exit: 0 for every handled outcome (a hold, a skip and a failed run included);
# 1 when the tick cannot work (no primary checkout or main, an unreadable
# crontab, or a failed lock call); 2 on usage or an unarmed caller; 3 when keyword-lag.py is missing.
set -u

pmr_decide() {
    local now="$1" quiet="$2" max="$3" t newest="" oldest=""
    while read -r t; do
        [ -n "$t" ] || continue
        case "$t" in *[!0-9]*) return 2 ;; esac
        if [ -z "$newest" ] || [ "$t" -gt "$newest" ]; then newest="$t"; fi
        if [ -z "$oldest" ] || [ "$t" -lt "$oldest" ]; then oldest="$t"; fi
    done
    if [ -z "$newest" ]; then echo hold; return 0; fi
    if [ $((now - newest)) -ge "$quiet" ] || [ $((now - oldest)) -ge "$max" ]; then
        echo fire
    else
        echo hold
    fi
}

pmr_usage() {
    echo "usage: post-merge-refresh.sh --halves search | --decide <now> <quiet> <max> < times" >&2
    exit 2
}

case "${1:-}" in
    --decide)
        [ $# -eq 4 ] || pmr_usage
        for _a in "$2" "$3" "$4"; do
            case "$_a" in '' | *[!0-9]*) pmr_usage ;; esac
        done
        pmr_decide "$2" "$3" "$4"
        exit $?
        ;;
    --halves)
        [ $# -eq 2 ] || pmr_usage
        case "$2" in search | both | graph) ;; *) pmr_usage ;; esac
        if [ "${PMR_ARMED_PID:-}" != "$PPID" ]; then
            printf 'post-merge-refresh: ERR refused: parent process %s is not the armed runner\n' "$PPID" >&2
            exit 2
        fi
        # A runner armed before the code map left passes both or graph until the next update.
        [ "$2" != graph ] || exit 0
        ;;
    *) pmr_usage ;;
esac

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/qmd-bin.sh
. "$HERE/../lib/qmd-bin.sh"
# shellcheck source=scripts/lib/flow-run-ledger.sh
. "$HERE/../lib/flow-run-ledger.sh"

QUIET_SECS=90
MAX_WAIT_SECS=600
REFRESH_DEADLINE_SECS=900
LOAD_DEFER_MAX_SECS=1800
LOCK_ALERT_SECS=1800
SKIP_ALERT_COUNT=12
FLOW_TASK="HIMMEL-PostMergeRefresh"
STALE_SECS=7200
FETCH_SECS=1800

PMR_STATE="${PMR_STATE:-$HOME/.himmel/state/post-merge-refresh}"
PMR_ALERT="${PMR_ALERT:-$HERE/cadence-alert.sh}"
PMR_LAG="${PMR_LAG:-$HERE/keyword-lag.py}"
PMR_REINDEX_LOCK="${PMR_REINDEX_LOCK:-$HOME/.claude/qmd-cadence/qmd-reindex.log.lock}"
PMR_REINDEX="${PMR_REINDEX:-$HERE/qmd-reindex.sh}"
PMR_LOG="${PMR_LOG:-$HOME/.claude/qmd-cadence/post-merge-refresh.log}"
if [ -z "${PMR_PRIMARY:-}" ]; then
    _common=$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || _common=""
    PMR_PRIMARY="${_common%/.git}"
    [ -n "$PMR_PRIMARY" ] || PMR_PRIMARY="$HERE/../.."
fi

if command -v ionice >/dev/null 2>&1; then LOWPRIO=(ionice -c 3 nice -n 15); else LOWPRIO=(nice -n 15); fi

log() { printf 'post-merge-refresh: %s\n' "$*"; }
die() { printf 'post-merge-refresh: ERR %s\n' "$*" >&2; exit 1; }

pmr_now() {
    case "${PMR_NOW:-}" in
        '') date +%s ;;
        *[!0-9]*) cat "$PMR_NOW" 2>/dev/null || date +%s ;;
        *) printf '%s\n' "$PMR_NOW" ;;
    esac
}

st_get() {
    local v
    v=$(cat "$PMR_STATE/$1" 2>/dev/null || true)
    if [ -z "$v" ] && [ "$1" = qmd_head_sha ]; then v=$(cat "$PMR_STATE/qmd.sha" 2>/dev/null || true); fi
    printf '%s' "$v"
}
st_put() {
    { printf '%s\n' "$2" > "$PMR_STATE/$1.tmp.$$" && mv -f "$PMR_STATE/$1.tmp.$$" "$PMR_STATE/$1"; } 2>/dev/null \
        || die "cannot write $PMR_STATE/$1"
}
st_rm() { rm -f "$PMR_STATE/$1"; }

alert_fail() {
    local step="$1" reason="$2" cause="$3" action="$4"
    "$PMR_ALERT" fail "post-merge-$step" "$reason" "$PMR_LOG" "$cause" "$action" >/dev/null 2>&1 || true
}
alert_clear() { "$PMR_ALERT" clear "$1" >/dev/null 2>&1 || true; }

pmr_skip() {
    local reason="$1" prev prev_reason prev_count count
    log "keyword skip=$reason"
    prev=$(st_get keyword.skips)
    prev_reason="${prev%% *}"
    prev_count="${prev##* }"
    if [ "$prev_reason" = "$reason" ] && [ -n "$prev_count" ]; then count=$((prev_count + 1)); else count=1; fi
    st_put keyword.skips "$reason $count"
    if [ "$count" -ge "$SKIP_ALERT_COUNT" ]; then
        alert_fail keyword "skipping for $reason" "the keyword refresh has skipped for $reason $count ticks running" "read $PMR_LOG and clear the cause"
    fi
}

LOCK_TAKEN=0
LOCK_LIVE=1
LOCK_DEAD=2
LOCK_HELD=""
LOCK_TOKEN="$$-$(date +%s)"
lock_release() {
    if [ -n "$LOCK_HELD" ] && [ "$(cat "$LOCK_HELD/owner" 2>/dev/null)" = "$LOCK_TOKEN" ]; then
        rm -f "$LOCK_HELD/pid" "$LOCK_HELD/owner" "$LOCK_HELD/acquired"
        rmdir "$LOCK_HELD" 2>/dev/null || true
    fi
    LOCK_HELD=""
}
trap lock_release EXIT
trap 'lock_release; exit 143' INT TERM

lock_acquire() {
    local dir="$1" now="$2" pid
    if mkdir "$dir" 2>/dev/null; then
        LOCK_HELD="$dir"
        if printf '%s\n' "$$" > "$dir/pid" && printf '%s\n' "$LOCK_TOKEN" > "$dir/owner" \
            && printf '%s\n' "$now" > "$dir/acquired"; then
            return "$LOCK_TAKEN"
        fi
        lock_release
        die "could not stamp lock $dir"
    fi
    pid=$(cat "$dir/pid" 2>/dev/null || true)
    if [ -z "$pid" ]; then sleep 1; pid=$(cat "$dir/pid" 2>/dev/null || true); fi
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then return "$LOCK_LIVE"; fi
    return "$LOCK_DEAD"
}

load_is_high() {
    local load="${PMR_LOAD:-}" cores
    if [ -z "$load" ]; then
        load=$(cut -d' ' -f1 /proc/loadavg 2>/dev/null) || load=""
        [ -n "$load" ] || load=$(sysctl -n vm.loadavg 2>/dev/null | tr -d '{}' | awk '{print $1}')
        [ -n "$load" ] || load=0
    fi
    cores=$(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 1)
    awk -v l="$load" -v c="$cores" 'BEGIN { exit !(l + 0 >= c + 0) }'
}

reindex_lock_is_live() {
    local pid
    [ -d "$PMR_REINDEX_LOCK" ] || return 1
    pid=$(cat "$PMR_REINDEX_LOCK/pid" 2>/dev/null || true)
    [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null
}

collect_times() {
    local from="$1" to="$2" line cur="" got acc=""
    local paths=()
    while IFS= read -r line; do
        case "$line" in
            @*)
                if [ -n "$cur" ] && [ ${#paths[@]} -gt 0 ]; then
                    got=$(qmd_collection_indexes himmel "${paths[@]}") || return 1
                    [ -z "$got" ] || acc="$acc$cur"$'\n'
                fi
                cur="${line#@}"
                paths=()
                ;;
            '') ;;
            *) paths=("${paths[@]+"${paths[@]}"}" "$line") ;;
        esac
    done < <(git -C "$PMR_PRIMARY" -c core.quotepath=off log --first-parent -m --name-only --format=@%ct "$from..$to")
    if [ -n "$cur" ] && [ ${#paths[@]} -gt 0 ]; then
        got=$(qmd_collection_indexes himmel "${paths[@]}") || return 1
        [ -z "$got" ] || acc="$acc$cur"$'\n'
    fi
    printf '%s' "${acc%$'\n'}"
}

pmr_index() { printf '%s\n' "${QMD_INDEX_PATH:-${INDEX_PATH:-${XDG_CACHE_HOME:-$HOME/.cache}/qmd/index.sqlite}}"; }

index_writer_pid() {
    local ino
    [ -r /proc/locks ] || return 0
    ino=$(stat -c %i "$(pmr_index)-shm" 2>/dev/null) || return 0  # gnu-ok: past the /proc/locks guard, so Linux
    [ -n "$ino" ] || return 0
    awk -v ino="$ino" '$4 == "WRITE" && $7 == 120 && $6 ~ (":" ino "$") { print $5; exit }' /proc/locks 2>/dev/null
}

pmr_tree() {
    ps -A -o pid= -o ppid= | PMR_ROOTS="$*" awk '
        { live[$1] = 1; kids[$2] = kids[$2] " " $1 }
        END {
            q = ENVIRON["PMR_ROOTS"]
            while (q != "") {
                n = split(q, a, " "); q = ""
                for (i = 1; i <= n; i++) if (live[a[i]] && !seen[a[i]]++) { print a[i]; q = q kids[a[i]] }
            }
        }'
}

pmr_signal() { printf '%s\n' "$2" | xargs kill "-$1" 2>/dev/null; }

pmr_bounded() {
    local secs="$1" pid wd rc fired="$PMR_STATE/keyword.deadline.$$"
    shift
    rm -f "$fired"
    "$@" &
    pid=$!
    (
        sleep "$secs"
        marked=1
        : > "$fired" || marked=0
        tree=$(pmr_tree "$pid")
        if [ "$marked" -eq 0 ]; then pmr_signal KILL "$tree"; exit 0; fi
        pmr_signal TERM "$tree"
        left="${QMD_KILL_GRACE_SECS:-5}"
        case "$left" in ''|*[!0-9]*) left=5 ;; esac
        left=$((10#$left))
        while [ "$left" -gt 0 ]; do
            sleep 1
            tree=$(pmr_tree "$tree")
            left=$((left - 1))
        done
        pmr_signal KILL "$tree"
    ) >/dev/null 2>&1 &
    wd=$!
    wait "$pid"
    rc=$?
    if [ -e "$fired" ]; then
        wait "$wd"
        rm -f "$fired"
        return 124
    fi
    pmr_signal TERM "$(pmr_tree "$wd")"
    return "$rc"
}

CAP=()
pmr_cap_init() {
    CAP=()
    [ "${PMR_NO_CAP:-}" != 1 ] || return 0
    command -v systemd-run >/dev/null 2>&1 || return 0
    systemd-run --user --scope --quiet -p MemoryMax=4G -p CPUQuota=150% true >/dev/null 2>&1 || return 0
    CAP=(systemd-run --user --scope --quiet -p MemoryMax=4G -p CPUQuota=150%)
}

run_keyword() {
    local args=(--update-collection himmel)
    [ -z "${PMR_QMD:-}" ] || args=(--qmd-bin "$PMR_QMD" "${args[@]}")
    pmr_bounded "$REFRESH_DEADLINE_SECS" env QMD_SQLITE_BUSY_TIMEOUT=30000 \
        QMD_REINDEX_EMBED_MAX_SECS=$((REFRESH_DEADLINE_SECS - 60)) \
        "${CAP[@]+"${CAP[@]}"}" "${LOWPRIO[@]}" bash "$PMR_REINDEX" "${args[@]}"
}

flow_rows() {
    local started="$1" ended="$2" rc="$3" from="$4" to="$5" flow=post-merge-keyword fired_at ended_at run_id outcome
    fired_at=$(date -u -d "@$started" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$started" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || _fr_now_utc)
    ended_at=$(date -u -d "@$ended" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$ended" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || _fr_now_utc)
    run_id=$(flow_run_id "$flow" "$fired_at" "$$")
    outcome=$(flow_run_classify "$rc")
    flow_run_append "$(flow_run_row_start "$flow" "$run_id" "$fired_at" "$(hostname 2>/dev/null || echo unknown)" "" "" "$FLOW_TASK" "$PMR_LOG" "$$")"
    flow_run_append "$(flow_run_row_end "$flow" "$run_id" "$ended_at" "$rc" "$outcome" "" "$from..$to")"
}

wait_gate_holds() {
    local step="$1" now="$2" retry
    retry=$(st_get "$step.retry")
    if [ -n "$retry" ] && [ "$now" -lt "$retry" ]; then log "$step hold=backoff until=$retry"; return 0; fi
    return 1
}

pmr_backoff() {
    PMR_FAILS=$(st_get "$1.fails"); PMR_FAILS=$(( ${PMR_FAILS:-0} + 1 ))
    st_put "$1.fails" "$PMR_FAILS"
    PMR_DELAY=3600
    if [ "$PMR_FAILS" -le 4 ]; then PMR_DELAY=$((300 << (PMR_FAILS - 1))); fi
    st_put "$1.retry" $(($2 + PMR_DELAY))
}

pmr_keyword() {
    local now branch main w force=0 times newest oldest t first writer
    local lock rc out start end paths_n=0
    now=$(pmr_now)
    branch=$(git -C "$PMR_PRIMARY" symbolic-ref -q --short HEAD 2>/dev/null || true)
    if [ "$branch" != main ]; then pmr_skip primary-off-main; return 0; fi
    main=$(git -C "$PMR_PRIMARY" rev-parse --verify -q refs/heads/main) || die "no refs/heads/main in $PMR_PRIMARY"
    w=$(st_get qmd_head_sha)
    [ "$w" != "$main" ] || return 0
    if [ -z "$w" ]; then
        force=1
        log "keyword no watermark; running whole"
    else
        git -C "$PMR_PRIMARY" merge-base --is-ancestor "$w" "$main" 2>/dev/null || force=1
    fi

    if [ "$force" = 0 ]; then
        if ! times=$(collect_times "$w" "$main"); then pmr_skip filter-error; return 0; fi
        if [ -z "$times" ]; then
            st_put qmd_head_sha "$main"
            log "keyword nothing from=$w to=$main"
            return 0
        fi
        if [ "$(printf '%s\n' "$times" | pmr_decide "$now" "$QUIET_SECS" "$MAX_WAIT_SECS")" != fire ]; then
            newest=""; oldest=""
            for t in $times; do
                if [ -z "$newest" ] || [ "$t" -gt "$newest" ]; then newest="$t"; fi
                if [ -z "$oldest" ] || [ "$t" -lt "$oldest" ]; then oldest="$t"; fi
            done
            log "keyword hold=window newest=$((now - newest))s oldest=$((now - oldest))s"
            return 0
        fi
    else
        [ -z "$w" ] || log "keyword watermark $w is not an ancestor of main; running whole once"
    fi

    if wait_gate_holds keyword "$now"; then return 0; fi
    if reindex_lock_is_live; then pmr_skip reindex-lock; return 0; fi
    writer=$(index_writer_pid)
    if [ -n "$writer" ]; then log "keyword index write lock held by pid $writer"; pmr_skip writer-lock; return 0; fi
    if load_is_high; then
        first=$(st_get keyword.defer)
        if [ -z "$first" ]; then first="$now"; st_put keyword.defer "$now"; fi
        for t in ${times:-}; do [ "$t" -ge "$first" ] || first="$t"; done
        if [ $((now - first)) -lt "$LOAD_DEFER_MAX_SECS" ]; then pmr_skip load; return 0; fi
    else
        st_rm keyword.defer
    fi

    lock="$PMR_STATE/qmd.lock"
    lock_acquire "$lock" "$now"
    rc=$?
    if [ "$rc" = "$LOCK_LIVE" ]; then
        local acquired holder; acquired=$(cat "$lock/acquired" 2>/dev/null || echo "$now")
        holder=$(cat "$lock/pid" 2>/dev/null || true)
        case "$acquired" in '' | *[!0-9]*) acquired="$now" ;; esac
        if [ $((now - acquired)) -ge "$LOCK_ALERT_SECS" ] && [ "$(st_get keyword.lockalert)" != "$acquired" ]; then
            st_put keyword.lockalert "$acquired"
            alert_fail keyword "lock held over 30 minutes" "the keyword refresh lock $lock has been held since $acquired by live pid $holder" "wait, or stop pid $holder"
        fi
        pmr_skip live-lock
        return 0
    elif [ "$rc" = "$LOCK_DEAD" ]; then
        log "keyword ERR dead lock holder: $lock is left in place; remove that directory to resume"
        alert_fail keyword "dead lock holder" "lock $lock names a process that is gone" "remove the directory $lock"
        pmr_skip dead-lock
        return 0
    fi
    st_rm keyword.lockalert
    st_rm keyword.defer
    if [ "$(st_get qmd_head_sha)" != "$w" ]; then log "keyword hold=raced"; return 0; fi
    if wait_gate_holds keyword "$now"; then return 0; fi

    if command -v flock >/dev/null 2>&1; then
        exec 8>"$PMR_STATE/qmd.flock"
        rc=0
        flock -n 8 || rc=$? # prim-ok: probes a lock held for the whole run; with_lock cannot hold it across the run
        if [ "$rc" -ne 0 ]; then
            exec 8>&-
            if [ "$rc" -ne 1 ]; then
                printf 'post-merge-refresh: ERR keyword cannot take %s (lock call exit %s)\n' "$PMR_STATE/qmd.flock" "$rc" >&2
                TICK_FAILED=1
                return 0
            fi
            pmr_skip live-lock
            return 0
        fi
    fi
    rm -f "$PMR_STATE/qmd.paths"
    unset PMR_CHANGED_PATHS
    if [ "$force" = 0 ]; then
        if git -C "$PMR_PRIMARY" -c core.quotepath=off diff --name-status --no-renames "$w..$main" > "$PMR_STATE/qmd.paths.tmp.$$" \
            && mv -f "$PMR_STATE/qmd.paths.tmp.$$" "$PMR_STATE/qmd.paths"; then
            paths_n=$(wc -l < "$PMR_STATE/qmd.paths" | tr -d ' ')
            export PMR_CHANGED_PATHS="$PMR_STATE/qmd.paths"
            log "keyword changed paths=$paths_n list=$PMR_CHANGED_PATHS"
        else
            rm -f "$PMR_STATE/qmd.paths.tmp.$$"
            log "keyword changed-path list unavailable; running whole"
        fi
    fi
    pmr_cap_init
    start=$(pmr_now)
    out=$(run_keyword 2>&1); rc=$?
    end=$(pmr_now)
    exec 8>&-
    [ -z "$out" ] || printf '%s\n' "$out" | sed "s/^/post-merge-refresh: keyword | /"

    if [ "$rc" = 0 ]; then
        st_put qmd_head_sha "$main"
        st_rm keyword.fails; st_rm keyword.skips; st_rm keyword.retry
        alert_clear post-merge-keyword
        flow_rows "$start" "$end" 0 "$w" "$main"
        log "keyword ok from=$w to=$main secs=$((end - start))"
        return 0
    fi
    if [ "$rc" = 9 ]; then pmr_skip embed-busy; return 0; fi
    if qmd_output_is_busy "$out"; then pmr_skip db-busy; return 0; fi

    st_rm keyword.skips
    pmr_backoff keyword "$end"
    flow_rows "$start" "$end" "$rc" "$w" "$main"
    log "keyword fail rc=$rc from=$w to=$main failures=$PMR_FAILS retry_in=${PMR_DELAY}s"
    if [ "$PMR_FAILS" -ge 3 ]; then
        alert_fail keyword "repeated failed refreshes" "$PMR_FAILS failed refreshes in a row, the latest exited $rc for $w..$main" "read $PMR_LOG"
    fi
    return 0
}

pmr_crontab() {
    local cmd err="$PMR_STATE/crontab.err" rc
    read -ra cmd <<<"${PMR_CRONTAB:-crontab -l}"
    PMR_CRON_ROWS=$(LC_ALL=C "${cmd[@]}" 2>"$err")
    rc=$?
    [ "$rc" = 0 ] || { [ "$rc" = 1 ] && grep -qi 'no crontab' "$err"; }
}

pmr_armed() {
    grep -qE "^[[:space:]]*[^#[:space:]].*# $1([[:space:]]|\$)" <<<"$PMR_CRON_ROWS"
}

pmr_page_dirs() {
    local cfg="${QMD_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/qmd}/index.yml"
    [ -r "$cfg" ] || return 1
    awk -v only="${1:-}" '
        function bare(s) { sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); if (s ~ /^".*"$/ || s ~ /^\047.*\047$/) s = substr(s, 2, length(s) - 2); return s }
        /^  [^ #].*:[ \t]*$/ { n = $0; sub(/:[ \t]*$/, "", n); n = bare(n) }
        /^    path:/ {
            p = $0; sub(/^    path:/, "", p); p = bare(p)
            if (p == "") next
            any = 1
            if (n ~ /^jira-/ || (only != "jira" && n == "luna")) { found = 1; print p }
        }
        END { if (!any || (only == "jira" && !found)) exit 1 }' "$cfg"
}

pmr_pages_newer() {
    local dirs d hit found=1
    dirs=$(pmr_page_dirs) || return 2
    while IFS= read -r d; do
        [ -n "$d" ] || continue
        hit=$(find "$d" -name '.?*' -prune -o \( -type d -o -name '*.md' \) -newer "$1" -print 2>/dev/null) || return 2
        [ -z "$hit" ] || found=0
    done <<<"$dirs"
    return "$found"
}

pmr_stamp_sync() {
    local marker="$PMR_STATE/pages.ok" stamp
    stamp="$(dirname "$(pmr_index)")/refresh-stamp"
    if [ -e "$stamp" ] && { [ ! -e "$marker" ] || [ "$stamp" -nt "$marker" ]; }; then touch -r "$stamp" "$marker"; fi
}

pmr_fetch_due() { local last; last=$(st_get watch.fetch); [ $(($(pmr_now) - ${last:-0})) -ge "$FETCH_SECS" ]; }

pmr_fetch() {
    local now rc
    now=$(pmr_now)
    if wait_gate_holds fetch "$now"; then return 0; fi
    git -C "$PMR_PRIMARY" remote get-url origin >/dev/null 2>&1 || [ -n "$(st_get watch.fetch)" ] || return 0
    st_put fetch.retry $((now + 300))
    pmr_bounded 120 env GIT_TERMINAL_PROMPT=0 git -C "$PMR_PRIMARY" fetch --quiet --no-write-fetch-head origin \
        +refs/heads/main:refs/remotes/origin/main >/dev/null 2>&1
    rc=$?
    if [ "$rc" = 0 ]; then
        st_put watch.fetch "$now"
        st_rm fetch.fails; st_rm fetch.retry
        alert_clear post-merge-fetch
        log "fetch ok"
        return 0
    fi
    pmr_backoff fetch "$(pmr_now)"
    log "fetch fail rc=$rc failures=$PMR_FAILS retry_in=${PMR_DELAY}s"
    [ "$PMR_FAILS" -lt 3 ] || alert_fail fetch "repeated failures" "origin main cannot be fetched, so the health check of the search index may miss newer merges" "read $PMR_LOG"
}

pmr_mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || echo 0; } # gnu-ok: the BSD form follows

pmr_aged() { [ -e "$1" ] && [ $(($(pmr_now) - $(pmr_mtime "$1"))) -gt "$STALE_SECS" ]; }

pmr_unknown() {
    local first
    first=$(st_get "watch.$1.since")
    if [ -z "$first" ]; then first=$(pmr_now); st_put "watch.$1.since" "$first"; fi
    VERDICT=""
    [ $(($(pmr_now) - first)) -le "$STALE_SECS" ] || VERDICT=1
}

pmr_stale() {
    local what="$1" cause="$2"
    case "$VERDICT" in
        1)
            log "stale $what: $cause"
            alert_fail "stale-$what" "older than 2 hours" "$cause" "read $PMR_LOG" ;;
        0) alert_clear "post-merge-stale-$what" ;;
    esac
}

pmr_watch() {
    local marker="$PMR_STATE/pages.ok" d dirs rc unread
    if ! pmr_crontab; then
        TICK_FAILED=1
        log "ERR cannot read the crontab; no fetch and no age alarm"
        return 0
    fi
    pmr_fetch
    if pmr_armed HIMMEL-Qmd-Reindex; then
        pmr_stamp_sync
        rc=2
        if dirs=$(pmr_page_dirs) && [ -z "$dirs" ]; then rc=1
        elif [ -e "$marker" ]; then pmr_pages_newer "$marker"; rc=$?; fi
        case "$rc" in
            0) st_rm watch.search.since; VERDICT=0; ! pmr_aged "$marker" || VERDICT=1 ;;
            1) st_rm watch.search.since; VERDICT=0 ;;
            *) pmr_unknown search ;;
        esac
        pmr_stale search "Luna or Jira pages changed, or cannot be read, and the search index is more than 2 hours old"
    fi
    if pmr_armed HIMMEL-JiraMirror; then
        if dirs=$(pmr_page_dirs jira); then
            VERDICT=0; unread=0
            while IFS= read -r d; do
                [ -n "$d" ] || continue
                if [ ! -e "$d/.cursor.json" ]; then unread=1; elif pmr_aged "$d/.cursor.json"; then VERDICT=1; fi
            done <<<"$dirs"
            if [ "$unread" = 1 ] && [ "$VERDICT" = 0 ]; then pmr_unknown jira; else st_rm watch.jira.since; fi
        else
            pmr_unknown jira
        fi
        pmr_stale jira "the Jira copy has not been synced for more than 2 hours, or its sync mark cannot be read"
    fi
}

pmr_sample() {
    local idx rc
    idx=$(pmr_index)
    if [ ! -f "$PMR_LAG" ]; then printf 'post-merge-refresh: ERR keyword-lag.py absent at %s\n' "$PMR_LAG" >&2; return 3; fi
    if [ ! -f "$idx" ]; then log "no index at $idx, sampler not run"; return 0; fi
    PMR_PRIMARY="$PMR_PRIMARY" PMR_NOW="$(pmr_now)" python3 -I "$PMR_LAG" tick --index "$idx" --state "$PMR_STATE"
    rc=$?
    [ "$rc" = 0 ] || log "sampler failed rc=$rc"
    return 0
}

git -C "$PMR_PRIMARY" rev-parse --git-dir >/dev/null 2>&1 || die "$PMR_PRIMARY is not a git checkout"
mkdir -p "$PMR_STATE" || die "cannot create $PMR_STATE"

TICK_FAILED=0
pmr_keyword
lock_release
pmr_sample
SAMPLE_RC=$?
if pmr_fetch_due; then pmr_watch; fi
if [ "$SAMPLE_RC" = 3 ]; then exit 3; fi
[ "$TICK_FAILED" = 0 ] || exit 1
alert_clear post-merge-tick
exit 0
