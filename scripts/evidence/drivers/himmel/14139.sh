#!/usr/bin/env bash
# evidence: the update's preview lists the steps of a real run, the plugin line says how many installed plugins are behind, and a Codex plugin outside the default set is named with both versions.
# not-shown: a real run on a station with Claude, Codex and T3 installed
# mutate: scripts/himmel-update.sh::behind_n=$((behind_n + 1))
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
src="$PWD"
[ -f "$src/scripts/himmel-update.sh" ] || fail "no updater at this ref"

w="$(mktemp -d "${TMPDIR:?}/update-preview.XXXXXX")" || fail "no scratch folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" HERMES_HOME="$w/no-hermes" HIMMEL_UPDATE_LOG_DIR="$w/logs" CODEX_HOME="$w/codex"
export HIMMEL_UPDATE_CLAUDE_BIN="$w/no-claude" CLAUDE_USER_SETTINGS="$w/home/.claude/settings.json"
export HIMMEL_MARKETPLACE_JSON="$w/marketplace.json" HIMMEL_INSTALLED_PLUGINS_JSON="$w/installed.json"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
repo="$w/repo"
mkdir -p "$HOME" "$repo/marketplace" || fail "no scratch folders"
cp -R "$src/scripts" "$repo/scripts" || fail "no copy of the scripts"
cp -R "$src/marketplace/.claude-plugin" "$repo/marketplace/" || fail "no copy of the manifest"
{ git init -q "$repo" && git -C "$repo" add -A &&
    git -C "$repo" -c user.name=t -c user.email=t@t commit -q -m fixture; } >/dev/null 2>&1 || fail "no fixture repository"

printf '{ "name": "himmel", "plugins": [ { "name": "a", "version": "1.0.0" }, { "name": "c", "version": "2.0.0" } ] }\n' >"$HIMMEL_MARKETPLACE_JSON"
printf '{ "plugins": { "a@himmel": [ { "scope": "user", "version": "1.0.0" } ], "c@himmel": [ { "scope": "user", "version": "1.0.0" } ] } }\n' >"$HIMMEL_INSTALLED_PLUGINS_JSON"

echo "1. one of two installed plugins is behind"
out="$(bash "$repo/scripts/himmel-update.sh" --plugins-check 2>&1)"
printf '%s\n' "$out" | grep -F '@himmel plugins installed' || true
grep -qF '2/2 @himmel plugins installed, 1 behind the checkout: c(1.0.0->2.0.0).' <<<"$out" || fail "the plugin line does not say that one is behind"

echo "2. the preview lists the steps of a real run"
out="$(bash "$repo/scripts/himmel-update.sh" --check 2>&1)"
for part in "codex plugin re-sync" "status line wiring" "Antigravity profiles" "T3 provider instances" "skill links for other agents" "disk temp cleaner"; do
    grep -q "^    - .*$part" <<<"$out" || fail "the preview does not name: $part"
    echo "   names: $part"
done

echo "3. a Codex plugin outside the default set"
mkdir -p "$CODEX_HOME/plugins/cache/himmel/luna-correlate/0.0.2"
printf '#!/bin/sh\nexit 0\n' >"$w/codex-stub"
chmod +x "$w/codex-stub"
out="$(CODEX_BIN="$w/codex-stub" HIMMEL_UPDATE_LIB=1 bash -c '. "$1"; update_codex check' _ "$repo/scripts/himmel-update.sh" 2>&1)"
grep -q 'outside the default set, not refreshed: luna-correlate installed 0.0.2, checkout ' <<<"$out" || fail "the outside plugin is not named"
echo "   named with both versions"

echo "EVIDENCE-CLAIM holds"
