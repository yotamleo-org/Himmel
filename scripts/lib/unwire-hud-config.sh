#!/usr/bin/env bash
# unwire-hud-config.sh -- remove the claude-hud config himmel wrote (the inverse
# of the config drop in wire-statusline.sh):
# ${CLAUDE_CONFIG_DIR:-~/.claude}/plugins/claude-hud/config.json.
set -euo pipefail

_UNWIRE_HUD_PAT='^([A-Z][A-Z0-9_]*=[A-Za-z0-9]+ )?bash "[^"]*/scripts/statusline/hud-custom-lines[.]sh"$'

unwire_hud_config() {
  local cfg="$1" dry="${2:-0}" himmel_root="${3:-}"
  command -v jq >/dev/null 2>&1 || { echo "unwire-hud-config: jq required" >&2; return 1; }
  if [ ! -e "$cfg" ] && [ ! -L "$cfg" ]; then
    echo "  no $cfg -- nothing to remove"
    return 0
  fi
  if ! jq -e --arg re "$_UNWIRE_HUD_PAT" '((.display.customLineCommand? // "") | tostring | test($re))' "$cfg" >/dev/null 2>&1; then
    echo "  kept $cfg -- not himmel's (no himmel customLineCommand, or not valid JSON)"
    return 0
  fi
  if [ -n "$himmel_root" ]; then
    local himmel_fwd="${himmel_root//\\//}"
    local hud_src="${himmel_fwd}/marketplace/plugins/claude-hud/config/himmel-config.json"
    if [ -f "$hud_src" ]; then
      local expected actual
      expected="$(cat "$hud_src")"
      expected="${expected//<himmel-path>/$himmel_fwd}"
      actual="$(cat "$cfg")"
      if [ "$actual" != "$expected" ]; then
        echo "  kept $cfg -- edited, not himmel's own template"
        return 0
      fi
    fi
  fi
  if [ "$dry" = "1" ]; then
    echo "DRY: would remove himmel hud config $cfg"
    return 0
  fi
  rm -f -- "$cfg" || return 1
  echo "  removed himmel hud config -> $cfg"
}

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  if [ "$#" -lt 1 ] || [ "$#" -gt 3 ]; then
    echo "usage: unwire-hud-config.sh <config-json-path> [dry_run] [himmel_root]" >&2
    exit 2
  fi
  unwire_hud_config "$@"
fi
