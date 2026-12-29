#!/usr/bin/env bash
# evidence: After a Bash call, a session with no Grep or Glob tool is told once to search through the shell, and one that has either is told nothing.
# not-shown: A live T3 Code or CLI session obeying the note, and the 7-day Tool health recount of error/Grep plus error/Glob.
# mutate: scripts/hooks/inject-search-tools-note.sh::case " $tools " in *" Grep "* | *" Glob "*) exit 0 ;; esac
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
command -v jq >/dev/null 2>&1 || fail "jq is missing"

cmd=$(jq -r '[.hooks.PostToolUse[] | select(.matcher == "Bash") | .hooks[].command | select(contains("inject-search-tools-note.sh"))][0] // empty' .claude/settings.json) ||
    fail "settings.json did not parse"
[ -n "$cmd" ] || fail "no PostToolUse Bash hook runs the search note"

. scripts/lib/prim.sh || fail "scripts/lib/prim.sh is missing"
T=$(tmpdir) || fail "mktemp failed"
printf '{"type":"api-request-shape","shape":{"tools":[{"name":"Bash"},{"name":"Read"}]}}\n' >"$T/bare"
printf '{"type":"api-request-shape","shape":{"tools":[{"name":"Bash"},{"name":"Grep"}]}}\n' >"$T/full"
call() {
    printf '{"session_id":"%s","transcript_path":"%s","tool_name":"Bash"}' "$1" "$T/$1" |
        CLAUDE_PROJECT_DIR="$PWD" TMPDIR="$T" sh -c "$cmd"
}

first=$(call bare)
again=$(call bare)
full=$(call full)
echo "no Grep or Glob, first call: ${first:-(nothing)}"
echo "no Grep or Glob, second call: ${again:-(nothing)}"
echo "Grep present: ${full:-(nothing)}"
case $first in
    *'"additionalContext"'*'no Grep or Glob'*) ;;
    *) fail "a session without the tools got no note" ;;
esac
[ -z "$again" ] || fail "the note was printed twice"
[ -z "$full" ] || fail "a session with Grep got the note"

! grep -q 'no Grep or Glob' CLAUDE.md AGENTS.md || fail "CLAUDE.md or AGENTS.md carries the note"
bash scripts/ci/check-no-absent-search-tools.sh || fail "the absent-search-tool check reports a hit"

echo 'EVIDENCE-CLAIM holds'
