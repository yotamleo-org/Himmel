#!/usr/bin/env bash
# Usage: bash scripts/hooks/test-inject-search-tools-note.sh
# shellcheck disable=SC2016
set -uo pipefail

hook="$(cd "$(dirname "$0")" && pwd)/inject-search-tools-note.sh"
out=$(printf '{}' | bash "$hook")
rc=$?
FAILED=0

check() {
    if eval "$2"; then
        echo "PASS $1"
    else
        echo "FAIL $1 (rc=$rc out=$out)"
        FAILED=$((FAILED + 1))
    fi
}

check "exits 0" '[ "$rc" -eq 0 ]'
check "the note is conditional on the tool list" 'case "$out" in "If your tool list has no Grep or Glob"*) true ;; *) false ;; esac'
check "the note names the shell searches" 'case "$out" in *"git grep"*"rg"*"git ls-files"*"-maxdepth"*) true ;; *) false ;; esac'

if [ "$FAILED" -gt 0 ]; then
    echo "$FAILED failed"
    exit 1
fi
echo "all passed"
