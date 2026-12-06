#!/usr/bin/env bash
# wire-statusline.sh — single source of truth for wiring the himmel statusLine
# into a Claude Code settings.json. Used by adopt.sh, setup.sh,
# and machine-setup/ubuntu.sh so the command string + merge logic live in one
# place instead of being duplicated per installer.
#
# Usage:
#   bash wire-statusline.sh <settings-json-path> <himmel-path>
#
# Does THREE things (the wiring switch to the forked
# claude-hud renderer; the vendored bash bar is RETAINED as fallback):
#   1. .statusLine = { type: "command",
#                      command: "[ -f \"<js>\" ] && exec node \"<js>\" || true" }
#      where <js> = <himmel>/marketplace/plugins/claude-hud/dist/index.js
#   2. .env.CLAUDE_HUD_ALLOW_EXTRA_CMD = "1"  (merged, preserving other env keys)
#      — activates hud's customLineCommand extra-cmd gate.
#   3. Drops the hud config: reads
#      marketplace/plugins/claude-hud/config/himmel-config.json from the himmel
#      clone, substitutes every <himmel-path> with this clone's path, and writes
#      it to ${CLAUDE_CONFIG_DIR:-~/.claude}/claude-hud.json (CLAUDE_CONFIG_DIR
#      trimmed, whitespace-only treated as unset — matching the hud's own
#      getClaudeConfigDir).
#      that is the hud's own CONFIG OVERRIDE path
#      (getConfigOverridePath() in marketplace/plugins/claude-hud/src/config.ts),
#      a sibling of `plugins/`, not a file inside it — Claude Code's
#      plugin-manager sweep (`.last_inuse_sweep`) only reaps `plugins/`, so a
#      file living beside it is never reaped. The hud deep-merges this override
#      on top of ${CLAUDE_CONFIG_DIR:-~/.claude}/plugins/claude-hud/config.json
#      (the hud's own default/base path), so this script never has to write
#      inside the swept plugin dir at all. A legacy config left at that
#      OLD path is removed once the new one publishes successfully (migration).
#      That path is the CONFIG DIR, always — never derived from the settings
#      file's own directory. The hud config is per-USER config,
#      not per-project: deriving it relative to the settings path dropped an
#      untracked .claude/plugins/claude-hud/config.json INSIDE the repo on
#      every project-scope install.
#   4. Drops the hud's RUNTIME cache state in that same dir whenever the wiring
#      actually CHANGED — see _wire_statusline_purge_hud_cache.
#      Both writes are STAGED and validated first, the purge runs next, and the
#      staged files are published last — so anything that can fail aborts the
#      wire with the OLD wiring still on disk, and the retry sees the same
#      change this run did.
#
# Idempotent (re-running yields the same result), atomic (temp file + mv), and
# non-destructive (all other keys / all other env keys preserved; file + parent
# dir created if absent). Requires jq. Paths are forward-slashed.
set -euo pipefail

# shellcheck source=scripts/lib/provenance.sh
. "$(dirname "${BASH_SOURCE[0]}")/provenance.sh"

# shellcheck source=scripts/lib/claude-config-dir.sh
. "$(dirname "${BASH_SOURCE[0]}")/claude-config-dir.sh"

_wire_statusline_scope() {
  local d c
  d="$(cd "$(dirname "$1")" && pwd -P)"
  for c in "$(claude_config_dir)" "$HOME/.claude"; do
    if [ -n "$c" ] && [ "$d" = "$(cd "$c" 2>/dev/null && pwd -P)" ]; then echo user; return 0; fi
  done
  echo project
}

_wire_statusline_record_key() {
  local settings="$1" scope="$2" base="$3" path="$4" unit="$5" new="$6" old op
  local -a pre
  old="$(printf '%s' "$base" | jq -c --argjson p "$path" \
    'try (getpath($p[:-1]) | select(type == "object" and has($p[-1])) | .[$p[-1]])')"
  if [ -z "$old" ]; then op=create; pre=(--pre-absent)
  elif [ "$(printf '%s' "$old" | jq -cS .)" = "$(printf '%s' "$new" | jq -cS .)" ]; then op=noop; pre=(--pre-json "$old")
  else op=replace; pre=(--pre-json "$old" --backup); fi
  prov_record "$op" json-key "$settings" --unit "$unit" --scope "$scope" --class code \
    --row "$scope-settings" --writer wire-statusline.sh "${pre[@]}" --post-json "$new"
}

_wire_statusline_record() {
  local settings="$1" base="$2" cmd="$3" scope env_pre
  scope="$(_wire_statusline_scope "$settings")" || return 1
  env_pre="$(printf '%s' "$base" | jq -c 'select(type == "object" and has("env")) | .env')"
  if [ -z "$env_pre" ]; then
    prov_record create json-key "$settings" --unit /env --scope "$scope" --class code \
      --row "$scope-settings" --writer wire-statusline.sh --pre-absent \
      --post-json "$(jq -c .env "$settings")" || return 1
  elif [ "$env_pre" = null ]; then
    prov_record replace json-key "$settings" --unit /env --scope "$scope" --class code \
      --row "$scope-settings" --writer wire-statusline.sh --pre-json null --backup \
      --post-json "$(jq -c .env "$settings")" || return 1
  fi
  _wire_statusline_record_key "$settings" "$scope" "$base" '["statusLine"]' /statusLine \
    "$(jq -nc --arg c "$cmd" '{type: "command", command: $c}')" || return 1
  _wire_statusline_record_key "$settings" "$scope" "$base" '["env","CLAUDE_HUD_ALLOW_EXTRA_CMD"]' \
    /env/CLAUDE_HUD_ALLOW_EXTRA_CMD '"1"'
}

_wire_statusline_hud_snapshot() {
  local cfg="$1" snap
  [ -f "$cfg" ] || return 0
  snap="$(mktemp)" || return 1
  cp -p "$cfg" "$snap" || { rm -f "$snap"; return 1; }
  printf '%s' "$snap"
}

_wire_statusline_record_hud() {
  local cfg="$1" snap="$2" op
  local -a pre
  if [ -z "$snap" ]; then op=create; pre=(--pre-absent)
  elif cmp -s "$snap" "$cfg" && [ "$(_prov_mode "$snap")" = "$(_prov_mode "$cfg")" ]; then op=noop; pre=(--pre-file "$snap")
  else op=replace; pre=(--pre-file "$snap" --backup); fi
  prov_record "$op" file "$cfg" --scope user --class code --row hud-config \
    --writer wire-statusline.sh "${pre[@]}" --post-file "$cfg"
}

_wire_statusline_record_purge() {
  local dir="$1" list="$2"
  prov_record replace tree "$dir" --scope user --class state --row hud-config \
    --writer wire-statusline.sh --pre-text "$(cat "$list")"
}

_wire_statusline_purge_hud_cache() {
  local hud_dir="$1" list="${2:-}"
  [ -d "$hud_dir" ] || return 0
  if [ ! -r "$hud_dir" ] || [ ! -x "$hud_dir" ]; then
    echo "wire-statusline: cannot enumerate hud cache dir (not readable): $hud_dir" >&2
    return 1
  fi
  (
    unset GLOBIGNORE
    shopt -u failglob dotglob 2>/dev/null || true
    shopt -s nullglob 2>/dev/null || true
    dropped=0
    for entry in "$hud_dir"/*; do
      [ -e "$entry" ] || continue
      case "${entry##*/}" in
        config.json|daily-cost.json|.*) continue ;;
      esac
      rm -rf "$entry" || exit 1
      [ -z "$list" ] || printf '%s\n' "${entry##*/}" >> "$list"
      dropped=1
    done
    [ "$dropped" -eq 1 ] && echo "  dropped stale hud cache state → $hud_dir"
    exit 0
  )
}

wire_statusline() {
  local settings="$1" himmel="$2"
  command -v jq >/dev/null 2>&1 || { echo "wire-statusline: jq required" >&2; return 1; }

  local himmel_fwd="${himmel//\\//}"
  local hud_js="${himmel_fwd}/marketplace/plugins/claude-hud/dist/index.js"
  local cmd="[ -f \"${hud_js}\" ] && exec node \"${hud_js}\" || true"

  local hud_dir; hud_dir="$(claude_config_dir)/plugins/claude-hud"
  local hud_old_cfg="$hud_dir/config.json"
  local hud_cfg_path; hud_cfg_path="$(claude_config_dir)/claude-hud.json"
  local prev_hud_cfg=""
  if [ -f "$hud_cfg_path" ]; then prev_hud_cfg="$(cat "$hud_cfg_path")"
  elif [ -f "$hud_old_cfg" ]; then prev_hud_cfg="$(cat "$hud_old_cfg")"
  fi

  local settings_dir; settings_dir="$(dirname "$settings")"
  mkdir -p "$settings_dir"
  local base="{}"
  if [ -s "$settings" ]; then
    base=$(cat "$settings")
    if [ -z "$(printf '%s' "$base" | tr -d '[:space:]')" ]; then
      base="{}"
    elif ! printf '%s' "$base" | jq -e . >/dev/null 2>&1; then
      echo "wire-statusline: $settings is not valid JSON — refusing to overwrite" >&2
      return 1
    fi
  fi

  local prev_cmd; prev_cmd="$(printf '%s' "$base" | jq -r '.statusLine.command? // ""')"

  local hud_src="${himmel_fwd}/marketplace/plugins/claude-hud/config/himmel-config.json"
  local hud_cfg=""
  local hud_cfg_tmp="${hud_cfg_path}.tmp"
  if [ -f "$hud_src" ]; then
    mkdir -p "$(claude_config_dir)"
    hud_cfg="$(cat "$hud_src")"
    hud_cfg="${hud_cfg//<himmel-path>/$himmel_fwd}"
    printf '%s\n' "$hud_cfg" > "$hud_cfg_tmp" \
      || { rm -f "$hud_cfg_tmp"; return 1; }
    if ! jq -e . "$hud_cfg_tmp" >/dev/null 2>&1; then
      rm -f "$hud_cfg_tmp"
      echo "wire-statusline: substituted hud config is not valid JSON — refusing to write" >&2
      return 1
    fi
  fi

  printf '%s' "$base" | jq --arg cmd "$cmd" \
    '.statusLine = { type: "command", command: $cmd }
     | .env.CLAUDE_HUD_ALLOW_EXTRA_CMD = "1"' \
    > "$settings.statusline.tmp" \
    || { rm -f "$settings.statusline.tmp" "$hud_cfg_tmp"; return 1; }

  if { [ -n "$prev_cmd" ] && [ "$prev_cmd" != "$cmd" ]; } || { [ -n "$hud_cfg" ] && [ "$prev_hud_cfg" != "$hud_cfg" ]; }; then
    local purge_list; purge_list="$(mktemp 2>/dev/null || true)"
    [ -n "$purge_list" ] \
      || echo "wire-statusline: warning: provenance record skipped (no temp file for the purge listing; the hud cache is still purged, uninstall will keep it)" >&2
    _wire_statusline_purge_hud_cache "$hud_dir" "$purge_list" \
      || { rm -f "$settings.statusline.tmp" "$hud_cfg_tmp" "$purge_list"; return 1; }
    if [ -s "$purge_list" ]; then
      _wire_statusline_record_purge "$hud_dir" "$purge_list" \
        || echo "wire-statusline: warning: provenance record failed (the hud cache was purged; uninstall will keep it)" >&2
    fi
    rm -f "$purge_list"
  fi

  if [ -n "$hud_cfg" ]; then
    local hud_snap="" hud_rec=1
    if [ -f "$hud_cfg_path" ]; then hud_snap="$(_wire_statusline_hud_snapshot "$hud_cfg_path")" || hud_rec=0; fi
    # prim-ok: publishes a config staged and validated earlier in this function (not a stdin write), ordered against the settings rename below.
    mv "$hud_cfg_tmp" "$hud_cfg_path" \
      || { rm -f "$settings.statusline.tmp" "$hud_cfg_tmp" "$hud_snap"; return 1; }
    if [ "$hud_rec" = 1 ]; then _wire_statusline_record_hud "$hud_cfg_path" "$hud_snap" || hud_rec=0; fi
    [ "$hud_rec" = 1 ] || echo "wire-statusline: warning: provenance record failed (the hud config is written; uninstall will keep it)" >&2
    rm -f "$hud_snap"
    if [ -f "$hud_old_cfg" ] && jq -e '((.display.customLineCommand? // "") | test("^([A-Z][A-Z0-9_]*=[A-Za-z0-9]+ )?bash \"[^\"]*/scripts/statusline/hud-custom-lines[.]sh\"$"))' "$hud_old_cfg" >/dev/null 2>&1; then
      rm -f "$hud_old_cfg"
    fi
  fi

  mv "$settings.statusline.tmp" "$settings" \
    || { rm -f "$settings.statusline.tmp"; return 1; }
  _wire_statusline_record "$settings" "$base" "$cmd" \
    || echo "wire-statusline: warning: provenance record failed (the statusLine is wired; uninstall will keep it)" >&2
  echo "  wired statusLine → $settings"
}

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  if [ "$#" -ne 2 ]; then
    echo "usage: wire-statusline.sh <settings-json-path> <himmel-path>" >&2
    exit 2
  fi
  wire_statusline "$1" "$2"
fi
