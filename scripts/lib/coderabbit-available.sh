#!/usr/bin/env bash
# coderabbit-available.sh — the ONE answer to "is CodeRabbit read for THIS repo, and may it hold a merge?".
_cr_setting() {
    local dir="${1:-$PWD}" common cfg
    shift
    common=$(cd "$dir" 2>/dev/null && git rev-parse --git-common-dir 2>/dev/null) || common=""
    if [ -n "$common" ]; then
        case "$common" in
            /*) cfg="$common/config" ;;
            *)  cfg="$dir/$common/config" ;;
        esac
        git config --file "$cfg" "$@" 2>/dev/null && return 0
    fi
    (cd "$dir" 2>/dev/null && git config --local "$@" 2>/dev/null)
}

cr_app_state() {
    [ "${CR_PROFILE:-}" = "none" ] && { printf 'disabled\n'; return 0; }

    case "${CR_APP:-}" in
        1) printf 'armed\n'; return 0 ;;
        0) printf 'disabled\n'; return 0 ;;
    esac

    local dir="${1:-$PWD}" val
    case "$(_cr_setting "$dir" --get himmel.coderabbit)" in
        show|hold|hold-and-wait) printf 'armed\n'; return 0 ;;
        off) printf 'disabled\n'; return 0 ;;
    esac
    val=$(_cr_setting "$dir" --bool --get himmel.coderabbit) || val=""
    case "$val" in
        true)  printf 'armed\n' ;;
        false) printf 'disabled\n' ;;
        *)
            if _cr_setting "$dir" --get himmel.coderabbit >/dev/null; then printf 'broken\n'
            else printf 'not-configured\n'; fi ;;
    esac
    return 0
}

cr_app_configured() {
    [ "$(cr_app_state "${1:-$PWD}")" = "armed" ]
}

cr_hold_mode() {
    local dir="${1:-$PWD}" word
    case "$(cr_app_state "$dir")" in
        disabled) printf 'off\n'; return 0 ;;
        broken) printf 'broken\n'; return 0 ;;
        not-configured) printf 'unset\n'; return 0 ;;
    esac
    word=$(_cr_setting "$dir" --get himmel.coderabbit) || word=""
    case "$word" in
        show|hold|hold-and-wait) printf '%s\n' "$word" ;;
        *)
            if [ "$(_cr_setting "$dir" --bool --get himmel.coderabbitRequired)" = true ]; then printf 'hold-and-wait\n'
            else printf 'hold\n'; fi ;;
    esac
}
