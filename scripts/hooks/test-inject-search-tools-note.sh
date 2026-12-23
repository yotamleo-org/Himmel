#!/usr/bin/env bash
# shellcheck disable=SC2016
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
hook="$here/inject-search-tools-note.sh"
. "$here/../lib/prim.sh" || exit 1
T=$(tmpdir) || exit 1
trap 'rm -rf "$T"' EXIT
export TMPDIR="$T"
FAILED=0
out='' rc=0

check() {
    if eval "$2"; then
        echo "PASS $1"
    else
        echo "FAIL $1 (rc=$rc out=$out)"
        FAILED=$((FAILED + 1))
    fi
}

shape() {
    local t sep='' list=''
    for t in "$@"; do
        list="$list$sep{\"name\":\"$t\",\"description\":\"d\"}"
        sep=,
    done
    printf '{"type":"api-request-shape","shape":{"tools":[%s]}}\n' "$list"
}
run() {
    local sid=$1 transcript=$2 agent=${3:-}
    out=$(printf '{"session_id":"%s","transcript_path":"%s",%s"tool_name":"Bash","tool_input":{"command":"ls"}}' \
        "$sid" "$transcript" "${agent:+\"agent_id\":\"$agent\",}" | bash "$hook")
    rc=$?
}
silent() { [ "$rc" -eq 0 ] && [ -z "$out" ]; }
noted() {
    [ "$rc" -eq 0 ] && jq -e '.hookSpecificOutput | .hookEventName == "PostToolUse"
        and (.additionalContext | contains("no Grep or Glob") and contains("git grep") and contains("-maxdepth"))' <<<"$out" >/dev/null 2>&1
}

{ echo '{"type":"user"}'; shape Read Bash Edit; } >"$T/bare.jsonl"
shape Read Bash Grep >"$T/grep.jsonl"
shape Read Bash Glob >"$T/glob.jsonl"
shape Read Edit >"$T/nobash.jsonl"
{ shape; shape Bash Read; } >"$T/side-request-first.jsonl"
pad=$(head -c 100000 /dev/zero | tr '\0' x)
printf '{"type":"api-request-shape","shape":{"system":"%s","tools":[{"name":"Bash"}]}}\n' "$pad" >"$T/long.jsonl"
printf 'not json\n{"type":"api-request-sh' >"$T/corrupt.jsonl"

run s-bare "$T/bare.jsonl"
check "Bash without Grep or Glob gets the note" 'noted'
mkdir "$T/spy" || exit 1
for tool in jq head; do
    printf '#!/bin/sh\necho %s >>"%s"\nexit 1\n' "$tool" "$T/spy.log" >"$T/spy/$tool"
    chmod +x "$T/spy/$tool"
done
PATH="$T/spy:$PATH" run s-bare "$T/bare.jsonl"
check "the second call is silent" 'silent'
check "the second call reads no transcript" '[ ! -e "$T/spy.log" ]'

run s-grep "$T/grep.jsonl"
check "a session with Grep gets nothing" 'silent'
run s-glob "$T/glob.jsonl"
check "a session with Glob gets nothing" 'silent'
run s-nobash "$T/nobash.jsonl"
check "a session without Bash gets nothing" 'silent'
run s-side "$T/side-request-first.jsonl"
check "a shape with no tools does not hide the session's own" 'noted'
run s-long "$T/long.jsonl"
check "a shape record over 64 KB is read" 'noted'

run s-late "$T/none.jsonl"
check "a missing transcript is silent" 'silent'
run s-late "$T/corrupt.jsonl"
check "a corrupt transcript is silent" 'silent'
run s-late "$T/bare.jsonl"
check "missing evidence does not use up the note" 'noted'

mkdir -p "$T/s-sub/subagents" || exit 1
shape Bash >"$T/s-sub/subagents/agent-a1.jsonl"
shape Bash Grep >"$T/s-sub/subagents/agent-a2.jsonl"
shape Bash Grep >"$T/s-sub.jsonl"
run s-sub "$T/s-sub.jsonl" a1
check "a subagent is judged by its own tool list" 'noted'
run s-sub "$T/s-sub.jsonl" a1
check "a subagent gets the note once" 'silent'
run s-sub "$T/s-sub.jsonl" a2
check "a subagent with Grep gets nothing" 'silent'

out=$(printf '{"session_id":"s-home","transcript_path":"%s"}' "$T/bare.jsonl" | env -u TMPDIR HOME="$T/home" bash "$hook")
rc=$?
check "without TMPDIR the marker goes under HOME" 'noted && [ -d "$T/home/himmel_tmp/himmel-search-note.s-home" ]'

out=$(printf 'junk' | bash "$hook")
rc=$?
check "a payload that is not JSON is silent" 'silent'

check "CLAUDE.md and AGENTS.md carry no note" '! grep -q "no Grep or Glob" "$here/../../CLAUDE.md" "$here/../../AGENTS.md"'

if [ "$FAILED" -gt 0 ]; then
    echo "$FAILED failed"
    exit 1
fi
echo "all passed"
