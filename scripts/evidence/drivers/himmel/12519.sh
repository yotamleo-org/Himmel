#!/usr/bin/env bash
# evidence: With no user settings, Claude updates both installed scopes and prunes the deleted project and the linked-worktree entry. Codex refreshes its cache and removes a retired config-only plugin.
# verify: feature
# mutate: scripts/himmel-update.sh::[ "$mode" = "check" ] || set -- "$@" --apply
# not-shown: live CLI behavior, test-VM provisioning and macOS
set -uo pipefail

w="$(mktemp -d "${TMPDIR:?}/ev-12519.XXXXXX")" || exit 2 # prim-ok: isolated driver scratch in the evidence sandbox
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" CODEX_HOME="$w/codex" CLAUDE_CONFIG_DIR="$w/claude-state"
export HIMMEL_UPDATE_CLAUDE_BIN="$w/claude" CODEX_BIN="$w/codex-cli"
unset CLAUDE_USER_SETTINGS
repo="$w/repo"
mkdir -p "$HOME" "$repo/scripts/codex" "$repo/marketplace/.claude-plugin" "$repo/marketplace/plugins/sample/.claude-plugin" || exit 2
cp scripts/himmel-update.sh "$repo/scripts/" || exit 2
mkdir -p "$repo/scripts/setup" && cp scripts/setup/dedupe-plugin-installs.sh "$repo/scripts/setup/" || exit 2
ln -s "$PWD/scripts/lib" "$PWD/scripts/guardrails" "$repo/scripts/" || exit 2
cp scripts/codex/{install-himmel-codex.sh,himmel-plugin-set.conf} "$repo/scripts/codex/" || exit 2
mkdir -p "$repo/scripts/machine-setup" && cp scripts/machine-setup/codex-floor-advisory.sh "$repo/scripts/machine-setup/" || exit 2
printf '%s\n' '{"name":"himmel","plugins":[{"name":"sample","source":"./plugins/sample"}]}' > "$repo/marketplace/.claude-plugin/marketplace.json" || exit 2
printf '%s\n' '{"name":"sample","version":"2.0.0"}' > "$repo/marketplace/plugins/sample/.claude-plugin/plugin.json" || exit 2

mkdir -p "${CLAUDE_CONFIG_DIR}/plugins" "$w/live" "${CODEX_HOME}/plugins/cache/himmel/sample/1.0.0" || exit 2
registry="${CLAUDE_CONFIG_DIR}/plugins/installed_plugins.json"
gitdir="$w/primary/.git/worktrees/t3"
mkdir -p "$gitdir" "$w/wt" || exit 2
printf '%s\n' "$w/wt/.git" > "$gitdir/gitdir" || exit 2
printf '../..\n' > "$gitdir/commondir" || exit 2
printf 'gitdir: %s\n' "$gitdir" > "$w/wt/.git" || exit 2
jq -n --arg live "$w/live" --arg wt "$w/wt" --arg dead "$w/gone" '{version:2,plugins:{"sample@himmel":[
  {scope:"user",version:"1.0.0"},
  {scope:"project",projectPath:$live,version:"1.0.0"},
  {scope:"project",projectPath:$wt,version:"1.0.0"},
  {scope:"project",projectPath:$dead,version:"1.0.0"}]}}' > "$registry" || exit 2
printf '[plugins."retired@himmel"]\nenabled = true\n' > "$CODEX_HOME/config.toml" || exit 2
cat > "$HIMMEL_UPDATE_CLAUDE_BIN" <<'STUB'
#!/usr/bin/env bash
set -eu
[ "$1 $2 $3 $4" = "plugin update sample@himmel --scope" ]
reg="${CLAUDE_CONFIG_DIR}/plugins/installed_plugins.json"
jq --arg scope "$5" --arg dir "$PWD" '.plugins["sample@himmel"] |= map(
  if .scope == $scope and ($scope == "user" or .projectPath == $dir) then .version = "2.0.0" else . end)' "$reg" > "$reg.new"
mv "$reg.new" "$reg"
STUB
cat > "$CODEX_BIN" <<'STUB'
#!/usr/bin/env bash
set -eu
cache="${CODEX_HOME}/plugins/cache/himmel/sample"
case "$*" in
  'plugin marketplace list') echo himmel ;;
  'plugin list') echo 'sample@himmel installed, enabled 1.0.0' ;;
  'plugin remove sample@himmel') rmdir "$cache/1.0.0" ;;
  'plugin add sample@himmel') mkdir "$cache/2.0.0" ;;
  'plugin remove retired@himmel') : > "$CODEX_HOME/config.toml" ;;
  'mcp get qmd') exit 1 ;;
  'mcp add qmd '*) printf '[mcp_servers.qmd]\nurl = "%s"\n' "$5" >> "$CODEX_HOME/config.toml" ;;
  *) exit 1 ;;
esac
STUB
chmod +x "$HIMMEL_UPDATE_CLAUDE_BIN" "$CODEX_BIN" || exit 2

echo "Fixture: installed 1.0.0, marketplace 2.0.0. Both CLIs are stubs."
bad=""
bash "$repo/scripts/himmel-update.sh" --only plugin-refresh >/dev/null || bad=" updater"
echo "Claude registry after refresh: $(jq -cr '.plugins["sample@himmel"] | map([.scope,.version])' "$registry")"
jq -e --arg live "$w/live" '.plugins["sample@himmel"] == [
  {scope:"user",version:"2.0.0"},{scope:"project",projectPath:$live,version:"2.0.0"}]' "$registry" >/dev/null || bad="$bad registry"
bash "$repo/scripts/codex/install-himmel-codex.sh" --plugins=sample >/dev/null || bad="$bad installer"
cache="${CODEX_HOME}/plugins/cache/himmel/sample"
echo "Codex cache after refresh: $(ls "$cache")"
[ -d "$cache/2.0.0" ] && [ ! -d "$cache/1.0.0" ] || bad="$bad cache"
grep -q 'retired@himmel' "$CODEX_HOME/config.toml"
case $? in
    0) echo "Codex retired entry: kept"; bad="$bad retired-plugin" ;;
    1) echo "Codex retired entry: removed" ;;
    *) echo "Codex retired entry: config.toml not readable"; bad="$bad retired-plugin" ;;
esac
if [ -n "$bad" ]; then echo "EVIDENCE-CLAIM fails:$bad"; exit 1; fi
echo "EVIDENCE-CLAIM holds"
