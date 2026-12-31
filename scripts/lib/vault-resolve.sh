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
#   1. config.vault_path, only a vault the user declared; else empty (skip)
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

_vault_abs() {
  case "$1" in /* | [A-Za-z]:[/\\]*) return 0 ;; esac
  return 1
}

_vault_same() {
  local declared
  declared="$(_vault_norm "$2")"
  _vault_abs "$declared" || return 1
  [ "$1" = "$declared" ] || { [ -d "$1" ] && [ "$1" -ef "$declared" ]; }
}

_vault_real_outside() {
  local c repo="$2"
  c="$(CDPATH='' cd -P -- "$1" 2>/dev/null && pwd -P)" || return 1
  [ "$c" -ef "$repo" ] && return 1
  while [ "${c%/*}" != "$c" ]; do
    c="${c%/*}"
    [ -n "$c" ] || return 0
    [ "$c" -ef "$HOME/Documents" ] && return 0
    [ "$c" -ef "$HOME" ] && return 0
    [ "$c" -ef "$repo" ] && return 1
    [ -e "$c/.git" ] && return 1
  done
  return 0
}

_vault_in_documents() {
  local p="$1" repo="${2%/.claude/*}"
  [ -n "${HOME:-}" ] && [ -d "$p/.obsidian" ] || return 1
  while [ "${p%/*}" != "$p" ]; do
    [ "$p" -ef "$repo" ] && return 1
    p="${p%/*}"
    if [ "$p" -ef "$HOME/Documents" ]; then
      _vault_real_outside "$1" "$repo"
      return
    fi
    [ -e "$p/.git" ] && return 1
  done
  return 1
}

_vault_declared() {
  local n="$1" registry="$2" config="$3" v
  if [ -n "${LUNA_VAULT_PATH:-}" ] && _vault_same "$n" "$LUNA_VAULT_PATH"; then
    return 0
  fi
  if [ -r "$registry" ]; then
    while IFS= read -r v; do
      if [ -n "$v" ] && _vault_same "$n" "$v"; then return 0; fi
    done < <(_vault_debom "$registry" | jq -r '(.vaults // {}) | to_entries[] | .value | strings' 2>/dev/null)
  fi
  _vault_in_documents "$n" "$config"
}

_vault_path_ok() {
  local p="$1" registry="$2" config="$3" n shown
  n="$(_vault_norm "$p")"
  shown="${p//[[:cntrl:]]/?}"
  if [ "$shown" != "$p" ]; then
    echo "vault-resolve: vault_path '$shown' is refused, no note is written: it contains a control character" >&2
    return 1
  fi
  case "/${p//\\//}/" in
    */../*)
      echo "vault-resolve: vault_path '$shown' is refused, no note is written: it contains '..'; name the vault by its full path" >&2
      return 1
      ;;
  esac
  if ! _vault_abs "$n"; then
    echo "vault-resolve: vault_path '$shown' is refused, no note is written: it is not an absolute path" >&2
    return 1
  fi
  _vault_declared "$n" "$registry" "$config" && return 0
  echo "vault-resolve: vault_path '$shown' is refused, no note is written: you have not declared this vault; an entry in ~/.claude/luna-vaults.json allows it (/end-session-wiki-setup adds it)" >&2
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
    _vault_path_ok "$cfg_vault_path" "$registry" "$config" || { printf ''; return 0; }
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
