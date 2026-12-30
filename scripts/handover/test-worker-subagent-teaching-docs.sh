#!/usr/bin/env bash
# Promise: a worker is told how to start its own reader and its own judge.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="${REPO:-$HERE/../..}"
DOCS="$REPO/docs/handover"
SECTION="$DOCS/worker-sections/subagents.md"
PREFACE="$DOCS/worker-preface.md"
BRIEF="$DOCS/worker-brief-template.md"
fails=0

pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1"; fails=$((fails + 1)); }
has() {
    if [ -f "$2" ] && grep -qF -- "$3" "$2"; then pass "$1"; else fail "$1 (missing '$3' in ${2##*/})"; fi
}

has "preface points a worker at the subagents section" "$PREFACE" "worker-sections/subagents.md"
has "brief template routes fan-out workers to the section" "$BRIEF" "worker-sections/subagents.md"
has "section starts the judge as an Agent call" "$SECTION" 'subagent_type: "judge"'
has "section starts the reader on another model family" "$SECTION" 'of another model family'
for a in reader judge; do has "$a.md is there" "$REPO/.claude/agents/$a.md" "name: $a"; done

[ "$fails" -eq 0 ] && { echo "all passed"; exit 0; }
echo "$fails failure(s)"
exit 1
