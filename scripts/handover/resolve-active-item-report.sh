#!/usr/bin/env bash
# scripts/handover/resolve-active-item-report.sh — best-effort wrapper around resolve-active-item.sh for /pr-check steps 4.6 and 4.7.
# Exit: 0 best-effort run (prints item dir or skip line to stdout, error to stderr); 2 help.
set -uo pipefail

case "${1:-}" in
  -h|--help)
    cat <<'EOF'
resolve-active-item-report.sh — best-effort wrapper around resolve-active-item.sh for /pr-check steps 4.6 and 4.7.

Usage:
  resolve-active-item-report.sh [--branch <name>]
  resolve-active-item-report.sh -h | --help

Options:
  --branch <name>  Branch name passed to resolve-active-item.sh (default: empty,
                   so resolve-active-item.sh uses the current repository branch).
  -h, --help       Show this help and exit 2 (nonzero so callers capturing
                   stdout never treat help text as a resolved item directory).

Behavior:
  Runs resolve-active-item.sh and never blocks the gate: prints the matched
  item directory on stdout (when inner rc is 0), prints a skip notice on stdout
  (when inner rc is 3), or prints an error line on stderr (on any other inner
  rc). Unknown arguments warn on stderr and are ignored.

Exit codes:
  0  Best-effort run completed.
  2  Help printed (-h / --help).
EOF
    exit 2 ;;
esac

HERE="$(cd "$(dirname "$0")" && pwd)"
branch=""
while [ $# -gt 0 ]; do case "$1" in
  --branch) branch="${2-}"; if [ $# -gt 1 ]; then shift 2; else shift; fi;;
  *) echo "resolve-active-item-report.sh: unknown arg $1 — ignoring, best-effort" >&2; shift;;
esac; done

item_rc=0
item_dir=$(bash "$HERE/resolve-active-item.sh" --branch "$branch") || item_rc=$?
if [ "$item_rc" -eq 0 ]; then
  printf '%s\n' "$item_dir"
elif [ "$item_rc" -eq 3 ]; then
  echo "4.6/4.7: no active handover item for $branch — handover bridges SKIPPED (not a failure)"
else
  echo "4.6/4.7: resolve-active-item.sh errored (rc=$item_rc) — handover bridges skipped, best-effort" >&2
fi
exit 0
