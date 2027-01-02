#!/usr/bin/env bash
# detect-hook-dup.sh -- ADVISORY warning when a himmel UNIVERSAL hook is wired at
# BOTH user scope AND a project's settings.json, so it fires twice (R4).
set -uo pipefail

_DHD_UNIVERSAL="auto-approve-safe-bash block-destructive-commands block-edit-on-main block-read-secrets inject-initiative"

_dhd_norm() { printf '%s' "${1%/}"; }

_dhd_has_hook() {
  local settings="$1" base="$2" pat
  [ -f "$settings" ] || { echo no; return; }
  command -v jq >/dev/null 2>&1 || { echo no; return; }
  jq -e . "$settings" >/dev/null 2>&1 || { echo no; return; }
  pat="scripts/hooks/${base}[.]sh"
  if jq -e --arg pat "$pat" 'any(.. | (.command? // empty) | strings; test($pat))' "$settings" >/dev/null 2>&1; then
    echo yes
  else
    echo no
  fi
}

detect_hook_dup() {
  local user="$1" project="$2" himmel="$3"
  if [ "$(_dhd_norm "$project")" = "$(_dhd_norm "$himmel/.claude/settings.json")" ]; then
    return 0
  fi
  local dups="" b
  for b in $_DHD_UNIVERSAL; do
    if [ "$(_dhd_has_hook "$user" "$b")" = yes ] && [ "$(_dhd_has_hook "$project" "$b")" = yes ]; then
      dups="$dups $b"
    fi
  done
  if [ -n "$dups" ]; then
    echo "  NOTE: these himmel UNIVERSAL hooks are wired at BOTH user and project scope (they fire twice):" >&2
    for b in $dups; do echo "    - $b" >&2; done
    echo "  The double-fire is benign + idempotent. Keep the project copy: launch-guard requires it." >&2
  fi
  return 0
}

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  [ "$#" -eq 3 ] || { echo "usage: detect-hook-dup.sh <user-settings> <project-settings> <himmel-root>" >&2; exit 2; }
  detect_hook_dup "$1" "$2" "$3"
fi
