#!/usr/bin/env bash
# Exit: 0 for every handled outcome (a hold, a skip and a failed run included);
# 1 when the tick cannot work (no primary checkout or main, unreadable crontab,
# failed lock call or dead lock it cannot remove); 2 on usage or an unarmed
# caller; 3 when keyword-lag.py is missing (the graph half's step still runs first).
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
    echo "usage: post-merge-refresh.sh --halves graph|search|both | --decide <now> <quiet> <max> < times" >&2
    exit 2
}

HALVES=""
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
        case "$2" in graph | search | both) HALVES="$2" ;; *) pmr_usage ;; esac
        if [ "${PMR_ARMED_PID:-}" != "$PPID" ]; then
            printf 'post-merge-refresh: ERR refused: parent process %s is not the armed runner\n' "$PPID" >&2
            exit 2
        fi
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
GRAPH_SLOW_SECS=300
LOAD_DEFER_MAX_SECS=1800
LOCK_ALERT_SECS=1800
SKIP_ALERT_COUNT=12
FLOW_TASK="HIMMEL-PostMergeRefresh"
STALE_SECS=7200
FETCH_SECS=1800

PMR_STATE="${PMR_STATE:-$HOME/.himmel/state/post-merge-refresh}"
PMR_ALERT="${PMR_ALERT:-$HERE/cadence-alert.sh}"
PMR_AST="${PMR_AST:-$HERE/../graphify/ast-update.sh}"
PMR_LAG="${PMR_LAG:-$HERE/keyword-lag.py}"
PMR_REINDEX_LOCK="${PMR_REINDEX_LOCK:-$HOME/.claude/qmd-cadence/qmd-reindex.log.lock}"
PMR_REINDEX="${PMR_REINDEX:-$HERE/qmd-reindex.sh}"
PMR_LOG="${PMR_LOG:-$HOME/.claude/graphmap-cadence/post-merge-refresh.log}"
PMR_GRAPH_CADENCE="${PMR_GRAPH_CADENCE:-$HERE/../graphify/graph-cadence.sh}"
PMR_GRAPH_STATUS="${PMR_GRAPH_STATUS:-$HERE/../graphify/graph-data-status.sh}"
PMR_PEER_HOOK="${PMR_PEER_HOOK:-$HOME/.himmel/graph-published}"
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
    if [ -z "$v" ]; then
        case "$1" in
            qmd_head_sha) v=$(cat "$PMR_STATE/qmd.sha" 2>/dev/null || true) ;;
            graphify_head_sha) v=$(cat "$PMR_STATE/graph.sha" 2>/dev/null || true) ;;
        esac
    fi
    printf '%s' "$v"
}
st_put() {
    { printf '%s\n' "$2" > "$PMR_STATE/$1.tmp.$$" && mv -f "$PMR_STATE/$1.tmp.$$" "$PMR_STATE/$1"; } 2>/dev/null \
        || die "cannot write $PMR_STATE/$1"
}
st_rm() { rm -f "$PMR_STATE/$1"; }

alert_fail() {
    local half="$1" reason="$2" cause="$3" action="$4"
    "$PMR_ALERT" fail "post-merge-$half" "$reason" "$PMR_LOG" "$cause" "$action" >/dev/null 2>&1 || true
}
alert_clear() { "$PMR_ALERT" clear "$1" >/dev/null 2>&1 || true; }

pmr_skip() {
    local half="$1" reason="$2" prev prev_reason prev_count count
    log "$half skip=$reason"
    prev=$(st_get "$half.skips")
    prev_reason="${prev%% *}"
    prev_count="${prev##* }"
    if [ "$prev_reason" = "$reason" ] && [ -n "$prev_count" ]; then count=$((prev_count + 1)); else count=1; fi
    st_put "$half.skips" "$reason $count"
    if [ "$count" -ge "$SKIP_ALERT_COUNT" ]; then
        alert_fail "$half" "skipping for $reason" "the $half refresh has skipped for $reason $count ticks running" "read $PMR_LOG and clear the cause"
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
AFTER_LOCK=""
trap 'lock_release; LOCK_HELD="$AFTER_LOCK"; lock_release' EXIT
trap 'lock_release; LOCK_HELD="$AFTER_LOCK"; lock_release; exit 143' INT TERM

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
    local half="$1" from="$2" to="$3" line cur="" got acc=""
    if [ "$half" = graph ]; then
        git -C "$PMR_PRIMARY" log --first-parent --format=%ct "$from..$to"
        return 0
    fi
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

run_reindex() {
    local args=("$@")
    [ -z "${PMR_QMD:-}" ] || args=(--qmd-bin "$PMR_QMD" "${args[@]}")
    pmr_bounded "$REFRESH_DEADLINE_SECS" env QMD_SQLITE_BUSY_TIMEOUT=30000 \
        QMD_REINDEX_EMBED_MAX_SECS=$((REFRESH_DEADLINE_SECS - 60)) \
        "${CAP[@]+"${CAP[@]}"}" "${LOWPRIO[@]}" bash "$PMR_REINDEX" "${args[@]}"
}

run_keyword() { run_reindex --update-collection himmel; }

run_graph() {
    "${CAP[@]+"${CAP[@]}"}" "${LOWPRIO[@]}" bash "$PMR_AST" "$PMR_PRIMARY"
}

flow_rows() {
    local flow="$1" started="$2" ended="$3" rc="$4" from="$5" to="$6" fired_at ended_at run_id outcome
    fired_at=$(date -u -d "@$started" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$started" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || _fr_now_utc)
    ended_at=$(date -u -d "@$ended" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -r "$ended" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || _fr_now_utc)
    run_id=$(flow_run_id "$flow" "$fired_at" "$$")
    outcome=$(flow_run_classify "$rc")
    flow_run_append "$(flow_run_row_start "$flow" "$run_id" "$fired_at" "$(hostname 2>/dev/null || echo unknown)" "" "" "$FLOW_TASK" "$PMR_LOG" "$$")"
    flow_run_append "$(flow_run_row_end "$flow" "$run_id" "$ended_at" "$rc" "$outcome" "" "$from..$to")"
}

wait_gate_holds() {
    local half="$1" now="$2" retry floor
    retry=$(st_get "$half.retry")
    if [ -n "$retry" ] && [ "$now" -lt "$retry" ]; then log "$half hold=backoff until=$retry"; return 0; fi
    if [ "$half" = graph ]; then
        floor=$(st_get graph.floor)
        if [ -n "$floor" ] && [ "$now" -lt $((floor + 1800)) ]; then log "$half hold=slow-floor since=$floor"; return 0; fi
    fi
    return 1
}

pmr_backoff() {
    PMR_FAILS=$(st_get "$1.fails"); PMR_FAILS=$(( ${PMR_FAILS:-0} + 1 ))
    st_put "$1.fails" "$PMR_FAILS"
    PMR_DELAY=3600
    if [ "$PMR_FAILS" -le 4 ]; then PMR_DELAY=$((300 << (PMR_FAILS - 1))); fi
    st_put "$1.retry" $(($2 + PMR_DELAY))
}

pmr_half() {
    pmr_half_step "$1"
    lock_release
    return 0
}

pmr_half_step() {
    local half="$1" pfx now branch main w force=0 times newest oldest t first retry floor
    local lock rc out start end flow wm paths_n=0
    if [ "$half" = keyword ]; then pfx="qmd"; wm=qmd_head_sha; flow="post-merge-keyword"; else pfx="graph"; wm=graphify_head_sha; flow="post-merge-graph"; fi
    now=$(pmr_now)
    branch=$(git -C "$PMR_PRIMARY" symbolic-ref -q --short HEAD 2>/dev/null || true)
    if [ "$branch" != main ]; then pmr_skip "$half" primary-off-main; return 0; fi
    main=$(git -C "$PMR_PRIMARY" rev-parse --verify -q refs/heads/main) || die "no refs/heads/main in $PMR_PRIMARY"
    w=$(st_get "$wm")
    [ "$w" != "$main" ] || return 0
    if [ -z "$w" ]; then
        force=1
        log "$half no watermark; running whole"
    else
        git -C "$PMR_PRIMARY" merge-base --is-ancestor "$w" "$main" 2>/dev/null || force=1
    fi

    if [ "$force" = 0 ]; then
        if ! times=$(collect_times "$half" "$w" "$main"); then pmr_skip "$half" filter-error; return 0; fi
        if [ -z "$times" ]; then
            st_put "$wm" "$main"
            log "$half nothing from=$w to=$main"
            return 0
        fi
        if [ "$(printf '%s\n' "$times" | pmr_decide "$now" "$QUIET_SECS" "$MAX_WAIT_SECS")" != fire ]; then
            newest=""; oldest=""
            for t in $times; do
                if [ -z "$newest" ] || [ "$t" -gt "$newest" ]; then newest="$t"; fi
                if [ -z "$oldest" ] || [ "$t" -lt "$oldest" ]; then oldest="$t"; fi
            done
            log "$half hold=window newest=$((now - newest))s oldest=$((now - oldest))s"
            return 0
        fi
    else
        [ -z "$w" ] || log "$half watermark $w is not an ancestor of main; running whole once"
    fi

    if wait_gate_holds "$half" "$now"; then return 0; fi
    if [ "$half" = keyword ] && reindex_lock_is_live; then pmr_skip "$half" reindex-lock; return 0; fi
    if [ "$half" = keyword ]; then
        local writer; writer=$(index_writer_pid)
        if [ -n "$writer" ]; then log "$half index write lock held by pid $writer"; pmr_skip "$half" writer-lock; return 0; fi
    fi
    if load_is_high; then
        first=$(st_get "$half.defer")
        if [ -z "$first" ]; then first="$now"; st_put "$half.defer" "$now"; fi
        for t in ${times:-}; do [ "$t" -ge "$first" ] || first="$t"; done
        if [ $((now - first)) -lt "$LOAD_DEFER_MAX_SECS" ]; then pmr_skip "$half" load; return 0; fi
    else
        st_rm "$half.defer"
    fi

    lock="$PMR_STATE/$pfx.lock"
    lock_acquire "$lock" "$now"
    rc=$?
    if [ "$rc" = "$LOCK_LIVE" ]; then
        local acquired holder; acquired=$(cat "$lock/acquired" 2>/dev/null || echo "$now")
        holder=$(cat "$lock/pid" 2>/dev/null || true)
        case "$acquired" in '' | *[!0-9]*) acquired="$now" ;; esac
        if [ $((now - acquired)) -ge "$LOCK_ALERT_SECS" ] && [ "$(st_get "$half.lockalert")" != "$acquired" ]; then
            st_put "$half.lockalert" "$acquired"
            alert_fail "$half" "lock held over 30 minutes" "the $half refresh lock $lock has been held since $acquired by live pid $holder" "wait, or stop pid $holder"
        fi
        pmr_skip "$half" live-lock
        return 0
    elif [ "$rc" = "$LOCK_DEAD" ]; then
        log "$half ERR dead lock holder: $lock is left in place; remove that directory to resume"
        alert_fail "$half" "dead lock holder" "lock $lock names a process that is gone" "remove the directory $lock"
        pmr_skip "$half" dead-lock
        return 0
    fi
    st_rm "$half.lockalert"
    st_rm "$half.defer"
    if [ "$(st_get "$wm")" != "$w" ]; then log "$half hold=raced"; return 0; fi
    if wait_gate_holds "$half" "$now"; then return 0; fi

    if command -v flock >/dev/null 2>&1; then
        exec 8>"$PMR_STATE/$pfx.flock"
        rc=0
        flock -n 8 || rc=$? # prim-ok: probes a per-half lock held for the whole run; with_lock cannot hold it across the half
        if [ "$rc" -ne 0 ]; then
            exec 8>&-
            if [ "$rc" -ne 1 ]; then
                printf 'post-merge-refresh: ERR %s cannot take %s (lock call exit %s)\n' "$half" "$PMR_STATE/$pfx.flock" "$rc" >&2
                TICK_FAILED=1
                return 0
            fi
            pmr_skip "$half" live-lock
            return 0
        fi
    fi
    rm -f "$PMR_STATE/$pfx.paths"
    unset PMR_CHANGED_PATHS
    if [ "$force" = 0 ]; then
        if git -C "$PMR_PRIMARY" -c core.quotepath=off diff --name-status --no-renames "$w..$main" > "$PMR_STATE/$pfx.paths.tmp.$$" \
            && mv -f "$PMR_STATE/$pfx.paths.tmp.$$" "$PMR_STATE/$pfx.paths"; then
            paths_n=$(wc -l < "$PMR_STATE/$pfx.paths" | tr -d ' ')
            export PMR_CHANGED_PATHS="$PMR_STATE/$pfx.paths"
            log "$half changed paths=$paths_n list=$PMR_CHANGED_PATHS"
        else
            rm -f "$PMR_STATE/$pfx.paths.tmp.$$"
            log "$half changed-path list unavailable; running whole"
        fi
    fi
    pmr_cap_init
    start=$(pmr_now)
    if [ "$half" = keyword ]; then out=$(run_keyword 2>&1); rc=$?; else out=$(run_graph 2>&1); rc=$?; fi
    end=$(pmr_now)
    exec 8>&-
    [ -z "$out" ] || printf '%s\n' "$out" | sed "s/^/post-merge-refresh: $half | /"

    if [ "$rc" = 0 ]; then
        st_put "$wm" "$main"
        st_rm "$half.fails"; st_rm "$half.skips"; st_rm "$half.retry"
        alert_clear "post-merge-$half"
        flow_rows "$flow" "$start" "$end" 0 "$w" "$main"
        if [ "$half" = graph ]; then
            if [ $((end - start)) -gt "$GRAPH_SLOW_SECS" ]; then st_put graph.floor "$start"; else st_rm graph.floor; fi
        fi
        log "$half ok from=$w to=$main secs=$((end - start))"
        return 0
    fi
    if [ "$half" = keyword ] && [ "$rc" = 9 ]; then pmr_skip "$half" embed-busy; return 0; fi
    if { [ "$half" = keyword ] && qmd_output_is_busy "$out"; }; then pmr_skip "$half" db-busy; return 0; fi
    if [ "$half" = graph ] && [ "$rc" = 4 ]; then pmr_skip "$half" promote-lock; return 0; fi

    st_rm "$half.skips"
    pmr_backoff "$half" "$end"
    flow_rows "$flow" "$start" "$end" "$rc" "$w" "$main"
    log "$half fail rc=$rc from=$w to=$main failures=$PMR_FAILS retry_in=${PMR_DELAY}s"
    if [ "$PMR_FAILS" -ge 3 ]; then
        alert_fail "$half" "repeated failed refreshes" "$PMR_FAILS failed refreshes in a row, the latest exited $rc for $w..$main" "read $PMR_LOG"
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

pmr_step_begin() {
    local retry
    retry=$(st_get "$1.retry")
    if [ -n "$retry" ] && [ "$(pmr_now)" -lt "$retry" ]; then log "$1 hold=backoff until=$retry"; return 1; fi
    return 0
}

pmr_step_end() {
    local step="$1" rc="$2" cause="$3"
    if [ "$rc" = 0 ]; then
        st_rm "$step.fails"; st_rm "$step.retry"
        alert_clear "post-merge-$step"
        log "$step ok"
        return 0
    fi
    pmr_backoff "$step" "$(pmr_now)"
    log "$step fail rc=$rc failures=$PMR_FAILS retry_in=${PMR_DELAY}s"
    [ "$PMR_FAILS" -lt 3 ] || alert_fail "$step" "repeated failures" "$cause" "read $PMR_LOG"
}

pmr_tip() { git -C "$PMR_PRIMARY" rev-parse --verify -q refs/remotes/origin/graph-data || true; }

pmr_built() {
    [ -n "$1" ] || return 0
    local bac
    bac=$(git -C "$PMR_PRIMARY" show "$1:built_at_commit" 2>/dev/null | head -n 1 | tr -d '[:space:]')
    [[ ! "$bac" =~ ^[0-9a-fA-F]{7,40}$ ]] || printf '%s\n' "$bac"
}

pmr_publish() {
    local g tip bac live of out rc status
    pmr_armed HIMMEL-GraphPublish-Himmel || return 0
    g=$(st_get graphify_head_sha)
    [ -n "$g" ] || return 0
    tip=$(pmr_tip)
    if [ -n "$tip" ]; then case "$(st_get publish.done)" in "$g $tip "*) return 0 ;; esac; fi
    pmr_step_begin publish || return 0
    out=$(pmr_bounded "$REFRESH_DEADLINE_SECS" env GRAPH_CADENCE_LEDGER_ROOT="$PMR_STATE" \
        "${LOWPRIO[@]}" bash "$PMR_GRAPH_CADENCE" --flow-name post-merge-publish 2>&1)
    rc=$?
    printf '%s\n' "$out" | sed 's/^/post-merge-refresh: publish | /'
    if [ "$rc" = 0 ]; then
        case "$out" in
            *'publish-graph-channel: published graph-data '* | *'publish-graph-channel: graph-data unchanged at '*) ;;
            *'was NOT published'*)
                log "publish skip=promote-lock"
                return 0 ;;
            *)
                status=$(pmr_bounded 60 bash "$PMR_GRAPH_STATUS" --repo "$PMR_PRIMARY" --out "$PMR_PRIMARY/graphify-out" 2>&1) || rc=$?
                log "publish nothing sent: $status" ;;
        esac
    fi
    if [ "$rc" = 0 ] && git -C "$PMR_PRIMARY" remote get-url origin >/dev/null 2>&1 && ! pmr_fetch_data; then
        rc=1
        log "publish: the published branch cannot be read back from origin"
    fi
    if [ "$rc" = 0 ]; then
        tip=$(pmr_tip)
        bac=$(pmr_built "$tip")
        if [ -z "$bac" ]; then
            rc=1
            log "publish: the published graph's build commit cannot be read"
        else
            live=$(bash "$HERE/../graphify/check-graph-freshness.sh" --out "$PMR_PRIMARY/graphify-out" --print-built-at 2>/dev/null) || live=""
            of="$bac"
            [ "$live" != "$bac" ] || of="$g"
            st_put publish.done "$g $tip $of"
        fi
    fi
    pmr_step_end publish "$rc" "the graph of $g could not be published to graph-data"
}

pmr_peer() {
    local pub tip bac out rc
    [ -x "$PMR_PEER_HOOK" ] || return 0
    pub=$(st_get publish.done)
    [ -n "$pub" ] || return 0
    [ "$(st_get peer.done)" != "$pub" ] || return 0
    pmr_step_begin peer || return 0
    read -r _ tip _ <<<"$pub"
    bac=$(pmr_built "$tip")
    if [ -z "$bac" ]; then
        out="the build commit of $tip cannot be read; the hook was not run"
        rc=1
    else
        out=$(pmr_bounded "$REFRESH_DEADLINE_SECS" "$PMR_PEER_HOOK" "$bac" 2>&1)
        rc=$?
    fi
    [ -z "$out" ] || printf '%s\n' "$out" | sed 's/^/post-merge-refresh: peer | /'
    [ "$rc" != 0 ] || st_put peer.done "$pub"
    pmr_step_end peer "$rc" "$PMR_PEER_HOOK could not give the other computer the graph built at $bac"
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

pmr_pages() {
    local marker="$PMR_STATE/pages.ok" stamp out rc seen=0
    [ "$HALVES" = both ] || return 0
    pmr_armed HIMMEL-Qmd-Reindex || return 0
    pmr_stamp_sync
    if [ -e "$marker" ]; then pmr_pages_newer "$marker"; seen=$?; fi
    if [ "$seen" = 1 ]; then
        [ -z "$(st_get pages.fails)" ] || pmr_step_end pages 0 ""
        return 0
    fi
    pmr_step_begin pages || return 0
    if [ "$seen" = 2 ]; then pmr_step_end pages 1 "the collection list or a page folder cannot be read"; return 0; fi
    if reindex_lock_is_live; then log "pages skip=reindex-lock"; return 0; fi
    if [ -n "$(index_writer_pid)" ]; then log "pages skip=writer-lock"; return 0; fi
    if load_is_high; then log "pages skip=load"; return 0; fi
    mkdir -p "$(dirname "$PMR_REINDEX_LOCK")"
    if ! lock_acquire "$PMR_REINDEX_LOCK" "$(pmr_now)"; then log "pages skip=reindex-lock"; return 0; fi
    if : >"$marker.new"; then
        pmr_cap_init
        out=$(run_reindex --no-cleanup 2>&1)
        rc=$?
    else
        out="cannot write $marker.new"
        rc=1
    fi
    [ -z "$out" ] || printf '%s\n' "$out" | sed 's/^/post-merge-refresh: pages | /'
    stamp="$(dirname "$(pmr_index)")/refresh-stamp"
    case "$rc" in
        9 | 75) rm -f "$marker.new"; lock_release; log "pages skip=busy"; return 0 ;;
        0) { { [ ! -e "$stamp" ] || touch -r "$marker.new" "$stamp"; } && mv -f "$marker.new" "$marker"; } || rc=1 ;;
        *) rm -f "$marker.new" ;;
    esac
    lock_release
    pmr_step_end pages "$rc" "changed Luna or Jira pages could not be taken into the search index"
}

pmr_git() { pmr_bounded 120 env GIT_TERMINAL_PROMPT=0 git -C "$PMR_PRIMARY" "$@" >/dev/null 2>&1; }

pmr_fetch_data() { pmr_git fetch --quiet --no-write-fetch-head origin +refs/heads/graph-data:refs/remotes/origin/graph-data; }

pmr_fetch_due() { local last; last=$(st_get watch.fetch); [ $(($(pmr_now) - ${last:-0})) -ge "$FETCH_SECS" ]; }

pmr_fetch() {
    local now last rc
    pmr_fetch_due || return 0
    now=$(pmr_now)
    last=$(st_get watch.fetch)
    git -C "$PMR_PRIMARY" remote get-url origin >/dev/null 2>&1 || [ -n "$last" ] || return 0
    pmr_step_begin fetch || return 0
    pmr_git fetch --quiet --no-write-fetch-head origin +refs/heads/main:refs/remotes/origin/main
    rc=$?
    if [ "$rc" = 0 ] && [ "$HALVES" != search ]; then
        pmr_git ls-remote --exit-code origin refs/heads/graph-data
        case $? in
            0) pmr_fetch_data || rc=1 ;;
            2) pmr_git update-ref -d refs/remotes/origin/graph-data || rc=1 ;;
            *) rc=1 ;;
        esac
    fi
    [ "$rc" != 0 ] || st_put watch.fetch "$now"
    pmr_step_end fetch "$rc" "origin cannot be fetched, so the age alarms may miss newer merges"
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

pmr_behind() {
    local times first
    if [ -z "$2" ] || ! times=$(git -C "$PMR_PRIMARY" log --first-parent --format=%ct "$2..$PMR_UPSTREAM" 2>/dev/null); then
        pmr_unknown "$1"
        return 0
    fi
    st_rm "watch.$1.since"
    first="${times##*$'\n'}"
    VERDICT=0
    [ -z "$first" ] || [ $(($(pmr_now) - first)) -le "$STALE_SECS" ] || VERDICT=1
}

pmr_published_of() {
    local tip rtip rof
    tip=$(pmr_tip)
    read -r _ rtip rof <<<"$(st_get publish.done)"
    if [ -n "$tip" ] && [ "$tip" = "$rtip" ]; then printf '%s' "$rof"; else pmr_built "$tip"; fi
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

pmr_watch_graph() {
    local of
    PMR_UPSTREAM=refs/remotes/origin/main
    git -C "$PMR_PRIMARY" rev-parse --verify -q "$PMR_UPSTREAM" >/dev/null || PMR_UPSTREAM=refs/heads/main

    pmr_behind graph "$(st_get graphify_head_sha)"
    pmr_stale graph "a merge is more than 2 hours old and this computer's code graph does not have it"
    if pmr_armed HIMMEL-GraphPublish-Himmel; then
        pmr_behind published "$(pmr_published_of)"
        pmr_stale published "a merge is more than 2 hours old and the published graph does not have it"
    fi
    if [ -x "$PMR_PEER_HOOK" ]; then
        read -r _ _ of <<<"$(st_get peer.done)"
        pmr_behind peer "$of"
        pmr_stale peer "a merge is more than 2 hours old and the other computer's graph does not have it"
    fi
}

pmr_watch() {
    local marker="$PMR_STATE/pages.ok" d dirs rc unread
    pmr_fetch
    [ "$HALVES" = search ] || pmr_watch_graph
    if [ "$HALVES" != search ] && pmr_armed HIMMEL-Qmd-Reindex; then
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

pmr_stuck() {
    [ -d "$1" ] || return 0
    [ $(($(pmr_now) - $(pmr_mtime "$1"))) -lt "$LOCK_ALERT_SECS" ] \
        || alert_fail after "lock held over 30 minutes" "$1 was left behind and nothing proves its tick is gone" "remove the directory $1"
}

pmr_takeover() {
    local dir="$1" gate="$1.takeover" pid
    if ! mkdir "$gate" 2>/dev/null; then
        if [ -d "$gate" ]; then
            log "after-graph skip=takeover-held"
            pmr_stuck "$gate"
        else
            TICK_FAILED=1
            log "ERR cannot create $gate"
            alert_fail after "dead lock cannot be removed" "$gate cannot be created" "remove the directory $dir"
        fi
        return 0
    fi
    pid=$(cat "$dir/pid" 2>/dev/null || true)
    if [ -z "$pid" ]; then
        log "after-graph skip=unstamped-lock"
        pmr_stuck "$dir"
    elif kill -0 "$pid" 2>/dev/null || [ "$(cat "$dir/pid" 2>/dev/null)" != "$pid" ]; then
        log "after-graph skip=live-lock"
    elif rm -f "$dir/pid" "$dir/owner" "$dir/acquired" && rmdir "$dir" 2>/dev/null; then
        log "after-graph: removed the lock of a tick that is gone; the next tick goes on"
    else
        TICK_FAILED=1
        log "ERR the lock of a gone tick cannot be removed: $dir"
        alert_fail after "dead lock cannot be removed" "the lock $dir of a gone tick cannot be removed" "remove the directory $dir"
    fi
    rmdir "$gate" 2>/dev/null || true
}

pmr_after() {
    local dir="$PMR_STATE/after.lock" rc since
    lock_acquire "$dir" "$(pmr_now)"
    rc=$?
    case "$rc" in
        "$LOCK_DEAD")
            pmr_takeover "$dir"
            return 0 ;;
        "$LOCK_LIVE")
            log "after-graph skip=live-lock"
            since=$(cat "$dir/acquired" 2>/dev/null || true)
            case "$since" in '' | *[!0-9]*) return 0 ;; esac
            [ $(($(pmr_now) - since)) -lt "$LOCK_ALERT_SECS" ] \
                || alert_fail after "lock held over 30 minutes" "the lock $dir has been held since $since" "wait, or stop the process it names"
            return 0 ;;
    esac
    AFTER_LOCK="$LOCK_HELD"
    LOCK_HELD=""
    alert_clear post-merge-after
    if pmr_crontab; then
        if [ "$HALVES" != search ]; then
            pmr_publish
            pmr_peer
        fi
        pmr_pages
        pmr_watch
    else
        TICK_FAILED=1
        log "ERR cannot read the crontab; the steps after the graph did not run"
    fi
    LOCK_HELD="$AFTER_LOCK"
    AFTER_LOCK=""
    lock_release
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
[ "$HALVES" = graph ] || pmr_half keyword
pmr_sample
SAMPLE_RC=$?
[ "$HALVES" = search ] || pmr_half graph
if [ "$HALVES" != search ] || pmr_fetch_due; then pmr_after; fi
if [ "$SAMPLE_RC" = 3 ]; then exit 3; fi
[ "$TICK_FAILED" = 0 ] || exit 1
alert_clear post-merge-tick
exit 0
