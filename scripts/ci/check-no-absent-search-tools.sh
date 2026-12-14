#!/usr/bin/env bash
#   check-no-absent-search-tools.sh           scan the agent files and hook scripts, from the repo root
#   check-no-absent-search-tools.sh FILE...   scan these files (agent *.md, *settings.json, the search note, else a hook)
#
# Exit: 0 clean, 1 a hit, 2 cannot evaluate (a named file is unreadable, or the repo scan finds no file).
set -uo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=scripts/lib/prim.sh
. "$root/scripts/lib/prim.sh" || exit 2

HOOK_SAYS='(use|using|try|trying|with|via)[[:space:]]+(the[[:space:]]+)?(Grep|Glob)[[:space:]]+tool'
NOTE_HOOK=inject-search-tools-note.sh

hits=0

scan_agent() {
    local file=$1 tools listed
    [ -r "$file" ] || { echo "check-no-absent-search-tools: cannot read: $file" >&2; exit 2; }
    tools=$(awk 'NR == 1 { if ($0 != "---") exit; next } /^---[[:space:]]*$/ { exit } /^tools:/ { print; exit }' "$file") ||
        { echo "check-no-absent-search-tools: awk failed on: $file" >&2; exit 2; }
    listed=$(printf '%s\n' "${tools#tools:}" | tr ',' '\n' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' | grep -x -E 'Grep|Glob')
    if [ -n "$listed" ]; then
        echo "HIT $file: tools line lists the Grep or Glob tool, which sessions here do not load: $tools"
        hits=$((hits + 1))
    fi
}

scan_hook() {
    local file=$1 found
    [ -r "$file" ] || { echo "check-no-absent-search-tools: cannot read: $file" >&2; exit 2; }
    found=$(grep -n -i -E "$HOOK_SAYS" "$file" | grep -v -E '^[0-9]+:[[:space:]]*#')
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        echo "HIT $file:${line%%:*}: refusal text names the Grep or Glob tool, which sessions here do not load"
        hits=$((hits + 1))
    done <<<"$found"
}

scan_wiring() {
    local file=$1
    [ -r "$file" ] || { echo "check-no-absent-search-tools: cannot read: $file" >&2; exit 2; }
    jq -e --arg h "$NOTE_HOOK" '[.hooks.PostToolUse[]? | select(.matcher == "Bash")
        | .hooks[]?.command // empty | select(contains($h))]
        | length == 1 and all(.[]; split("; else ") | all(.[]; contains($h)))' "$file" >/dev/null
    case $? in
        0) ;;
        1) echo "HIT $file: PostToolUse on Bash does not run $NOTE_HOOK once in every branch"
           hits=$((hits + 1)) ;;
        *) echo "check-no-absent-search-tools: jq failed on: $file" >&2; exit 2 ;;
    esac
}

probe_note() {
    printf '{"session_id":"%s","transcript_path":"%s"}' "$2" "$3/$2" | TMPDIR="$3" bash "$1" 2>/dev/null
}

scan_note() {
    local file=$1 dir first again full
    [ -r "$file" ] || { echo "check-no-absent-search-tools: cannot read: $file" >&2; exit 2; }
    dir=$(tmpdir) || exit 2
    printf '{"type":"api-request-shape","shape":{"tools":[{"name":"Bash"}]}}\n' >"$dir/bare"
    printf '{"type":"api-request-shape","shape":{"tools":[{"name":"Bash"},{"name":"Grep"}]}}\n' >"$dir/full"
    first=$(probe_note "$file" bare "$dir")
    again=$(probe_note "$file" bare "$dir")
    full=$(probe_note "$file" full "$dir")
    rm -rf "$dir"
    case $first in
        *'"additionalContext"'*) [ -z "$again$full" ] && return 0 ;;
    esac
    echo "HIT $file: not one note for a session with no Grep or Glob tool and silence otherwise"
    hits=$((hits + 1))
}

if [ "$#" -gt 0 ]; then
    for f in "$@"; do
        case "$f" in
            *settings.json) scan_wiring "$f" ;;
            *"/$NOTE_HOOK") scan_note "$f" ;;
            *.md) scan_agent "$f" ;;
            *) scan_hook "$f" ;;
        esac
    done
else
    cd "$root" || exit 2
    agents=0 hooksn=0
    for f in .claude/agents/*.md marketplace/plugins/*/agents/*.md; do
        [ -f "$f" ] || continue
        agents=$((agents + 1))
        scan_agent "$f"
    done
    for f in scripts/hooks/*.sh marketplace/plugins/*/hooks/*.sh; do
        [ -f "$f" ] || continue
        case "${f##*/}" in test-*) continue ;; esac
        hooksn=$((hooksn + 1))
        scan_hook "$f"
    done
    if [ "$agents" -eq 0 ] || [ "$hooksn" -eq 0 ]; then
        echo "check-no-absent-search-tools: found $agents agent files and $hooksn hook scripts; cannot evaluate" >&2
        exit 2
    fi
    scan_note "scripts/hooks/$NOTE_HOOK"
    [ ! -f .claude/settings.json ] || scan_wiring .claude/settings.json
fi

if [ "$hits" -gt 0 ]; then
    echo "check-no-absent-search-tools: $hits hit(s); name grep, git grep, find with -maxdepth or git ls-files through Bash instead" >&2
    exit 1
fi
echo "check-no-absent-search-tools: clean"
exit 0
