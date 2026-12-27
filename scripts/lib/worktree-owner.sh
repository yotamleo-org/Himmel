#!/usr/bin/env bash
# worktree-owner.sh — who made a linked worktree, written down once when it is made. It removes, moves and locks nothing.
#   record <old> <new> <flag>   the post-checkout hook's work, for a new tree only   |   list [dir]   every linked tree with its record
# Nothing may be decided by a record: "unknown" or "no record" is never a reason to remove a tree.
WTO_RECORD=himmel-owner

wto_plain() {
    case "${1:-}" in '' | *[!A-Za-z0-9:._%-]*) printf unknown ;; *) printf '%s' "$1" ;; esac
}

wto_ticket_of() {
    local key=${JIRA_PROJECT_KEY:-HIMMEL} found=1
    case "$key" in '' | *[!A-Za-z0-9]*) key=HIMMEL ;; esac
    shopt -s nocasematch
    if [[ $1 =~ (^|[^A-Za-z0-9])$key-([0-9]+) ]]; then
        printf '%s-%s' "$key" "${BASH_REMATCH[2]}"
        found=0
    fi
    shopt -u nocasematch
    return "$found"
}

wto_record() {
    local dir tmp path branch commit session=unknown
    case "${1:-}" in '' | *[!0]*) return 0 ;; esac
    dir=$(git rev-parse --absolute-git-dir 2>/dev/null) && [ -n "$dir" ] || return 1
    local is_linked_tree="$dir/commondir"
    [ -f "$is_linked_tree" ] || return 0
    [ ! -e "$dir/$WTO_RECORD" ] || return 0
    path=$(pwd -P)
    case "$path" in *$'\n'*) path=unknown ;; esac
    if branch=$(git symbolic-ref -q HEAD 2>/dev/null); then branch=${branch#refs/heads/}; else branch=detached; fi
    case "${2:-}" in *[!0-9a-f]* | '') commit=unknown ;; *) commit=$2 ;; esac
    if [ -n "${CLAUDE_CODE_SESSION_ID:-}" ]; then
        session="claude $(wto_plain "$CLAUDE_CODE_SESSION_ID")"
    elif [ -n "${CODEX_THREAD_ID:-}" ]; then
        session="codex $(wto_plain "$CODEX_THREAD_ID")"
    fi
    tmp="$dir/$WTO_RECORD.$$"
    printf 'made %s\npath %s\nbranch %s\ncommit %s\nthread %s\nsession %s\nticket %s\n' \
        "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$path" "$branch" "$commit" "$(wto_plain "${T3CODE_THREAD_ID:-}")" "$session" \
        "$(wto_ticket_of "$branch" || printf unknown)" >"$tmp" 2>/dev/null || { rm -f "$tmp" 2>/dev/null; return 1; }
    ln "$tmp" "$dir/$WTO_RECORD" 2>/dev/null
    rm -f "$tmp" 2>/dev/null
    [ -s "$dir/$WTO_RECORD" ]
}

wto_list() {
    local common admin tree key value made branch commit thread session ticket
    common=$(git -C "${1:-.}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) && [ -d "$common" ] ||
        { echo "worktree-owner: no git repository at ${1:-.} (git 2.31 or newer is needed)" >&2; return 1; }
    printf 'tree\tmade\tbranch then\tcommit then\tthread\tsession\tticket\n'
    for admin in "$common"/worktrees/*/; do
        [ -f "${admin}gitdir" ] || continue
        tree=""
        IFS= read -r tree <"${admin}gitdir" || [ -n "$tree" ] || continue
        case "$tree" in /*) ;; *) tree="$admin$tree" ;; esac
        made="no record" branch=unknown commit=unknown thread=unknown session=unknown ticket=unknown
        if [ -f "$admin$WTO_RECORD" ]; then
            while read -r key value; do
                case "$key" in
                    made) made=$value ;; branch) branch=$value ;; commit) commit=$value ;;
                    thread) thread=$value ;; session) session=$value ;; ticket) ticket=$value ;;
                esac
            done <"$admin$WTO_RECORD"
        fi
        printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "${tree%/.git}" "$made" "$branch" "$commit" "$thread" "$session" "$ticket"
    done
    echo "worktree-owner: \"unknown\" or \"no record\" is never a reason to remove a tree" >&2
}

_wto_main() {
    case "${1:-}" in
        record) shift; wto_record "$@" ;;
        list) [ "$#" -le 2 ] || { echo "usage: worktree-owner.sh list [dir]" >&2; return 2; }
            wto_list "${2:-.}" ;;
        *) echo "usage: worktree-owner.sh record <old> <new> <flag> | list [dir]" >&2; return 2 ;;
    esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    _wto_main "$@"
fi
