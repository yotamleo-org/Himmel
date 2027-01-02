#!/usr/bin/env bash
# moments.sh — a ticket that was not started yet is noticed while it is still early.
#   branch <name>   when a worktree is made: says it in one sentence. Never refuses.
#   commit <file>   the commit-msg hook: refused until every ticket in the title was started.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/load-dotenv.sh
. "$HERE/../lib/load-dotenv.sh" || exit 1
# shellcheck source=scripts/lib/project-mode.sh
. "$HERE/../lib/project-mode.sh" || exit 1

not_started() {
    local pattern ticket found=1
    load_dotenv TRACKER JIRA_PROJECT_KEY TICKET_ID_PATTERN
    pattern=$(project_mode_id_pattern) || return 1
    [ -n "$pattern" ] || return 1
    for ticket in $(printf '%s\n' "$1" | grep -oE "$pattern" | sed 's/^[^0-9A-Za-z]*//; s/[^0-9A-Za-z]*$//; s/^LOCAL-//' | sort -u); do
        bash "$HERE/minerva.sh" started "$ticket" >/dev/null
        [ $? -ne 3 ] || found=0
    done
    return "$found"
}

case "${1:-}" in
    branch)
        not_started "$(printf '%s' "$2" | tr '[:lower:]' '[:upper:]')" 2>&1
        exit 0 ;;
    commit)
        for under_way in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD rebase-merge rebase-apply; do
            [ ! -e "$(git rev-parse --git-path "$under_way")" ] || exit 0
        done
        title=$(grep -v '^#' "$2" | sed '/^[[:space:]]*$/d' | head -n 1)
        case "$title" in 'Revert "'* | revert:* | revert\(*) exit 0 ;; esac
        ! not_started "$title" || { echo "Nothing was committed; your changes are still here." >&2; exit 1; } ;;
    *) echo "usage: moments.sh branch <name> | commit <file>" >&2; exit 2 ;;
esac
