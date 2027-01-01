#!/usr/bin/env bash
# Codex project hooks export the checkout root and pass the checks of a chain to the adapter.
case "$0" in
  -*|*$'\n'*) HOOK_DIR="$(dirname "$0")" ;;
  */*) HOOK_DIR=${0%/*}; HOOK_DIR=${HOOK_DIR:-/} ;;
  *) HOOK_DIR=. ;;
esac
if [[ $HOOK_DIR == /*/.codex && $HOOK_DIR != *//* && $HOOK_DIR != */./* &&
      $HOOK_DIR != */../* && $HOOK_DIR != *$'\n'* && ! -o physical ]]; then
  CLAUDE_PROJECT_DIR=${HOOK_DIR%/*}
else
  HOOK_DIR="$(cd "$HOOK_DIR" && pwd)"
  CLAUDE_PROJECT_DIR="$(cd "$HOOK_DIR/.." && pwd)"
fi
export CLAUDE_PROJECT_DIR
HIMMEL_CODEX_HOOK_LIFECYCLE=""
export HIMMEL_CODEX_HOOK_LIFECYCLE
HIMMEL_CODEX_HOOK_EVENT=""
export HIMMEL_CODEX_HOOK_EVENT
while :; do
  case "${1:-}" in
    --lifecycle) HIMMEL_CODEX_HOOK_LIFECYCLE=1; shift ;;
    --permission-request) HIMMEL_CODEX_HOOK_EVENT=PermissionRequest; shift ;;
    --sandbox|--no-sandbox) shift ;;
    *) break ;;
  esac
done
hook=${1:-}
case "$hook" in
  chain:*)
    list="$CLAUDE_PROJECT_DIR/.codex/hook-chains.conf"
    why="cannot read .codex/hook-chains.conf"
    if [ -f "$list" ] && [ -r "$list" ]; then
      why="not in .codex/hook-chains.conf"
      while read -r chain checks || [ -n "$chain" ]; do
        [ "$chain" = "${hook#chain:}:" ] || continue
        why="no checks in .codex/hook-chains.conf"
        [ -z "$checks" ] || { why=""; hook=${checks// /+}; }
        break
      done < "$list"
    fi
    # The adapter refuses this text as a malformed name, in the form the event needs.
    [ -z "$why" ] || hook="$hook ($why)" ;;
esac
exec bash "$CLAUDE_PROJECT_DIR/.codex/codex-hook-adapter.sh" "$hook"
