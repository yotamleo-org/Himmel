#!/usr/bin/env bash
# scripts/lib/initiative-workers.sh — pure worker resolver.
_IL_VOCAB="plan execute prcheck pr ticket merge public handover"
_IL_INTERACTIVE_ALL="prcheck pr ticket handover"
_IL_AFK_ALL="execute prcheck pr ticket merge handover"

_il_norm() { printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]'; }

_il_truthy() {
  case "$(_il_norm "${1:-}")" in
    ''|0|false|off|no) return 1;;
    *) return 0;;
  esac
}

_il_filter() {
  local wanted="$1" out="" t
  for t in $_IL_VOCAB; do
    case "$wanted" in *",$t,"*) out="${out:+$out }$t";; esac
  done
  printf '%s' "$out"
}

resolve_workers() {
  local init_val="${1:-}" afk_val="${2:-}" selector="${3:-}"
  local base all_set norm
  if _il_truthy "$selector"; then
    base="$afk_val"; all_set="$_IL_AFK_ALL"
  else
    base="$init_val"; all_set="$_IL_INTERACTIVE_ALL"
  fi
  norm="$(_il_norm "$base")"
  case "$norm" in
    ''|0|false|off|no) return 0;;
    1|true|on|yes|all) printf '%s' "$all_set"; return 0;;
  esac
  _il_filter ",$norm,"
}

il_afk_active() {
  case "${HIMMEL_AFK:-}" in
    ''|0|[Ff][Aa][Ll][Ss][Ee]|[Nn][Oo]|[Oo][Ff][Ff]) return 1 ;;
  esac
  return 0
}

resolve_workers_env() {
  local sel=""
  if il_afk_active; then sel=1; fi
  resolve_workers "${HIMMEL_INITIATIVE:-}" "${HIMMEL_INITIATIVE_AFK:-}" "$sel"
}
