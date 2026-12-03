#!/usr/bin/env bash
# Validate the root instruction files in the staged index (Himmel only).
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck disable=SC1091
if ! { [ -r "$SCRIPT_DIR/../guardrails/lib.sh" ] && . "$SCRIPT_DIR/../guardrails/lib.sh"; } 2>/dev/null; then
    echo "→ agents-md-fresh: cannot source guardrails/lib.sh — fail-closed" >&2; exit 2
fi
rc=0; is_himmel_dev_repo || rc=$?
[ "$rc" -eq 2 ] && { echo "→ agents-md-fresh: cannot resolve repo root — fail-closed" >&2; exit 2; }
[ "$rc" -eq 1 ] && exit 0   # not a himmel-dev checkout → no-op (mirrors doc-guard)

staged=$(git diff --cached --name-only -- ':(top,literal)AGENTS.md' ':(top,literal)CLAUDE.md' ':(top,literal)GEMINI.md') || exit 2
[ -n "$staged" ] || exit 0

for file in AGENTS.md CLAUDE.md; do
    bytes=$(git cat-file -s ":$file") || { echo "Stage the repository's $file." >&2; exit 1; }
    [ "$bytes" -gt 0 ] || { echo "$file is empty in the index." >&2; exit 1; }
    if [ "$file" = AGENTS.md ] && [ "$bytes" -ge 5800 ] && [ "${AGENTS_MD_OK:-0}" != 1 ]; then
        echo "AGENTS.md is $bytes bytes. Keep the root instructions under 5800 bytes." >&2
        exit 1
    fi
done
gemini=$(git ls-files -- ':(top,literal)GEMINI.md') || exit 2
if [ -n "$gemini" ]; then
    echo "A tracked root GEMINI.md duplicates the existing Antigravity instruction source." >&2
    exit 1
fi
