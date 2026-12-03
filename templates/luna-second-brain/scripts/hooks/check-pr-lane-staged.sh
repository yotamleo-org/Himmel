#!/usr/bin/env bash
# Pre-commit hook: hand every staged PR-lane path, deletions and rename sources
# included, to check-pr-lane-isolation.sh. pre-commit itself never passes a
# deleted file to a hook, so a `files:` filter alone would let a commit on main
# delete or move a PR-lane file unchecked.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
lane='^(_Templates/|_?CLAUDE\.md$|docs/|\.gitignore$|\.obsidian/)'
churn='^\.obsidian/(plugins/[^/]+/data\.json|app\.json|appearance\.json|workspace(-mobile)?\.json)$'

staged="$(mktemp -t pr-lane-staged.XXXXXX)" || exit 1
trap 'rm -f "$staged"' EXIT
if ! git diff --cached --name-only --no-renames -z > "$staged"; then
    echo "ERROR: pr-lane-isolation could not list the staged paths. Refusing to allow commit." >&2
    exit 1
fi

matched=()
while IFS= read -r -d '' path; do
    if [[ "$path" =~ $lane ]] && ! [[ "$path" =~ $churn ]]; then
        matched+=("$path")
    fi
done < "$staged"

[ "${#matched[@]}" -gt 0 ] || exit 0
bash "$SCRIPT_DIR/check-pr-lane-isolation.sh" "${matched[@]}"
