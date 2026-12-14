#!/usr/bin/env bash
# evidence: A session that starts in this repo is told to search through the shell when it has no Grep or Glob tool, by the SessionStart chain and by CLAUDE.md and AGENTS.md.
# not-shown: A live T3 Code or CLI session obeying the note, and the 7-day Tool health recount of error/Grep plus error/Glob.
# mutate: scripts/hooks/inject-search-tools-note.sh:2
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
command -v jq >/dev/null 2>&1 || fail "jq is missing"

cmd=$(jq -r '[.hooks.SessionStart[].hooks[].command | select(contains("inject-initiative.sh"))][0] // empty' .claude/settings.json) ||
    fail "settings.json did not parse"
[ -n "$cmd" ] || fail "no SessionStart chain found"
out=$(printf '{"session_id":"evidence-11218","hook_event_name":"SessionStart"}' | CLAUDE_PROJECT_DIR="$PWD" sh -c "$cmd" 2>&1)
note=$(printf '%s\n' "$out" | grep -F 'If your tool list has no Grep or Glob') ||
    fail "the SessionStart chain prints no shell-search fallback"
echo "SessionStart chain says: $note"

for f in CLAUDE.md AGENTS.md; do
    line=$(grep -F 'If your tool list has no Grep or Glob' "$f") || fail "$f carries no fallback"
    echo "$f says: $line"
done

bash scripts/ci/check-no-absent-search-tools.sh || fail "the absent-search-tool check reports a hit"

echo 'EVIDENCE-CLAIM holds'
