#!/usr/bin/env bash
#   check-no-absent-search-tools.sh           scan the agent files and hook scripts, from the repo root
#   check-no-absent-search-tools.sh FILE...   scan these files (*.md as an agent file, anything else as a hook script)
#
# Exit: 0 clean, 1 a hit, 2 cannot evaluate (a named file is unreadable, or the repo scan finds no file).
set -uo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"

HOOK_SAYS='(use|using|try|trying|with|via)[[:space:]]+(the[[:space:]]+)?(Grep|Glob)[[:space:]]+tool'
CONDITIONAL='(if|when|unless)[^.]*(tool list|your tools)'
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

scan_start() {
    local file=$1 need=$2 found
    [ -r "$file" ] || { echo "check-no-absent-search-tools: cannot read: $file" >&2; exit 2; }
    found=$(grep -n -w -E 'Grep|Glob' "$file" | grep -v -i -E "$CONDITIONAL")
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        echo "HIT $file:${line%%:*}: session-start text names the Grep or Glob tool without saying what to do when the tool list lacks it"
        hits=$((hits + 1))
    done <<<"$found"
    [ "$need" = fallback ] || return 0
    found=$(grep -w -E 'Grep|Glob' "$file" | grep -i -E "$CONDITIONAL")
    if ! grep -q -w -E 'git grep|git ls-files|rg|find' <<<"$found"; then
        echo "HIT $file: no conditional fallback to shell search for a session with no Grep or Glob tool"
        hits=$((hits + 1))
    fi
}

scan_wiring() {
    local file=$1
    [ -r "$file" ] || { echo "check-no-absent-search-tools: cannot read: $file" >&2; exit 2; }
    jq -e --arg h "$NOTE_HOOK" '[.hooks.SessionStart[]? | select((.matcher // "") | . == "" or . == "*")
        | .hooks[]?.command // empty | select(contains($h))]
        | length > 0 and all(.[]; split("; else ") | all(.[]; contains($h)))' "$file" >/dev/null
    case $? in
        0) ;;
        1) echo "HIT $file: SessionStart does not run $NOTE_HOOK in every branch"
           hits=$((hits + 1)) ;;
        *) echo "check-no-absent-search-tools: jq failed on: $file" >&2; exit 2 ;;
    esac
}

if [ "$#" -gt 0 ]; then
    for f in "$@"; do
        case "${f##*/}" in
            CLAUDE.md | AGENTS.md | *preface*.md) scan_start "$f" fallback ;;
            GEMINI.md) scan_start "$f" any ;;
            *settings.json) scan_wiring "$f" ;;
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
    for f in CLAUDE.md AGENTS.md docs/handover/worker-preface.md "scripts/hooks/$NOTE_HOOK"; do
        scan_start "$f" fallback
    done
    scan_start GEMINI.md any
    [ ! -f .claude/settings.json ] || scan_wiring .claude/settings.json
fi

if [ "$hits" -gt 0 ]; then
    echo "check-no-absent-search-tools: $hits hit(s); name grep, git grep, find with -maxdepth or git ls-files through Bash instead" >&2
    exit 1
fi
echo "check-no-absent-search-tools: clean"
exit 0
