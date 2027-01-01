#!/usr/bin/env bash
# Promise: the settings page names only checks that something starts and says where the installed ones run, and the update page names every step --only takes.
# selector: tree-scan
# shellcheck disable=SC2016
# Usage: bash scripts/docs/test-docs-guard-table.sh
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CONFIG="$ROOT/docs/configuration.md"
PLUGINS="marketplace/plugins/himmel-ops/hooks/hooks.json marketplace/plugins/himmel-guard/hooks/hooks.json"

fail=0
ok() { printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n       %s\n' "$1" "$2"; }

commands() {
  local list
  for list in "$@"; do jq -r '.. | objects | .command // empty' "$ROOT/$list" || return 1; done
}
code() { grep -vE '^[[:space:]]*#' "$ROOT/$1"; }
starts() { grep -qE "(^|[^A-Za-z0-9_.-])$1\.sh([^A-Za-z0-9_.-]|$)" <<<"$2" && [ -n "$(git -C "$ROOT" ls-files -- "*/$1.sh")" ]; }

# shellcheck disable=SC2086
if ! {
  by_plugin="$(commands $PLUGINS)" \
  && listed="$(commands .claude/settings.json .codex/hooks.json .agents/hooks.json && code scripts/hooks/antigravity-hook-adapter.sh | grep -vE 'emit_deny|echo ')" \
  && installed="$(grep '"script":' "$ROOT/scripts/lib/wire-pretooluse-hooks.sh")" \
  && mac="$(code scripts/machine-setup/macos.sh | grep 'ARM_HOOK=')"
}; then
  echo "FAIL a hook list could not be read" >&2
  exit 1
fi

wrong_rows() {
  local cell name
  sed -n '/^### 3\.2 /,/^### Workflow-guard switches/p' "$1" | sed -n 's/^\(| `[^|]*\)|.*/\1/p' | while IFS= read -r cell; do
    for name in $(grep -oE '`[a-z][a-z0-9-]+`' <<<"$cell" | tr -d '`'); do
      case "$cell" in *'*(plugin)*'*) starts "$name" "$by_plugin" || echo "$name:no-plugin-starts-it"; continue ;; esac
      starts "$name" "$listed$by_plugin" && continue
      if starts "$name" "$installed"; then
        case "$cell" in *"only where the installer added it"*) ;; *) echo "$name:does-not-say-installer" ;; esac
      elif starts "$name" "$mac"; then
        case "$cell" in *"only where the Mac setup script added it"*) ;; *) echo "$name:does-not-say-Mac-setup" ;; esac
      else
        echo "$name:nothing-starts-it"
      fi
    done
  done
}

rows="$(sed -n '/^### 3\.2 /,/^### Workflow-guard switches/p' "$CONFIG" | grep -c '^| `')"
if [ "$rows" -ge 10 ]; then ok "the guard table has $rows rows"; else bad "the guard table has rows" "found $rows"; fi
wrong="$(wrong_rows "$CONFIG")"
if [ -z "$wrong" ]; then ok "something starts every check in the table, and its row says where"; else bad "something starts every check in the table, and its row says where" "$(tr '\n' ' ' <<<"$wrong")"; fi

fx="$(mktemp -d "${TMPDIR:-/tmp}/guard-table.XXXXXX")" || exit 1
trap 'rm -rf "$fx"' EXIT
control() {
  printf '### 3.2 Control\n\n| %s | text | off | none |\n### Workflow-guard switches\n' "$2" > "$fx/page.md"
  if [ "$(wrong_rows "$fx/page.md")" = "$3" ]; then ok "control: $1"; else bad "control: $1" "got '$(wrong_rows "$fx/page.md")'"; fi
}
control "a check that nothing starts is found" '`made-up-check`' 'made-up-check:nothing-starts-it'
if starts block-read-secrets 'bash scripts/hooks/block-read-secrets.sh.disabled'; then bad "control: a switched-off path is not a start" "it passed"; else ok "control: a switched-off path is not a start"; fi
control "a check in a hook list passes" '`block-read-secrets`' ''
control "a check that only the installer adds must say so" '`block-edit-on-main`' 'block-edit-on-main:does-not-say-installer'
control "a check that only the Mac setup adds must say so" '`auto-arm-on-cap`' 'auto-arm-on-cap:does-not-say-Mac-setup'
control "a wrong plugin mark is found" '`mcp-policy` *(plugin)*' 'mcp-policy:no-plugin-starts-it'

arms="$(sed -n '/^    case "$only_item" in$/,/^    esac$/p' "$ROOT/scripts/himmel-update.sh" | sed -n 's/^        \([a-z][a-z0-9_-]*\)).*/\1/p' | sort)"
page="$(sed -n '/^`--only <item>` re-runs/,/) without/p' "$ROOT/docs/setup/updating.md" | sed 's/^`--only <item>`//; s/) without.*//' | grep -oE '`[a-z][a-z0-9_-]+`' | tr -d '`' | sort)"
if [ -n "$arms" ] && [ "$arms" = "$page" ]; then
  ok "the update page lists the steps --only runs"
else
  bad "the update page lists the steps --only runs" "differs: $(comm -3 <(printf '%s\n' "$arms") <(printf '%s\n' "$page") | tr -s '\t\n' '  ')"
fi

[ "$fail" -eq 0 ]
