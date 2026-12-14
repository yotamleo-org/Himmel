#!/usr/bin/env bash
# PostToolUse Bash: a session or subagent whose tool list has Bash but neither
# Grep nor Glob is told so once; every other case prints nothing. Claude Code's
# own prompt still recommends both tools where it omits them. Fails open.
set -uo pipefail

payload=$(cat)
re='"session_id"[[:space:]]*:[[:space:]]*"([A-Za-z0-9_-]+)"'
[[ $payload =~ $re ]] || exit 0
sid=${BASH_REMATCH[1]}
agent=''
re='"agent_id"[[:space:]]*:[[:space:]]*"([A-Za-z0-9_-]+)"'
[[ $payload =~ $re ]] && agent=${BASH_REMATCH[1]}
marker="${TMPDIR:-/tmp}/himmel-search-note.$sid${agent:+.$agent}"
[ -e "$marker" ] && exit 0

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "inject-search-tools-note.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
command -v jq >/dev/null 2>&1 || exit 0
transcript=$(printf '%s' "$payload" | jq -r '.transcript_path // empty' 2>/dev/null) || exit 0 # swallow-ok: fail-open nudge, a bad payload prints nothing
[ -z "$agent" ] || transcript="${transcript%.jsonl}/subagents/agent-$agent.jsonl"
[ -f "$transcript" ] && [ -r "$transcript" ] || exit 0

# read-sink-ok: bounded head of the hook-supplied transcript, only tool names are matched; nothing read is printed or sent
tools=$(head -c 1048576 "$transcript" | jq -R -r 'fromjson? | select(.type? == "api-request-shape") | [.shape.tools[]?.name] | select(index("Bash")) | join(" ")' 2>/dev/null) # swallow-ok: no readable shape stays silent and unmarked, so a later call retries
tools=${tools%%$'\n'*}
[ -n "$tools" ] || exit 0
mkdir "$marker" 2>/dev/null || exit 0
case " $tools " in *" Grep "* | *" Glob "*) exit 0 ;; esac
printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"Your tool list has no Grep or Glob: never call them (the call errors); search through Bash with git grep, rg, git ls-files or find <dir> -maxdepth N."}}'
exit 0
