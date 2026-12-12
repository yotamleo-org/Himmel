#!/usr/bin/env bash
# workers.sh — TRANSPORT ONLY. Locates the himmel checkout and re-execs the
# single-source worker resolver (scripts/lib/initiative-workers.sh).
set -u

_find_repo() {
  local cand
  if [ -n "${HIMMEL_REPO:-}" ] && [ -f "${HIMMEL_REPO}/scripts/lib/initiative-workers.sh" ]; then
    printf '%s' "$HIMMEL_REPO"; return 0
  fi
  cand="$(git rev-parse --show-toplevel 2>/dev/null || true)"
  if [ -n "$cand" ] && [ -f "$cand/scripts/lib/initiative-workers.sh" ]; then
    printf '%s' "$cand"; return 0
  fi
  cand="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel 2>/dev/null || true)"
  if [ -n "$cand" ] && [ -f "$cand/scripts/lib/initiative-workers.sh" ]; then
    printf '%s' "$cand"; return 0
  fi
  cand="$HOME/Documents/github/himmel"
  if [ -f "$cand/scripts/lib/initiative-workers.sh" ]; then
    printf '%s' "$cand"; return 0
  fi
  return 1
}

repo="$(_find_repo)" || { printf ''; exit 0; }
# shellcheck source=/dev/null
. "$repo/scripts/lib/initiative-workers.sh"
resolve_workers_env
