#!/usr/bin/env bash
# shellcheck disable=SC2015
# test-e2e-symmetry.sh -- END-TO-END install -> uninstall roundtrip for the
# settings.json wiring. Unlike the hermetic unit suites (which test
# one helper in isolation), this drives the REAL setup `[9/10]` wire sequence and
# the REAL `uninstall.sh [6/8]` against a sandbox HOME (a scratch dir the suite
# makes and exports as $HOME -- never the operator's), then asserts the round trip
# leaves its settings.json byte-clean of himmel wiring while preserving the
# operator's own keys.
#
# jq-only (no git / node / bun) -- runs on a bare test VM and in CI, not just on a
# full himmel install. This is the foundation the VM harness uses for uninstall
# (and, later, upgrade) e2e coverage.
#
# Usage: bash scripts/test-e2e-symmetry.sh
set -u
here="$(cd "$(dirname "$0")" && pwd)"
repo_root="$(cd "$here/.." && pwd)"
lib="$repo_root/scripts/lib"
fails=0
check(){ [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }

command -v jq >/dev/null 2>&1 || { echo "test-e2e-symmetry: jq required" >&2; exit 2; }

td="$(mktemp -d)"
trap 'rm -rf "$td"' EXIT
HIMMEL_FAKE="C:/fake/himmel"
export HOME="$td/home"
export HIMMEL_PROVENANCE_DIR="$HOME/.himmel"
unset CLAUDE_CONFIG_DIR
SETTINGS="$HOME/.claude/settings.json"
mkdir -p "$(dirname "$SETTINGS")" "$HOME/cwd"
cd "$HOME/cwd" || exit 2

cat > "$SETTINGS" <<'JSON'
{
  "hooks": {
    "PreToolUse": [
      {"matcher":"Bash","hooks":[{"type":"command","command":"bash /opt/rtk-hook-guard.sh"}]}
    ]
  },
  "permissions": {"allow":["mcp__obsidian-vault__obsidian_simple_search"]},
  "statusLine": {"type":"command","command":"bash /opt/my-status.sh"},
  "env": {"HANDOVER_DIR": "/srv/my-handovers"}
}
JSON
USER_STATUSLINE_CANON=$(jq -cS .statusLine "$SETTINGS")

echo "==== PHASE INSTALL (the setup [9/10] wire sequence) ===="
bash "$lib/wire-statusline.sh"        "$SETTINGS" "$HIMMEL_FAKE" >/dev/null
bash "$lib/wire-himmel-repo.sh"       "$SETTINGS" "$HIMMEL_FAKE" >/dev/null
bash "$lib/wire-pretooluse-hooks.sh"  "$SETTINGS" "$HIMMEL_FAKE" >/dev/null
bash "$lib/wire-pretooluse-hooks.sh"  --sessionstart "$SETTINGS" "$HIMMEL_FAKE" "inject-initiative.sh" >/dev/null
bash "$lib/wire-handover-dir.sh"      "$SETTINGS" "$td/himmel-handover" >/dev/null

check "install: 3 PreToolUse himmel hooks present" \
  "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("scripts/hooks/(auto-approve-safe-bash|block-edit-on-main|block-read-secrets)"))] | length' "$SETTINGS")" "3"
check "install: SessionStart inject-initiative present" \
  "$(jq -r '[.hooks.SessionStart[].hooks[].command | select(test("inject-initiative"))] | length' "$SETTINGS")" "1"
check "install: statusLine wired"    "$(jq -r '.statusLine.type' "$SETTINGS")" "command"
check "install: env.HIMMEL_REPO set" "$(jq -r '.env.HIMMEL_REPO' "$SETTINGS")" "C:/fake/himmel"
check "install: rtk guard preserved" "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("rtk-hook-guard"))] | length' "$SETTINGS")" "1"
check "install: MCP allow preserved" "$(jq -r '.permissions.allow[0]' "$SETTINGS")" "mcp__obsidian-vault__obsidian_simple_search"

echo "==== PHASE UNINSTALL (the real uninstall.sh [6/8]) ===="
out=$(HIMMEL_USER_SETTINGS="$SETTINGS" TELEGRAM_CHANNEL_DIR="$HOME/.claude/channels/telegram" BRIDGE_ROOT="$HOME/.claude/handover/bridge" \
  HIMMELCTL_CACHE_DIR="$HOME/.claude/himmel" HIMMEL_PROVENANCE_DIR="$HIMMEL_PROVENANCE_DIR" \
  bash "$repo_root/scripts/uninstall.sh" --yes --keep-telegram-state --skip-tasks --skip-plugins --skip-hooks </dev/null 2>&1) || true

printf '%s\n' "$out" | grep -q '\[6/8\] Unwiring' && check "uninstall: [6/8] ran" yes yes || check "uninstall: [6/8] ran" no yes
check "uninstall: PreToolUse himmel hooks gone" \
  "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("scripts/hooks/(auto-approve-safe-bash|block-edit-on-main|block-read-secrets)"))] | length' "$SETTINGS")" "0"
check "uninstall: SessionStart inject-initiative gone" \
  "$(jq -r '[.hooks.SessionStart[]?.hooks[]?.command // empty | select(test("inject-initiative"))] | length' "$SETTINGS")" "0"
check "RED1 uninstall: user statusLine byte-identical after round trip" \
  "$(jq -cS .statusLine "$SETTINGS")" "$USER_STATUSLINE_CANON"
check "RED2 uninstall: user env.HANDOVER_DIR survives" \
  "$(jq -r '.env.HANDOVER_DIR // "ABSENT"' "$SETTINGS")" "/srv/my-handovers"
check "uninstall: env.HIMMEL_REPO removed"  "$(jq -r '.env.HIMMEL_REPO // "ABSENT"' "$SETTINGS")" "ABSENT"
check "uninstall: rtk guard SURVIVED"       "$(jq -r '[.hooks.PreToolUse[].hooks[].command | select(test("rtk-hook-guard"))] | length' "$SETTINGS")" "1"
check "uninstall: MCP allow SURVIVED"       "$(jq -r '.permissions.allow[0]' "$SETTINGS")" "mcp__obsidian-vault__obsidian_simple_search"

echo "==== ROUNDTRIP INVARIANT ===="
check "roundtrip: zero himmel hook commands remain" \
  "$(jq -r '[.. | .command? // empty | strings | select(test("/scripts/hooks/(auto-approve-safe-bash|block-edit-on-main|block-read-secrets|inject-initiative)"))] | length' "$SETTINGS")" "0"

[ "$fails" -eq 0 ] && echo "E2E ALL PASS" || { echo "$fails E2E FAILED"; exit 1; }
