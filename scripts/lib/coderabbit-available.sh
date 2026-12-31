#!/usr/bin/env bash
# coderabbit-available.sh — the ONE answer to "is CodeRabbit's App configured for THIS
# repo?".
cr_app_state() {
    [ "${CR_PROFILE:-}" = "none" ] && { printf 'disabled\n'; return 0; }

    case "${CR_APP:-}" in
        1) printf 'armed\n'; return 0 ;;
        0) printf 'disabled\n'; return 0 ;;
    esac

    local dir="${1:-$PWD}" val common cfg
    common=$(cd "$dir" 2>/dev/null && git rev-parse --git-common-dir 2>/dev/null) || common=""
    if [ -n "$common" ]; then
        case "$common" in
            /*) cfg="$common/config" ;;
            *)  cfg="$dir/$common/config" ;;
        esac
        val=$(git config --file "$cfg" --bool --get himmel.coderabbit 2>/dev/null) || val=""
    else
        val=""
    fi
    if [ -z "$val" ]; then
        val=$(cd "$dir" 2>/dev/null && git config --bool --local --get himmel.coderabbit 2>/dev/null) || val=""
    fi
    case "$val" in
        true)  printf 'armed\n'; return 0 ;;
        false) printf 'disabled\n'; return 0 ;;
    esac

    if [ -n "$common" ] && ( git config --file "$cfg" --get himmel.coderabbit ) >/dev/null 2>&1; then
        printf 'broken\n'
    elif ( cd "$dir" 2>/dev/null && git config --local --get himmel.coderabbit ) >/dev/null 2>&1; then
        printf 'broken\n'
    else
        printf 'not-configured\n'
    fi
    return 0
}

cr_app_configured() {
    [ "$(cr_app_state "${1:-$PWD}")" = "armed" ]
}
