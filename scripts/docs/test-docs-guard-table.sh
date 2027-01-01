#!/usr/bin/env bash
# Promise: the settings page names only checks that a hook list starts, and the update page names every step --only takes.
# selector: tree-scan
# shellcheck disable=SC2016
# Usage: bash scripts/docs/test-docs-guard-table.sh [<repo-root>]
set -uo pipefail

ROOT="${1:-$(cd "$(dirname "$0")/../.." && pwd)}"
CONFIG="$ROOT/docs/configuration.md"
UPDATING="$ROOT/docs/setup/updating.md"
LISTS=(
  .claude/settings.json
  .codex/hooks.json
  .agents/hooks.json
  scripts/hooks/antigravity-hook-adapter.sh
  marketplace/plugins/himmel-ops/hooks/hooks.json
  marketplace/plugins/himmel-guard/hooks/hooks.json
  scripts/lib/wire-pretooluse-hooks.sh
)

fail=0
ok() { printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n       %s\n' "$1" "$2"; }

started=""
by_plugin=""
for list in "${LISTS[@]}"; do
  [ -f "$ROOT/$list" ] || { bad "read the hook lists" "no $list"; continue; }
  text="$(grep -vE '^[[:space:]]*#' "$ROOT/$list")"
  started="$started$text
"
  case "$list" in
    marketplace/*) by_plugin="$by_plugin$text
" ;;
  esac
done

not_in() {
  local text="$1" name out=""
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    grep -qE "(^|[^a-z0-9-])$name([^a-z0-9-]|$)" <<<"$text" || out="$out $name"
  done
  printf '%s' "$out"
}

cells="$(sed -n '/^### 3\.2 /,/^### Workflow-guard switches/p' "$CONFIG" | sed -n 's/^\(| `[^|]*\)|.*/\1/p')"
names="$(grep -oE '`[a-z][a-z0-9-]+`' <<<"$cells" | tr -d '`')"
count="$(grep -c . <<<"$names")"
if [ "$count" -ge 10 ]; then ok "the guard table has $count names"; else bad "the guard table has names" "found $count"; fi

idle="$(not_in "$started" <<<"$names")"
if [ -z "$idle" ]; then ok "a hook list starts every check in the table"; else bad "a hook list starts every check in the table" "nothing starts:$idle"; fi

idle="$(grep -F '*(plugin)*' <<<"$cells" | sed 's/^| `\([^`]*\)`.*/\1/' | not_in "$by_plugin")"
if [ -z "$idle" ]; then ok "a plugin starts every check marked (plugin)"; else bad "a plugin starts every check marked (plugin)" "no plugin starts:$idle"; fi

items="$(sed -n 's/^UPD_ITEMS="\(.*\)"$/\1/p' "$ROOT/scripts/himmel-update.sh" | tr ' ' '\n' | sort)"
page="$(sed -n '/^`--only <item>` re-runs/,/) without/p' "$UPDATING" | sed 's/^`--only <item>`//; s/) without.*//' | grep -oE '`[a-z][a-z0-9_-]+`' | tr -d '`' | sort)"
if [ -n "$items" ] && [ "$items" = "$page" ]; then
  ok "the update page lists the steps --only takes"
else
  bad "the update page lists the steps --only takes" "differs: $(comm -3 <(printf '%s\n' "$items") <(printf '%s\n' "$page") | tr -s '\t\n' '  ')"
fi

[ "$fail" -eq 0 ]
