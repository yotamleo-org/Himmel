#!/usr/bin/env bash
# statechart-renderer.sh — sourced: read-only, network-free check that the pinned Pele statechart renderer is installed under site/node_modules.
# statechart_pele_state <site-dir> sets PELE_STATE (ok|missing|mismatch|unpinned), PELE_PINNED and PELE_INSTALLED.

# shellcheck disable=SC2034  # the PELE_* results are read by the sourcing script
statechart_pele_state() {
  local site="$1" pj entry
  PELE_STATE="" PELE_PINNED="" PELE_INSTALLED=""
  PELE_PINNED="$(sed -n 's/^[[:space:]]*"pele":[[:space:]]*"\([^"]*\)".*/\1/p' "$site/package.json" 2>/dev/null | head -1)"
  if [ -z "$PELE_PINNED" ]; then PELE_STATE=unpinned; return 1; fi
  pj="$site/node_modules/pele/package.json"
  if [ ! -f "$pj" ]; then PELE_STATE=missing; return 1; fi
  PELE_INSTALLED="$(sed -n 's/^[[:space:]]*"version":[[:space:]]*"\([^"]*\)".*/\1/p' "$pj" 2>/dev/null | head -1)"
  if [ "$PELE_INSTALLED" != "$PELE_PINNED" ]; then PELE_STATE=mismatch; return 1; fi
  entry="$site/node_modules/pele/dist/pele.js"
  if [ ! -f "$entry" ] || [ ! -r "$entry" ] || [ ! -s "$entry" ]; then PELE_STATE=missing; return 1; fi
  PELE_STATE=ok
}
