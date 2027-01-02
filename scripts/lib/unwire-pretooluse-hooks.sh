#!/usr/bin/env bash
# unwire-pretooluse-hooks.sh -- remove himmel's UNIVERSAL hooks from a Claude Code
# settings.json (the inverse of wire-pretooluse-hooks.sh). Used by:
#   - uninstall.sh [6/6] to tear down user-scope wiring (install/uninstall symmetry),
#   - R4 duplication remediation: `--scope project --target <repo>` removes the
#     redundant project-scope copy when a project ALSO has user-scope wiring.
#
# Removes ONLY the UNIVERSAL himmel hooks (by BASENAME) -- preserving every
# non-himmel hook and the HIMMEL-DEV-ONLY hooks (check-cr-marker, block-backend-tier,
# auto-arm, check-update-available, ...):
#   PreToolUse: auto-approve-safe-bash, block-edit-on-main, block-read-secrets
#               (drop the hook object; prune a stanza only when it becomes empty)
#   SessionStart: inject-initiative (splice out the hook OBJECT; prune the wrapper
#                 stanza ONLY if its hooks[] becomes empty -- never delete a
#                 sibling like check-update-available.sh, SC12)
#
# `--chain` widens the PreToolUse removal from the trio to the whole hook-set
# list of wire-pretooluse-hooks.sh (aliases and the merge gate included); it is
# for dropping a project's adopted chain, never for a duplicate.
#
# Usage:
#   bash unwire-pretooluse-hooks.sh <settings-json-path> [<dry_run>] [--chain]
#   bash unwire-pretooluse-hooks.sh --scope project --target <repo> [--dry-run] [--chain]
#
# Idempotent (absent -> no-op), atomic (temp file + mv), refuses invalid JSON,
# preserves siblings. Requires jq. Source it to call unwire_pretooluse_hooks
# directly, or invoke via bash.
set -euo pipefail

# shellcheck source=scripts/lib/settings-write.sh
. "$(dirname "${BASH_SOURCE[0]}")/settings-write.sh"

_unwire_list_pat() {
  bash "$(dirname "${BASH_SOURCE[0]}")/wire-pretooluse-hooks.sh" --print-hook-set \
    | jq -r --arg which "$1" '
        (if $which != "chain" then map(select(.name != "block-unresolved-cr-merge")) else . end)
        | ([.[] | .name, .aliases[]] | join("|")) as $names
        | "scripts/hooks/(" + $names + ")[.]sh"'
}
_unwire_antigravity() {
  bash -c '. "$1" && printf "%s\n" "$WIRE_ANTIGRAVITY_OURS_JQ" && wire_antigravity_spec' _ "$(dirname "${BASH_SOURCE[0]}")/wire-pretooluse-hooks.sh"
}
_unwire_codex_pat() {
  bash -c '. "$1" && wire_codex_specs' _ "$(dirname "${BASH_SOURCE[0]}")/wire-pretooluse-hooks.sh" | jq -r 'map(.pat) | join("|")'
}
_UNWIRE_PRE_PAT="$(_unwire_list_pat trio 2>/dev/null || true)"
_UNWIRE_CHAIN_PAT="$(_unwire_list_pat chain 2>/dev/null || true)"
_UNWIRE_ANTIGRAVITY_KEY=himmel-project-checks
_UNWIRE_SS_PAT='scripts/hooks/(inject-initiative|project-notes)[.]sh'
_UNWIRE_NOTES_PAT='scripts/hooks/project-notes[.]sh'
_UNWIRE_SE_PAT='scripts/hooks/end-session-wiki[.]sh'

unwire_pretooluse_hooks() {
  local settings="$1" dry_run="${2:-0}" pre_pat="$_UNWIRE_PRE_PAT" what="PreToolUse trio"
  if [ "${3:-}" = "--chain" ]; then pre_pat="$_UNWIRE_CHAIN_PAT"; what="PreToolUse chain"; fi
  command -v jq >/dev/null 2>&1 || { echo "unwire-pretooluse-hooks: jq required" >&2; return 1; }
  [ -n "$pre_pat" ] || { echo "unwire-pretooluse-hooks: no hook-set list from wire-pretooluse-hooks.sh" >&2; return 1; }
  settings_link_refused "$settings" && return 1
  if [ ! -f "$settings" ]; then
    [ "$dry_run" -eq 1 ] && echo "DRY: $settings absent -> no-op"
    return 0
  fi
  local base
  base=$(cat "$settings")
  if [ -z "$(printf '%s' "$base" | tr -d '[:space:]')" ]; then
    [ "$dry_run" -eq 1 ] && echo "DRY: $settings empty -> no-op"
    return 0
  fi
  if ! printf '%s' "$base" | jq -e . >/dev/null 2>&1; then
    echo "unwire-pretooluse-hooks: $settings is not valid JSON -- refusing to modify" >&2
    return 1
  fi
  if [ "$dry_run" -eq 1 ]; then
    echo "DRY: remove UNIVERSAL himmel hooks ($what + SessionStart inject-initiative) from $settings"
    return 0
  fi
  if printf '%s' "$base" | jq --arg pre "$pre_pat" --arg ss "$_UNWIRE_SS_PAT" '
    if (type == "object") and ((.hooks | type) == "object") then
      if (.hooks | has("PreToolUse")) then
        .hooks.PreToolUse = ((.hooks.PreToolUse)
          | map(.hooks = ((.hooks // []) | map(select((.command // "") | test($pre) | not))))
          | map(select((.hooks | length) > 0)))
      else . end
      | if (.hooks | has("SessionStart")) then
          .hooks.SessionStart = ((.hooks.SessionStart)
            | map(.hooks = ((.hooks // []) | map(select((.command // "") | test($ss) | not))))
            | map(select((.hooks | length) > 0)))
        else . end
    else . end
  ' | atomic_settings_write "$settings"; then
    echo "  removed UNIVERSAL himmel hooks -> $settings"
  else
    echo "unwire-pretooluse-hooks: could not rewrite $settings -- left unchanged" >&2
    return 1
  fi
}

unwire_sessionend_hook() {
  local settings="$1" dry_run="${2:-0}" base
  command -v jq >/dev/null 2>&1 || { echo "unwire-pretooluse-hooks: jq required" >&2; return 1; }
  settings_link_refused "$settings" && return 1
  if [ ! -f "$settings" ]; then
    [ "$dry_run" -eq 1 ] && echo "DRY: $settings absent -> no-op"
    return 0
  fi
  base=$(cat "$settings") # read-sink-ok: the caller-named settings.json under the operator-selected target, rewritten in place
  if [ -z "$(printf '%s' "$base" | tr -d '[:space:]')" ]; then
    [ "$dry_run" -eq 1 ] && echo "DRY: $settings empty -> no-op"
    return 0
  fi
  if ! printf '%s' "$base" | jq -e . >/dev/null 2>&1; then
    echo "unwire-pretooluse-hooks: $settings is not valid JSON -- refusing to modify" >&2
    return 1
  fi
  if [ "$dry_run" -eq 1 ]; then
    echo "DRY: remove himmel SessionEnd hook from $settings"
    return 0
  fi
  # shellcheck disable=SC2016  # a jq program: $se is a jq binding
  if printf '%s' "$base" | jq --arg se "$_UNWIRE_SE_PAT" '
    if (type == "object") and ((.hooks | type) == "object") and ((.hooks.SessionEnd | type) == "array") then
      .hooks.SessionEnd = (.hooks.SessionEnd
        | map(.hooks = ((.hooks // []) | map(select((.command // "") | test($se) | not))))
        | map(select((.hooks | length) > 0)))
      | if (.hooks.SessionEnd | length) == 0 then del(.hooks.SessionEnd) else . end
    else . end
  ' | atomic_settings_write "$settings"; then
    echo "  removed himmel SessionEnd hook (if present) -> $settings"
  else
    echo "unwire-pretooluse-hooks: could not rewrite $settings -- left unchanged" >&2
    return 1
  fi
}

unwire_codex_hooks() {
  local settings="$1" dry_run="${2:-0}" out pat
  command -v jq >/dev/null 2>&1 || { echo "unwire-pretooluse-hooks: jq required" >&2; return 1; }
  pat=$(_unwire_codex_pat) && [ -n "$pat" ] || { echo "unwire-pretooluse-hooks: no hook-set list from wire-pretooluse-hooks.sh" >&2; return 1; }
  settings_link_refused "$settings" && return 1
  [ -s "$settings" ] || return 0
  # shellcheck disable=SC2016  # a jq program: $pat is a jq binding
  if ! out=$(jq --arg pat "$pat" '
    def ours: (.command // "") | test($pat);
    if any(.hooks.PreToolUse[]?.hooks[]?; ours) then
      .hooks.PreToolUse |= map(if any(.hooks[]?; ours) then .hooks |= map(select(ours | not)) | select((.hooks | length) > 0) else . end)
      | if (.hooks.PreToolUse | length) == 0 then del(.hooks.PreToolUse) else . end
    else empty end
  ' "$settings"); then
    echo "unwire-pretooluse-hooks: $settings could not be read as a hook list -- left unchanged" >&2
    return 1
  fi
  [ -n "$out" ] || return 0
  if [ "$dry_run" -eq 1 ]; then
    echo "DRY: remove himmel's Codex checks from $settings"
    return 0
  fi
  printf '%s\n' "$out" | atomic_settings_write "$settings" || return 1
  echo "  removed himmel's Codex checks -> $settings"
}

unwire_antigravity_hooks() {
  local settings="$1" dry_run="${2:-0}" out rule
  command -v jq >/dev/null 2>&1 || { echo "unwire-pretooluse-hooks: jq required" >&2; return 1; }
  settings_link_refused "$settings" && return 1
  [ -s "$settings" ] || return 0
  rule="$(_unwire_antigravity)" || { echo "unwire-pretooluse-hooks: no Antigravity entry from wire-pretooluse-hooks.sh" >&2; return 1; }
  # shellcheck disable=SC2016  # a jq program: $k and $spec are jq bindings
  if ! out=$(jq --arg k "$_UNWIRE_ANTIGRAVITY_KEY" --argjson spec "${rule##*$'\n'}" "${rule%$'\n'*}"' if (.[$k] | ours($spec)) then del(.[$k]) elif has($k) then (if .[$k] | tostring | contains("harnesses/antigravity-checks.sh") then "changed" else "other" end) else empty end' "$settings"); then
    echo "unwire-pretooluse-hooks: $settings could not be read as a hook list -- left unchanged" >&2
    return 1
  fi
  [ -n "$out" ] || return 0
  if [ "$out" = '"other"' ]; then
    echo "  left the entry $_UNWIRE_ANTIGRAVITY_KEY in $settings: it is not as the install wrote it. Remove it yourself if you do not want it."
    return 0
  fi
  if [ "$out" = '"changed"' ]; then
    echo "  left the entry $_UNWIRE_ANTIGRAVITY_KEY in $settings: it is not as the install wrote it, and it starts Himmel's checks. Without them Antigravity would refuse every call, so the uninstall stops here. Take the entry out yourself, then run the uninstall again." >&2
    return 1
  fi
  if [ "$dry_run" -eq 1 ]; then
    echo "DRY: remove himmel's Antigravity checks from $settings"
    return 0
  fi
  printf '%s\n' "$out" | atomic_settings_write "$settings" || return 1
  echo "  removed himmel's Antigravity checks -> $settings"
}

unwire_sessionstart_hook() {
  local settings="$1" dry_run="${2:-0}" pat="${3:-$_UNWIRE_SS_PAT}" base
  command -v jq >/dev/null 2>&1 || { echo "unwire-pretooluse-hooks: jq required" >&2; return 1; }
  settings_link_refused "$settings" && return 1
  if [ ! -f "$settings" ]; then
    [ "$dry_run" -eq 1 ] && echo "DRY: $settings absent -> no-op"
    return 0
  fi
  base=$(cat "$settings") || return 1 # read-sink-ok: the caller-named settings.json under the operator-selected target, rewritten in place
  if [ -z "$(printf '%s' "$base" | tr -d '[:space:]')" ]; then
    [ "$dry_run" -eq 1 ] && echo "DRY: $settings empty -> no-op"
    return 0
  fi
  if ! printf '%s' "$base" | jq -e . >/dev/null 2>&1; then
    echo "unwire-pretooluse-hooks: $settings is not valid JSON -- refusing to modify" >&2
    return 1
  fi
  if [ "$dry_run" -eq 1 ]; then
    echo "DRY: remove himmel SessionStart hooks from $settings"
    return 0
  fi
  if printf '%s' "$base" | jq --arg ss "$pat" '
    if (type == "object") and ((.hooks | type) == "object") and ((.hooks.SessionStart | type) == "array") then
      .hooks.SessionStart = (.hooks.SessionStart
        | map(.hooks = ((.hooks // []) | map(select((.command // "") | test($ss) | not))))
        | map(select((.hooks | length) > 0)))
      | if (.hooks.SessionStart | length) == 0 then del(.hooks.SessionStart) else . end
    else . end
  ' | atomic_settings_write "$settings"; then
    echo "  removed himmel SessionStart hook (if present) -> $settings"
  else
    echo "unwire-pretooluse-hooks: could not rewrite $settings -- left unchanged" >&2
    return 1
  fi
}

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  if [ "${1:-}" = "--sessionend" ]; then
    [ "$#" -ge 2 ] || { echo "usage: unwire-pretooluse-hooks.sh --sessionend <settings> [<dry_run>]" >&2; exit 2; }
    unwire_sessionend_hook "$2" "${3:-0}"
    exit $?
  fi
  if [ "${1:-}" = "--codex" ]; then
    [ "$#" -ge 2 ] || { echo "usage: unwire-pretooluse-hooks.sh --codex <hooks.json> [<dry_run>]" >&2; exit 2; }
    unwire_codex_hooks "$2" "${3:-0}"
    exit $?
  fi
  if [ "${1:-}" = "--notes" ]; then
    [ "$#" -ge 2 ] || { echo "usage: unwire-pretooluse-hooks.sh --notes <settings> [<dry_run>]" >&2; exit 2; }
    unwire_sessionstart_hook "$2" "${3:-0}" "$_UNWIRE_NOTES_PAT"
    exit $?
  fi
  if [ "${1:-}" = "--antigravity" ]; then
    [ "$#" -ge 2 ] || { echo "usage: unwire-pretooluse-hooks.sh --antigravity <hooks.json> [<dry_run>]" >&2; exit 2; }
    unwire_antigravity_hooks "$2" "${3:-0}"
    exit $?
  fi
  if [ "${1:-}" = "--sessionstart" ]; then
    [ "$#" -ge 2 ] || { echo "usage: unwire-pretooluse-hooks.sh --sessionstart <settings> [<dry_run>]" >&2; exit 2; }
    unwire_sessionstart_hook "$2" "${3:-0}"
    exit $?
  fi
  _settings=""; _scope=""; _target=""; _dry=0; _chain=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --chain)   _chain=--chain; shift ;;
      --scope)   _scope="$2"; shift 2 ;;
      --target)  _target="$2"; shift 2 ;;
      --dry-run) _dry=1; shift ;;
      -h|--help) echo "usage: unwire-pretooluse-hooks.sh <settings> [<dry_run>] [--chain] | --scope project --target <repo> [--dry-run] [--chain]" >&2; exit 0 ;;
      *)         if [ -z "$_settings" ]; then _settings="$1"; else _dry="$1"; fi; shift ;;
    esac
  done
  if [ "$_scope" = "project" ]; then
    [ -n "$_target" ] || { echo "unwire-pretooluse-hooks: --scope project requires --target <repo>" >&2; exit 2; }
    _settings="$_target/.claude/settings.json"
  fi
  [ -n "$_settings" ] || { echo "usage: unwire-pretooluse-hooks.sh <settings> [<dry_run>] [--chain] | --scope project --target <repo> [--dry-run] [--chain]" >&2; exit 2; }
  unwire_pretooluse_hooks "$_settings" "$_dry" "$_chain"
fi
