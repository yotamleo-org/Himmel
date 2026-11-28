#!/usr/bin/env bash
# himmel Codex hook wrapper; Codex selects this file through command.
#
# Resolve + run the adapter, which runs the guardrail and translates an exit-2
# block into the JSON deny Codex understands.
HOOK_DIR="$(cd "$(dirname "$0")" && pwd)"
CLAUDE_PROJECT_DIR="$(cd "$HOOK_DIR/.." && pwd)"
export CLAUDE_PROJECT_DIR
HIMMEL_CODEX_HOOK_LIFECYCLE=""
export HIMMEL_CODEX_HOOK_LIFECYCLE
while :; do
  case "${1:-}" in
    --lifecycle) HIMMEL_CODEX_HOOK_LIFECYCLE=1; shift ;;
    --sandbox|--no-sandbox) shift ;;
    *) break ;;
  esac
done
exec bash "$CLAUDE_PROJECT_DIR/.codex/codex-hook-adapter.sh" "${1:-}"
