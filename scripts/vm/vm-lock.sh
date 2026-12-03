#!/usr/bin/env bash
# vm-lock.sh — a FIFO, per-name advisory lock for VirtualBox lifecycle calls
#
# Platform guard (linux-only): the lock itself is pure POSIX filesystem
# primitives (mkdir, set -C) with no VBoxManage dependency of its own — the
# constraint is the STATION, not this file's logic. It guards VBoxManage
# calls that only ever run on this Linux station and inside Linux guest
# VMs (see the divergence note below); a Windows port would first need a
# Windows caller to lock for, which does not exist.
#
# WHY THIS EXISTS: an after-report.sh debug session forgot to pin
# VBOXMANAGE_PATH and fell through to the station's REAL VBoxManage, which
# then cloned and snapshotted a real VM with nothing structural in the way.
# The containment that stopped it was a brief instruction, not code. This
# file plus after-report.sh's own opt-in guard (see its header) are the
# structural fix: every real VBoxManage-touching span in after-report.sh now
# runs only while holding a lock named for the VM it is about to touch.
#
# THIS IS A DELIBERATE, DOCUMENTED MIRROR of the FIFO suite lock that landed
# in scripts/ci/run-shell-tests.sh (the `_suite_lock_*` /
# `suite_lock_*` block) — NOT a refactor to
# share code with it. That file is deliberately self-contained and bash
# 3.2-safe, and its lock just landed; extracting a shared library now risks
# regressing eight rounds of fixes for a net-new, lower-concurrency use case.
# So: same properties, a SEPARATE, SIMPLER implementation, with the
# following DELIBERATE divergences from the original, each closing a
# specific gap the original hit or accepting a specific tradeoff:
#
#   - SECONDS, not nanoseconds, for `started`/`seen`. The suite lock moved to
#     nanoseconds because many suite runners can plausibly start in
#     the same wall-clock second on one busy host. A VM lock's contenders are
#     at most HIMMEL_VM_AR_MAX after-report.sh processes (small, operator-set)
#     plus this file's own test suite — same-second collisions are the rare
#     case, not the common one, and a pid tiebreak (identical to the
#     original's own tiebreak for an exact tie) resolves them exactly the
#     same way. Revisit if this lock ever gates something with suite-lock-
#     scale concurrency.
#   - No BSD/uutils/MSYS-specific probing (the original's `date +%N`
#     capability probe, the uutils-mkdir-both-win-race comment). This
#     station and the guest VMs are Linux; the VM lock has no Windows/Git
#     Bash call site today. The underlying race THAT probing defends
#     against (two `mkdir`s of the same path both reporting success) is
#     still defended against here via the SAME fix the suite lock uses —
#     the owner-file `set -C` create is the real arbiter, not the `mkdir`.
#   - Messaging is shorter. The original's refusal text is long because it
#     had to teach an operator to tell "live holder" from "provably dead"
#     from "unverifiable" apart (shipped after a wrong "wait for
#     it" verdict at a corpse) — the CLASSIFICATION logic that came out of
#     that is kept verbatim in spirit here (pid_present / confirmed-dead /
#     unverifiable are three different code paths below, never collapsed
#     into one), just narrated in fewer words.
#   - No forge-relative "scope this run to a subtree" advice (meaningless
#     for a VM name) and no SUITE_TIER_MODE-shaped config surface — this
#     lock has exactly one axis: which VM name is contended.
#
# PROPERTIES CARRIED OVER DELIBERATELY (operator-specified, non-negotiable):
#   - Tickets named for the OWNER'S PID — unique by construction, never a
#     scanned max+1 sequence number (the original's own round-1 bug).
#   - THREE time fields, never conflated: `started` (arrival, branded once,
#     immutable, the sole FIFO ordering key), `seen` (liveness, refreshed by
#     the owner every poll), `stale_after` (the ticket's OWN expiry window,
#     branded by its owner, read verbatim by every prune/turn check — never
#     recomputed from the READER's own interval, which is what let a
#     fast-polling reader prune a healthy slow-polling waiter in the
#     original).
#   - The staleness ceiling for a ticket's own `stale_after` is an ABSOLUTE
#     constant (HIMMEL_VM_QUEUE_STALE_AFTER_CEILING), never
#     reader-relative — a reader-relative cap prunes a healthy waiter with a
#     legitimately longer lease.
#   - Short-circuits ("lock disabled", re-entrancy) are checked BEFORE the
#     queue-turn check, in BOTH the immediate-acquire and the waiting entry
#     points — putting the turn-check first
#     means a nested call whose own parent already holds the lock blocks on
#     its own parent forever, because the turn-check gate means the
#     short-circuited acquire underneath is never even reached.
#   - A no-wait caller YIELDS to any live queued waiter rather than jumping
#     it, even when the lock itself is free at that instant: an ad-hoc no-wait run can otherwise starve the FIFO queue
#     forever no matter how many callers upgrade to it.
#
# Usage (source, then call):
#   vm_lock_acquire_waiting <name>   # 0 acquired; 2 refused (instant/permanent
#                                    # — HIMMEL_VM_LOCK_PERMANENT names why);
#                                    # 5 waited the full budget and gave up
#   vm_lock_release <name>           # safe to call unconditionally (checks
#                                    # ownership itself); call from a trap
#
# Env:
#   HIMMEL_VM_LOCK              0 disables the lock entirely (default 1)
#   HIMMEL_VM_LOCK_DIR          base dir for lock state (default /tmp; test seam)
#   HIMMEL_VM_LOCK_TTL          seconds after which a held lock is presumed
#                               abandoned even if its pid still answers
#                               (default 14400 = 4h, mirrors SUITE_LOCK_TTL)
#   HIMMEL_VM_LOCK_WAIT         seconds to wait for a held lock (default 0 =
#                               refuse immediately, like SUITE_LOCK_WAIT)
#   HIMMEL_VM_LOCK_WAIT_INTERVAL  seconds between heartbeat polls (default 60)
#   HIMMEL_VM_QUEUE_STALE_AFTER_CEILING  absolute cap on a ticket's own
#                               stale_after window (default = HIMMEL_VM_LOCK_TTL)
set -uo pipefail

: "${HIMMEL_VM_LOCK:=1}"
: "${HIMMEL_VM_LOCK_DIR:=/tmp}"

_vm_lock_num() {
    local name="$1" val="$2" default="$3" min="${4:-0}" v
    case "$val" in
        ''|*[!0-9]*)
            printf 'WARN: %s="%s" is not a non-negative integer — using %s\n' "$name" "$val" "$default" >&2
            printf '%s' "$default"
            return 0
            ;;
    esac
    v=$(( 10#$val ))
    if [ "$v" -lt "$min" ]; then
        printf 'WARN: %s="%s" must be >= %s — using %s\n' "$name" "$val" "$min" "$default" >&2
        printf '%s' "$default"
        return 0
    fi
    printf '%s' "$v"
}

HIMMEL_VM_LOCK_TTL=$(_vm_lock_num HIMMEL_VM_LOCK_TTL "${HIMMEL_VM_LOCK_TTL:-14400}" 14400 1)
HIMMEL_VM_LOCK_WAIT=$(_vm_lock_num HIMMEL_VM_LOCK_WAIT "${HIMMEL_VM_LOCK_WAIT:-0}" 0 0)
HIMMEL_VM_LOCK_WAIT_INTERVAL=$(_vm_lock_num HIMMEL_VM_LOCK_WAIT_INTERVAL "${HIMMEL_VM_LOCK_WAIT_INTERVAL:-60}" 60 1)
HIMMEL_VM_QUEUE_STALE_AFTER_CEILING=$(_vm_lock_num HIMMEL_VM_QUEUE_STALE_AFTER_CEILING \
    "${HIMMEL_VM_QUEUE_STALE_AFTER_CEILING:-$HIMMEL_VM_LOCK_TTL}" "$HIMMEL_VM_LOCK_TTL" 1)
HIMMEL_VM_QUEUE_STALE_AFTER=$(( 10#$HIMMEL_VM_LOCK_WAIT_INTERVAL * 3 ))
[ "$HIMMEL_VM_QUEUE_STALE_AFTER" -gt "$HIMMEL_VM_QUEUE_STALE_AFTER_CEILING" ] \
    && HIMMEL_VM_QUEUE_STALE_AFTER="$HIMMEL_VM_QUEUE_STALE_AFTER_CEILING"

HIMMEL_VM_LOCK_PERMANENT=0

HIMMEL_VM_LOCK_QUIET=0

_VM_LOCK_GEN_DIRS=()
_VM_LOCK_GEN_VALS=()

_vm_lock_gen_set() {
    local i n=${#_VM_LOCK_GEN_DIRS[@]}
    for ((i = 0; i < n; i++)); do
        if [ "${_VM_LOCK_GEN_DIRS[$i]}" = "$1" ]; then
            _VM_LOCK_GEN_VALS[i]="$2"
            return 0
        fi
    done
    _VM_LOCK_GEN_DIRS[n]="$1"
    _VM_LOCK_GEN_VALS[n]="$2"
}

_vm_lock_gen_get() {
    local i n=${#_VM_LOCK_GEN_DIRS[@]}
    for ((i = 0; i < n; i++)); do
        if [ "${_VM_LOCK_GEN_DIRS[$i]}" = "$1" ]; then
            printf '%s' "${_VM_LOCK_GEN_VALS[$i]}"
            return 0
        fi
    done
    return 0
}

_vm_lock_gen_unset() {
    local i j n=${#_VM_LOCK_GEN_DIRS[@]}
    for ((i = 0; i < n; i++)); do
        [ "${_VM_LOCK_GEN_DIRS[$i]}" = "$1" ] || continue
        for ((j = i; j < n - 1; j++)); do
            _VM_LOCK_GEN_DIRS[j]="${_VM_LOCK_GEN_DIRS[$((j + 1))]}"
            _VM_LOCK_GEN_VALS[j]="${_VM_LOCK_GEN_VALS[$((j + 1))]}"
        done
        unset "_VM_LOCK_GEN_DIRS[$((n - 1))]" "_VM_LOCK_GEN_VALS[$((n - 1))]"
        return 0
    done
    return 0
}

_vm_lock_is_held() {
    case ":${HIMMEL_VM_LOCK_HELD:-}:" in
        *":$1:"*) return 0 ;;
        *) return 1 ;;
    esac
}

_vm_lock_mark_held() {
    local dir="$1"
    _vm_lock_is_held "$dir" || HIMMEL_VM_LOCK_HELD="${HIMMEL_VM_LOCK_HELD:+$HIMMEL_VM_LOCK_HELD:}$dir"
    export HIMMEL_VM_LOCK_HELD
    _vm_lock_gen_set "$dir" "$(_vm_lock_owner_raw "$dir")"
}

_vm_lock_unmark_held() {
    local dir="$1" part new=""
    local IFS=:
    for part in ${HIMMEL_VM_LOCK_HELD:-}; do
        [ "$part" = "$dir" ] && continue
        new="${new:+$new:}$part"
    done
    HIMMEL_VM_LOCK_HELD="$new"
    export HIMMEL_VM_LOCK_HELD
    _vm_lock_gen_unset "$dir"
}

_vm_lock_path() { printf '%s/himmel-vm-lock-%s' "$HIMMEL_VM_LOCK_DIR" "$1"; }

_vm_lock_host() { printf '%s' "${HOSTNAME:-$(hostname 2>/dev/null || echo unknown)}"; }

_vm_lock_same_host() {
    [ "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" = \
      "$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')" ]
}

_vm_lock_probe_pid() {
    local err rc=0
    err=$(kill -0 "$1" 2>&1) || rc=$?
    [ "$rc" -eq 0 ] && return 0
    case "$err" in
        *"No such process"*) return 1 ;;
        *) return 2 ;;
    esac
}

_vm_lock_drop() {
    local f
    [ -L "$1" ] && return 1
    for f in "$1"/* "$1"/.[!.]* "$1"/..?*; do
        if [ -e "$f" ] || [ -L "$f" ]; then
            case "$f" in
                "$1"/owner) ;;
                *) return 1 ;;
            esac
        fi
    done
    rm -f "$1/owner" 2>/dev/null
    rmdir "$1" 2>/dev/null
}

_vm_lock_dir_empty() {
    local f
    for f in "$1"/* "$1"/.[!.]* "$1"/..?*; do
        if [ -e "$f" ] || [ -L "$f" ]; then return 1; fi
    done
    return 0
}

_vm_lock_owner_raw() { cat "$1/owner" 2>/dev/null || printf ''; }

_vm_lock_owner_field() {
    local k v
    [ -f "$1" ] || { printf ''; return 0; }
    while IFS='=' read -r k v; do
        [ "$k" = "$2" ] && { printf '%s' "$v"; return 0; }
    done < "$1" 2>/dev/null
    printf ''
}

_vm_lock_wait_brand() {
    local s=0
    while [ "$s" -lt 20 ]; do
        case "$(_vm_lock_owner_field "$1/owner" started)" in
            ''|*[!0-9]*) ;;
            *) return 0 ;;
        esac
        sleep 0.05
        s=$((s + 1))
    done
    case "$(_vm_lock_owner_field "$1/owner" started)" in
        ''|*[!0-9]*) return 1 ;;
        *) return 0 ;;
    esac
}

_vm_lock_claim_contended() {
    _vm_lock_wait_brand "$1" && return 0
    [ -f "$1/owner" ]
}

_vm_lock_claim() {
    local dir="$1"; shift
    mkdir "$dir" 2>/dev/null || return 1
    local payload
    payload=$(
        printf 'pid=%s\n' "$$"
        printf 'host=%s\n' "$(_vm_lock_host)"
        printf 'started=%s\n' "$(date +%s)"
        printf '%s\n' "$@"
    )
    if ! ( set -C; printf '%s\n' "$payload" > "$dir/owner" ) 2>/dev/null; then
        [ -e "$dir/owner" ] || rmdir "$dir" 2>/dev/null
        return 1
    fi
    return 0
}

_vm_lock_reclaim() {
    local dir="$1" expected="$2" claim="${1}.claim" rc=1

    if ! mkdir "$claim" 2>/dev/null; then
        local c_started c_age=-1
        if _vm_lock_wait_brand "$claim"; then
            c_started=$(_vm_lock_owner_field "$claim/owner" started)
            case "$c_started" in
                ''|*[!0-9]*) ;;
                *) c_age=$(( $(date +%s) - 10#$c_started )) ;;
            esac
            if [ "$c_age" -ge 0 ] && [ "$c_age" -lt 120 ]; then
                return 1
            fi
        elif [ -f "$claim/owner" ]; then
            return 1
        fi
        if ! _vm_lock_drop "$claim"; then
            echo "RECLAIM ERROR: could not clear a stranded takeover claim at $claim" >&2
            return 2
        fi
        if ! mkdir "$claim" 2>/dev/null; then
            _vm_lock_claim_contended "$claim" && return 1
            echo "RECLAIM ERROR: could not create a takeover claim at $claim" >&2
            return 2
        fi
    fi
    if ! ( set -C; printf 'pid=%s\nhost=%s\nstarted=%s\n' "$$" "$(_vm_lock_host)" "$(date +%s)" \
            > "$claim/owner" ) 2>/dev/null; then
        _vm_lock_claim_contended "$claim" && return 1
        rmdir "$claim" 2>/dev/null
        echo "RECLAIM ERROR: could not brand the takeover claim at $claim" >&2
        return 2
    fi

    if [ "$(_vm_lock_owner_raw "$dir")" = "$expected" ]; then
        if _vm_lock_drop "$dir"; then
            if _vm_lock_claim "$dir"; then
                rc=0
            elif _vm_lock_wait_brand "$dir"; then
                rc=1
            else
                echo "RECLAIM ERROR: dropped the abandoned lock at $dir but could not re-acquire it" >&2
                rc=2
            fi
        else
            echo "RECLAIM ERROR: $dir holds more than a lone owner file — not a vm-lock; refusing to delete it" >&2
            rc=2
        fi
    fi
    _vm_lock_drop "$claim"
    return "$rc"
}

_vm_lock_owner_stale() {
    local dir="$1" o_started now dated=0 same_host=0 probe_rc=2
    _VM_LOCK_O_RAW=$(_vm_lock_owner_raw "$dir")
    _VM_LOCK_O_PID=$(_vm_lock_owner_field "$dir/owner" pid)
    case "$_VM_LOCK_O_PID" in *[!0-9]*) _VM_LOCK_O_PID='' ;; esac
    _VM_LOCK_O_HOST=$(_vm_lock_owner_field "$dir/owner" host)
    _VM_LOCK_O_AGE=-1
    o_started=$(_vm_lock_owner_field "$dir/owner" started)
    now=$(date +%s)
    case "$o_started" in
        ''|*[!0-9]*) ;;
        *) _VM_LOCK_O_AGE=$(( now - 10#$o_started )); dated=1 ;;
    esac
    _vm_lock_same_host "$_VM_LOCK_O_HOST" "$(_vm_lock_host)" && same_host=1
    if [ -n "$_VM_LOCK_O_PID" ] && [ "$same_host" -eq 1 ]; then
        probe_rc=0
        _vm_lock_probe_pid "$_VM_LOCK_O_PID" || probe_rc=$?
        [ "$probe_rc" -eq 1 ] && return 0
    fi
    [ "$dated" -eq 1 ] && [ "$_VM_LOCK_O_AGE" -ge "$HIMMEL_VM_LOCK_TTL" ] && return 0
    if [ "$dated" -eq 0 ]; then
        { [ -z "$_VM_LOCK_O_PID" ] || [ "$same_host" -eq 0 ]; } && return 0
    fi
    [ "$probe_rc" -eq 0 ] && return 1
    return 2
}

vm_lock_holder_live() {
    local dir rc=0; dir=$(_vm_lock_path "$1")
    if [ ! -e "$dir" ] && [ ! -L "$dir" ]; then echo none; return 0; fi
    if [ -L "$dir" ] || [ ! -d "$dir" ]; then echo unknown; return 0; fi
    if [ ! -e "$dir/owner" ] && [ ! -L "$dir/owner" ]; then
        if _vm_lock_dir_empty "$dir"; then echo none; else echo unknown; fi
        return 0
    fi
    if [ -L "$dir/owner" ] || [ ! -f "$dir/owner" ] || [ ! -r "$dir/owner" ]; then echo unknown; return 0; fi
    _vm_lock_owner_stale "$dir" || rc=$?
    case "$rc" in
        0) echo dead ;;
        1) echo live ;;
        *) echo unknown ;;
    esac
    return 0
}

vm_lock_acquire() {
    local name="$1" dir; dir=$(_vm_lock_path "$name")
    HIMMEL_VM_LOCK_PERMANENT=0
    [ "$HIMMEL_VM_LOCK" = "0" ] && return 0
    _vm_lock_is_held "$dir" && return 0

    if [ -L "$dir" ]; then
        [ "$HIMMEL_VM_LOCK_QUIET" -eq 1 ] || echo "REFUSED: $dir is a symlink — the vm-lock must be a real directory (check HIMMEL_VM_LOCK_DIR)." >&2
        HIMMEL_VM_LOCK_PERMANENT=1
        return 1
    fi
    mkdir -p "$(dirname "$dir")" 2>/dev/null

    if _vm_lock_claim "$dir"; then
        _vm_lock_mark_held "$dir"
        return 0
    fi

    _vm_lock_wait_brand "$dir"
    if [ ! -f "$dir/owner" ]; then
        if ! _vm_lock_dir_empty "$dir"; then
            [ "$HIMMEL_VM_LOCK_QUIET" -eq 1 ] || echo "REFUSED: $dir exists, has no owner file, and is not empty — this does not look like a vm-lock. Check HIMMEL_VM_LOCK_DIR." >&2
            HIMMEL_VM_LOCK_PERMANENT=1
            return 1
        fi
        if _vm_lock_reclaim "$dir" ""; then
            _vm_lock_mark_held "$dir"
            return 0
        fi
    fi

    local o_raw o_pid o_host age stale=0 stale_rc=0
    _vm_lock_owner_stale "$dir" || stale_rc=$?
    [ "$stale_rc" -eq 0 ] && stale=1
    o_raw="$_VM_LOCK_O_RAW" o_pid="$_VM_LOCK_O_PID" o_host="$_VM_LOCK_O_HOST" age="$_VM_LOCK_O_AGE"

    if [ "$stale" -eq 1 ]; then
        local reclaim_rc=0
        _vm_lock_reclaim "$dir" "$o_raw" || reclaim_rc=$?
        if [ "$reclaim_rc" -eq 0 ]; then
            echo "NOTE: cleared an abandoned vm-lock for '$name' (pid=${o_pid:-?} host=${o_host:-?} age=${age}s)" >&2
            _vm_lock_mark_held "$dir"
            return 0
        fi
        if [ "$reclaim_rc" -eq 2 ]; then
            HIMMEL_VM_LOCK_PERMANENT=1
            [ "$HIMMEL_VM_LOCK_QUIET" -eq 1 ] || echo "REFUSED: could not take over the vm-lock for '$name' — reclaim failed (RECLAIM ERROR above)." >&2
            return 1
        fi
        [ "$HIMMEL_VM_LOCK_QUIET" -eq 1 ] || echo "REFUSED: lost the race to take over the vm-lock for '$name' — another run claimed it; nothing wedged, retry." >&2
        return 1
    fi

    [ "$HIMMEL_VM_LOCK_QUIET" -eq 1 ] || echo "REFUSED: another run holds the vm-lock for '$name' (pid=${o_pid:-unknown} host=${o_host:-unknown} age=${age}s), TTL ${HIMMEL_VM_LOCK_TTL}s. HIMMEL_VM_LOCK=0 opts out; HIMMEL_VM_LOCK_WAIT=<seconds> queues for it." >&2
    return 1
}

_vm_lock_queue_dir() { printf '%s.q' "$(_vm_lock_path "$1")"; }

HIMMEL_VM_QUEUE_TICKET_DIR=""
HIMMEL_VM_QUEUE_TICKET_STARTED=""
HIMMEL_VM_QUEUE_BLOCKER_PID=""
HIMMEL_VM_QUEUE_BLOCKER_HOST=""

_vm_lock_queue_brand() {
    local dir="$1" started="$2" stale_after="$3" tmp
    tmp="$(dirname "$dir")/.brand.$$.tmp"
    if ! { printf 'pid=%s\n' "$$"
           printf 'host=%s\n' "$(_vm_lock_host)"
           printf 'started=%s\n' "$started"
           printf 'stale_after=%s\n' "$stale_after"
           printf 'seen=%s\n' "$(date +%s)"
         } > "$tmp" 2>/dev/null; then
        rm -f "$tmp" 2>/dev/null
        return 1
    fi
    # prim-ok: queue records retain the caller's umask permissions for waiters; atomic_write would force mode 0600.
    mv -f "$tmp" "$dir/owner" 2>/dev/null || { rm -f "$tmp" 2>/dev/null; return 1; }
}

_vm_lock_queue_resolve_stale_after() {
    case "$1" in
        ''|*[!0-9]*) printf '%s' "$HIMMEL_VM_QUEUE_STALE_AFTER"; return 0 ;;
    esac
    local v=$(( 10#$1 ))
    if [ "$v" -le 0 ] || [ "$v" -gt "$HIMMEL_VM_QUEUE_STALE_AFTER_CEILING" ]; then
        printf '%s' "$HIMMEL_VM_QUEUE_STALE_AFTER"
    else
        printf '%s' "$v"
    fi
}

vm_lock_queue_join() {
    local qdir; qdir=$(_vm_lock_queue_dir "$1")
    local tdir="$qdir/$$" stamp
    mkdir -p "$qdir" 2>/dev/null || return 0
    mkdir "$tdir" 2>/dev/null || return 0
    stamp=$(date +%s)
    if ! _vm_lock_queue_brand "$tdir" "$stamp" "$HIMMEL_VM_QUEUE_STALE_AFTER"; then
        rmdir "$tdir" 2>/dev/null
        return 0
    fi
    HIMMEL_VM_QUEUE_TICKET_DIR="$tdir"
    HIMMEL_VM_QUEUE_TICKET_STARTED="$stamp"
    return 0
}

vm_lock_queue_leave() {
    [ -n "$HIMMEL_VM_QUEUE_TICKET_DIR" ] || return 0
    _vm_lock_drop "$HIMMEL_VM_QUEUE_TICKET_DIR"
    HIMMEL_VM_QUEUE_TICKET_DIR=""
    HIMMEL_VM_QUEUE_TICKET_STARTED=""
}

_vm_lock_queue_ticket_dead() {
    local dir="$1" o_pid o_host o_seen o_stale_after now age=-1 dated=0 same_host=0 probe_rc=0
    _vm_lock_wait_brand "$dir" || return 0
    o_pid=$(_vm_lock_owner_field "$dir/owner" pid)
    case "$o_pid" in *[!0-9]*) o_pid='' ;; esac
    o_host=$(_vm_lock_owner_field "$dir/owner" host)
    o_seen=$(_vm_lock_owner_field "$dir/owner" seen)
    case "$o_seen" in ''|*[!0-9]*) o_seen=$(_vm_lock_owner_field "$dir/owner" started) ;; esac
    o_stale_after=$(_vm_lock_queue_resolve_stale_after "$(_vm_lock_owner_field "$dir/owner" stale_after)")
    now=$(date +%s)
    case "$o_seen" in
        ''|*[!0-9]*) ;;
        *) age=$(( now - 10#$o_seen )); dated=1 ;;
    esac
    _vm_lock_same_host "$o_host" "$(_vm_lock_host)" && same_host=1
    if [ -n "$o_pid" ] && [ "$same_host" -eq 1 ]; then
        _vm_lock_probe_pid "$o_pid" || probe_rc=$?
        [ "$probe_rc" -eq 1 ] && return 0
    fi
    [ "$dated" -eq 1 ] && [ "$age" -ge "$o_stale_after" ] && return 0
    if [ "$dated" -eq 0 ] && { [ -z "$o_pid" ] || [ "$same_host" -eq 0 ]; }; then
        return 0
    fi
    return 1
}

vm_lock_queue_prune() {
    local qdir; qdir=$(_vm_lock_queue_dir "$1")
    local f
    [ -d "$qdir" ] || return 0
    for f in "$qdir"/*; do
        [ -d "$f" ] || continue
        case "${f##*/}" in ''|*[!0-9]*) continue ;; esac
        [ "$f" = "$HIMMEL_VM_QUEUE_TICKET_DIR" ] && continue
        _vm_lock_queue_ticket_dead "$f" && _vm_lock_drop "$f"
    done
}

vm_lock_queue_live_count() {
    local qdir; qdir=$(_vm_lock_queue_dir "$1")
    local f n=0
    if [ -d "$qdir" ]; then
        vm_lock_queue_prune "$1"
        for f in "$qdir"/*; do
            [ -d "$f" ] || continue
            case "${f##*/}" in ''|*[!0-9]*) continue ;; esac
            n=$((n + 1))
        done
    fi
    printf '%s' "$n"
}

vm_lock_queue_is_our_turn() {
    HIMMEL_VM_QUEUE_BLOCKER_PID=""
    HIMMEL_VM_QUEUE_BLOCKER_HOST=""
    [ -n "$HIMMEL_VM_QUEUE_TICKET_DIR" ] || return 0
    vm_lock_queue_prune "$1"

    local my_started
    my_started=$(_vm_lock_owner_field "$HIMMEL_VM_QUEUE_TICKET_DIR/owner" started)
    case "$my_started" in
        ''|*[!0-9]*)
            my_started=""
            if [ -n "$HIMMEL_VM_QUEUE_TICKET_STARTED" ]; then
                mkdir -p "$HIMMEL_VM_QUEUE_TICKET_DIR" 2>/dev/null
                if _vm_lock_queue_brand "$HIMMEL_VM_QUEUE_TICKET_DIR" \
                        "$HIMMEL_VM_QUEUE_TICKET_STARTED" "$HIMMEL_VM_QUEUE_STALE_AFTER"; then
                    my_started="$HIMMEL_VM_QUEUE_TICKET_STARTED"
                fi
            fi
            case "$my_started" in
                ''|*[!0-9]*) return 0 ;;
            esac
            ;;
        *)
            _vm_lock_queue_brand "$HIMMEL_VM_QUEUE_TICKET_DIR" "$my_started" \
                "$(_vm_lock_queue_resolve_stale_after "$(_vm_lock_owner_field "$HIMMEL_VM_QUEUE_TICKET_DIR/owner" stale_after)")"
            ;;
    esac

    local qdir; qdir=$(_vm_lock_queue_dir "$1")
    local f pid started host blocked=0 have_best=0 best_started=0 best_pid=0
    for f in "$qdir"/*; do
        [ -d "$f" ] || continue
        [ "$f" = "$HIMMEL_VM_QUEUE_TICKET_DIR" ] && continue
        pid="${f##*/}"
        case "$pid" in ''|*[!0-9]*) continue ;; esac
        started=$(_vm_lock_owner_field "$f/owner" started)
        host=$(_vm_lock_owner_field "$f/owner" host)
        case "$started" in
            ''|*[!0-9]*)
                blocked=1
                if [ "$have_best" -eq 0 ]; then
                    HIMMEL_VM_QUEUE_BLOCKER_PID="$pid"
                    HIMMEL_VM_QUEUE_BLOCKER_HOST="$host"
                fi
                continue
                ;;
        esac
        if [ "$started" -lt "$my_started" ] || \
           { [ "$started" -eq "$my_started" ] && [ "$pid" -lt "$$" ]; }; then
            blocked=1
            if [ "$have_best" -eq 0 ] || [ "$started" -lt "$best_started" ] || \
               { [ "$started" -eq "$best_started" ] && [ "$pid" -lt "$best_pid" ]; }; then
                have_best=1
                best_started="$started"
                best_pid="$pid"
                HIMMEL_VM_QUEUE_BLOCKER_PID="$pid"
                HIMMEL_VM_QUEUE_BLOCKER_HOST="$host"
            fi
        fi
    done
    [ "$blocked" -eq 1 ] && return 1
    return 0
}

vm_lock_acquire_waiting() {
    local name="$1"

    if [ "$HIMMEL_VM_LOCK_WAIT" -le 0 ]; then
        if [ "$HIMMEL_VM_LOCK" = "0" ] || _vm_lock_is_held "$(_vm_lock_path "$name")"; then
            vm_lock_acquire "$name" && return 0
            return 2
        fi
        local qcount; qcount=$(vm_lock_queue_live_count "$name")
        if [ "$qcount" -gt 0 ]; then
            [ "$HIMMEL_VM_LOCK_QUIET" -eq 1 ] || echo "REFUSED: $qcount queued waiter(s) already ahead for vm-lock '$name' — this is a no-wait attempt, it yields to them rather than cutting in line. HIMMEL_VM_LOCK_WAIT=<seconds> to queue instead." >&2
            return 2
        fi
        vm_lock_acquire "$name" && return 0
        return 2
    fi

    if [ "$HIMMEL_VM_LOCK" = "0" ] || _vm_lock_is_held "$(_vm_lock_path "$name")"; then
        vm_lock_acquire "$name" && return 0
        return 2
    fi

    local start deadline now waited nap remaining
    start=$(date +%s)
    deadline=$(( start + 10#$HIMMEL_VM_LOCK_WAIT ))
    vm_lock_queue_join "$name"

    HIMMEL_VM_LOCK_QUIET=1
    while :; do
        if vm_lock_queue_is_our_turn "$name" && vm_lock_acquire "$name"; then
            HIMMEL_VM_LOCK_QUIET=0
            waited=$(( $(date +%s) - start ))
            [ "$waited" -gt 0 ] && echo "ACQUIRED: got the vm-lock for '$name' after waiting ${waited}s." >&2
            vm_lock_queue_leave
            return 0
        fi
        now=$(date +%s)
        [ "$HIMMEL_VM_LOCK_PERMANENT" -eq 1 ] && break
        [ "$now" -ge "$deadline" ] && break
        echo "WAITING: vm-lock '$name' still contended (waited $(( now - start ))s of ${HIMMEL_VM_LOCK_WAIT}s budget)..." >&2
        nap="$HIMMEL_VM_LOCK_WAIT_INTERVAL"
        remaining=$(( deadline - now ))
        [ "$nap" -gt "$remaining" ] && nap="$remaining"
        sleep "$nap"
    done
    HIMMEL_VM_LOCK_QUIET=0

    if vm_lock_queue_is_our_turn "$name" && vm_lock_acquire "$name"; then
        waited=$(( $(date +%s) - start ))
        echo "ACQUIRED: got the vm-lock for '$name' after waiting ${waited}s." >&2
        vm_lock_queue_leave
        return 0
    fi
    if [ "$HIMMEL_VM_LOCK_PERMANENT" -eq 1 ]; then
        echo "NOT QUEUED: the refusal above is a safety refusal, not a held lock — waiting cannot clear it." >&2
        vm_lock_queue_leave
        return 2
    fi
    waited=$(( $(date +%s) - start ))
    if [ -n "$HIMMEL_VM_QUEUE_BLOCKER_PID" ]; then
        echo "GAVE UP: waited ${waited}s for vm-lock '$name' — still behind an older waiter (pid=$HIMMEL_VM_QUEUE_BLOCKER_PID host=${HIMMEL_VM_QUEUE_BLOCKER_HOST:-unknown})." >&2
    else
        echo "GAVE UP: waited ${waited}s for vm-lock '$name' and it is still held." >&2
    fi
    printf 'VM-LOCK-WAIT EXPIRED after %ss — vm-lock '"'"'%s'"'"' NOT acquired\n' "$waited" "$name"
    vm_lock_queue_leave
    return 5
}

_vm_lock_release_cas() {
    local dir="$1" expected="$2" claim="${1}.claim"
    if ! mkdir "$claim" 2>/dev/null; then
        return 0
    fi
    if ! ( set -C; printf 'pid=%s\nhost=%s\nstarted=%s\n' "$$" "$(_vm_lock_host)" "$(date +%s)" \
            > "$claim/owner" ) 2>/dev/null; then
        return 0
    fi
    if [ "$(_vm_lock_owner_raw "$dir")" = "$expected" ]; then
        _vm_lock_drop "$dir"
    fi
    _vm_lock_drop "$claim"
    return 0
}

vm_lock_release() {
    local name="$1" dir; dir=$(_vm_lock_path "$name")
    local gen; gen=$(_vm_lock_gen_get "$dir")
    if [ -n "$gen" ]; then
        _vm_lock_release_cas "$dir" "$gen"
    fi
    _vm_lock_unmark_held "$dir"
}
