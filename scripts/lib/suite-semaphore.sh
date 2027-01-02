#!/usr/bin/env bash
# scripts/lib/suite-semaphore.sh -- the machine-wide suite concurrency budget
# Sourced by the two suite chokepoints: scripts/quiet-run.sh
# (label `suite`) and scripts/ci/run-shell-tests.sh. A slot has a second half in the old place, named by _suite_sem_old_half alone.

# shellcheck disable=SC2034  # SUITE_SEM_WAITED/GRANT/DEADLINE/ACQUIRED_AT are outputs read by the caller
_SUITE_SEM_LIB_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=proc-tree.sh
# shellcheck disable=SC1091
. "$_SUITE_SEM_LIB_DIR/proc-tree.sh"
if type -P jq >/dev/null 2>&1; then jq() { HOME=/dev/null command jq "$@"; }; fi

SUITE_SEM_SLOT=''
SUITE_SEM_OLD_SLOT=''
SUITE_SEM_OWNER_PID=''

_suite_sem_legacy_dir() {
    printf '/tmp/himmel-suite-semaphore-%s.d\n' "$(id -u)"
}

_suite_sem_state_dir() {
    printf '%s/.himmel/state/suite-semaphore\n' "${HOME:-}"
}

_suite_sem_old_half() {
    local new
    [ -z "${HIMMEL_SUITE_SEMAPHORE_DIR:-}" ] && [ -n "${HOME:-}" ] || return 1
    new=$(_suite_sem_state_dir)
    case "$1" in
        "$new"|"$new"/*) printf '%s%s\n' "$(_suite_sem_legacy_dir)" "${1#"$new"}" ;;
        *) return 1 ;;
    esac
}

suite_sem_dir() {
    local new old
    if [ -n "${HIMMEL_SUITE_SEMAPHORE_DIR:-}" ]; then
        printf '%s\n' "$HIMMEL_SUITE_SEMAPHORE_DIR"
        return 0
    fi
    if [ -z "${HOME:-}" ]; then
        _suite_sem_legacy_dir
        return 0
    fi
    new=$(_suite_sem_state_dir)
    old=$(_suite_sem_old_half "$new") || old=''
    if [ -e "$old" ] || [ -L "$old" ]; then
        printf '%s\n' "$old"
    else
        printf '%s\n' "$new"
    fi
}

_suite_sem_first_dir() {
    local dir new
    dir=$(suite_sem_dir)
    new=$(_suite_sem_state_dir)
    [ "$dir" != "$(_suite_sem_old_half "$new")" ] || dir=$new
    printf '%s\n' "$dir"
}

_suite_sem_ensure_dir() {
    local old
    case "$1" in */heavy-lint) _suite_sem_ensure_dir "${1%/*}" || return 1 ;; esac
    _suite_sem_ensure_place "$1" || return 1
    old=$(_suite_sem_old_half "$1") || return 0
    _suite_sem_ensure_place "$old"
}

_suite_sem_ensure_place() {
    local dir="$1"
    if [ -n "${HIMMEL_SUITE_SEMAPHORE_DIR:-}" ]; then
        mkdir -p "$dir" 2>/dev/null && return 0
    elif [ -L "$dir" ]; then
        printf 'ERR suite-semaphore: refusing %s: it is a symbolic link\n' "$dir" >&2
        return 1
    else
        [ -d "$dir" ] || { mkdir -p "${dir%/*}" && mkdir -m 700 "$dir"; } 2>/dev/null
        if [ -d "$dir" ] && [ ! -L "$dir" ]; then
            [ -O "$dir" ] && return 0
            printf 'ERR suite-semaphore: refusing %s: it is not owned by this user\n' "$dir" >&2
            return 1
        fi
    fi
    printf 'ERR suite-semaphore: cannot create %s\n' "$dir" >&2
    return 1
}

_suite_sem_uint() {
    case "$1" in
        ''|*[!0-9]*) printf '%s\n' "$2" ;;
        *) if [ "$((10#$1))" -gt 0 ]; then printf '%s\n' "$((10#$1))"; else printf '%s\n' "$2"; fi ;;
    esac
}

_suite_sem_ppid() {
    local pid="$1" line
    if [ -r "/proc/$pid/status" ]; then
        while IFS= read -r line; do
            case "$line" in
                PPid:*) line=${line#PPid:}; printf '%s\n' "${line//[!0-9]/}"; return 0 ;;
            esac
        done <"/proc/$pid/status"
        return 0
    fi
    line=$(ps -o ppid= -p "$pid" 2>/dev/null) || line=''
    printf '%s\n' "${line//[!0-9]/}"
}

_suite_sem_is_ancestor() {
    local want="$1" cur="$$" hops=0
    while [ -n "$cur" ] && [ "$cur" != "0" ] && [ "$hops" -lt 64 ]; do
        [ "$cur" = "$want" ] && return 0
        [ "$cur" = "1" ] && return 1
        cur=$(_suite_sem_ppid "$cur")
        hops=$((hops + 1))
    done
    return 1
}

_suite_sem_read_owner() {
    local line
    SO_PID=''; SO_ID=''; SO_LABEL=''; SO_STARTED=''; SO_DETAIL=''
    [ -f "$1/owner" ] || return 1
    while IFS= read -r line; do
        case "$line" in
            pid=*)     SO_PID=${line#pid=} ;;
            identity=*) SO_ID=${line#identity=} ;;
            label=*)   SO_LABEL=${line#label=} ;;
            started=*) SO_STARTED=${line#started=} ;;
            detail=*)  SO_DETAIL=${line#detail=} ;;
        esac
    done <"$1/owner"
    return 0
}

_suite_sem_stale() {
    local slot="$1" ttl now rc=0
    SUITE_SEM_STALE_WHY=''
    if ! _suite_sem_read_owner "$slot"; then
        if [ -n "$(find "$slot" -maxdepth 0 -mmin +1 2>/dev/null)" ]; then  # gnu-ok: -maxdepth/-mmin are BSD find too; bash has no mtime-age test
            SUITE_SEM_STALE_WHY='no owner record for over a minute'
            return 0
        fi
        return 1
    fi
    case "$SO_PID" in
        ''|*[!0-9]*) SUITE_SEM_STALE_WHY='owner record has no valid pid'; return 0 ;;
    esac
    proc_tree_liveness_matches "$SO_PID" "$SO_ID" || rc=$?
    if [ "$rc" -eq 1 ]; then
        SUITE_SEM_STALE_WHY="owner pid $SO_PID is gone or now names another process"
        return 0
    fi
    ttl=$(_suite_sem_uint "${HIMMEL_SUITE_SLOT_TTL:-}" 14400)
    now=$(date +%s)
    case "$SO_STARTED" in ''|*[!0-9]*) SO_STARTED=0 ;; esac
    if [ $((now - SO_STARTED)) -gt "$ttl" ]; then
        SUITE_SEM_STALE_WHY="older than HIMMEL_SUITE_SLOT_TTL=${ttl}s"
        return 0
    fi
    return 1
}

_suite_sem_claim() {
    mkdir "$1" 2>/dev/null || return 1
    ( set -C; : >"$1/claim" ) 2>/dev/null && return 0
    rmdir "$1" 2>/dev/null
    return 1
}

_suite_sem_unclaim() {
    rm -f "$1/claim" 2>/dev/null
    rmdir "$1" 2>/dev/null
}

_suite_sem_unclaim_old() {
    local old
    old=$(find "$1" -maxdepth 0 -mmin +1) || return 1  # gnu-ok: -maxdepth/-mmin are BSD find too
    [ -n "$old" ] || return 0
    find "$1/claim" -mmin +1 -delete  # gnu-ok: -mmin/-delete are BSD find too
    rmdir "$1"
}

_suite_sem_reclaim() {
    local slot="$1" guard="$1.reclaim" tomb
    if ! _suite_sem_claim "$guard"; then
        if [ -d "$guard" ]; then
            _suite_sem_unclaim_old "$guard" 2>/dev/null
            return 1
        fi
        if ! _suite_sem_claim "$guard"; then
            [ -d "$guard" ] && return 1
            return 3
        fi
    fi
    if _suite_sem_stale "$slot"; then
        tomb="$slot.tomb.$$.$RANDOM"
        if mv "$slot" "$tomb" 2>/dev/null; then
            rm -rf "$tomb"
            printf 'suite-semaphore: reclaimed %s (%s; label %s)\n' \
                "${slot##*/}" "$SUITE_SEM_STALE_WHY" "${SO_LABEL:-?}" >&2
        fi
    fi
    _suite_sem_unclaim "$guard"
    return 0
}

_suite_sem_held_under() {
    local held="$1" sub="$2" dir
    if [ -n "${HIMMEL_SUITE_SEMAPHORE_DIR:-}" ]; then
        set -- "$HIMMEL_SUITE_SEMAPHORE_DIR"
    else
        set -- "$(suite_sem_dir)" "$(_suite_sem_old_half "$(_suite_sem_state_dir)")"
    fi
    for dir in "$@"; do
        [ -n "$dir" ] || continue
        case "$held" in "$dir$sub"/slot-*) ;; *) continue ;; esac
        case "${held#"$dir$sub"/slot-}" in ''|*[!0-9]*) continue ;; esac
        return 0
    done
    return 1
}

_suite_sem_held_ok() {
    local held="${HIMMEL_SUITE_SLOT_HELD:-}"
    [ -n "$held" ] || return 1
    _suite_sem_held_under "$held" '' || return 1
    _suite_sem_read_owner "$held" || return 1
    case "$SO_PID" in ''|*[!0-9]*) return 1 ;; esac
    _suite_sem_is_ancestor "$SO_PID" || return 1
    proc_tree_liveness_matches "$SO_PID" "$SO_ID"
}

_suite_sem_drop() {
    local guard="$1.reclaim" n=0 rc=1
    [ -n "$1" ] && [ -d "$1" ] || return 1
    until _suite_sem_claim "$guard"; do
        n=$((n + 1))
        [ "$n" -lt 50 ] || return 1
        sleep 0.1
    done
    if _suite_sem_read_owner "$1" && [ "$SO_PID" = "$2" ] && rm -rf "$1"; then rc=0; fi
    _suite_sem_unclaim "$guard"
    return "$rc"
}

_suite_sem_give_back() {
    _suite_sem_drop "$2" "$3" || true
    _suite_sem_drop "$1" "$3"
}

_suite_sem_take() {
    local slot="$1" label="$2" id detail
    _suite_sem_claim "$slot" || return 1
    id=$(proc_tree_process_identity "$$") || id=''
    detail=$(printf '%s' "${HIMMEL_SUITE_SLOT_DETAIL:-}" | LC_ALL=C tr -d '[:cntrl:]')
    detail=${detail:0:200}
    [ -z "$detail" ] || detail="detail=$detail"$'\n'
    if ! { printf 'pid=%s\nidentity=%s\nlabel=%s\nstarted=%s\n%s' \
        "$$" "$id" "$label" "$(date +%s)" "$detail" >"$slot/owner.tmp" \
        && mv "$slot/owner.tmp" "$slot/owner"; }; then
        rm -rf "$slot" 2>/dev/null
        return 1
    fi
    return 0
}

_suite_sem_try() {
    local slot="$1" label="$2" old held="$1"
    _suite_sem_take "$slot" "$label" || return 1
    if old=$(_suite_sem_old_half "$slot"); then
        _suite_sem_take "$old" "$label" || { rm -rf -- "$slot"; return 1; }
        held="$old"
    fi
    SUITE_SEM_SLOT="$slot"
    SUITE_SEM_OLD_SLOT="$old"
    SUITE_SEM_OWNER_PID="$$"
    export HIMMEL_SUITE_SLOT_HELD="$held"
    return 0
}

_suite_sem_log_long_held() {
    local log="$1/long-held.log" slot="slot-$2" now="$3" age="$4" guard="$5/long-held.lock"
    _suite_sem_claim "$guard" || return 0
    if ! grep -qE "^[0-9]+ $slot pid=$SO_PID label=.* age=[0-9]+s started=$SO_STARTED detail=" "$log" 2>/dev/null; then
        { printf '%s %s pid=%s label=%s age=%s started=%s detail=%s\n' \
            "$now" "$slot" "$SO_PID" "$SO_LABEL" "$age" "$SO_STARTED" "$SO_DETAIL" >>"$log"; } 2>/dev/null || true
    fi
    _suite_sem_unclaim "$guard" || true
    return 0
}

_suite_sem_busy_report() {
    local dir="$1" n="$2" hint="$3" i=1 now age cap suffix holder
    now=$(date +%s)
    cap=$(_suite_sem_uint "${HIMMEL_SUITE_SLOT_CAP:-}" 1200)
    {
        printf 'ERR suite-semaphore: all %s suite slot(s) on this machine are busy.\n' "$n"
        while [ "$i" -le "$n" ]; do
            holder=$(_suite_sem_old_half "$dir/slot-$i") || holder=''
            if [ -z "$holder" ] || [ ! -f "$holder/owner" ]; then holder="$dir/slot-$i"; fi
            if _suite_sem_read_owner "$holder"; then
                suffix=''
                case "$SO_STARTED" in
                    ''|*[!0-9]*) age='?' ;;
                    *)
                        age="$((now - SO_STARTED))s"
                        if [ "$((now - SO_STARTED))" -gt "$cap" ]; then
                            suffix=" HELD PAST CAP detail=$SO_DETAIL"
                            _suite_sem_log_long_held "$dir" "$i" "$now" "$age" "$holder"
                        fi
                        ;;
                esac
                printf '  slot-%s: pid %s, label %s, age %s%s\n' "$i" "$SO_PID" "${SO_LABEL:-?}" "$age" "$suffix"
            else
                printf '  slot-%s: being taken (no owner record yet)\n' "$i"
            fi
            i=$((i + 1))
        done
        printf 'Retry, waiting up to 60s for a slot:\n'
        printf '  SUITE_LOCK_WAIT=60 %s\n' "$hint"
        printf 'Run it once; do not loop on rc 75.\n'
        printf 'The budget is HIMMEL_SUITE_SLOTS (default 3), set in the LAUNCHING shell.\n'
    } >&2
}

_suite_sem_try_all() {
    local dir="$1" n="$2" label="$3" i=1 rc half again
    _suite_sem_ensure_dir "$dir" || return 2
    while [ "$i" -le "$n" ]; do
        _suite_sem_try "$dir/slot-$i" "$label" && return 0
        again=0
        for half in "$dir/slot-$i" "$(_suite_sem_old_half "$dir/slot-$i")"; do
            if [ -z "$half" ] || ! _suite_sem_stale "$half"; then continue; fi
            if _suite_sem_reclaim "$half"; then rc=0; else rc=$?; fi
            if [ "$rc" -eq 3 ]; then
                printf 'ERR suite-semaphore: cannot create the reclaim guard %s.reclaim (permission or IO failure, not contention)\n' "$half" >&2
                return 2
            fi
            again=1
        done
        [ "$again" -eq 0 ] || { _suite_sem_try "$dir/slot-$i" "$label" && return 0; }
        i=$((i + 1))
    done
    for half in "$dir" "$(_suite_sem_old_half "$dir")"; do
        if [ -z "$half" ] || { [ -w "$half" ] && [ -x "$half" ]; }; then continue; fi
        printf 'ERR suite-semaphore: cannot write in %s (permission, not contention)\n' "$half" >&2
        return 2
    done
    return 1
}

_suite_sem_reap_scopes() {
    local reaper="${HIMMEL_REAP_ORPHAN_SCOPES:-$_SUITE_SEM_LIB_DIR/../station-ops/reap-orphan-scopes.sh}" tmo='' out=''
    [ -z "${_SUITE_SEM_SCOPES_REAPED:-}" ] || return 1
    _SUITE_SEM_SCOPES_REAPED=1
    [ -f "$reaper" ] || return 1
    tmo=$(command -v timeout || command -v gtimeout) || tmo=''
    if [ -n "$tmo" ]; then out=$("$tmo" 20 bash "$reaper" 2>/dev/null); else out=$(bash "$reaper" 2>/dev/null); fi
    case "$out" in *'reap-orphan-scopes: stopped '*) return 0 ;; esac
    return 1
}

_suite_sem_heavy_slots() {
    local v="${HIMMEL_HEAVY_LINT_SLOTS:-}" cfg
    cfg="${HIMMEL_CONFIG_JSON:-${HOME:-}/.himmel/config.json}"
    if [ -z "$v" ] && [ -r "$cfg" ] && command -v jq >/dev/null 2>&1; then
        v=$(jq -r '.policy.HIMMEL_HEAVY_LINT_SLOTS // empty' "$cfg" 2>/dev/null) || v=''
    fi
    _suite_sem_uint "$v" 2
}

_suite_sem_heavy_held_ok() {
    local held="${HIMMEL_HEAVY_LINT_HELD:-}"
    [ -n "$held" ] || return 1
    _suite_sem_held_under "$held" /heavy-lint || return 1
    _suite_sem_read_owner "$held" || return 1
    case "$SO_PID" in ''|*[!0-9]*) return 1 ;; esac
    _suite_sem_is_ancestor "$SO_PID" || return 1
    proc_tree_liveness_matches "$SO_PID" "$SO_ID"
}

SUITE_SEM_HEAVY_SLOT=''
SUITE_SEM_HEAVY_OLD_SLOT=''

suite_sem_heavy_acquire() {
    local label="${1:-heavy-lint}" hint="${2:-}" dir n poll wait began told now rc=0
    local sv_slot="$SUITE_SEM_SLOT" sv_old="$SUITE_SEM_OLD_SLOT" sv_owner="$SUITE_SEM_OWNER_PID" sv_held="${HIMMEL_SUITE_SLOT_HELD:-}" sv_set="${HIMMEL_SUITE_SLOT_HELD+x}"
    _suite_sem_heavy_held_ok && return 0
    dir="$(_suite_sem_first_dir)/heavy-lint"
    n=$(_suite_sem_heavy_slots)
    poll=$(_suite_sem_uint "${HIMMEL_SUITE_SLOT_POLL:-}" 1)
    wait=$(_suite_sem_uint "${HIMMEL_HEAVY_LINT_WAIT:-}" 0)
    began=$(date +%s)
    told=$began
    while :; do
        if _suite_sem_try_all "$dir" "$n" "$label"; then
            SUITE_SEM_HEAVY_SLOT="$SUITE_SEM_SLOT"
            SUITE_SEM_HEAVY_OLD_SLOT="$SUITE_SEM_OLD_SLOT"
            export HIMMEL_HEAVY_LINT_HELD="$HIMMEL_SUITE_SLOT_HELD"
            rc=0
            break
        else
            rc=$?
        fi
        [ "$rc" -eq 2 ] && break
        now=$(date +%s)
        if [ "$now" -ge "$told" ]; then
            printf 'suite-semaphore: all %s heavy-lint slot(s) on this computer are busy; waiting (%ss so far)\n' "$n" "$((now - began))" >&2
            told=$((now + 300))
        fi
        if [ "$wait" -gt 0 ] && [ "$((now - began))" -ge "$wait" ]; then
            printf 'ERR suite-semaphore: all %s heavy-lint slot(s) busy after %ss; retry: %s\n' "$n" "$wait" "$hint" >&2
            rc=75
            break
        fi
        sleep "$poll"
    done
    SUITE_SEM_SLOT="$sv_slot"
    SUITE_SEM_OLD_SLOT="$sv_old"
    SUITE_SEM_OWNER_PID="$sv_owner"
    if [ -n "$sv_set" ]; then export HIMMEL_SUITE_SLOT_HELD="$sv_held"; else unset HIMMEL_SUITE_SLOT_HELD; fi
    return "$rc"
}

suite_sem_heavy_release() {
    [ -n "$SUITE_SEM_HEAVY_SLOT" ] || return 0
    if _suite_sem_give_back "$SUITE_SEM_HEAVY_SLOT" "$SUITE_SEM_HEAVY_OLD_SLOT" "$$"; then
        unset HIMMEL_HEAVY_LINT_HELD
    fi
    SUITE_SEM_HEAVY_SLOT=''
    SUITE_SEM_HEAVY_OLD_SLOT=''
    return 0
}

_suite_sem_acquire_until() {
    local label="$1" hint="$2" deadline="$3" dir n poll rc
    if _suite_sem_held_ok; then
        return 0
    fi
    dir=$(_suite_sem_first_dir)
    n=$(_suite_sem_uint "${HIMMEL_SUITE_SLOTS:-}" 3)
    poll=$(_suite_sem_uint "${HIMMEL_SUITE_SLOT_POLL:-}" 1)
    while :; do
        if _suite_sem_try_all "$dir" "$n" "$label"; then return 0; else rc=$?; fi
        [ "$rc" -eq 2 ] && return 2
        if [ "$(date +%s)" -ge "$deadline" ]; then
            if _suite_sem_reap_scopes; then
                if _suite_sem_try_all "$dir" "$n" "$label"; then return 0; fi
            fi
            _suite_sem_busy_report "$dir" "$n" "$hint"
            return 75
        fi
        sleep "$poll"
    done
}

suite_sem_acquire() {
    local label="$1" hint="$2" wait
    wait=${SUITE_LOCK_WAIT:-0}
    case "$wait" in ''|*[!0-9]*) wait=0 ;; esac
    wait=$((10#$wait))
    _suite_sem_acquire_until "$label" "$hint" "$(( $(date +%s) + wait ))" || return $?
}

suite_sem_release() {
    [ -n "$SUITE_SEM_SLOT" ] || return 0
    _suite_sem_give_back "$SUITE_SEM_SLOT" "$SUITE_SEM_OLD_SLOT" "$SUITE_SEM_OWNER_PID" || true
    SUITE_SEM_SLOT=''
    SUITE_SEM_OLD_SLOT=''
    return 0
}


SUITE_SEM_QUEUE_K=5
SUITE_SEM_WAITED=''
SUITE_SEM_GRANT=''
SUITE_SEM_DEADLINE=''
SUITE_SEM_ACQUIRED_AT=''
_SQ_ELIG=()
_SQ_ORDER=()

_suite_sem_barrier() {
    local point="$1" bdir="${HIMMEL_SUITE_SEM_BARRIER:-}" var visit max k waited=0 f
    _SQ_BARRIER_ACTIVE=0
    [ "${HIMMEL_TEST_FIXTURE:-}" = 1 ] && [ -n "$bdir" ] || return 0
    case ",${HIMMEL_SUITE_SEM_BARRIER_POINTS:-}," in *",$point,"*) ;; *) return 0 ;; esac
    var="_SQ_VISIT_${point//-/_}"
    visit=$(( ${!var:-0} + 1 ))
    printf -v "$var" '%s' "$visit"
    _SQ_BARRIER_ACTIVE=1
    f="$bdir/$$.$point.$visit"
    : >"$f" 2>/dev/null || return 0
    max=$(_suite_sem_uint "${HIMMEL_SUITE_SEM_BARRIER_MAX:-}" 30)
    max=$((max * 10))
    while [ "$waited" -lt "$max" ]; do
        [ -e "$f.go" ] && return 0
        if [ -f "$bdir/$$.$point.open" ]; then
            IFS= read -r k <"$bdir/$$.$point.open" 2>/dev/null || k=''
            case "$k" in ''|*[!0-9]*) ;; *) [ "$visit" -gt "$((10#$k))" ] && return 0 ;; esac
        fi
        sleep 0.1
        waited=$((waited + 1))
    done
    printf 'suite-semaphore: barrier timeout %s.%s\n' "$point" "$visit" >&2
    return 0
}

_suite_sem_read_ticket() {
    local line
    _SQ_TPID=''; _SQ_TID=''
    [ -f "$1" ] || return 1
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            pid=*) _SQ_TPID=${line#pid=} ;;
            identity=*) _SQ_TID=${line#identity=} ;;
        esac
    done <"$1" 2>/dev/null
    case "$_SQ_TPID" in ''|*[!0-9]*|0*) return 1 ;; esac
    [ -n "$_SQ_TID" ] || return 1
    return 0
}

_suite_sem_list_eligible() {
    local q="$1" out name tries=0 rc
    _SQ_ELIG=()
    while :; do
        if out=$(find "$q" -maxdepth 1 -mindepth 1 -type f -name 't.*' -mmin -1 -print 2>/dev/null); then rc=0; else rc=$?; fi
        [ "$rc" -eq 0 ] && break
        tries=$((tries + 1))
        [ "$tries" -lt 3 ] || return 1
        [ -d "$q" ] && [ -r "$q" ] && [ -x "$q" ] || return 1
    done
    [ -n "$out" ] || return 0
    while IFS= read -r name; do
        name=${name##*/}
        [[ $name =~ ^t\.[0-9]\.[0-9]{10}\.[A-Za-z0-9_-]+$ ]] || continue
        _suite_sem_read_ticket "$q/$name" || continue
        _SQ_ELIG[${#_SQ_ELIG[@]}]="$name"
    done < <(printf '%s\n' "$out" | LC_ALL=C sort)
    return 0
}

_suite_sem_read_streak() {
    local f="$1/streak" line='' count name
    _SQ_SCOUNT=0; _SQ_SNAME=''
    if [ ! -e "$f" ] && [ ! -L "$f" ]; then return 0; fi
    if [ -L "$f" ] || [ ! -f "$f" ] || [ ! -r "$f" ]; then return 3; fi
    IFS= read -r line <"$f" 2>/dev/null || [ -n "$line" ] || return 2
    count=${line%% *}
    name=${line#* }
    case "$count" in ''|*[!0-9]*) return 2 ;; esac
    case "$name" in ''|*' '*) return 2 ;; esac
    [ "$count" != "$line" ] || return 2
    _SQ_SCOUNT=$((10#$count))
    _SQ_SNAME="$name"
    return 0
}

_suite_sem_order_compute() {
    local count="$1" sname="$2" name n minn='' best k i=0
    k=$((SUITE_SEM_QUEUE_K - 1))
    _SQ_ORDER=(); _SQ_OLDEST=''; _SQ_COUNT=0; _SQ_AGING=0
    [ "${#_SQ_ELIG[@]}" -gt 0 ] || return 0
    for name in "${_SQ_ELIG[@]}"; do
        n=${name:4:10}
        if [ -z "$minn" ] || [[ $n < $minn ]]; then minn="$n"; _SQ_OLDEST="$name"; fi
    done
    [ "$sname" = "$_SQ_OLDEST" ] && _SQ_COUNT="$count"
    best=${_SQ_ELIG[0]:2:1}
    if [ "$_SQ_COUNT" -ge "$k" ] && [ "${_SQ_OLDEST:2:1}" -gt "$best" ]; then
        _SQ_AGING=1
        _SQ_ORDER[0]="$_SQ_OLDEST"
        i=1
    fi
    for name in "${_SQ_ELIG[@]}"; do
        [ "$_SQ_AGING" -eq 1 ] && [ "$name" = "$_SQ_OLDEST" ] && continue
        _SQ_ORDER[i]="$name"
        i=$((i + 1))
    done
    return 0
}

suite_sem_queue_order() {
    local name
    _suite_sem_list_eligible "$1" 2>/dev/null || return 0
    _suite_sem_read_streak "$1" 2>/dev/null || true
    _suite_sem_order_compute "$_SQ_SCOUNT" "$_SQ_SNAME" 2>/dev/null
    [ "${#_SQ_ORDER[@]}" -gt 0 ] || return 0
    for name in "${_SQ_ORDER[@]}"; do printf '%s\n' "$name"; done
}

_suite_sem_finish() {
    local now
    now=$(date +%s)
    SUITE_SEM_GRANT="$1"
    SUITE_SEM_WAITED=$((now - _SQ_START))
    SUITE_SEM_ACQUIRED_AT=''
    [ "$2" -ne 0 ] || SUITE_SEM_ACQUIRED_AT="$now"
    return "$2"
}

_suite_sem_note_seen() {
    local name
    [ "${#_SQ_ELIG[@]}" -gt 0 ] || return 0
    for name in "${_SQ_ELIG[@]}"; do
        [ "$name" = "$_SQ_NAME" ] && continue
        case " $_SQ_SEEN " in *" $name "*) ;; *) _SQ_SEEN="$_SQ_SEEN $name" ;; esac
    done
}

_suite_sem_enqueue() {
    local q old id nonce tmp n max att=0 entries e name
    old=$(_suite_sem_old_half "$_SQ_DIR") || old=''
    q="${old:-$_SQ_DIR}/queue"
    _SQ_QUEUE="$q"; _SQ_NAME=''; _SQ_OWN=''; _SQ_WHY=''
    if [ -L "$q" ]; then _SQ_WHY='queue is a symlink'; return 1; fi
    if [ -e "$q" ] && [ ! -d "$q" ]; then _SQ_WHY='queue is not a directory'; return 1; fi
    mkdir -p "$q" 2>/dev/null || { _SQ_WHY='cannot create queue'; return 1; }
    find "$q" -maxdepth 1 >/dev/null 2>&1 || { _SQ_WHY='cannot list queue'; return 1; }
    if [ -L "$q/seq.d" ]; then _SQ_WHY='seq.d is a symlink'; return 1; fi
    mkdir -p "$q/seq.d" 2>/dev/null || { _SQ_WHY='cannot create seq.d'; return 1; }
    id=$(proc_tree_process_identity "$$") || id=''
    [ -n "$id" ] || { _SQ_WHY='empty process identity'; return 1; }
    _SQ_ID="$id"
    while :; do
        att=$((att + 1))
        [ "$att" -le 64 ] || { _SQ_WHY='seq claim failed after 64 attempts'; return 1; }
        entries=$(find "$q/seq.d" -maxdepth 1 -mindepth 1 -type d -print 2>/dev/null) || { _SQ_WHY='cannot list seq.d'; return 1; }
        max=0
        while IFS= read -r e; do
            e=${e##*/}
            case "$e" in ''|*[!0-9]*) continue ;; esac
            [ "$((10#$e))" -gt "$max" ] && max=$((10#$e))
        done <<<"$entries"
        _suite_sem_barrier pre-claim
        n=$((max + 1))
        [ "$n" -le 9999999999 ] || { _SQ_WHY='seq exhausted'; return 1; }
        mkdir "$q/seq.d/$n" 2>/dev/null || continue
        entries=$(find "$q/seq.d" -maxdepth 1 -mindepth 1 -type d -print 2>/dev/null) || { _SQ_WHY='cannot list seq.d'; return 1; }
        local bigger=0
        while IFS= read -r e; do
            e=${e##*/}
            case "$e" in ''|*[!0-9]*) continue ;; esac
            [ "$((10#$e))" -gt "$n" ] && bigger=1
        done <<<"$entries"
        [ "$bigger" -eq 0 ] && break
    done
    _SQ_N="$n"
    nonce="$(date +%s)-$$-$RANDOM$RANDOM"
    _SQ_NONCE="$nonce"
    name=$(printf 't.%s.%010d.%s' "$_SQ_RANK" "$n" "$nonce")
    tmp="$q/.new.$nonce"
    printf 'pid=%s\nidentity=%s\n' "$$" "$id" >"$tmp" 2>/dev/null || { rm -f "$tmp" 2>/dev/null; _SQ_WHY='cannot write ticket'; return 1; }
    if ! ln "$tmp" "$q/$name" 2>/dev/null; then
        rm -f "$tmp" 2>/dev/null
        _SQ_WHY='cannot create ticket'
        return 1
    fi
    rm -f "$tmp" 2>/dev/null
    _SQ_NAME="$name"
    _SQ_OWN="$q/$name"
    return 0
}

_suite_sem_sweep_dead() {
    local name lr
    while IFS= read -r -d '' name; do
        name=${name##*/}
        [[ $name =~ ^t\.[0-9]\.[0-9]{10}\.[A-Za-z0-9_-]+$ ]] || continue
        [ "$name" != "$_SQ_NAME" ] || continue
        if _suite_sem_read_ticket "$_SQ_QUEUE/$name"; then
            lr=0
            proc_tree_liveness_matches "$_SQ_TPID" "$_SQ_TID" || lr=$?
            [ "$lr" -eq 1 ] || continue
            _suite_sem_reap "$name" "$_SQ_TPID" "$_SQ_TID" || true
        else
            [ -f "$_SQ_QUEUE/$name" ] && rm -f "$_SQ_QUEUE/$name" 2>/dev/null
        fi
    done < <(find "$_SQ_QUEUE" -maxdepth 1 -mindepth 1 -type f -name 't.*' -mmin +1 -print0 2>/dev/null)  # gnu-ok: -maxdepth/-mindepth/-mmin/-print0 are BSD find too
    return 0
}

_suite_sem_queue_fallback() {
    local rc
    [ -z "$_SQ_OWN" ] || rm -f "$_SQ_OWN" 2>/dev/null
    printf 'suite-semaphore: queue unavailable (%s); waiting unranked\n' "$1" >&2
    if _suite_sem_acquire_until "$_SQ_LABEL" "$_SQ_HINT" "$_SQ_DEADLINE"; then rc=0; else rc=$?; fi
    _suite_sem_finish fallback "$rc"
}

_suite_sem_expire() {
    local ranks='' n=0 name
    if _suite_sem_list_eligible "$_SQ_QUEUE" 2>/dev/null; then
        n=${#_SQ_ELIG[@]}
        if [ "$n" -gt 0 ]; then
            for name in "${_SQ_ELIG[@]}"; do ranks="$ranks ${name:2:1}"; done
        fi
    fi
    rm -f "$_SQ_OWN" 2>/dev/null
    _suite_sem_busy_report "$_SQ_DIR" "$_SQ_SLOTS" "$_SQ_HINT"
    printf 'suite-semaphore: queue: %s waiting (ranks%s)\n' "$n" "${ranks:- none}" >&2
    _suite_sem_finish expired 75
}

_suite_sem_reap() {
    local name="$1" pid="$2" ident="$3" q="$_SQ_QUEUE" tomb
    tomb="$q/.tomb.$name.$$"
    if ! mv "$q/$name" "$tomb" 2>/dev/null; then
        if [ -e "$q/$name" ] || [ -L "$q/$name" ]; then return 1; fi
        return 0
    fi
    if _suite_sem_read_ticket "$tomb" && [ "$_SQ_TPID" = "$pid" ] && [ "$_SQ_TID" = "$ident" ]; then
        rm -f "$tomb" 2>/dev/null
        return 0
    fi
    if ln "$tomb" "$q/$name" 2>/dev/null; then
        rm -f "$tomb" 2>/dev/null
    else
        printf 'suite-semaphore: could not restore ticket %s; tomb kept\n' "$name" >&2
    fi
    return 1
}

_suite_sem_decide_stale() {
    local lock="$1" lr=0
    if _suite_sem_read_ticket "$lock/owner"; then
        proc_tree_liveness_matches "$_SQ_TPID" "$_SQ_TID" || lr=$?
        [ "$lr" -ne 1 ] || return 0
        [ -n "$(find "$lock" -maxdepth 0 -mmin +10 2>/dev/null)" ]  # gnu-ok: -maxdepth/-mmin are BSD find too; bash has no mtime-age test
        return
    fi
    [ -n "$(find "$lock" -maxdepth 0 -mmin +1 2>/dev/null)" ]  # gnu-ok: -maxdepth/-mmin are BSD find too; bash has no mtime-age test
}

_suite_sem_decide_lock() {
    local lock="$_SQ_QUEUE/.decide.lock" guard="$_SQ_QUEUE/.decide.lock.reclaim" tomb i=0
    _SQ_DLOCK=0
    while [ "$i" -lt 50 ]; do
        i=$((i + 1))
        if _suite_sem_claim "$lock"; then  # prim-ok: the decision section mutates this shell's globals, which with_lock's subshell cannot, and it needs a bounded stale reclaim
            _SQ_DLOCK=1
            printf 'pid=%s\nidentity=%s\n' "$$" "$_SQ_ID" >"$lock/owner" 2>/dev/null || true
            return 0
        fi
        if _suite_sem_decide_stale "$lock"; then
            if _suite_sem_claim "$guard"; then
                if _suite_sem_decide_stale "$lock"; then
                    tomb="$_SQ_QUEUE/.decide.tomb.$$.$RANDOM"
                    if mv "$lock" "$tomb" 2>/dev/null; then
                        rm -rf "$tomb" 2>/dev/null
                        printf 'suite-semaphore: reclaimed a stale decision lock\n' >&2
                    fi
                fi
                _suite_sem_unclaim "$guard" || true
                continue
            fi
            _suite_sem_unclaim_old "$guard" 2>/dev/null || true
        fi
        sleep 0.1
    done
    return 1
}

_suite_sem_decide_unlock() {
    local lock="$_SQ_QUEUE/.decide.lock"
    [ "${_SQ_DLOCK:-0}" -eq 1 ] || return 0
    _SQ_DLOCK=0
    if _suite_sem_read_ticket "$lock/owner" && [ "$_SQ_TPID" != "$$" ]; then return 0; fi
    rm -rf "$lock" 2>/dev/null
    return 0
}

_suite_sem_rank_decide() {
    local q="$_SQ_QUEUE" first lr warned=0 name found sc
    _suite_sem_barrier holding
    touch -c "$_SQ_OWN" 2>/dev/null || true
    while :; do
        _suite_sem_list_eligible "$q" || { _SQ_WHY='cannot list queue'; return 3; }
        found=0
        if [ "${#_SQ_ELIG[@]}" -gt 0 ]; then
            for name in "${_SQ_ELIG[@]}"; do [ "$name" = "$_SQ_NAME" ] && found=1; done
        fi
        [ "$found" -eq 1 ] || { _SQ_WHY='own ticket missing'; return 3; }
        if _suite_sem_read_streak "$q"; then sc=0; else sc=$?; fi
        case "$sc" in
            3) _SQ_WHY='streak unreadable or not a regular file'; return 3 ;;
            2)
                if [ "$warned" -eq 0 ]; then printf 'suite-semaphore: streak malformed; reset\n' >&2; fi
                warned=1
                ;;
        esac
        _suite_sem_order_compute "$_SQ_SCOUNT" "$_SQ_SNAME"
        _suite_sem_note_seen
        first="${_SQ_ORDER[0]}"
        if [ "$first" = "$_SQ_NAME" ]; then
            _suite_sem_barrier granted
            return 0
        fi
        lr=0
        if _suite_sem_read_ticket "$q/$first"; then
            proc_tree_liveness_matches "$_SQ_TPID" "$_SQ_TID" || lr=$?
        else
            lr=2
        fi
        if [ "$lr" -eq 1 ]; then
            _suite_sem_barrier pre-reap
            if _suite_sem_reap "$first" "$_SQ_TPID" "$_SQ_TID"; then
                _SQ_REAPED="$_SQ_REAPED $first"
                continue
            fi
        fi
        suite_sem_release
        _suite_sem_barrier yielded
        return 1
    done
}

_suite_sem_degrade() {
    printf 'suite-semaphore: queue degraded (%s); slot kept\n' "$1" >&2
    rm -f "$_SQ_OWN" 2>/dev/null
    _suite_sem_finish degraded 0
}

_suite_sem_note_grant() {
    local q="$_SQ_QUEUE" why='' newcount tmp label seen_live=0 name fail='' e entries cnt half
    for half in "$SUITE_SEM_SLOT" "$SUITE_SEM_OLD_SLOT"; do
        if [ -z "$half" ] || [ -n "$why" ]; then
            continue
        elif ! _suite_sem_read_owner "$half"; then
            why='owner record missing'
        elif [ "$SO_PID" != "$$" ] || [ "$SO_ID" != "$_SQ_ID" ]; then
            why="owned by pid ${SO_PID:-?}"
        fi
    done
    if [ -n "$why" ]; then
        printf 'suite-semaphore: slot lost (%s); re-queuing\n' "$why" >&2
        for half in "$SUITE_SEM_OLD_SLOT" "$SUITE_SEM_SLOT"; do
            if [ -n "$half" ] && _suite_sem_read_owner "$half" && [ "$SO_PID" = "$$" ] && [ "$SO_ID" = "$_SQ_ID" ]; then
                _suite_sem_drop "$half" "$$" || true
            fi
        done
        SUITE_SEM_SLOT=''; SUITE_SEM_OLD_SLOT=''; SUITE_SEM_OWNER_PID=''
        unset HIMMEL_SUITE_SLOT_HELD
        return 3
    fi
    if [ -e "$q/streak" ] || [ -L "$q/streak" ]; then
        if [ -L "$q/streak" ] || [ ! -f "$q/streak" ]; then
            _suite_sem_degrade 'streak is not a regular file'
            return 0
        fi
    fi
    if [ "$_SQ_NAME" = "$_SQ_OLDEST" ] || [ -z "$_SQ_OLDEST" ]; then
        cnt='0 -'
    else
        newcount=$((_SQ_COUNT + 1))
        [ "$newcount" -le $((SUITE_SEM_QUEUE_K - 1)) ] || newcount=$((SUITE_SEM_QUEUE_K - 1))
        cnt="$newcount $_SQ_OLDEST"
    fi
    tmp="$q/.streak.$_SQ_NONCE"
    # prim-ok: the streak commit must be one rename of a nonce-named file, with a fault degrading the grant
    if ! { printf '%s\n' "$cnt" >"$tmp" && mv -f "$tmp" "$q/streak"; } 2>/dev/null; then
        rm -f "$tmp" 2>/dev/null
        _suite_sem_degrade 'streak commit failed'
        return 0
    fi
    for name in $_SQ_SEEN; do
        case " $_SQ_REAPED " in *" $name "*) ;; *) seen_live=1 ;; esac
    done
    if entries=$(find "$q/seq.d" -maxdepth 1 -mindepth 1 -type d -print 2>/dev/null); then
        while IFS= read -r e; do
            e=${e##*/}
            case "$e" in ''|*[!0-9]*) continue ;; esac
            if [ "$((10#$e))" -gt "$_SQ_N" ]; then seen_live=1; fi
            if [ "$((10#$e))" -lt "$_SQ_N" ]; then rmdir "$q/seq.d/$e" 2>/dev/null || fail='seq.d prune'; fi
        done <<<"$entries"
    else
        fail='seq.d listing'
    fi
    if [ "$_SQ_AGING" -eq 1 ] && [ "$_SQ_NAME" = "$_SQ_OLDEST" ]; then label=aged
    elif [ "$seen_live" -eq 1 ]; then label=ranked
    else label=uncontended; fi
    find "$q" -maxdepth 1 -mindepth 1 -name '.tomb.*' -mmin +1 -exec rm -f {} + 2>/dev/null || true  # gnu-ok: -maxdepth/-mindepth/-mmin are BSD find too
    rm -f "$_SQ_OWN" 2>/dev/null || fail="${fail:-own ticket removal}"
    if [ -e "$_SQ_OWN" ]; then fail="${fail:-own ticket removal}"; fi
    if [ -n "$fail" ]; then printf 'suite-semaphore: queue cleanup failed (%s)\n' "$fail" >&2; fi
    _suite_sem_finish "$label" 0
    return 0
}

_suite_sem_half_free() {
    [ ! -e "$1" ] || _suite_sem_stale "$1"
}

suite_sem_acquire_ranked() {
    local label="$1" hint="$2" rank="${3:-}" n wait poll rc d g now first slotstate free_seen=0 firstiter=1 si
    _SQ_START=$(date +%s)
    SUITE_SEM_WAITED=0; SUITE_SEM_GRANT=error; SUITE_SEM_DEADLINE=''; SUITE_SEM_ACQUIRED_AT=''
    wait=${SUITE_LOCK_WAIT:-0}
    case "$wait" in ''|*[!0-9]*) wait=0 ;; esac
    wait=$((10#$wait))
    _SQ_DEADLINE=$((_SQ_START + wait))
    SUITE_SEM_DEADLINE="$_SQ_DEADLINE"
    _SQ_LABEL="$label"; _SQ_HINT="$hint"; _SQ_RANK="$rank"
    _SQ_QUEUE=''; _SQ_NAME=''; _SQ_OWN=''; _SQ_SEEN=''; _SQ_REAPED=''; _SQ_OLDEST=''
    _SQ_COUNT=0; _SQ_AGING=0; _SQ_N=0; _SQ_NONCE=''; _SQ_ID=''; _SQ_WHY=''; _SQ_DLOCK=0; _SQ_SLOTS=1
    case "$rank" in
        [0-9]) ;;
        *) printf 'ERR suite-semaphore: rank must be a digit 0-9\n' >&2; return 2 ;;
    esac
    if [ -n "${BASHPID:-}" ] && [ "$BASHPID" != "$$" ]; then
        printf 'ERR suite-semaphore: the ranked acquire must be called from the waiting process, not a subshell\n' >&2
        return 2
    fi
    n=$(_suite_sem_uint "${HIMMEL_SUITE_SLOTS:-}" 3)
    _SQ_SLOTS="$n"
    if _suite_sem_held_ok; then
        _suite_sem_finish reentrant 0
        return 0
    fi
    _SQ_DIR=$(_suite_sem_first_dir)
    _suite_sem_ensure_dir "$_SQ_DIR" || return 2
    poll=$(_suite_sem_uint "${HIMMEL_SUITE_SLOT_POLL:-}" 1)
    if ! _suite_sem_enqueue; then
        _suite_sem_queue_fallback "$_SQ_WHY"
        return $?
    fi
    _suite_sem_sweep_dead
    _suite_sem_barrier enqueued
    if [ "$_SQ_BARRIER_ACTIVE" -eq 1 ] && [ "$(date +%s)" -ge "$_SQ_DEADLINE" ]; then
        _suite_sem_expire
        return $?
    fi
    while :; do
        if [ "$firstiter" -eq 0 ] && [ "$(date +%s)" -ge "$_SQ_DEADLINE" ]; then
            _suite_sem_expire
            return $?
        fi
        firstiter=0
        touch -c "$_SQ_OWN" 2>/dev/null || true
        if [ ! -e "$_SQ_OWN" ]; then
            _suite_sem_queue_fallback 'own ticket missing'
            return $?
        fi
        if ! _suite_sem_list_eligible "$_SQ_QUEUE"; then
            _suite_sem_queue_fallback 'cannot list queue'
            return $?
        fi
        _suite_sem_read_streak "$_SQ_QUEUE" || true
        _suite_sem_order_compute "$_SQ_SCOUNT" "$_SQ_SNAME"
        _suite_sem_note_seen
        first="${_SQ_ORDER[0]:-}"
        slotstate=busy
        si=1
        while [ "$si" -le "$n" ]; do
            if _suite_sem_half_free "$_SQ_DIR/slot-$si" && _suite_sem_half_free "$(_suite_sem_old_half "$_SQ_DIR/slot-$si")"; then slotstate=free; break; fi
            si=$((si + 1))
        done
        if [ "$slotstate" = free ]; then free_seen=$((free_seen + 1)); else free_seen=0; _suite_sem_reap_scopes || true; fi
        if [ "$first" = "$_SQ_NAME" ] || [ "$free_seen" -ge 2 ]; then
            _suite_sem_barrier pre-try
            if [ "$_SQ_BARRIER_ACTIVE" -eq 1 ] && [ "$(date +%s)" -ge "$_SQ_DEADLINE" ]; then
                _suite_sem_expire
                return $?
            fi
            if _suite_sem_try_all "$_SQ_DIR" "$n" "$_SQ_LABEL"; then rc=0; else rc=$?; fi
            case "$rc" in
                2)
                    rm -f "$_SQ_OWN" 2>/dev/null
                    _suite_sem_finish error 2
                    return $?
                    ;;
                0)
                    free_seen=0
                    if [ "$n" -gt 1 ] && ! _suite_sem_decide_lock; then
                        suite_sem_release
                        d=1
                    elif _suite_sem_rank_decide; then d=0; else d=$?; fi
                    case "$d" in
                        0)
                            if _suite_sem_note_grant; then g=0; else g=1; fi
                            _suite_sem_decide_unlock
                            if [ "$g" -eq 0 ]; then return 0; fi
                            continue
                            ;;
                        3)
                            _suite_sem_decide_unlock
                            _suite_sem_degrade "$_SQ_WHY"
                            return 0
                            ;;
                        *)
                            _suite_sem_decide_unlock
                            if [ "$(date +%s)" -ge "$_SQ_DEADLINE" ]; then
                                _suite_sem_expire
                                return $?
                            fi
                            ;;
                    esac
                    ;;
            esac
        fi
        sleep "$poll"
    done
}
