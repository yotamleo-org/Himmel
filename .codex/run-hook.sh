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
      members=""
      while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in "${hook#chain:}:"*) checks=${line#"${hook#chain:}:"} ;; *) continue ;; esac
        if [ -n "$members" ]; then why="twice in .codex/hook-chains.conf"; break; fi
        case "$checks" in
          '') why="no checks in .codex/hook-chains.conf"; break ;;
          *[!A-Za-z0-9_.\ -]*|*'  '*|*' '|[!\ ]*) why="its line in .codex/hook-chains.conf is not a list of file names"; break ;;
        esac
        why=""
        checks=${checks# }
        members=${checks// /+}
      done < "$list"
    fi
    if [ -n "$why" ]; then hook="$hook ($why)"; else hook=$members; fi ;;
esac
exec bash "$CLAUDE_PROJECT_DIR/.codex/codex-hook-adapter.sh" "$hook"
