#!/usr/bin/env bash

_timeout_bin_resolve() {
    local _c _p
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
    echo "timeout-bin: no GNU 'timeout'/'gtimeout' on PATH (macOS: brew install coreutils) -- bounded calls run UNBOUNDED and hang-guard rows SKIP" >&2
    return 1
}
_timeout_bin_resolve || true
