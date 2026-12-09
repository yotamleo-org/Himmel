#!/usr/bin/env bash
# salus posture-A egress floor (PreToolUse, all tools): hard-DENY (exit 2) any call that could move PHI to a web, cloud or network service.
# Default-allow with a denylist of literal tool names; a parse error allows. Antigravity gets the same floor from himmel's block-agy-salus-egress.sh.
# Exit: 0 allow, 2 block (stderr shown to the model).
set -euo pipefail

payload="$(cat 2>/dev/null || true)"
tn="$(printf '%s' "$payload" | grep -oE '"tool_name"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed -E 's/.*"([^"]*)"$/\1/' || true)"

deny() { echo "posture-A FLOOR: '$1' blocked — medical PHI must not leave the machine by web, cloud MCP or network command." >&2; exit 2; }

case "$tn" in
  WebSearch|WebFetch|gemini-subagent) deny "$tn" ;;
  Skill)
    sk="$(printf '%s' "$payload" | grep -oE '"(skill|command|name)"[[:space:]]*:[[:space:]]*"[^"]*"' | head -1 | sed -E 's/.*"([^"]*)"$/\1/' || true)"
    case "$sk" in
      research|research-deep|x-read|x-pulse|notebooklm|youtube|deep-research|autoresearch) deny "Skill:$sk" ;;
    esac ;;
  mcp__obsidian-vault__*|mcp__plugin_qmd_qmd__*) ;;
  mcp__*) deny "$tn (cloud MCP disabled in the medical-PHI session; only localhost obsidian-vault + local qmd are allowed)" ;;
  Bash)
    cmd="$(printf '%s' "$payload" | grep -oE '"command"[[:space:]]*:[[:space:]]*"([^"\\]|\\.)*"' | head -1 || true)"
    case "$cmd" in
      *"git push"*|*"git remote add"*|*"git remote set-url"*|*"curl "*|*"curl.exe"*|*"wget "*|*"Invoke-WebRequest"*|*"Invoke-RestMethod"*|*"scp "*|*"rclone "*) deny "network/push command" ;;
    esac ;;
esac
exit 0
