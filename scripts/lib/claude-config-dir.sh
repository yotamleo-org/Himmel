#!/usr/bin/env bash
# claude-config-dir.sh — the Claude Code config dir, resolved the way the HUD's
# own getClaudeConfigDir() does (marketplace/plugins/claude-hud/src/claude-config-dir.ts).
claude_config_dir() {
  local d="${CLAUDE_CONFIG_DIR:-}"
  d="${d#"${d%%[![:space:]]*}"}"
  d="${d%"${d##*[![:space:]]}"}"
  if [ -z "$d" ]; then
    printf '%s\n' "$HOME/.claude"
    return 0
  fi
  # shellcheck disable=SC2088  # matching/stripping a literal '~/' prefix, not expanding one
  case "$d" in
    '~') d="$HOME" ;;
    '~/'*) d="$HOME/${d#\~/}" ;;
  esac
  printf '%s\n' "$d"
}
