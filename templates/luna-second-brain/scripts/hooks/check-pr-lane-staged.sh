#!/usr/bin/env bash
# Pre-commit hook: hand every staged PR-lane path, deletions and rename sources
# included, to check-pr-lane-isolation.sh. pre-commit itself never passes a
# deleted file to a hook, so a `files:` filter alone would let a commit on main
# delete or move a PR-lane file unchecked.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
lane='^(_Templates/|_?CLAUDE\.md$|docs/|\.gitignore$|\.obsidian/)'
churn='^\.obsidian/(plugins/[^/]+/data\.json|app\.json|appearance\.json|workspace(-mobile)?\.json)$'

matched=()
while IFS= read -r path; do
    [ -n "$path" ] || continue
    if [[ "$path" =~ $lane ]] && ! [[ "$path" =~ $churn ]]; then
        matched+=("$path")
    fi
done < <(git -c core.quotepath=off diff --cached --name-only --no-renames)

[ "${#matched[@]}" -gt 0 ] || exit 0
exec bash "$SCRIPT_DIR/check-pr-lane-isolation.sh" "${matched[@]}"
