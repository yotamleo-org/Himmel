#!/usr/bin/env bash
# Promise: in a project that installs Himmel, a command that destroys work is refused once, also beside the plugin himmel-guard; caches may go, the user can switch it off, and an uninstall takes it out.
# The checks only read each command, nothing here runs one.
set -u
REALPATH="$PATH"
# shellcheck source=tests/testlib-adopt-sequences.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/tests/testlib-adopt-sequences.sh"
CHECK=block-destructive-commands
PLUGIN="$R/marketplace/plugins/himmel-guard"
fails=0
ok() { echo "PASS $1"; }
bad() { echo "FAIL $1"; fails=$((fails + 1)); }

X="$(mktemp -d "$TMP/destructive.XXXXXX")" || exit 1
new_fixture "$X" || { echo "fixture setup failed" >&2; exit 1; }
P="$X/home/proj"
mkdir -p "$P/drafts" "$P/node_modules/a" "$X/home/.himmel" || exit 1
echo mine > "$P/drafts/plan.md"
echo code > "$P/node_modules/a/index.js"
ln -s "$REALNODE" "$X/bin/node" || exit 1
for tool in npm codex; do printf '#!/bin/sh\nexit 0\n' > "$X/bin/$tool" && chmod 755 "$X/bin/$tool" || exit 1; done
fixture_env

# times <hook list> <command>: how many of its entries for a Bash call refuse the command.
times() {
  local cmd rc n=0 payload
  payload="$(jq -nc --arg c "$2" --arg d "$P" '{hook_event_name: "PreToolUse", session_id: "s1", cwd: $d, tool_name: "Bash", tool_input: {command: $c}}')"
  while IFS= read -r cmd; do
    rc=0
    ( cd "$P" && printf '%s' "$payload" | env -u DESTRUCTIVE_OK PATH="$REALPATH" HOME="$X/home" CLAUDE_PROJECT_DIR="$P" CLAUDE_PLUGIN_ROOT="$PLUGIN" sh -c "$cmd" ) > "$X/said" 2>&1 || rc=$?
    if [ "$rc" = 2 ] || grep -q '"decision":"block"\|"permissionDecision":"deny"' "$X/said"; then n=$((n + 1)); cp "$X/said" "$X/refusal"; fi
  done < <(jq -r --arg f "$CHECK.sh" '.hooks.PreToolUse[] | select(.matcher as $m | "Bash" | test("^(" + $m + ")$")) | .hooks[].command | select(contains($f))' "$1")
  echo "$n"
}
is() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: want $2, got $3: $(head -c 300 "$X/said" 2>/dev/null)"; fi; }

shared="$P/.claude/settings.json"
codex="$P/.codex/hooks.json"
plugin="$PLUGIN/hooks/hooks.json"
wipe='rm -rf drafts'

( cd "$P" && bash "$R/scripts/adopt.sh" --profile core --scope project --target "$P" </dev/null ) > "$X/adopt.out" 2>&1 || { tail -n 5 "$X/adopt.out"; exit 1; }
is "Claude Code is refused a folder with work in it" 1 "$(times "$shared" "$wipe")"
if grep -q 'ask the user to run it in their own terminal' "$X/refusal"; then ok "the refusal says what to do instead"; else bad "the refusal does not say what to do instead: $(head -c 300 "$X/refusal")"; fi
is "Codex is refused it too" 1 "$(times "$codex" "$wipe")"
is "a cache folder may go with Claude Code" 0 "$(times "$shared" 'rm -rf node_modules')"
is "a cache folder may go with Codex" 0 "$(times "$codex" 'rm -rf node_modules')"
is "the plugin stays quiet where the project runs the check" 0 "$(times "$plugin" "$wipe")"
if grep -q 'destroy' "$X/adopt.out"; then ok "the install says that it is checked"; else bad "the install does not name it"; fi

mv "$P/scripts/hooks/$CHECK.sh" "$X/kept.sh"
is "the plugin takes over when the project's copy is gone" 1 "$(times "$plugin" "$wipe")"
mv "$X/kept.sh" "$P/scripts/hooks/$CHECK.sh"

settings="$X/home/.himmel/config.json"
[ -f "$settings" ] || echo '{"version":1}' > "$settings"
cp "$settings" "$X/settings"
for value in off on; do
  jq --arg v "$value" '.policy.destructive_check = $v' "$X/settings" > "$settings"
  want=1
  [ "$value" = on ] || want=0
  is "switched $value: Claude Code" "$want" "$(times "$shared" "$wipe")"
  is "switched $value: Codex" "$want" "$(times "$codex" "$wipe")"
done
cp "$X/settings" "$settings"

( cd "$P" && env HIMMEL_UNINSTALL_REAL_HOME=1 bash "$R/scripts/uninstall.sh" --yes --skip-tasks </dev/null ) > "$X/un.out" 2>&1 || bad "the uninstall failed: $(tail -n 3 "$X/un.out")"
if grep -qs "$CHECK" "$shared" "$P/.claude/settings.local.json" "$codex"; then bad "the uninstall leaves the check in a hook list"; else ok "the uninstall takes the check out of every hook list"; fi
if [ -f "$P/drafts/plan.md" ]; then ok "the work is still there"; else bad "the work is gone"; fi

[ "$fails" -eq 0 ] || { echo "$fails failed"; exit 1; }
echo "ALL PASS"
