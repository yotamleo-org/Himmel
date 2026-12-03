#!/usr/bin/env bash
# kill-tree.sh. Sourceable process-tree killer, split out of
# claude-headless.sh's inline `kill_tree` so it is independently testable
# (claude-headless.sh itself is not sourceable — it validates argv and exits
# on failure at parse time).
#
# The original inline version forked a FRESH `ps -eo pid=,ppid=` at every
# recursion level, each fork sitting inside its own `| while` pipeline
# subshell, with no visited set and no depth bound. Under a busy process
# table (the exact conditions of the 2026-09-04 incidents this ticket
# tracks) that meant dozens of `ps` forks per kill plus unbounded recursion
# on any cyclic/racing ppid entry — and is what produced the bash SIGSEGV
# observed both times.
#
# A SINGLE snapshot fixes the fork-storm and the
# cycle/depth hazards, but narrows correctness — a process forked after the
# snapshot but before its parent is signalled is invisible to that one
# snapshot and survives. So this walks in bounded SWEEPS: each sweep takes
# ONE fresh `ps -eo pid=,ppid=` snapshot and walks the tree from the root
# again, via a here-string (never a `|` pipeline — a pipeline puts the walk
# in a subshell, which would silently drop the visited set the moment the
# loop exits). The cycle-guard visited set is reset at the START of every
# sweep, not shared across sweeps: sweep 2 must be free to re-descend
# through pids sweep 1 already walked, so it can reach a newly-forked
# grandchild visible only in sweep 2's snapshot. Re-signalling an
# already-dead pid is a harmless `kill -TERM ... || true` no-op, so no
# separate "already signalled" set is needed. Total `ps` forks per
# kill_tree() call is therefore at most 16, or exactly the validated count of a
# nonempty KILL_TREE_SWEEPS; otherwise 2 to 16, until a sweep adds no pid.
#
#
# Bash 3.2 safe: no associative arrays, visited-set membership is a plain
# space-delimited string tested with a `case` glob.
#
# Depth 0 is the root itself; KILL_TREE_MAX_DEPTH=2 kills the root plus its
# first two generations and leaves deeper descendants alone, in EVERY
# sweep. Default 32 is a backstop against a cyclic/corrupt table, not a
# real-world ceiling.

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
