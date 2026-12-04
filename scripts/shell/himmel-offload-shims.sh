#!/usr/bin/env bash
# shellcheck shell=bash

__himmel_root=
__himmel_shim_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" 2>/dev/null && pwd -P)

if [ -n "${HIMMEL_ROOT:-}" ] && [ -f "$HIMMEL_ROOT/scripts/claude-codex" ]; then
  __himmel_root="$HIMMEL_ROOT"
else
  __himmel_candidate=$(cd -- "$__himmel_shim_dir/../.." 2>/dev/null && pwd -P)
  if [ -f "$__himmel_candidate/scripts/claude-codex" ]; then
    __himmel_root="$__himmel_candidate"
  fi
fi

if [ -n "$__himmel_root" ] && [ -f "$__himmel_root/scripts/claude-codex" ]; then
  cc-codex() { bash "$__himmel_root/scripts/claude-codex" "$@"; }
fi

himmel_offload_shims_install() {
  local shim_path bashrc esc_path source_line
  shim_path="$__himmel_shim_dir/$(basename -- "${BASH_SOURCE[0]}")"
  bashrc="${HOME:?HOME is required}/.bashrc"
  esc_path=${shim_path//\'/\'\\\'\'}
  source_line="[ -f '$esc_path' ] && . '$esc_path'"
  if [ ! -f "$bashrc" ] || ! tr -d '\r' < "$bashrc" | grep -Fqx "$source_line"; then
    printf '\n%s\n' "$source_line" >> "$bashrc"
  fi
}

if [ "${BASH_SOURCE[0]:-}" = "${0:-}" ]; then
  case "${1:-}" in
    install) himmel_offload_shims_install ;;
    *) echo "Usage: bash scripts/shell/himmel-offload-shims.sh install" >&2; exit 2 ;;
  esac
fi
