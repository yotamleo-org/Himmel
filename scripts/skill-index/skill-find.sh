#!/usr/bin/env bash
# scripts/skill-index/skill-find.sh — /skill-find wrapper: checks the qmd 'skills' collection is registered and non-empty,
# then queries it; otherwise prints the rebuild commands instead of qmd's bare `Collection not found`.
# Usage: skill-find.sh <intent text> [limit] (default 5). Exit: 0 query ran (a 0-hit search is still 0); 2 no intent text; 3 the 'skills' collection is missing or empty (rebuild commands to stderr, qmd never queried); 127 qmd not resolvable.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=../lib/qmd-bin.sh
# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/qmd-bin.sh"

intent="${1:-}"
limit="${2:-${LIMIT:-5}}"
if [ -z "$intent" ]; then
    echo "Usage: skill-find.sh <intent text> [limit]" >&2
    exit 2
fi

print_rebuild_remedy() {
    local q
    q="$(printf '%q' "${SKILL_INDEX_DIR:-$HOME/.claude/skill-index}")"
    cat >&2 <<EOF
skill-find: the 'skills' qmd collection is missing or empty — /skill-find
would otherwise silently fall back to guessing skill/command names. Rebuild it:
  bash scripts/skill-index/build-skill-index.sh --out $q
  SKILL_INDEX_DIR=$q bash scripts/skill-index/ensure-skill-index.sh
EOF
}

if ! has_qmd; then
    echo "skill-find: qmd is not resolvable on this machine" >&2
    qmd_install_hint >&2
    exit 127
fi

list_out="$(qmd_cmd collection list 2>/dev/null)"
files_line="$(printf '%s\n' "$list_out" | grep -A2 '^skills (' | grep 'Files:')"
count="$(printf '%s' "$files_line" | grep -oE '[0-9]+' || true)"
if [ -z "$count" ] || [ "$count" -eq 0 ]; then
    print_rebuild_remedy
    exit 3
fi

qmd_cmd query --collection skills --intent "$intent" --lex "$intent" --vec "$intent" --limit "$limit"
