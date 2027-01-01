#!/usr/bin/env bash
# Promise: the install page and First steps name only commands and checks that an install for one project brings along.
# selector: tree-scan
# shellcheck disable=SC2016
# Usage: bash scripts/docs/test-install-page-names.sh
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck source=../lib/prim.sh
. "$ROOT/scripts/lib/prim.sh" || exit 1
PLUGINS="$ROOT/marketplace/plugins"

fail=0
ok() { printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n       %s\n' "$1" "$2"; }

copied="$(grep -oE '^  (\.claude/commands|scripts/hooks)/[A-Za-z0-9_-]+\.(md|sh)$' "$ROOT/scripts/adopt.sh" | tr -d ' ')"
starter="$(jq -r '.starterPlugins[]' "$ROOT/docs/setup/settings-template.json")"
guards="$(jq -r '.. | objects | .command // empty' "$PLUGINS/himmel-guard/hooks/hooks.json")"
if [ -z "$copied" ] || [ -z "$starter" ] || [ -z "$guards" ]; then echo "FAIL the lists of what an install brings could not be read" >&2; exit 1; fi

on() {
  grep -qxF "$1@himmel" <<<"$starter" || tr '\n' ' ' < "$2" | grep -E "\`$1@himmel\` plugin, which a starter install does not" >/dev/null
}
missing_commands() {
  local name plugin
  grep -oE '`/[a-z][a-z:-]*' "$1" | tr -d '`/' | sort -u | while IFS= read -r name; do
    case "$name" in
      hooks) ;;
      *)
        ! grep -qxF ".claude/commands/$name.md" <<<"$copied" || continue
        for plugin in himmel-ops handover; do
          case "$name" in *:*) if [ "$plugin" != "${name%%:*}" ] || ! grep -qxF "$plugin@himmel" <<<"$starter"; then continue; fi ;; esac
          [ -f "$PLUGINS/$plugin/commands/${name#*:}.md" ] || [ -f "$PLUGINS/$plugin/skills/${name#*:}/SKILL.md" ] || continue
          ! on "$plugin" "$1" || continue 2
        done
        echo "/$name" ;;
    esac
  done
}
missing_checks() {
  local name
  grep -oE '(block|check)-[a-z-]+(\.sh|`)' "$1" | sed -E 's/(\.sh|`)$//' | sort -u | while IFS= read -r name; do
    grep -qxF "scripts/hooks/$name.sh" <<<"$copied" || grep -qF "/$name.sh\"" <<<"$guards" || echo "$name"
  done
}
none() {
  if [ -z "$2" ]; then ok "$1"; else bad "$1" "not there: $(tr '\n' ' ' <<<"$2")"; fi
}
for page in setup/install.md getting-started.md; do
  none "every command on $page comes with an install" "$(missing_commands "$ROOT/docs/$page")"
  none "every check on $page comes with an install" "$(missing_checks "$ROOT/docs/$page")"
done

fx="$(tmpdir)" || exit 1
trap 'rm -rf "$fx"' EXIT
printf '`/handover:handover-setup` `/made-up` `/himmel-ops:made-up` `/handover-resume` `/himmel-ops:himmel-doctor` `block-made-up` `block-read-secrets.sh` `block-destructive-commands.sh`\n' > "$fx/page.md"
got="$(missing_commands "$fx/page.md" | sort | tr '\n' ' ')$(missing_checks "$fx/page.md")"
if [ "$got" = "/handover:handover-setup /himmel-ops:made-up /made-up block-made-up" ]; then ok "control: made-up names are found, real ones pass"; else bad "control: made-up names are found, real ones pass" "got '$got'"; fi

[ "$fail" -eq 0 ]
