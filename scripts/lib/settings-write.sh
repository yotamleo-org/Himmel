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

atomic_settings_commit() {
  # prim-ok: the staged file sits beside its target and already carries the mode, so the rename is atomic
  mv -f -- "$1" "$2" || { rm -f -- "$1"; echo "settings-write: $2 could not be written; the file is unchanged" >&2; return 1; }
}

atomic_settings_stage() {
  local target="${1:-}" own="${2:-}" content mode tmp
  [ -n "$target" ] || return 2
  [ "$own" = replace ] || ! settings_link_refused "$target" || return 1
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
    if [ "$own" != replace ] && grep -q '[^[:space:]]' "$target" &&! jq -es 'length == 1' "$target" >/dev/null 2>&1; then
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
  if ! { { [ ! -f "$target" ] ||{ cp -p -- "$target" "$tmp" && chmod u+w "$tmp"; }; } && printf '%s\n' "$content" >|"$tmp" && chmod "$mode" "$tmp"; }; then
    rm -f -- "$tmp"
    echo "settings-write: $target could not be written; the file is unchanged" >&2
    return 1
  fi
  printf '%s' "$tmp"
}

_settings_history_state() {
  local base=""
  if [ -e "$1" ]; then base="$(cat "$1" 2>/dev/null)" || { echo bad; return; }; fi
  printf '%s' "$base" | jq -rs '
    if length == 0 then "absent"
    elif length > 1 or (.[0] | type) != "object" then "bad"
    elif .[0] | has("cleanupPeriodDays") then "set"
    else "absent" end' 2>/dev/null || echo bad
}

# The same lock file as settings-lock.mjs: <settings>.lock, created exclusively, holding the writer's pid.
# A lock left by a dead writer is named, not removed: between the look and the removal a live writer can take it.
_settings_lock() {
  local lock="$1.lock" tries=0 holder
  until (set -C; printf '%s\n' "$$" > "$lock") 2>/dev/null; do
    tries=$((tries + 1))
    if [ "$tries" -ge 50 ]; then
      holder="$(cat "$lock" 2>/dev/null)" || holder=""
      echo "settings-write: $lock is held${holder:+ by process $holder} or cannot be created; $1 is unchanged. If no such process runs, remove that file and run this step again." >&2
      return 1
    fi
    sleep 0.1
  done
}

settings_keep_history() {
  local file="$1" dry="${2:-0}" state rc=0
  command -v jq >/dev/null 2>&1 || { echo "settings-write: jq is missing, so the session history period was not set in $file" >&2; return 1; }
  state="$(_settings_history_state "$file")"
  if [ "$state" = absent ]; then
    ! settings_link_refused "$file" || return 1
    if [ "$dry" = 1 ]; then echo "DRY: would set cleanupPeriodDays to 180 in $file"; return 0; fi
    mkdir -p "$(dirname "$file")" && _settings_lock "$file" || return 1
    state="$(_settings_history_state "$file")"
    if [ "$state" = absent ]; then
      { [ ! -e "$file" ] || cat "$file"; } | jq -s '(.[0] // {}) | if has("cleanupPeriodDays") then . else . + {cleanupPeriodDays: 180} end' | atomic_settings_write "$file" || rc=1
    fi
    rm -f -- "$file.lock"
    [ "$rc" = 0 ] || return 1
  fi
  case "$state" in
    absent) echo "  session history: Claude Code keeps sessions for 180 days (cleanupPeriodDays in $file)" ;;
    set) echo "  session history: cleanupPeriodDays already stands in $file, left as it is" ;;
    *) echo "settings-write: $file cannot be read as one JSON object; the file is unchanged and the session history period was not set" >&2; return 1 ;;
  esac
}
