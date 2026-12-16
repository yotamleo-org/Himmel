#!/usr/bin/env bash
# scripts/lib/timeout-bin.sh — SOURCED. Resolve a GNU-semantics `timeout` ONCE.
#
# `timeout` is a GNU coreutil: stock macOS ships neither it nor `gtimeout`
# (brew's coreutils installs the latter). Sourcing this sets:
#
#   _TIMEOUT_BIN  absolute path of the first of `timeout`, `gtimeout` that answers
#                 `--version` (rejects a non-GNU `timeout` that is not a
#                 command wrapper), else the portable shims/timeout; EMPTY if neither.
#
# and prints ONE stderr line when it is empty. Resolved to an absolute path on
# purpose: a call that overrides PATH (`PATH=$stub:$PATH cmd`) looks a bare name
# up in the NEW PATH.
#
# Use it as a bound that degrades to unbounded:
#   ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 5 20} bash "$SUT" ...
# but a row whose assertion IS "this terminates" must NOT run unbounded — an
# absent bound turns that failing row into a hung suite. Guard it instead:
#   if [ -n "$_TIMEOUT_BIN" ]; then <row>; else skip "<row>: no timeout"; fi
#
# bash 3.2-safe. Sourcing is idempotent: it re-resolves against the current PATH.

_timeout_bin_resolve() {
    local _c _p _s
    _TIMEOUT_BIN=""
    _TIMEOUT_BIN_PORTABLE=""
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
    _s="$(cd -P "${_s%/*}" 2>/dev/null && pwd -P)/shims/timeout"
    if [ -x "$_s" ] && "$_s" --version >/dev/null 2>&1; then
        _TIMEOUT_BIN="$_s"; _TIMEOUT_BIN_PORTABLE=1
        return 0
    fi
    echo "timeout-bin: no GNU 'timeout'/'gtimeout' on PATH (macOS: brew install coreutils) -- bounded calls run UNBOUNDED and hang-guard rows SKIP" >&2
    return 1
}
_timeout_bin_resolve || true
