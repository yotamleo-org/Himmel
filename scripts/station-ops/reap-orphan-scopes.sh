#!/usr/bin/env bash
# usage: reap-orphan-scopes.sh [--dry-run]
# Stops himmel-batch-suite-* user scopes whose launcher and parent are both gone.
# A cancelled worker leaves its cgroup-run.sh scope under `systemd --user`, still holding RAM and a suite slot.
set -uo pipefail

dry=0
case "${1:-}" in
  '') ;;
  --dry-run) dry=1 ;;
  *) echo "usage: reap-orphan-scopes.sh [--dry-run]" >&2; exit 2 ;;
esac

sc="${REAP_SCOPES_SYSTEMCTL:-}"
if [ -z "$sc" ]; then
  [ "$(uname -s)" = Linux ] || exit 0
  sc="$(command -v systemctl)" || exit 0
  "$sc" --user --version >/dev/null 2>&1 || exit 0
fi
[ -x "$sc" ] || exit 0

state="${REAP_SCOPES_STATE_DIR:-${HIMMEL_STATE_DIR:-${HOME:-}/.himmel/state}}"
meta_dir="$state/cgroup-scopes"
proc_dir="${REAP_SCOPES_PROC_DIR:-}"

alive() {
  case "$1" in ''|*[!0-9]*) return 1 ;; esac
  [ "$1" -gt 1 ] || return 1
  if [ -n "$proc_dir" ]; then [ -d "$proc_dir/$1" ]; return $?; fi
  kill -0 "$1" 2>/dev/null || ps -p "$1" >/dev/null 2>&1
}

meta_get() {
  local line
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in "$2="*) printf '%s' "${line#"$2="}"; return 0 ;; esac
  done < "$1"
  return 1
}

verdict() {
  local unit="$1" meta="$meta_dir/$1.meta" lp pp pid
  if [ -f "$meta" ]; then
    lp="$(meta_get "$meta" launcher_pid)" || lp=""
    pp="$(meta_get "$meta" parent_pid)" || pp=""
    case "$lp" in ''|*[!0-9]*) return 1 ;; esac
    alive "$lp" && return 1
    alive "$pp" && return 1
    printf 'launcher %s and parent %s are gone' "$lp" "${pp:-?}"
    return 0
  fi
  pid="${unit#himmel-batch-suite-}"
  pid="${pid%%-*}"
  case "$pid" in ''|*[!0-9]*) return 1 ;; esac
  alive "$pid" && return 1
  printf 'no meta and scope pid %s is gone' "$pid"
}

units="$("$sc" --user list-units 'himmel-batch-suite-*' --no-pager --no-legend --full 2>/dev/null)" || exit 0
log="$meta_dir/reaped.jsonl"
active=" "
n=0
while IFS= read -r line; do
  # shellcheck disable=SC2086  # splitting the list-units row into fields is the point
  set -- $line
  [ "${1:-}" = "●" ] && shift
  u="${1:-}"
  case "$u" in himmel-batch-suite-*.scope|himmel-batch-suite-*.service) ;; *) continue ;; esac
  active="$active$u "
  why="$(verdict "$u")" || continue
  if [ "$dry" = 1 ]; then
    printf 'reap-orphan-scopes: would stop %s (%s)\n' "$u" "$why"
  else
    "$sc" --user stop "$u" >/dev/null 2>&1 || { printf 'reap-orphan-scopes: could not stop %s\n' "$u" >&2; continue; }
    rm -f "$meta_dir/$u.meta"
    mkdir -p "$meta_dir" 2>/dev/null && printf '{"ts":"%s","kind":"orphan-scope-reaped","unit":"%s","why":"%s"}\n' \
      "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$u" "$why" >> "$log" 2>/dev/null
    printf 'reap-orphan-scopes: stopped %s (%s)\n' "$u" "$why"
  fi
  n=$((n + 1))
done <<< "$units"

if [ "$dry" = 0 ] && [ -d "$meta_dir" ]; then
  for m in "$meta_dir"/himmel-batch-suite-*.meta; do
    [ -e "$m" ] || continue
    u="${m##*/}"; u="${u%.meta}"
    case "$active" in *" $u "*) continue ;; esac
    lp="$(meta_get "$m" launcher_pid)" || lp=""
    pp="$(meta_get "$m" parent_pid)" || pp=""
    alive "$lp" || alive "$pp" || rm -f "$m"
  done
fi
if [ "$dry" = 1 ]; then verb=found; else verb=reaped; fi
printf 'reap-orphan-scopes: %s %d orphan scope(s)\n' "$verb" "$n"
exit 0
