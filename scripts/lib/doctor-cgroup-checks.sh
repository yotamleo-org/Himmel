#!/usr/bin/env bash
# doctor-cgroup-checks.sh — sourced by himmel-doctor.sh: C144 batch-cgroup swap thrash, recent thrash rows, suite-semaphore pile-ups.

_cg_num() { case "${1:-}" in ''|*[!0-9]*) return 1 ;; esac; printf '%s' "$1"; }
_cg_read() { local v=""; [ -r "$1" ] || return 1; read -r v < "$1" 2>/dev/null || [ -n "$v" ] || return 1; printf '%s' "$v"; }

_cg_psi_full_avg60() {
    [ -r "$1" ] || return 0
    awk '$1 == "full" { for (i = 2; i <= NF; i++) if ($i ~ /^avg60=/) { sub(/^avg60=/, "", $i); print $i } }' "$1" 2>/dev/null
}

_cg_ge() { awk -v a="${1:-0}" -v b="$2" 'BEGIN { exit !(a + 0 >= b + 0) }'; }

_cg_mtime() {
    local m
    m=$(stat -c %Y "$1" 2>/dev/null) || m=$(stat -f %m "$1" 2>/dev/null) || return 1 # gnu-ok: GNU stat first, BSD stat -f fallback
    _cg_num "$m"
}

_cg_scan_scopes() {
    local fs="$1" d unit cur high swap psi over="" heavy="" mib
    while IFS= read -r d; do
        [ -d "$d" ] || continue
        unit="${d##*/}"
        cur=$(_cg_read "$d/memory.current") || continue
        high=$(_cg_read "$d/memory.high") || continue
        cur=$(_cg_num "$cur") || continue
        high=$(_cg_num "$high") || continue
        swap=$(_cg_read "$d/memory.swap.current") || swap=0
        swap=$(_cg_num "$swap") || swap=0
        psi=$(_cg_psi_full_avg60 "$d/memory.pressure"); psi="${psi:-0.00}"
        mib=$(( swap / 1048576 ))
        if [ $((cur + high / 50)) -ge "$high" ]; then
            if _cg_ge "$psi" 15 || { [ "$swap" -ge 268435456 ] && _cg_ge "$psi" 5; }; then
                heavy="$heavy${heavy:+; }$unit memory.current=$((cur / 1048576))MiB >= memory.high=$((high / 1048576))MiB, swap=${mib}MiB, memory.pressure full avg60=$psi%"
            elif _cg_ge "$psi" 5 || [ "$swap" -ge 268435456 ]; then
                over="$over${over:+; }$unit over memory.high ($((cur / 1048576))MiB >= $((high / 1048576))MiB), swap=${mib}MiB, full avg60=$psi%"
            fi
        elif [ "$swap" -ge 268435456 ]; then
            over="$over${over:+; }$unit swapped ${mib}MiB while below memory.high"
        fi
    done < <(find "$fs" -maxdepth 8 -type d \( -name "himmel-batch-*.scope" -o -name "himmel-batch-*.service" \) 2>/dev/null)
    _CG_HEAVY="$heavy"; _CG_OVER="$over"
}

_cg_recent_thrash() {
    local ledger="$1" now="$2"
    [ -r "$ledger" ] || return 0
    jq -nrR --argjson now "$now" '
        [ inputs | fromjson? | select(type == "object" and .cause == "cgroup-thrash")
          | select((.ts // "" | try fromdateiso8601 catch 0) >= ($now - 86400)) ]
        | if length == 0 then empty else "\(length) \(.[-1].unit // "?") \(.[-1].ticket // "-")" end' "$ledger" 2>/dev/null
}

cgroup_check_thrash_and_semaphore() {
    local id=C144-cgroup-thrash fs="${HIMMEL_CGROUP_FS:-}" ledger="${HIMMEL_CGROUP_EVENTS_LEDGER:-${HOME:-}/.himmel/cgroup-events.jsonl}"
    local sem="${HIMMEL_SUITE_SEMAPHORE_DIR:-}" now bad=0
    [ -n "$sem" ] || sem=$(. "$(dirname "${BASH_SOURCE[0]}")/suite-semaphore.sh" >/dev/null 2>&1 && suite_sem_dir) || sem=""
    local remedy="set SHELLCHECK_RANGE_JOBS=1 and run fewer concurrent prepublishes (or suites) at once; stop the stuck unit: systemctl --user stop <unit>"
    now="${HIMMEL_DOCTOR_NOW:-}"
    _cg_num "$now" >/dev/null || now="$(date +%s)"
    declare -F proc_tree_liveness_matches >/dev/null 2>&1 || . "$(dirname "${BASH_SOURCE[0]}")/proc-tree.sh" 2>/dev/null || :

    if [ -z "$fs" ] && [ "$(uname -s)" = Linux ]; then fs=/sys/fs/cgroup; fi
    if [ -n "$fs" ] && [ -d "$fs" ]; then
        _cg_scan_scopes "$fs"
        if [ -n "$_CG_HEAVY" ]; then
            emit FAIL "$id" "a live batch cgroup is thrashing in swap/reclaim: $_CG_HEAVY" "$remedy"; bad=1
        fi
        if [ -n "$_CG_OVER" ]; then
            emit WARN "$id" "a live batch cgroup is under memory pressure: $_CG_OVER" "$remedy"; bad=1
        fi
    fi

    if command -v jq >/dev/null 2>&1; then
        local rec n unit ticket
        rec=$(_cg_recent_thrash "$ledger" "$now")
        if [ -n "$rec" ]; then
            n="${rec%% *}"; rec="${rec#* }"; unit="${rec%% *}"; ticket="${rec#* }"
            emit WARN "$id" "$n cgroup-thrash row(s) in $ledger in the last 24h; latest unit $unit, ticket $ticket" "$remedy"; bad=1
        fi
    fi

    if [ -d "$sem" ]; then
        local stale_sec="${HIMMEL_SEMAPHORE_STALE_TICKET_SEC:-300}" cap="${HIMMEL_SUITE_SLOT_CAP:-1200}" t line tpid tid mt dead=0 live=0 held=0 s st rc
        _cg_num "$stale_sec" >/dev/null || stale_sec=300
        case "$cap" in ''|*[!0-9]*|0) cap=1200 ;; esac
        for t in "$sem"/queue/t.*; do
            [ -f "$t" ] || continue
            tpid=""; tid=""
            while IFS= read -r line || [ -n "$line" ]; do
                case "$line" in pid=*) tpid="${line#pid=}" ;; identity=*) tid="${line#identity=}" ;; esac
            done < "$t" 2>/dev/null
            case "$tpid" in ''|*[!0-9]*) tpid="" ;; esac
            if [ -n "$tpid" ]; then
                rc=0
                proc_tree_liveness_matches "$tpid" "$tid" || rc=$?
                if [ "$rc" -ne 1 ]; then live=$((live+1)); continue; fi
            fi
            mt=$(_cg_mtime "$t") || continue
            [ $((now - mt)) -gt "$stale_sec" ] && dead=$((dead+1))
        done
        if [ "$dead" -gt 0 ]; then
            emit WARN "$id" "$dead dead-PID queue ticket(s) older than ${stale_sec}s in $sem/queue" "remove the dead t.* files under $sem/queue (their pids are gone); the semaphore does not reap them yet"; bad=1
        fi
        local budget="${HIMMEL_SUITE_SLOTS:-6}" opid oid
        case "$budget" in ''|*[!0-9]*|0) budget=6 ;; esac
        for s in "$sem"/slot-*; do
            [ -d "$s" ] || continue
            case "${s##*/slot-}" in ''|*[!0-9]*) continue ;; esac
            st=""; opid=""; oid=""
            while IFS= read -r line || [ -n "$line" ]; do
                case "$line" in started=*) st="${line#started=}" ;; pid=*) opid="${line#pid=}" ;; identity=*) oid="${line#identity=}" ;; esac
            done < "$s/owner" 2>/dev/null
            case "$st" in ''|*[!0-9]*) continue ;; esac
            case "$opid" in ''|*[!0-9]*) ;; *) rc=0; proc_tree_liveness_matches "$opid" "$oid" || rc=$?; [ "$rc" -ne 1 ] || continue ;; esac
            [ $((now - st)) -gt "$cap" ] && held=$((held+1))
        done
        if [ "$held" -gt 0 ] && [ "$held" -ge "$budget" ] && [ "$live" -gt 0 ]; then
            emit WARN "$id" "all $held suite slot(s) have been held past ${cap}s with $live waiter(s) queued" "check the holders in $sem/slot-*/owner; a thrashing suite holds every waiter: see the C144 cgroup finding"; bad=1
        fi
    fi

    [ "$bad" -eq 1 ] || emit OK "$id" "no thrashing batch cgroup, no recent cgroup-thrash row, no stale suite-semaphore ticket"
}
