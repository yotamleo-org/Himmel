#!/usr/bin/env bash
# unwire-statusline.sh -- roll back the himmel statusLine in a Claude Code
# settings.json (the inverse of wire-statusline.sh; HIMMEL install/uninstall
# symmetry). Acts only on a himmel statusLine; a user's own custom statusLine is left untouched.
set -euo pipefail

# shellcheck source=scripts/lib/settings-write.sh
. "$(dirname "${BASH_SOURCE[0]}")/settings-write.sh"

_UNWIRE_SL_PAT='marketplace/plugins/claude-hud/dist/index[.]js|scripts/(statusline/bin/statusline|where-are-we/statusline)[.]sh'

unwire_statusline() {
  local settings="$1" himmel="${2:-}" hud_gate="${3:-0}"
  command -v jq >/dev/null 2>&1 || { echo "unwire-statusline: jq required" >&2; return 1; }
  settings_link_refused "$settings" && return 1
  [ -f "$settings" ] || return 0
  local base tmp
  base=$(cat "$settings")
  [ -z "$(printf '%s' "$base" | tr -d '[:space:]')" ] && return 0
  if ! printf '%s' "$base" | jq -e . >/dev/null 2>&1; then
    echo "unwire-statusline: $settings is not valid JSON -- refusing to modify" >&2
    return 1
  fi
  local match_re="$_UNWIRE_SL_PAT"
  tmp=$(mktemp "$settings.unwiresl.XXXXXX") || return 1
  cp -p "$settings" "$tmp" || { rm -f "$tmp"; return 1; }
  if [ -n "$himmel" ]; then
    local himmel_fwd="${himmel//\\//}"
    local cmd="bash \"${himmel_fwd}/scripts/where-are-we/statusline.sh\""
    printf '%s' "$base" | jq --arg re "$match_re" --arg cmd "$cmd" '
      if ((.statusLine.command? // "") | test($re))
      then .statusLine.command = $cmd else . end
    ' > "$tmp" || { rm -f "$tmp"; return 1; }
    mv "$tmp" "$settings" || { rm -f "$tmp"; return 1; } # prim-ok: mktemp sibling cp -p copy of the target, so the rename is atomic and keeps its mode
    echo "  repointed himmel statusLine to bash-bar fallback (if present) -> $settings"
  else
    printf '%s' "$base" | jq --arg re "$match_re" --arg gate "$hud_gate" '
      ((.statusLine.command? // "") | test($re)) as $ours
      | if $ours then del(.statusLine) else . end
      | if $gate == "1" and (.env | type) == "object" and ($ours or .env.CLAUDE_HUD_ALLOW_EXTRA_CMD == "1")
        then del(.env.CLAUDE_HUD_ALLOW_EXTRA_CMD) | if .env == {} then del(.env) else . end
        else . end
    ' > "$tmp" || { rm -f "$tmp"; return 1; }
    mv "$tmp" "$settings" || { rm -f "$tmp"; return 1; } # prim-ok: mktemp sibling cp -p copy of the target, so the rename is atomic and keeps its mode
    echo "  removed himmel statusLine (if present) -> $settings"
  fi
}

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  _hud_gate=0
  if [ "${1:-}" = "--with-hud-gate" ]; then _hud_gate=1; shift; fi
  if [ "$#" -lt 1 ] || [ "$#" -gt 2 ]; then
    echo "usage: unwire-statusline.sh [--with-hud-gate] <settings-json-path> [himmel-path]" >&2; exit 2
  fi
  unwire_statusline "$1" "${2:-}" "$_hud_gate"
fi
