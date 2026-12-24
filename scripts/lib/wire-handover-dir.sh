#!/usr/bin/env bash
# wire-handover-dir.sh -- set env.HANDOVER_DIR in a Claude Code settings.json
# to the handover state root.
set -euo pipefail

# shellcheck source=scripts/lib/settings-write.sh
. "$(dirname "${BASH_SOURCE[0]}")/settings-write.sh"
# shellcheck source=scripts/lib/provenance.sh
. "$(dirname "${BASH_SOURCE[0]}")/provenance.sh"
# shellcheck source=scripts/lib/claude-config-dir.sh
. "$(dirname "${BASH_SOURCE[0]}")/claude-config-dir.sh"

_wire_handover_dir_scope() {
  local d c
  d="$(cd "$(dirname "$1")" && pwd -P)"
  for c in "$(claude_config_dir)" "$HOME/.claude"; do
    if [ -n "$c" ] && [ "$d" = "$(cd "$c" 2>/dev/null && pwd -P)" ]; then echo user; return 0; fi
  done
  echo project
}

_wire_handover_dir_record() {
  local settings="$1" base="$2" key="$3" val="$4" scope new old op env_pre
  local -a pre
  scope="$(_wire_handover_dir_scope "$settings")" || return 1
  new="$(jq -nc --arg v "$val" '$v')"
  env_pre="$(printf '%s' "$base" | jq -c 'select(type == "object" and has("env")) | .env')"
  old="$(printf '%s' "$base" | jq -c --arg k "$key" 'select((.env | type == "object") and (.env | has($k))) | .env[$k]')"
  if [ -z "$old" ]; then op=create; pre=(--pre-absent)
  elif [ "$(printf '%s' "$old" | jq -cS .)" = "$new" ]; then op=noop; pre=(--pre-json "$old")
  else op=replace; pre=(--pre-json "$old" --backup); fi
  if [ -z "$env_pre" ]; then
    prov_record create json-key "$settings" --unit /env --scope "$scope" --class code \
      --row "$scope-settings" --writer wire-handover-dir.sh --pre-absent \
      --post-json "$(jq -c .env "$settings")" || return 1
  elif [ "$env_pre" = null ]; then
    prov_record replace json-key "$settings" --unit /env --scope "$scope" --class code \
      --row "$scope-settings" --writer wire-handover-dir.sh --pre-json null --backup \
      --post-json "$(jq -c .env "$settings")" || return 1
  fi
  prov_record "$op" json-key "$settings" --unit "/env/$key" --scope "$scope" --class code \
    --row "$scope-settings" --writer wire-handover-dir.sh "${pre[@]}" --post-json "$new"
}

wire_handover_dir() {
  local settings="$1" hdir="$2"
  command -v jq >/dev/null 2>&1 || { echo "wire-handover-dir: jq required" >&2; return 1; }

  local hdir_fwd="${hdir//\\//}"

  settings_link_refused "$settings" && return 1
  mkdir -p "$(dirname "$settings")"
  local base="{}"
  if [ -s "$settings" ]; then
    base=$(cat "$settings")
    if [ -z "$(printf '%s' "$base" | tr -d '[:space:]')" ]; then
      base="{}"
    elif ! printf '%s' "$base" | jq -e . >/dev/null 2>&1; then
      echo "wire-handover-dir: $settings is not valid JSON -- refusing to overwrite" >&2
      return 1
    fi
  fi

  if printf '%s' "$base" | jq --arg hdir "$hdir_fwd" \
    '.env = ((.env // {}) + { HANDOVER_DIR: $hdir })' \
    | atomic_settings_write "$settings"; then
    _wire_handover_dir_record "$settings" "$base" HANDOVER_DIR "$hdir_fwd" \
      || echo "wire-handover-dir: warning: provenance record failed (env.HANDOVER_DIR is wired; uninstall will keep it)" >&2
  else
    return 1
  fi
  echo "  set env.HANDOVER_DIR -> $settings"
}

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  if [ "$#" -ne 2 ]; then
    echo "usage: wire-handover-dir.sh <settings-json-path> <handover-dir>" >&2
    exit 2
  fi
  wire_handover_dir "$1" "$2"
fi
