#!/usr/bin/env bash
# kill-tree.sh. Sourceable process-tree killer, split out of
# claude-headless.sh's inline `kill_tree` so it is independently testable
# (claude-headless.sh itself is not sourceable — it validates argv and exits

KILL_TREE_MAX_DEPTH="${KILL_TREE_MAX_DEPTH:-32}"

_kill_tree_visited=""

_kill_tree_validate_uint() {
  local name="$1" value="$2" ceiling="$3" fallback="$4" minimum="$5" stripped
  case "$value" in
    ''|*[!0-9]*)
      echo "kill-tree.sh: invalid $name '$value', falling back to $fallback" >&2
      printf '%s' "$fallback"
      return
      ;;
  esac
  stripped="${value#"${value%%[!0]*}"}"
  [ -n "$stripped" ] || stripped=0
  if [ "${#stripped}" -gt "${#ceiling}" ] || { [ "${#stripped}" -eq "${#ceiling}" ] && [ "$stripped" -gt "$ceiling" ]; }; then
    echo "kill-tree.sh: invalid $name '$value' (exceeds $ceiling), falling back to $fallback" >&2
    printf '%s' "$fallback"
    return
  fi
  if [ "$stripped" -lt "$minimum" ]; then
    echo "kill-tree.sh: invalid $name '$value' (below $minimum), falling back to $fallback" >&2
    printf '%s' "$fallback"
    return
  fi
  printf '%s' "$value"
}

_kill_tree_seen() {
  case " $_kill_tree_visited " in
    *" $1 "*) return 0 ;;
    *) return 1 ;;
  esac
}

_kill_tree_frozen=""
_kill_tree_reversed=""

_kill_tree_freeze() {
  local pid="$1" depth="$2" snapshot="$3"
  local cpid ppid
  case " $_kill_tree_frozen " in
    *" $pid "*) ;;
    *)
      if [ "$pid" != "$$" ]; then
        kill -STOP "$pid" 2>/dev/null || true
        _kill_tree_frozen="$_kill_tree_frozen $pid"
      fi
      ;;
  esac
  if [ "$depth" -lt "$KILL_TREE_MAX_DEPTH" ]; then
    while IFS=' ' read -r cpid ppid; do
      [ -n "$cpid" ] || continue
      [ "$ppid" = "$pid" ] || continue
      _kill_tree_seen "$cpid" && continue
      _kill_tree_visited="$_kill_tree_visited $cpid"
      _kill_tree_freeze "$cpid" "$((depth + 1))" "$snapshot"
    done <<< "$snapshot"
  fi
}

kill_tree() {
  local root="$1" snapshot sweep ps_status pid limit fixed before
  local IFS=$' \t\n'
  case "$root" in
    ''|*[!0-9]*) return 0 ;;
  esac
  [ "$root" -gt 1 ] || return 0

  KILL_TREE_MAX_DEPTH="$(_kill_tree_validate_uint "KILL_TREE_MAX_DEPTH" "$KILL_TREE_MAX_DEPTH" 4096 32 0)"
  limit=16 fixed=0
  if [ -n "${KILL_TREE_SWEEPS:-}" ]; then
    limit="$(_kill_tree_validate_uint "KILL_TREE_SWEEPS" "$KILL_TREE_SWEEPS" 16 2 1)"
    fixed=1
  fi

  _kill_tree_frozen=""
  sweep=0
  while [ "$sweep" -lt "$limit" ]; do
    before="$_kill_tree_frozen"
    snapshot="$(ps -eo pid=,ppid= 2>/dev/null)"
    ps_status=$?
    if [ "$ps_status" -ne 0 ] || [ -z "$snapshot" ]; then
      echo "kill-tree.sh: ps snapshot failed for root pid $root, descendants may survive" >&2
    fi
    _kill_tree_visited="$root"
    _kill_tree_freeze "$root" 0 "$snapshot"
    sweep=$((sweep + 1))
    [ "$fixed" = 1 ] || [ "$sweep" -lt 2 ] || [ "$_kill_tree_frozen" != "$before" ] || break
  done

  for pid in $_kill_tree_frozen; do
    _kill_tree_reversed="$pid $_kill_tree_reversed"
  done
  for pid in $_kill_tree_reversed; do
    kill -TERM "$pid" 2>/dev/null || true
  done
  for pid in $_kill_tree_reversed; do
    kill -CONT "$pid" 2>/dev/null || true
  done
  _kill_tree_reversed=""
  return 0
}
