#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
command -v node >/dev/null 2>&1 || { echo "FAIL fixture: node not found"; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "FAIL fixture: jq not found"; exit 1; }

FAILED=0
pass() { echo "PASS $1"; }
fail() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }

SCRATCH=$(. "$HERE/../lib/himmel-tmp.sh" && himmel_tmp_mkdir hooks-empty-pkg-13159) || { echo "FAIL fixture: mktemp"; exit 1; }
trap 'rm -rf "$SCRATCH"' EXIT
mkdir -p "$SCRATCH/scripts"
cp -R "$HERE" "$SCRATCH/scripts/hooks"
git -C "$SCRATCH" init -q 2>/dev/null || true

run_row() {
    local cmd="$1" input
    input=$(printf '{"tool_name":"Bash","tool_input":{"command":%s}}' "$(printf '%s' "$cmd" | jq -Rs .)")
    printf '%s' "$input" | (cd "$SCRATCH" && CLAUDE_PROJECT_DIR="$SCRATCH" node "$SCRATCH/scripts/hooks/run-hook-with-bash.js" "$SCRATCH/scripts/hooks/block-git-stash.sh") >/dev/null 2>&1
    echo "$?"
}

check() {
    local label="$1" want="$2" cmd="$3" got
    got=$(run_row "$cmd")
    if [ "$got" = "$want" ]; then pass "$label (rc=$got)"; else fail "$label - wanted rc=$want, got rc=$got"; fi
}

check "no root file: git stash denied" 2 'git stash'
check "no root file: git status allowed" 0 'git status'

: > "$SCRATCH/package.json"
check "empty root package.json: git stash denied" 2 'git stash'
check "empty root package.json: git status allowed" 0 'git status'

if [ "$FAILED" -gt 0 ]; then echo "$FAILED row(s) failed"; exit 1; fi
echo "all rows passed"
