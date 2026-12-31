#!/usr/bin/env bash
# detach.sh — run a command detached from the caller so it survives the caller
# returning AND exiting.
_DETACH_LIB_DIR=""
if [ -n "${BASH_VERSION:-}" ]; then
    _DETACH_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || _DETACH_LIB_DIR=""
fi

detach_run() {
    if [ "${HIMMEL_DETACH_INLINE:-}" = "1" ]; then
        "$@" </dev/null >/dev/null 2>&1
        return 0
    fi
    if [ -z "${DETACH_NO_SETSID:-}" ] && command -v setsid >/dev/null 2>&1; then
        setsid "$@" </dev/null >/dev/null 2>&1 &
    else
        "$@" </dev/null >/dev/null 2>&1 &
    fi
    disown 2>/dev/null || true
    return 0
}

detach_queued() {
    _dq_key="$1"
    shift
    _dq_cleanup=""
    if [ "${1:-}" = "--cleanup" ]; then
        _dq_cleanup="$2"
        shift 2
    fi
    if [ "${HIMMEL_DETACH_INLINE:-}" = "1" ]; then
        "$@" </dev/null >/dev/null 2>&1
        return 0
    fi
    _dq_script="${_DETACH_LIB_DIR:-}/../hooks/stop-queue.mjs"
    if [ "${HIMMEL_STOP_QUEUE_OFF:-}" != "1" ] && [ -n "${_DETACH_LIB_DIR:-}" ] \
        && [ -f "$_dq_script" ] && command -v node >/dev/null 2>&1; then
        if [ -n "$_dq_cleanup" ]; then
            node "$_dq_script" enqueue --key "$_dq_key" --cleanup "$_dq_cleanup" -- "$@" </dev/null >/dev/null 2>&1 && return 0
        else
            node "$_dq_script" enqueue --key "$_dq_key" -- "$@" </dev/null >/dev/null 2>&1 && return 0
        fi
    fi
    detach_run "$@"
}
