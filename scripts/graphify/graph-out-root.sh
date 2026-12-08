#!/usr/bin/env bash
# graph-out-root.sh — sourced resolver for where a corpus's promoted graphify-out/ lives (luna's sits out of the vault so Obsidian does not watch it).
# Usage: . graph-out-root.sh; out_root="$(graphify_out_root_for luna)"
# Empty stdout (himmel's own corpus stays in-corpus) means no override: omit --out-root from refresh-graph-map.sh.
graphify_out_root_for() {
  case "$1" in
    luna) printf '%s' "${GRAPHIFY_LUNA_OUT_ROOT:-$HOME/.local/share/himmel/graphify/luna}" ;;
    *) printf '' ;;
  esac
}
