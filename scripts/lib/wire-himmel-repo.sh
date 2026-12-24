#!/usr/bin/env bash
# wire-himmel-repo.sh -- set env.HIMMEL_REPO in a Claude Code settings.json to
# the himmel clone path. The worker resolver + minerva transport anchor
# to HIMMEL_REPO (marketplace/plugins/himmel-ops/scripts/workers.sh); setup.sh and
# adopt.sh call this so it is set without a manual export. Sibling of
# wire-statusline.sh -- same shape, different key.
#
# Usage:
#   bash wire-himmel-repo.sh <settings-json-path> <himmel-path>
#
# Sets:
#   .env.HIMMEL_REPO = "<himmel-path forward-slashed>"   (all other .env keys
#   preserved -- HIMMEL_INITIATIVE etc. are never clobbered).
#
# Idempotent (re-setting the same value is a no-op), atomic (temp file + mv),
# non-destructive (other keys preserved; file + parent dir created if absent).
# Requires jq. Invoked via bash, never sourced.
set -euo pipefail

# shellcheck source=scripts/lib/settings-write.sh
. "$(dirname "${BASH_SOURCE[0]}")/settings-write.sh"
# shellcheck source=scripts/lib/provenance.sh
. "$(dirname "${BASH_SOURCE[0]}")/provenance.sh"
# shellcheck source=scripts/lib/claude-config-dir.sh
. "$(dirname "${BASH_SOURCE[0]}")/claude-config-dir.sh"

_wire_himmel_repo_scope() {
  local d c
  d="$(cd "$(dirname "$1")" && pwd -P)"
  for c in "$(claude_config_dir)" "$HOME/.claude"; do
    if [ -n "$c" ] && [ "$d" = "$(cd "$c" 2>/dev/null && pwd -P)" ]; then echo user; return 0; fi
  done
  echo project
}

_wire_himmel_repo_record() {
  local settings="$1" base="$2" key="$3" val="$4" scope new old op env_pre
  local -a pre
  scope="$(_wire_himmel_repo_scope "$settings")" || return 1
  new="$(jq -nc --arg v "$val" '$v')"
  env_pre="$(printf '%s' "$base" | jq -c 'select(type == "object" and has("env")) | .env')"
  old="$(printf '%s' "$base" | jq -c --arg k "$key" 'select((.env | type == "object") and (.env | has($k))) | .env[$k]')"
  if [ -z "$old" ]; then op=create; pre=(--pre-absent)
  elif [ "$(printf '%s' "$old" | jq -cS .)" = "$new" ]; then op=noop; pre=(--pre-json "$old")
  else op=replace; pre=(--pre-json "$old" --backup); fi
  if [ -z "$env_pre" ]; then
    prov_record create json-key "$settings" --unit /env --scope "$scope" --class code \
      --row "$scope-settings" --writer wire-himmel-repo.sh --pre-absent \
      --post-json "$(jq -c .env "$settings")" || return 1
  elif [ "$env_pre" = null ]; then
    prov_record replace json-key "$settings" --unit /env --scope "$scope" --class code \
      --row "$scope-settings" --writer wire-himmel-repo.sh --pre-json null --backup \
      --post-json "$(jq -c .env "$settings")" || return 1
  fi
  prov_record "$op" json-key "$settings" --unit "/env/$key" --scope "$scope" --class code \
    --row "$scope-settings" --writer wire-himmel-repo.sh "${pre[@]}" --post-json "$new"
}

wire_himmel_repo() {
  local settings="$1" himmel="$2"
  command -v jq >/dev/null 2>&1 || { echo "wire-himmel-repo: jq required" >&2; return 1; }

  local himmel_fwd="${himmel//\\//}"

  settings_link_refused "$settings" && return 1
  mkdir -p "$(dirname "$settings")"
  local base="{}"
  if [ -s "$settings" ]; then
    base=$(cat "$settings")
    if [ -z "$(printf '%s' "$base" | tr -d '[:space:]')" ]; then
      base="{}"
    elif ! printf '%s' "$base" | jq -e . >/dev/null 2>&1; then
      echo "wire-himmel-repo: $settings is not valid JSON -- refusing to overwrite" >&2
      return 1
    fi
  fi

  if printf '%s' "$base" | jq --arg repo "$himmel_fwd" \
    '.env = ((.env // {}) + { HIMMEL_REPO: $repo })' \
    | atomic_settings_write "$settings"; then
    _wire_himmel_repo_record "$settings" "$base" HIMMEL_REPO "$himmel_fwd" \
      || echo "wire-himmel-repo: warning: provenance record failed (env.HIMMEL_REPO is wired; uninstall will keep it)" >&2
  else
    return 1
  fi
  echo "  set env.HIMMEL_REPO -> $settings"
}

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  if [ "$#" -ne 2 ]; then
    echo "usage: wire-himmel-repo.sh <settings-json-path> <himmel-path>" >&2
    exit 2
  fi
  wire_himmel_repo "$1" "$2"
fi
