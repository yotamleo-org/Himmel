#!/usr/bin/env bash
# lane-classify — positive cheap-lane provenance classifier (WS7,
# spec D1.1). A branch is a cheap lane IFF it carries a POSITIVE marker:
#   codex/* → cheap-codex (hermes-Codex convention, adopted in harness-compat.md)
# Everything else → claude. Absence is never cheap-lane: an unmarked branch is
# indistinguishable from ordinary Claude work, so it takes the Claude chain
# (D1.1). lane_classify_record <branch> [<lane>...] adds the launch record's
# corroboration: cheap-codex also when any lane given is claudex, codex or codex-t3*
# (the lane= values of the role=worker launch lines naming the branch, which
# ready-check item 22 reads); else antigravity for an antigravity-t3* lane; else claude.
# Both functions are pure (no I/O). A known-Codex PR with neither marker is
# flagged cheap by the operator/validating session as its lane verdict.
# bash 3.2-safe.
set -euo pipefail

lane_classify() {
  case "$1" in
    codex/*) printf 'cheap-codex\n' ;;
    *)       printf 'claude\n' ;;
  esac
}

lane_classify_record() {
  local b="$1" l cls=claude
  shift
  if [ "$(lane_classify "$b")" = cheap-codex ]; then printf 'cheap-codex\n'; return 0; fi
  for l in "$@"; do
    case "$l" in
      claudex|codex|codex-t3|codex-t3-*) printf 'cheap-codex\n'; return 0 ;;
      antigravity-t3|antigravity-t3-*) cls=antigravity ;;
    esac
  done
  printf '%s\n' "$cls"
}

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  [ $# -eq 1 ] || { echo "usage: lane-classify.sh <branch>" >&2; exit 1; }
  lane_classify "$1"
fi
