#!/usr/bin/env bash
# wire-statusline.sh — single source of truth for wiring the himmel statusLine
# into a Claude Code settings.json, for every installer.
# Usage: wire-statusline.sh <settings-json-path> <himmel-path>
set -euo pipefail

# shellcheck source=scripts/lib/settings-write.sh
. "$(dirname "${BASH_SOURCE[0]}")/settings-write.sh"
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
    for entry in "$hud_dir"/* "$hud_dir"/data/*; do
      [ -e "$entry" ] || continue
      case "${entry#"$hud_dir"/}" in
        config.json|config.undo.json|daily-cost.json|data/daily-cost.json|.*) continue ;;
        data) if [ -d "$entry" ] && [ ! -L "$entry" ]; then continue; fi ;;
      esac
      rm -rf "$entry" || exit 1
      [ -z "$list" ] || printf '%s\n' "${entry#"$hud_dir"/}" >> "$list"
      dropped=1
    done
    [ "$dropped" -eq 1 ] && echo "  dropped stale hud cache state → $hud_dir"
    exit 0
  )
}

_WIRE_HUD_OURS='^(HIMMEL_[A-Z0-9_]*=[^ ]+ )?bash "[^"]*/scripts/statusline/hud-custom-lines[.]sh"$'

_WIRE_HUD_MAX_BYTES=65536

_wire_statusline_hud_too_large() { [ "$(printf '%s\n' "$1" | wc -c)" -gt "$_WIRE_HUD_MAX_BYTES" ]; }

_wire_statusline_read_hud() {
  local content rc=0
  [ ! -L "$1" ] || return 1
  [ -f "$1" ] || { echo '{}'; return 0; }
  content="$(sh "$(dirname "${BASH_SOURCE[0]}")/run-node.sh" -e '
    const fs = require("fs");
    const [path, max] = process.argv.slice(1);
    const { O_RDONLY, O_NOFOLLOW, O_NONBLOCK } = fs.constants;
    try {
      const fd = fs.openSync(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK);
      const info = fs.fstatSync(fd);
      const bytes = info.isFile() && info.size <= max ? fs.readFileSync(fd) : "";
      const value = JSON.parse(bytes.toString("utf8"));
      if (!value || typeof value !== "object" || Array.isArray(value)) throw new Error("not settings");
      fs.writeFileSync(1, bytes);
    } catch {
      process.exitCode = 3;
    }
  ' "$1" "$_WIRE_HUD_MAX_BYTES" </dev/null)" || rc=$?
  case "$rc" in 0) printf '%s' "$content" ;; 3) return 1 ;; *) return 2 ;; esac
}

_wire_statusline_hud_jq() {
  local program="$1"; shift
  jq -n --arg ours "$_WIRE_HUD_OURS" "$@" '
    def is_ours: (.display | type) == "object" and (.display.customLineCommand | type == "string" and test($ours));
    def renew($template): if is_ours then .display.customLineCommand = $template.display.customLineCommand else . end;
    def without($o): with_entries(.key as $k
      | if ($o | has($k) | not) then .
        elif ([.value, $o[$k]] | all(type == "object")) then .value |= without($o[$k])
        else empty end);
    '"$program"
}

_wire_statusline_hud_all_himmels() {
  # shellcheck disable=SC2016
  [ "$(_wire_statusline_hud_jq '($legacy | is_ours) and $template * ($legacy | renew($template)) == $template' \
    --argjson template "$1" --argjson legacy "$2")" = true ]
}

_wire_statusline_merge_hud() {
  # shellcheck disable=SC2016
  _wire_statusline_hud_jq '($legacy | if is_ours then del(.display.customLineCommand) else . end) as $lower
    | ($template | without($lower)) * $own | renew($template) | select(. != $own)' \
    --argjson template "$1" --argjson own "$2" --argjson legacy "$3"
}

wire_statusline() {
  local settings="$1" himmel="$2"
  command -v jq >/dev/null 2>&1 || { echo "wire-statusline: jq required" >&2; return 1; }

  local himmel_fwd="$himmel"
  local hud_js="${himmel_fwd}/marketplace/plugins/claude-hud/dist/index.js"
  local cmd="[ -f \"${hud_js}\" ] && exec node \"${hud_js}\" || true"

  local hud_dir; hud_dir="$(claude_config_dir)/plugins/claude-hud"
  local hud_old_cfg="$hud_dir/config.json"
  local hud_cfg_path; hud_cfg_path="$(claude_config_dir)/claude-hud.json"
  local prev_hud_cfg=""

  settings_link_refused "$settings" && return 1
  local settings_dir; settings_dir="$(dirname "$settings")"
  mkdir -p "$settings_dir"
  if [ ! -w "$settings_dir" ]; then
    echo "wire-statusline: $settings_dir is not writable; nothing was changed" >&2
    return 1
  fi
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
  local hud_cfg="" hud_drop_legacy=0
  local hud_staged=""
  if [ -f "$hud_src" ]; then
    mkdir -p "$(claude_config_dir)"
    local hud_template hud_own hud_legacy hud_rc=0
    hud_template="$(cat "$hud_src")"
    hud_template="${hud_template//<himmel-path>/$himmel_fwd}"
    hud_legacy="$(_wire_statusline_read_hud "$hud_old_cfg")" || hud_rc=$?
    if [ "$hud_rc" = 1 ]; then
      echo "wire-statusline: warning: $hud_old_cfg cannot be read as settings; it stays as it is" >&2
      hud_legacy='{}'
    fi
    if [ "$hud_rc" != 2 ] && _wire_statusline_hud_all_himmels "$hud_template" "$hud_legacy"; then hud_drop_legacy=1; hud_legacy='{}'; fi
    if [ "$hud_rc" = 2 ]; then
      echo "wire-statusline: warning: Node did not start, so $hud_old_cfg could not be checked; the display settings stay as they are" >&2
    elif hud_own="$(_wire_statusline_read_hud "$hud_cfg_path")"; then
      hud_cfg="$(_wire_statusline_merge_hud "$hud_template" "$hud_own" "$hud_legacy")" || {
        echo "wire-statusline: the display settings could not be merged; nothing was changed" >&2
        return 1
      }
      prev_hud_cfg="$hud_own"
      [ -n "$hud_cfg" ] || hud_cfg="$hud_own"
      if _wire_statusline_hud_too_large "$hud_cfg"; then hud_cfg="$(printf '%s' "$hud_cfg" | jq -c .)" || return 1; fi
      if _wire_statusline_hud_too_large "$hud_cfg"; then
        echo "wire-statusline: warning: $hud_cfg_path would grow past what the status line reads; the display settings stay as they are" >&2
        hud_cfg=""
      fi
    else
      echo "wire-statusline: warning: $hud_cfg_path cannot be read as settings; it stays as it is" >&2
    fi
  fi
  if [ -n "$hud_cfg" ]; then
    hud_staged="$(printf '%s\n' "$hud_cfg" | atomic_settings_stage "$hud_cfg_path" replace)" || return 1
  fi

  local new_settings
  new_settings="$(printf '%s' "$base" | jq --arg cmd "$cmd" \
    '.statusLine = { type: "command", command: $cmd }
     | .env.CLAUDE_HUD_ALLOW_EXTRA_CMD = "1"')" \
    || { rm -f "$hud_staged"; return 1; }
  local staged
  staged="$(printf '%s\n' "$new_settings" | atomic_settings_stage "$settings")" \
    || { rm -f "$hud_staged"; return 1; }

  if { [ -n "$prev_cmd" ] && [ "$prev_cmd" != "$cmd" ]; } || { [ -n "$hud_cfg" ] && [ "$prev_hud_cfg" != "$hud_cfg" ]; }; then
    local purge_list; purge_list="$(mktemp 2>/dev/null || true)"
    [ -n "$purge_list" ] \
      || echo "wire-statusline: warning: provenance record skipped (no temp file for the purge listing; the hud cache is still purged, uninstall will keep it)" >&2
    _wire_statusline_purge_hud_cache "$hud_dir" "$purge_list" \
      || { rm -f "$staged" "$hud_staged" "$purge_list"; return 1; }
    if [ -s "$purge_list" ]; then
      _wire_statusline_record_purge "$hud_dir" "$purge_list" \
        || echo "wire-statusline: warning: provenance record failed (the hud cache was purged; uninstall will keep it)" >&2
    fi
    rm -f "$purge_list"
  fi

  if [ -n "$hud_cfg" ]; then
    local hud_snap="" hud_rec=1
    if [ -f "$hud_cfg_path" ]; then hud_snap="$(_wire_statusline_hud_snapshot "$hud_cfg_path")" || hud_rec=0; fi
    atomic_settings_commit "$hud_staged" "$hud_cfg_path" \
      || { rm -f "$staged" "$hud_snap"; return 1; }
    if [ "$hud_rec" = 1 ]; then _wire_statusline_record_hud "$hud_cfg_path" "$hud_snap" || hud_rec=0; fi
    [ "$hud_rec" = 1 ] || echo "wire-statusline: warning: provenance record failed (the hud config is written; uninstall will keep it)" >&2
    rm -f "$hud_snap"
    if [ "$hud_drop_legacy" = 1 ]; then rm -f "$hud_old_cfg"; fi
  fi

  atomic_settings_commit "$staged" "$settings" || return 1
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
