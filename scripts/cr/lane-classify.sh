#!/usr/bin/env bash
# lane-classify — positive cheap-lane provenance classifier (WS7,
# spec D1.1).
set -euo pipefail

lane_classify() {
  case "$1" in
    codex/*) printf 'cheap-codex\n' ;;
    *)       printf 'claude\n' ;;
  esac
}

lane_classify_record() {
  local b="$1" l
  shift
  if [ "$(lane_classify "$b")" = cheap-codex ]; then printf 'cheap-codex\n'; return 0; fi
  for l in "$@"; do
    case "$l" in claudex|codex) printf 'cheap-codex\n'; return 0 ;; esac
  done
  printf 'claude\n'
}

if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  [ $# -eq 1 ] || { echo "usage: lane-classify.sh <branch>" >&2; exit 1; }
  lane_classify "$1"
fi
