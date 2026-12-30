#!/usr/bin/env bash
# settings-write.sh -- the one atomic writer for the settings files the installer rewrites. Source it, then: jq ... | atomic_settings_write <target>

_settings_write_mode() {
  local m
  m=$(stat -L -c %a "$1" 2>/dev/null) || m=$(stat -L -f %Lp "$1" 2>/dev/null) || return 1  # gnu-ok: BSD stat -f paired on the same line
  printf '%s' "$m"
}

settings_link_refused() {
  local link="$1" target
  [ -L "$link" ] || return 1
  target="$(readlink "$link")"
  case "$target" in /*) ;; *) target="$(dirname "$link")/$target" ;; esac
  echo "settings-write: $link is a link to $target and was not changed. Run this step against $target instead, or turn the link into a file and run it again." >&2
}

atomic_settings_write() {
  local tmp
  tmp="$(atomic_settings_stage "${1:-}")" || return
  atomic_settings_commit "$tmp" "$1"
}

# The second half of atomic_settings_stage: renames the staged file <1> onto <2>.
atomic_settings_commit() {
  # prim-ok: the staged file sits beside its target and already carries the mode, so the rename is atomic
  mv -f -- "$1" "$2" || { rm -f -- "$1"; echo "settings-write: $2 could not be written; the file is unchanged" >&2; return 1; }
}

# Writes and checks the new content beside <target> and prints the staged file's name.
atomic_settings_stage() {
  local target="${1:-}" content mode tmp
  [ -n "$target" ] || return 2
  settings_link_refused "$target" && return 1
  content="$(cat)" || return 1
  if ! printf '%s' "$content" | jq -es 'length == 1 and (.[0] | type == "object")' >/dev/null 2>&1; then
    echo "settings-write: no usable JSON was produced for $target; the file is unchanged" >&2
    return 1
  fi
  if [ -d "$target" ]; then
    echo "settings-write: $target is a folder; nothing was written" >&2
    return 1
  fi
  if [ -e "$target" ]; then
    if grep -q '[^[:space:]]' "$target" && ! jq -es 'length == 1' "$target" >/dev/null 2>&1; then
      echo "settings-write: $target is not one valid JSON value; the file is unchanged" >&2
      return 1
    fi
    mode="$(_settings_write_mode "$target")" || {
      echo "settings-write: the mode of $target cannot be read; the file is unchanged" >&2
      return 1
    }
  else
    mode="$(printf '%03o' "$((0666 & ~$(umask)))")"
  fi
  # prim-ok: the mode is set on the staged file before the rename, which atomic_write cannot do
  tmp="$(mktemp "$(dirname "$target")/.settings-write.XXXXXX")" || return 1
  if ! { { [ ! -e "$target" ] || { cp -p -- "$target" "$tmp" && chmod u+w "$tmp"; }; } && printf '%s\n' "$content" >|"$tmp" && chmod "$mode" "$tmp"; }; then
    rm -f -- "$tmp"
    echo "settings-write: $target could not be written; the file is unchanged" >&2
    return 1
  fi
  printf '%s' "$tmp"
}
