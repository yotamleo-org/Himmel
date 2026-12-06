#!/usr/bin/env bash
# scripts/lib/watch-loop.sh -- a BOUNDED poll-loop runner.
#
# WHY: on 2026-08-16 a `watch-branches.sh` poll loop written into a Claude
# session's scratchpad was found still running ~10 hours after its session
# died -- fully orphaned, continuously spawning short-lived children, and a
# meaningful contributor to an unresponsive box. Scratchpad watcher loops
# have no TTL, never check whether the session they serve still exists, and
# nothing sweeps for them. The fix is not a watcher supervisor (a permanent
# process to solve permanent processes); the loops must BOUND THEMSELVES.
# Any session that wants a watch/poll loop should call this instead of
# hand-rolling `while true`.
#
# USAGE:
#   bash scripts/lib/watch-loop.sh --parent-pid <pid> \
#        [--ttl <seconds>] [--interval <seconds>] [--max-iterations <n>] \
#        -- <command...>
#
# Each iteration, in order, it stops (exit 0) when:
#   (a) elapsed wall time has reached --ttl (default 3600s);
#   (b) the iteration count has reached --max-iterations (0 = unlimited);
#   (c) `kill -0 <parent-pid>` says the parent is gone (the session that
#       spawned the watcher has exited -- stop serving a dead owner).
# Otherwise it runs <command...> once, bounded by --interval (a hung probe
# would otherwise block the loop from ever re-checking its own TTL or parent
# liveness -- bounding it by the TTL instead of --interval would still let a
# hung probe mask a dead parent for up to the whole remaining TTL, which is
# NOT "within about one interval"; exit status deliberately ignored -- a
# probe that fails is a result, not a reason to stop) and sleeps --interval,
# both capped to what's left of the TTL near expiry, before the next
# iteration.
#
# Always exits 0 when it stops itself and prints ONE reason line
# (ttl | max-iterations | parent-gone) so an operator reading a log knows
# why it stopped. Usage errors exit 2.
#
# Caveats, by design: the parent probe is `kill -0`, so the pid must be
# same-user (a foreign pid's EPERM is indistinguishable from gone), a
# REUSED pid looks alive, and an exited-but-unreaped (zombie) parent also
# looks alive -- the TTL is the backstop for all three.
#
# CONVENTIONS: bash 3.2-safe (no associative arrays, no mapfile). ASCII
# only, like scripts/lib/proc-tree.sh. No config file, no plugin surface --
# this is a guard, not a framework.
set -u

usage() {
    sed -n '2,/^set -u$/p' "${BASH_SOURCE[0]}" | sed '$d'
}

_wl_timeout() {
    local secs="$1"; shift
    local _wl_monitor_was_on=0
    [ "$secs" -lt 1 ] 2>/dev/null && secs=1
    if command -v timeout >/dev/null 2>&1; then timeout -k 1 "$secs" "$@"; return; fi
    if command -v gtimeout >/dev/null 2>&1; then gtimeout -k 1 "$secs" "$@"; return; fi
    if command -v setsid >/dev/null 2>&1; then
        setsid "$@" &
    else
        case $- in *m*) _wl_monitor_was_on=1 ;; esac
        set -m
        "$@" &
        [ "$_wl_monitor_was_on" -eq 1 ] || set +m
    fi
    local cpid=$! waited=0
    while kill -0 "$cpid" 2>/dev/null; do
        if [ "$waited" -ge "$secs" ]; then
            kill -TERM -- -"$cpid" 2>/dev/null || kill "$cpid" 2>/dev/null
            sleep 1
            { kill -0 -- -"$cpid" 2>/dev/null || kill -0 "$cpid" 2>/dev/null; } && { kill -KILL -- -"$cpid" 2>/dev/null || kill -9 "$cpid" 2>/dev/null; }
            wait "$cpid" 2>/dev/null
            return 124
        fi
        sleep 1
        waited=$((waited + 1))
    done
    wait "$cpid"
}

PARENT_PID=""
TTL=3600
INTERVAL=15
MAX_ITER=0

while [ $# -gt 0 ]; do
    case "$1" in
        --parent-pid) shift; PARENT_PID="${1:-}" ;;
        --ttl) shift; TTL="${1:-}" ;;
        --interval) shift; INTERVAL="${1:-}" ;;
        --max-iterations) shift; MAX_ITER="${1:-}" ;;
        --) shift; break ;;
        -h|--help) usage; exit 0 ;;
        *) printf 'watch-loop: unknown arg %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
    shift
done

for _v in PARENT_PID TTL INTERVAL; do
    case "${!_v}" in ''|*[!0-9]*) printf 'watch-loop: %s must be a positive integer (got "%s")\n' "$_v" "${!_v}" >&2; exit 2 ;; esac
    [ "${!_v}" -gt 0 ] || { printf 'watch-loop: %s must be > 0\n' "$_v" >&2; exit 2; }
done
case "$MAX_ITER" in ''|*[!0-9]*) printf 'watch-loop: --max-iterations must be a non-negative integer\n' >&2; exit 2 ;; esac
if [ $# -lt 1 ]; then
    printf 'watch-loop: no command given after --\n' >&2
    usage >&2
    exit 2
fi

SECONDS=0
iterations=0
reason=""
while :; do
    if [ "$SECONDS" -ge "$TTL" ]; then
        reason=ttl
        break
    fi
    if [ "$MAX_ITER" -gt 0 ] && [ "$iterations" -ge "$MAX_ITER" ]; then
        reason=max-iterations
        break
    fi
    if ! kill -0 "$PARENT_PID" 2>/dev/null; then
        reason=parent-gone
        break
    fi
    remaining=$((TTL - SECONDS))
    probe_bound=$INTERVAL
    [ "$remaining" -lt "$probe_bound" ] && probe_bound=$remaining
    _wl_timeout "$probe_bound" "$@"
    iterations=$((iterations + 1))
    if ! kill -0 "$PARENT_PID" 2>/dev/null; then
        reason=parent-gone
        break
    fi
    remaining=$((TTL - SECONDS))
    sleep_for=$INTERVAL
    [ "$remaining" -lt "$sleep_for" ] && sleep_for=$remaining
    [ "$sleep_for" -lt 0 ] && sleep_for=0
    sleep "$sleep_for"
done

printf 'watch-loop: exiting (%s) after %d iteration(s), %ds elapsed\n' "$reason" "$iterations" "$SECONDS"
exit 0
