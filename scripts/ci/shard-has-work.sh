#!/usr/bin/env bash
# scripts/ci/shard-has-work.sh — does shell-unit shard <i/n> have
# any suite to run under the current selection env?
# Platform guard: bash 3.2+; Linux CI is the only caller.
set -uo pipefail
case "${1:-}" in
-h|--help)
  cat <<'EOF'
shard-has-work.sh: does shell-unit shard <i/n> have any suite to run under the current SUITE_* variables?
Usage: shard-has-work.sh <i/n> [<scan root>] [-- <runner args>]    (root defaults .)
Prints has_work=true|false; anything it cannot read prints true.
Exit: 0 answer printed, 2 usage.
EOF
  exit 0 ;;
esac

shard="${1:-}"
[ -n "$shard" ] || { echo "usage: shard-has-work.sh <i/n> [<root>] [-- <runner args>]" >&2; exit 2; }
shift
root=.
if [ "$#" -gt 0 ] && [ "$1" != "--" ]; then root="$1"; shift; fi
[ "${1:-}" = "--" ] && shift
here="$(cd "$(dirname "$0")" && pwd)"

if ! out=$(bash "$here/run-shell-tests.sh" --list --shard "$shard" "$@" "$root" 2>&1); then
  echo "shard-has-work: --list failed, assuming work" >&2
  echo "has_work=true"
  exit 0
fi
case "$out" in
  *"== Summary =="*) ;;
  *) echo "shard-has-work: no summary footer, assuming work" >&2; echo "has_work=true"; exit 0 ;;
esac
nl='
'
run_marker='[RUN ]'
case "$nl$out" in
  *"${nl}${run_marker}"*) echo "has_work=true" ;;
  *) echo "has_work=false" ;;
esac
