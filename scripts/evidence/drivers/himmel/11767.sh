#!/usr/bin/env bash
# evidence: plugin-refresh makes two claude calls however many linked-worktree entries the registry holds, and the dedupe prune clears the dead and redundant worktree entries.
# verify: feature
# mutate: scripts/himmel-update.sh::$name@himmel was uninstalled but the reinstall failed
# not-shown: live ~/.claude registry, real claude CLI behavior and the chief's live apply
set -uo pipefail

w="$(mktemp -d "${TMPDIR:?}/ev-11767.XXXXXX")" || exit 2 # prim-ok: isolated driver scratch in the evidence sandbox
trap 'rm -rf "$w"' EXIT
export HOME="$w/home" CLAUDE_CONFIG_DIR="$w/claude-state"
export HIMMEL_UPDATE_CLAUDE_BIN="$w/claude"
unset CLAUDE_USER_SETTINGS HIMMEL_INSTALLED_PLUGINS_JSON
repo="$w/repo"
mkdir -p "$HOME" "$repo/scripts" "$repo/marketplace/.claude-plugin" "$repo/marketplace/plugins/sample/.claude-plugin" || exit 2
cp scripts/himmel-update.sh "$repo/scripts/" || exit 2
mkdir -p "$repo/scripts/setup" && cp scripts/setup/dedupe-plugin-installs.sh "$repo/scripts/setup/" || exit 2
ln -s "$PWD/scripts/lib" "$PWD/scripts/guardrails" "$repo/scripts/" || exit 2
printf '%s\n' '{"name":"himmel","plugins":[{"name":"sample","source":"./plugins/sample"}]}' > "$repo/marketplace/.claude-plugin/marketplace.json" || exit 2
printf '%s\n' '{"name":"sample","version":"2.0.0"}' > "$repo/marketplace/plugins/sample/.claude-plugin/plugin.json" || exit 2

primary="$w/primary"
mkdir -p "${CLAUDE_CONFIG_DIR}/plugins" "$primary/.git/worktrees" "$w/wts" || exit 2
for i in $(seq 1 30); do
    mkdir -p "$w/wts/t3-$i" "$primary/.git/worktrees/t3-$i" || exit 2
    printf '%s\n' "$w/wts/t3-$i/.git" > "$primary/.git/worktrees/t3-$i/gitdir" || exit 2
    printf '../..\n' > "$primary/.git/worktrees/t3-$i/commondir" || exit 2
    printf 'gitdir: %s\n' "$primary/.git/worktrees/t3-$i" > "$w/wts/t3-$i/.git" || exit 2
done
registry="${CLAUDE_CONFIG_DIR}/plugins/installed_plugins.json"
jq -n --arg prim "$primary" --arg wts "$w/wts" --arg dead "$w/dead" '{version:2,plugins:{"sample@himmel":(
  [{scope:"user",version:"1.0.0"},{scope:"project",projectPath:$prim,version:"1.0.0"}]
  + [range(1;31) | {scope:"project",projectPath:($wts + "/t3-" + (. | tostring)),version:"1.0.0"}]
  + [range(1;11) | {scope:"project",projectPath:($dead + "/t3-" + (. | tostring)),version:"1.0.0"}])}}' > "$registry" || exit 2
cat > "$HIMMEL_UPDATE_CLAUDE_BIN" <<'STUB'
#!/usr/bin/env bash
set -eu
echo "$PWD|$*" >> "$STUB_LOG"
[ "$1 $2 $3 $4" = "plugin update sample@himmel --scope" ]
reg="${CLAUDE_CONFIG_DIR}/plugins/installed_plugins.json"
jq --arg scope "$5" --arg dir "$PWD" '.plugins["sample@himmel"] |= map(
  if .scope == $scope and ($scope == "user" or .projectPath == $dir) then .version = "2.0.0" else . end)' "$reg" > "$reg.new"
mv "$reg.new" "$reg"
STUB
chmod +x "$HIMMEL_UPDATE_CLAUDE_BIN" || exit 2
export STUB_LOG="$w/claude.log"
: > "$STUB_LOG"

echo "Fixture: 1 user entry, 1 primary checkout entry, 30 live linked-worktree entries, 10 dead entries; all at 1.0.0, marketplace 2.0.0."
bad=""
bash "$repo/scripts/himmel-update.sh" --only plugin-refresh >/dev/null || bad=" updater"
calls="$(wc -l < "$STUB_LOG" | tr -d ' ')"
echo "claude plugin update calls during plugin-refresh: $calls"
[ "$calls" = 2 ] || bad="$bad crawl"
grep -qF "$w/wts" "$STUB_LOG" && bad="$bad worktree-entered"
echo "Registry entries after plugin-refresh: $(jq -r '.plugins["sample@himmel"] | length' "$registry")"
[ "$(jq -r '.plugins["sample@himmel"] | length' "$registry")" = 2 ] || bad="$bad prune"

bash scripts/setup/dedupe-plugin-installs.sh --prune-worktrees --apply >/dev/null || bad="$bad dedupe"
echo "Registry after --prune-worktrees --apply: $(jq -cr '.plugins["sample@himmel"] | map([.scope, (.projectPath // "" | sub("^.*/"; ""))])' "$registry")"
jq -e '.plugins["sample@himmel"] | length == 2 and any(.scope == "user") and any((.projectPath // "") | endswith("/primary"))' "$registry" >/dev/null || bad="$bad worktree-prune"

if [ -n "$bad" ]; then echo "EVIDENCE-CLAIM fails:$bad"; exit 1; fi
echo "EVIDENCE-CLAIM holds"
