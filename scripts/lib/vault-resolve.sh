#!/usr/bin/env bash
# Pure vault-root resolver for the end-session-wiki hook.
# bash 3.2-safe. No eval. Source it, then call resolve_vault_root.
#
#   resolve_vault_root <config_json> <registry_json> [<dry_run>]
#     echoes the resolved vault root (a leading "~/" is left LITERAL for the
#     caller to expand once) OR an empty string => the caller must skip (log,
#     no write). Always returns 0; emptiness is the skip signal.
#
# Resolution order (first match wins):
#   1. config.vault_path (existing absolute key)
#   2. config.vault NAME (validated) -> registry[name] -> else ~/Documents/<name>
#      (the convention path is used only if it exists with an .obsidian/ marker,
#       or in dry-run); an invalid name or no real vault => empty (skip).
#   3. LUNA_VAULT_PATH env
#   4. default: registry["luna"] -> else the ~/Documents/luna convention, but
#      ONLY if it's a real vault (.obsidian/ marker) or in dry-run. No configured
#      and no real luna vault => empty (skip) — the hook never materializes a
#      phantom vault for an adopter who never set luna up.

# Emit a file's text with a leading UTF-8 BOM (EF BB BF) stripped, if present.
# A BOM makes jq treat the file as invalid JSON, so the resolver would skip and
# the hook would silently stop capturing. bash 3.2-safe (ANSI-C
# quoting + prefix removal); no GNU-only sed.
_vault_debom() {
  local c
  c="$(cat "$1" 2>/dev/null)" || return 1
  printf '%s' "${c#$'\xef\xbb\xbf'}"
}

_vault_jq() {
  [ -r "$1" ] || { printf ''; return; }
  local v
  v="$(_vault_debom "$1" | jq -r "$2" 2>/dev/null)"
  [ "$v" = "null" ] && v=""
  printf '%s' "$v"
}

_vault_name_valid() {
  [ "${#1}" -le 64 ] || return 1
  case "$1" in
    '' | . | ..) return 1 ;;
    *..*) return 1 ;;
    [!A-Za-z0-9]*) return 1 ;;
    *[!A-Za-z0-9._-]*) return 1 ;;
  esac
  return 0
}

_vault_norm() {
  local p="$1"
  # shellcheck disable=SC2088  # the "~/" is a literal case-pattern, not an expansion
  case "$p" in "~/"*) p="${HOME:-}/${p#\~/}" ;; esac
  while [ "${#p}" -gt 1 ] && [ "${p%/}" != "$p" ]; do p="${p%/}"; done
  printf '%s' "$p"
}

_vault_config_tracked() {
  command -v git >/dev/null 2>&1 || return 1
  git -C "$(dirname "$1")" ls-files --error-unmatch -- "$(basename "$1")" >/dev/null 2>&1
}

_vault_path_ok() {
  local p="$1" config="$2" registry="$3" dry_run="$4" n v rest
  case "/$p/" in */../*) return 1 ;; esac
  _vault_config_tracked "$config" || return 0
  n="$(_vault_norm "$p")"
  case "$n" in /* | [A-Za-z]:[/\\]*) ;; *) return 1 ;; esac
  if [ -n "${LUNA_VAULT_PATH:-}" ] && [ "$n" = "$(_vault_norm "$LUNA_VAULT_PATH")" ]; then
    return 0
  fi
  if [ -r "$registry" ]; then
    while IFS= read -r v; do
      [ -n "$v" ] && [ "$n" = "$(_vault_norm "$v")" ] && return 0
    done < <(_vault_debom "$registry" | jq -r '(.vaults // {}) | to_entries[] | .value | strings' 2>/dev/null)
  fi
  if [ -n "${HOME:-}" ]; then
    case "$n" in
      "$HOME/Documents/"*)
        rest="${n#"$HOME/Documents/"}"
        if _vault_name_valid "$rest" && { [ "$dry_run" = "true" ] || [ -d "$n/.obsidian" ]; }; then
          return 0
        fi
        ;;
    esac
  fi
  return 1
}

resolve_vault_root() {
  local config="$1" registry="$2" dry_run="${3:-false}"
  local cfg_vault_path has_vault cfg_vault reg conv def

  if [ -r "$config" ] && ! _vault_debom "$config" | jq -e 'type == "object"' >/dev/null 2>&1; then
    printf ''
    return 0
  fi

  cfg_vault_path="$(_vault_jq "$config" 'if has("vault_path") then .vault_path else "" end | tostring')"
  if [ -n "$cfg_vault_path" ]; then
    _vault_path_ok "$cfg_vault_path" "$config" "$registry" "$dry_run" || { printf ''; return 0; }
    printf '%s\n' "$cfg_vault_path"
    return 0
  fi

  has_vault="$(_vault_jq "$config" 'has("vault") | tostring')"
  cfg_vault="$(_vault_jq "$config" 'if has("vault") then .vault else "" end | tostring')"
  if [ "$has_vault" = "true" ]; then
    _vault_name_valid "$cfg_vault" || { printf ''; return 0; }
    if [ -r "$registry" ]; then
      reg="$(_vault_debom "$registry" | jq -r --arg n "$cfg_vault" '(.vaults[$n]?) as $v | if ($v | type) == "string" then $v else "" end' 2>/dev/null)"
    else
      reg=""
    fi
    if [ -n "$reg" ]; then
      case "$reg" in *..*) printf ''; return 0 ;; esac
      # shellcheck disable=SC2088  # the "~/" is a literal case-pattern, not an expansion
      case "$reg" in /* | "~/"*) ;; *) printf ''; return 0 ;; esac
      printf '%s\n' "$reg"
      return 0
    fi
    conv="$HOME/Documents/$cfg_vault"
    if [ "$dry_run" = "true" ] || [ -d "$conv/.obsidian" ]; then
      printf '%s\n' "$conv"
      return 0
    fi
    printf ''
    return 0
  fi

  if [ -n "${LUNA_VAULT_PATH:-}" ]; then
    printf '%s\n' "$LUNA_VAULT_PATH"
    return 0
  fi

  def="$(_vault_jq "$registry" '.vaults.luna // ""')"
  if [ -n "$def" ]; then
    printf '%s\n' "$def"
    return 0
  fi
  conv="$HOME/Documents/luna"
  if [ "$dry_run" = "true" ] || [ -d "$conv/.obsidian" ]; then
    printf '%s\n' "$conv"
    return 0
  fi
  printf ''
  return 0
}
