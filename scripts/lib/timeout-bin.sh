#!/usr/bin/env bash
# scripts/lib/timeout-bin.sh — SOURCED.

_timeout_bin_resolve() {
    local CDPATH='' _c _p _s _reason="bundled watchdog unavailable"
    _TIMEOUT_BIN=""
    for _c in timeout gtimeout; do
        _p="$(command -v "$_c" 2>/dev/null)" || continue
        [ -n "$_p" ] || continue
        case "$_p" in
            /*) ;;
            */*) _p="$(cd -P "${_p%/*}" 2>/dev/null && pwd -P)/${_p##*/}" || continue ;;
            *) continue ;;
        esac
        if "$_p" --version >/dev/null 2>&1; then
            _TIMEOUT_BIN="$_p"
            return 0
        fi
    done
    _s="${BASH_SOURCE[0]}"
    case "$_s" in */*) ;; *) _s="./$_s" ;; esac
    _s="$(cd -P "${_s%/*}" 2>/dev/null && pwd -P)/shims/timeout" || _s=""
    if [ -z "$_TIMEOUT_BIN" ] && [ -x "$_s" ]; then
        _reason=""
        for _c in bash mktemp sleep cat rm; do
            command -v "$_c" >/dev/null 2>&1 || _reason="${_reason:-bundled watchdog needs} $_c"
        done
        if [ -z "$_reason" ]; then
            _TIMEOUT_BIN="$_s"
            return 0
        fi
    fi
    echo "timeout-bin: no GNU 'timeout'/'gtimeout' on PATH, $_reason (macOS: brew install coreutils) -- bounded calls run UNBOUNDED and hang-guard rows SKIP" >&2
    return 1
}
_timeout_bin_resolve || true
