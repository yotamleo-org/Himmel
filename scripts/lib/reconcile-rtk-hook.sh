#!/usr/bin/env bash
# reconcile-rtk-hook.sh — standalone "reconcile now" path for the rtk
# PreToolUse hook in a Claude Code settings.json.
set -uo pipefail

# shellcheck source=scripts/lib/settings-write.sh
. "$(dirname "${BASH_SOURCE[0]}")/settings-write.sh"

BARE_RTK_RE='^[[:space:]]*rtk[[:space:]]+hook[[:space:]]+claude([[:space:]]|$)'

PLAIN_GUARD_RE='^bash "[^"]*/scripts/hooks/rtk-hook-guard[.]sh"$'

reconcile_rtk_hook() {
  local settings="$1" himmel="$2"
  command -v jq >/dev/null 2>&1 || { echo "reconcile-rtk-hook: jq required" >&2; return 1; }

  if [ ! -s "$settings" ] || [ -z "$(tr -d '[:space:]' < "$settings")" ]; then
    echo "  reconcile-rtk-hook: no rtk hook to reconcile in $settings (run 'rtk init -g' first)."
    return 0
  fi
  if ! jq -e . "$settings" >/dev/null 2>&1; then
    echo "reconcile-rtk-hook: $settings is not valid JSON — refusing to modify" >&2
    return 1
  fi

  local himmel_fwd="$himmel"
  local guard="bash \"${himmel_fwd}/scripts/hooks/rtk-hook-guard.sh\""

  local before after
  before=$(jq -S . "$settings")

  after=$(jq --arg re "$BARE_RTK_RE" --arg pg "$PLAIN_GUARD_RE" --arg guard "$guard" '
    (.hooks.PreToolUse[]?.hooks[]? | select((.command // "") | test($re))).command = $guard
    | (.hooks.PreToolUse[]?.hooks[]? | select((.command // "") | test($pg))).command = $guard
    | if ((.hooks? // {}) | has("PreToolUse")) then
        .hooks.PreToolUse |= (
          reduce .[] as $g ({out: [], seen: false};
            ( reduce ($g.hooks // [])[] as $h ({hooks: [], seen: .seen};
                if (($h.command // "") | test($pg))
                then (if .seen then . else {hooks: (.hooks + [$h]), seen: true} end)
                else {hooks: (.hooks + [$h]), seen: .seen}
                end)
            ) as $r
            | {out: (.out + [$g + {hooks: $r.hooks}]), seen: $r.seen})
          | .out
          | map(select(((.hooks // []) | length) > 0))
        )
      else . end
  ' "$settings") || { echo "reconcile-rtk-hook: jq transform failed — $settings unchanged" >&2; return 1; }

  if [ "$(printf '%s' "$after" | jq -S .)" = "$before" ]; then
    echo "  reconcile-rtk-hook: already reconciled (1 guard entry) — no change."
    return 0
  fi

  if printf '%s\n' "$after" | atomic_settings_write "$settings"; then
    echo "  reconcile-rtk-hook: reconciled $settings → exactly one rtk-hook-guard entry."
  else
    echo "reconcile-rtk-hook: failed to write $settings — left unchanged" >&2
    return 1
  fi
}

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  if [ "$#" -ne 2 ]; then
    echo "usage: reconcile-rtk-hook.sh <settings-json-path> <himmel-path>" >&2
    exit 2
  fi
  reconcile_rtk_hook "$1" "$2"
fi
