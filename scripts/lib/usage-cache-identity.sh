#!/usr/bin/env bash
# usage-cache-identity.sh — shared account-identity helper.

_usage_cache_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    printf '%s' "$1" | sha256sum | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    printf '%s' "$1" | shasum -a 256 | awk '{print $1}'
  else
    return 1
  fi
}

# shellcheck disable=SC2120 # optional $1 override; every in-repo caller wants the default
current_account_hash() {
  local config="${1:-${CLAUDE_ACCOUNT_CONFIG:-${HOME:-}/.claude.json}}" uuid hash
  command -v jq >/dev/null 2>&1 || return 0
  [ -r "$config" ] || return 0
  uuid=$(jq -r 'if (.oauthAccount.accountUuid | type) == "string" then .oauthAccount.accountUuid else empty end' "$config" 2>/dev/null)
  [ -n "$uuid" ] || return 0
  hash=$(_usage_cache_sha256 "$uuid") || return 0
  printf '%s' "$hash" | cut -c1-16
}

usage_cache_account_mismatch() {
  local cache="$1" cached current
  command -v jq >/dev/null 2>&1 || return 0
  cached=$(jq -r 'if (.account | type) == "string" then .account else empty end' "$cache" 2>/dev/null)
  [ -n "$cached" ] || return 0
  # shellcheck disable=SC2119 # default $1 (no override) is intended here
  current=$(current_account_hash)
  [ -n "$current" ] || return 0
  [ "$cached" = "$current" ] && return 1
  return 0
}
