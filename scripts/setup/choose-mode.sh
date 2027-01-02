#!/usr/bin/env bash
# choose-mode.sh -- ask for the tracker and forge, write git config.

_CM_LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd)/project-mode.sh"

_cm_resolve() {
    local root="$1" fn="$2"
    shift 2
    # shellcheck source=/dev/null
    # shellcheck disable=SC2086,SC2163  # $fn is a function name plus its flag; "$@" holds VAR=value words
    (cd "$root" && { [ $# -eq 0 ] || export "$@"; } && . "$_CM_LIB" && $fn)
}

_cm_ask() {
    local root="$1" key="$2" var="$3" fn="$4" choices="$5" cur def ans msg
    cur=$(git -C "$root" config --get "himmel.$key" 2>/dev/null) || cur=""
    if [ -n "$cur" ]; then def="$cur"; else def="auto: $(_cm_resolve "$root" "$fn" 2>/dev/null || echo '?')"; fi
    printf '  %s (%s) [%s]: ' "$key" "$choices" "$def"
    ans=""
    IFS= read -r ans || true
    printf '\n'
    ans=$(printf '%s' "$ans" | tr -d '[:space:]')
    if [ -z "$ans" ] || [ "$ans" = "$cur" ]; then return 0; fi
    case "|$choices|" in
        *"|$ans|"*) ;;
        *) echo "  invalid $key '$ans' (expected $choices); kept ${cur:-auto}" >&2; return 0 ;;
    esac
    if ! msg=$(_cm_resolve "$root" "$fn" "$var=$ans" 2>&1 >/dev/null); then
        echo "  ${msg:-project-mode refused $key=$ans}; kept ${cur:-auto}" >&2
        return 0
    fi
    git -C "$root" config "himmel.$key" "$ans" || { echo "  could not write git config himmel.$key" >&2; return 1; }
    echo "  wrote git config himmel.$key=$ans"
}

choose_mode() {
    local root="$1" t f req rc=0
    [ -f "$_CM_LIB" ] || { echo "  choose-mode: resolver missing ($_CM_LIB); skipped" >&2; return 0; }
    _cm_ask "$root" tracker TRACKER project_mode_tracker 'jira|github|local|none' || rc=1
    _cm_ask "$root" forge FORGE 'project_mode_forge --quiet' 'github|bitbucket|local-git' || rc=1
    t=$(_cm_resolve "$root" project_mode_tracker 2>&1) || { echo "  mode unresolved: $t" >&2; return "$rc"; }
    f=$(_cm_resolve "$root" 'project_mode_forge --quiet' 2>&1) || { echo "  mode unresolved: $f" >&2; return "$rc"; }
    echo "  mode: tracker=$t forge=$f"
    req=$(_cm_resolve "$root" project_mode_id_required 2>/dev/null) || req=1
    if [ "$req" = 0 ] && [ "$t" != none ]; then
        echo "  commits need no ticket ID: no ticket system is chosen, or TICKET_ID_REQUIRED=0 is set (docs/configuration.md#tracker-and-forge)"
    elif [ "$req" = 0 ]; then
        echo "  tracker=none: commits need no ticket ID locally; set TICKET_ID_REQUIRED=0 in your CI workflow too (docs/configuration.md#tracker-and-forge)"
    fi
    return "$rc"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    case "${1:-}" in
        -h|--help)
            cat <<'USAGE'
choose-mode.sh - ask for the tracker and the forge and write them to git config.

Usage: choose-mode.sh [repo-root]     (default: the current repository)
An answer that scripts/lib/project-mode.sh refuses is not written. Enter keeps the
current value; without a terminal nothing is asked or written.
Keys: himmel.tracker, himmel.forge (docs/configuration.md#tracker-and-forge).
Exit codes: 0 done or nothing changed, 1 git config could not be written.
USAGE
            exit 0 ;;
    esac
    if [ -t 0 ]; then
        choose_mode "${1:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
    else
        echo "  (non-interactive: tracker/forge left as configured; see docs/configuration.md#tracker-and-forge)"
    fi
fi
