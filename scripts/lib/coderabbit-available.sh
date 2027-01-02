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

_cra_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# the value of CODERABBIT for the project in <dir>: its project.conf, then this computer's himmel.conf; empty when nobody chose. With "project" as second word only the project's own file counts
cr_chosen() {
    [ -f "$_cra_dir/load-dotenv.sh" ] || return 0
    # shellcheck source=scripts/lib/load-dotenv.sh
    # shellcheck disable=SC1091
    (
        cd "${1:-$PWD}" 2>/dev/null && . "$_cra_dir/load-dotenv.sh" || exit 0
        if [ "${2:-}" != project ]; then _himmel_config_layers CODERABBIT; exit; fi
        conf=$(_himmel_project_conf)
        [ -z "$conf" ] || [ ! -f "$conf" ] || _load_dotenv_extract "$conf" CODERABBIT
    ) | sed -n 's/^CODERABBIT=//p'
}

_cr_word() {
    local dir="$1" word
    word=$(cr_chosen "$dir")
    case "$word" in
        best-effort|wait|off) printf '%s\n' "$word"; return 0 ;;
        ?*) printf 'broken\n'; return 0 ;;
    esac
    word=$(_cr_setting "$dir" --bool --get himmel.coderabbit) || word=""
    case "$word" in
        true)
            if [ "$(_cr_setting "$dir" --bool --get himmel.coderabbitRequired)" = true ]; then printf 'wait\n'
            else printf 'best-effort\n'; fi ;;
        false) printf 'off\n' ;;
        *)
            if _cr_setting "$dir" --get himmel.coderabbit >/dev/null; then printf 'broken\n'
            else printf 'unset\n'; fi ;;
    esac
}

cr_app_state() {
    [ "${CR_PROFILE:-}" = "none" ] && { printf 'disabled\n'; return 0; }

    case "${CR_APP:-}" in
        1) printf 'armed\n'; return 0 ;;
        0) printf 'disabled\n'; return 0 ;;
    esac

    case "$(_cr_word "${1:-$PWD}")" in
        best-effort|wait) printf 'armed\n' ;;
        off) printf 'disabled\n' ;;
        unset) printf 'not-configured\n' ;;
        *) printf 'broken\n' ;;
    esac
    return 0
}

cr_app_configured() {
    [ "$(cr_app_state "${1:-$PWD}")" = "armed" ]
}

# Himmel writes a comment to CodeRabbit only where this project chose it: a value for the whole computer never posts anywhere.
cr_app_chosen_here() {
    cr_app_configured "$PWD" || return 1
    [ "${CR_APP:-}" = 1 ] || [ "$(_cr_setting "$PWD" --bool --get himmel.coderabbit)" = true ] || [ -n "$(cr_chosen "$PWD" project)" ]
}

cr_hold_mode() {
    local dir="${1:-$PWD}"
    case "$(cr_app_state "$dir")" in
        disabled) printf 'off\n' ;;
        broken) printf 'broken\n' ;;
        not-configured) printf 'unset\n' ;;
        *) if [ "$(_cr_word "$dir")" = wait ]; then printf 'wait\n'; else printf 'best-effort\n'; fi ;;
    esac
}
