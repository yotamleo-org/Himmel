#!/usr/bin/env bash
# Promise: a project copy of the himmel-update command beside the plugin copy, or a missing plugin copy, goes unnoticed.
set -uo pipefail

ROOT="${1:-$(CDPATH='' cd "$(dirname "$0")/.." && pwd)}"
PLUGIN_DIR="marketplace/plugins/himmel-ops"

pass=0
fail=0
ok() { pass=$((pass + 1)); echo "  PASS: $1"; }
bad() { fail=$((fail + 1)); echo "  FAIL: $1"; }

for n in himmel-update himmel-update-all; do
  if [ -f "$ROOT/$PLUGIN_DIR/commands/$n.md" ]; then ok "the plugin ships commands/$n.md"
  else bad "the plugin copy $PLUGIN_DIR/commands/$n.md is missing"; fi
done

for rel in .claude/commands .claude/skills .agents/skills .codex/skills .agents/commands; do
  [ -d "$ROOT/$rel" ] || continue
  strays=""
  for p in "$ROOT/$rel"/himmel-update*; do
    [ -e "$p" ] && strays="$strays ${p#"$ROOT"/}"
  done
  if [ -n "$strays" ]; then
    bad "a project mirror of the himmel-update command exists:$strays"
    for s in $strays; do
      if [ -f "$ROOT/$s" ] && [ -f "$ROOT/$PLUGIN_DIR/commands/$(basename "$s")" ] \
        && ! cmp -s "$ROOT/$s" "$ROOT/$PLUGIN_DIR/commands/$(basename "$s")"; then
        echo "        $s has drifted from the plugin copy"
      fi
    done
  else
    ok "$rel holds no himmel-update copy"
  fi
done

echo "passed $pass, failed $fail"
[ "$fail" -eq 0 ]
