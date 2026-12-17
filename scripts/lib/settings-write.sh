#!/usr/bin/env bash
# settings-write.sh -- the one atomic writer for the settings files the installer rewrites. Source it, then: jq ... | atomic_settings_write <target>

settings_write_lib_dir="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || return 1
# shellcheck source=prim.sh
. "$settings_write_lib_dir/prim.sh" || return 1

_settings_write_mode() {
  local m
  m=$(stat -L -c %a "$1" 2>/dev/null) || m=$(stat -L -f %Lp "$1" 2>/dev/null) || return 1  # gnu-ok: BSD stat -f paired on the same line
  printf '%s' "$m"
}

atomic_settings_write() {
  local target="${1:-}" content mode=""
  [ -n "$target" ] || return 2
  if [ -L "$target" ]; then
    echo "atomic-settings-write: $target is a symlink -- refusing to write through or replace it" >&2
    return 1
  fi
  content="$(cat)" || return 1
  if ! printf '%s' "$content" | jq -e . >/dev/null 2>&1; then
    echo "atomic-settings-write: refusing empty or invalid JSON for $target" >&2
    return 1
  fi
  if [ -e "$target" ]; then mode="$(_settings_write_mode "$target")" || mode=""; fi
  [ -n "$mode" ] || mode="$(printf '%03o' "$((0666 & ~$(umask)))")"
  printf '%s\n' "$content" | atomic_write "$target" || return 1
  chmod "$mode" "$target" || {
    echo "atomic-settings-write: $target was written but its mode could not be set to $mode" >&2
    return 1
  }
}
