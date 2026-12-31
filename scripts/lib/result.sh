#!/usr/bin/env bash
# Platform guard: POSIX bash 3.2+.
# result.sh — fail-closed tri-state results for gate and hook scripts.
# Exit: 0 ok, 1 fail, 2 unknown.
# shellcheck disable=SC2034  # RESULT_* are the caller-facing outputs

RESULT_STATE="unknown"
RESULT_RC=""
RESULT_OUT=""

run_or_unknown() {
    RESULT_STATE="unknown"; RESULT_RC=""; RESULT_OUT=""
    [ $# -ge 1 ] || return 2
    local _out _rc
    _out="$("$@")"
    _rc=$?
    RESULT_RC="$_rc"
    RESULT_OUT="$_out"
    case "$_rc" in
        0) RESULT_STATE="ok";   return 0 ;;
        1) RESULT_STATE="fail"; return 1 ;;
        *) RESULT_STATE="unknown"; return 2 ;;
    esac
}

require_ok() {
    local _label="${1-}"
    shift
    run_or_unknown "$@"
    local _r=$?
    if [ "$_r" -ne 0 ]; then
        printf '%s: %s (rc=%s)\n' "$_label" "$(result_render)" "$RESULT_RC" >&2
    fi
    return "$_r"
}

result_render() {
    case "$RESULT_STATE" in
        ok)   echo "OK" ;;
        fail) echo "FAIL" ;;
        *)    echo "UNKNOWN" ;;
    esac
}
