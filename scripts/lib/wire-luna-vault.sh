#!/usr/bin/env bash
# wire-luna-vault.sh -- set env.LUNA_VAULT_PATH in a Claude Code settings.json to
# the scaffolded luna vault path. The end-session-wiki resolver
# reads LUNA_VAULT_PATH from the process environment (scripts/lib/vault-resolve.sh).
set -euo pipefail

# shellcheck source=scripts/lib/provenance.sh
. "$(dirname "${BASH_SOURCE[0]}")/provenance.sh"
# shellcheck source=scripts/lib/claude-config-dir.sh
. "$(dirname "${BASH_SOURCE[0]}")/claude-config-dir.sh"

_wire_luna_vault_scope() {
  local d c
  d="$(cd "$(dirname "$1")" && pwd -P)"
  for c in "$(claude_config_dir)" "$HOME/.claude"; do
    if [ -n "$c" ] && [ "$d" = "$(cd "$c" 2>/dev/null && pwd -P)" ]; then echo user; return 0; fi
  done
  echo project
}

_wire_luna_vault_record() {
  local settings="$1" base="$2" key="$3" val="$4" scope new old op env_pre
  local -a pre
  scope="$(_wire_luna_vault_scope "$settings")" || return 1
  new="$(jq -nc --arg v "$val" '$v')"
  env_pre="$(printf '%s' "$base" | jq -c 'select(type == "object" and has("env")) | .env')"
  old="$(printf '%s' "$base" | jq -c --arg k "$key" 'select((.env | type == "object") and (.env | has($k))) | .env[$k]')"
  if [ -z "$old" ]; then op=create; pre=(--pre-absent)
  elif [ "$(printf '%s' "$old" | jq -cS .)" = "$new" ]; then op=noop; pre=(--pre-json "$old")
  else op=replace; pre=(--pre-json "$old" --backup); fi
  if [ -z "$env_pre" ]; then
    prov_record create json-key "$settings" --unit /env --scope "$scope" --class code \
      --row "$scope-settings" --writer wire-luna-vault.sh --pre-absent \
      --post-json "$(jq -c .env "$settings")" || return 1
  elif [ "$env_pre" = null ]; then
    prov_record replace json-key "$settings" --unit /env --scope "$scope" --class code \
      --row "$scope-settings" --writer wire-luna-vault.sh --pre-json null --backup \
      --post-json "$(jq -c .env "$settings")" || return 1
  fi
  prov_record "$op" json-key "$settings" --unit "/env/$key" --scope "$scope" --class code \
    --row "$scope-settings" --writer wire-luna-vault.sh "${pre[@]}" --post-json "$new"
}

wire_luna_vault() {
  local settings="$1" vault="$2"
  command -v jq >/dev/null 2>&1 || { echo "wire-luna-vault: jq required" >&2; return 1; }

  local vault_fwd="${vault//\\//}"

  mkdir -p "$(dirname "$settings")"
  local base="{}"
  if [ -s "$settings" ]; then
    base=$(cat "$settings")
    if [ -z "$(printf '%s' "$base" | tr -d '[:space:]')" ]; then
      base="{}"
    elif ! printf '%s' "$base" | jq -e . >/dev/null 2>&1; then
      echo "wire-luna-vault: $settings is not valid JSON -- refusing to overwrite" >&2
      return 1
    fi
  fi

  if printf '%s' "$base" | jq --arg vault "$vault_fwd" \
    '.env = ((.env // {}) + { LUNA_VAULT_PATH: $vault })' \
    > "$settings.lunavault.tmp" && mv "$settings.lunavault.tmp" "$settings"; then
    _wire_luna_vault_record "$settings" "$base" LUNA_VAULT_PATH "$vault_fwd" \
      || echo "wire-luna-vault: warning: provenance record failed (env.LUNA_VAULT_PATH is wired; uninstall will keep it)" >&2
  else
    return 1
  fi
  echo "  set env.LUNA_VAULT_PATH -> $settings"
  local here clone
  here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"; clone="$(dirname "$(dirname "$here")")"
  bash "$here/wire-pretooluse-hooks.sh" --sessionend "$settings" "$clone" \
    || echo "wire-luna-vault: warning: wiring the SessionEnd hook (end-session-wiki.sh) failed; env.LUNA_VAULT_PATH stays wired" >&2
}

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  if [ "$#" -ne 2 ]; then
    echo "usage: wire-luna-vault.sh <settings-json-path> <vault-path>" >&2
    exit 2
  fi
  wire_luna_vault "$1" "$2"
fi
