#!/usr/bin/env bash
# project-mode.sh — the one owner of "which tracker, which forge" (spec section 1).
_project_mode_origin_host() {
    local u rest authority scheme
    u=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
    scheme="${u%%://*}"
    authority=""
    case "$u" in
        *://*)
            case "$scheme" in
                ''|*[!a-z0-9+.-]*) ;;
                *) rest="${u#*://}"; authority="${rest%%/*}" ;;
            esac
            ;;
    esac
    if [ -z "$authority" ]; then
        case "${u%%/*}" in
            *:*) authority="${u%%:*}" ;;
        esac
    fi
    authority="${authority##*@}"
    authority="${authority%%:*}"
    printf '%s' "${authority%.}"
}

_project_mode_detect_forge() {
    local origin host
    if [ "$(git rev-parse --is-inside-work-tree 2>/dev/null)" != true ]; then
        printf 'none\n'
        return 0
    fi
    origin=$(git remote get-url origin 2>/dev/null) || origin=""
    host=$(_project_mode_origin_host "$origin")
    case "$host" in
        github.com|*.github.com) printf 'github\n' ;;
        *)
            if [ -n "$origin" ] && [ "${1:-}" != quiet ]; then
                echo "project-mode: origin (${host:-no host}) is not on github.com — forge is local-git (set FORGE or git config himmel.forge to choose)" >&2
            fi
            printf 'local-git\n'
            ;;
    esac
}

project_mode_tracker() {
    local t src
    if [ -n "${TRACKER:-}" ]; then
        t="$TRACKER"; src="TRACKER"
    else
        t=$(git config --get himmel.tracker 2>/dev/null) || t=""
        src="git config himmel.tracker"
    fi
    if [ -z "$t" ]; then
        if [ -n "${JIRA_PROJECT_KEY:-}" ]; then printf 'jira\n'; else printf 'local\n'; fi
        return 0
    fi
    case "$t" in
        jira)
            if [ -z "${JIRA_PROJECT_KEY:-}" ]; then
                echo "project-mode: $src=jira but JIRA_PROJECT_KEY is not set — set it, or choose TRACKER=github|local|none" >&2
                return 2
            fi
            ;;
        github|local|none) ;;
        *)
            echo "project-mode: invalid $src='$t' (expected jira|github|local|none)" >&2
            return 2
            ;;
    esac
    printf '%s\n' "$t"
}

project_mode_dropped() {
    if [ "${FORGE:-}" = bitbucket ] || [ "$(git config --get himmel.forge)" = bitbucket ]; then
        echo "Himmel no longer works with Bitbucket and ignores this setting. To stop this line, remove FORGE=bitbucket or run git config --unset himmel.forge (with --global if it is set for all projects)."
    fi
}

project_mode_forge() {
    local quiet="" f src dropped
    if [ "${1:-}" = --for-guard ]; then
        _project_mode_detect_forge quiet
        return 0
    fi
    [ "${1:-}" = --quiet ] && quiet=quiet
    if [ -z "$quiet" ]; then
        dropped=$(project_mode_dropped)
        [ -z "$dropped" ] || { printf '%s\n' "$dropped" >&2; quiet=quiet; }
    fi
    f="${FORGE:-}"; src="FORGE"
    [ "$f" != bitbucket ] || f=""
    if [ -n "$f" ]; then
        case "$f" in
            github|local-git|none) ;;
            *) echo "project-mode: invalid FORGE='$f' (expected github|local-git|none)" >&2; return 2 ;;
        esac
    else
        f=$(git config --get himmel.forge 2>/dev/null) || f=""
        src="git config himmel.forge"
        case "$f" in
            ''|bitbucket) _project_mode_detect_forge $quiet; return 0 ;;
            github|local-git) ;;
            *) echo "project-mode: invalid $src='$f' (expected github|local-git)" >&2; return 2 ;;
        esac
    fi
    if [ "$f" = local-git ] && [ "$(_project_mode_detect_forge quiet)" = github ]; then
        echo "project-mode: $src=local-git refused — origin is github.com; local-git is never selected on a hosted origin (I8)" >&2
        return 2
    fi
    printf '%s\n' "$f"
}

project_mode_id_pattern() {
    local t key prefix nl='
'
    if [ -n "${TICKET_ID_PATTERN:-}" ]; then
        case "$TICKET_ID_PATTERN" in
            *"$nl"*)
                echo "project-mode: TICKET_ID_PATTERN is multi-line (expected one ERE; join alternatives with |)" >&2
                return 2
                ;;
        esac
        printf '%s\n' "$TICKET_ID_PATTERN"
        return 0
    fi
    t=$(project_mode_tracker) || return 2
    case "$t" in
        jira)
            key=$(printf '%s' "$JIRA_PROJECT_KEY" | sed 's/[][\\.^$*+?(){}|]/\\&/g')
            printf '%s-[0-9]+\n' "$key"
            ;;
        local)
            prefix=$(git config --get himmel.trackerPrefix 2>/dev/null) || prefix=""
            [ -n "$prefix" ] || { printf '%s\n' '(^|[^0-9A-Za-z_])(#|LOCAL-)[0-9]+([^0-9A-Za-z_]|$)'; return 0; }
            case "$prefix" in
                [A-Z]*) ;;
                *) prefix="" ;;
            esac
            case "$prefix" in
                ''|*[!A-Z0-9]*)
                    echo "project-mode: invalid git config himmel.trackerPrefix (expected an uppercase letter, then A-Z/0-9)" >&2
                    return 2
                    ;;
            esac
            printf '(^|[^0-9A-Za-z_])%s-[0-9]+([^0-9A-Za-z_]|$)\n' "$prefix"
            ;;
        github) printf '%s\n' '(^|[^0-9A-Za-z_])#[0-9]+([^0-9A-Za-z_]|$)' ;;
        none) printf '\n' ;;
    esac
}

project_mode_commit_rule() {
    local top f
    git rev-parse --git-dir >/dev/null 2>&1 || return 0
    top=$(git rev-parse --show-toplevel) || return 1
    for f in "$top"/commitlint.config.* "$top"/.commitlintrc* "$top"/.gitlint; do
        [ ! -f "$f" ] || { printf '%s\n' "${f##*/}"; return 0; }
    done
    ! grep -Eq '^[[:space:]]*"commitlint"[[:space:]]*:' "$top/package.json" 2>/dev/null || printf 'package.json\n'
}

project_mode_conventional() {
    local value="${CONVENTIONAL_COMMITS:-}"
    while [[ "$value" = *$'\n' ]]; do value="${value%?}"; done
    case "$value" in
        0|[Ff][Aa][Ll][Ss][Ee]|[Oo][Ff][Ff]|[Nn][Oo]) return 1 ;;
        [Pp][Uu][Ll][Ll]-[Rr][Ee][Qq][Uu][Ee][Ss][Tt][Ss]) [ "${1:-commit}" = pull-request ] ;;
        '') [ -z "$(project_mode_commit_rule)" ] ;;
    esac
}

project_mode_id_required() {
    local t chosen key value
    if [ -n "${TICKET_ID_REQUIRED:-}" ]; then
        case "$TICKET_ID_REQUIRED" in
            *"
"*|*"	"*)
                echo "project-mode: TICKET_ID_REQUIRED carries a newline or TAB (expected 1|0)" >&2
                return 2
                ;;
        esac
        printf '%s\n' "$TICKET_ID_REQUIRED"
        return 0
    fi
    t=$(project_mode_tracker) || return 2
    if [ "$t" = none ]; then printf '0\n'; return 0; fi
    chosen="${TRACKER:-}${JIRA_PROJECT_KEY:-}${TICKET_ID_PATTERN:-}"
    for key in himmel.tracker himmel.trackerPrefix; do
        value=$(git config --get "$key") || [ $? -eq 1 ] || { echo "project-mode: git config $key cannot be read" >&2; return 2; }
        chosen="$chosen$value"
    done
    if [ -z "$chosen" ]; then printf '0\n'; return 0; fi
    printf '1\n'
}

project_mode_phases() {
    local f
    f=$(project_mode_forge) || return 2
    case "$f" in
        github)    printf 'LIVE PR-OPEN CI READY GO MERGED WRAPPED\n' ;;
        local-git) printf 'LIVE READY GO MERGED WRAPPED\n' ;;
        none)      printf 'LIVE READY WRAPPED\n' ;;
    esac
}

project_mode_env() {
    local t f r p
    t=$(project_mode_tracker) || return 2
    f=$(project_mode_forge --quiet) || return 2
    r=$(project_mode_id_required) || return 2
    p=$(project_mode_id_pattern) || return 2
    printf 'TRACKER=%s\tFORGE=%s\tTICKET_ID_REQUIRED=%s\tTICKET_ID_PATTERN=%s\n' "$t" "$f" "$r" "$p"
}
