#!/usr/bin/env bash
# evidence: plugin reconcile leaves the user settings file alone once the plugin set is no longer recorded at user scope, and still writes it while recorded.
# not-shown: the himmelctl unwire descriptors, the update and plugin profile writers, graphify MCP and statusline removal, and symlinked settings targets
# not-shown: listed project reporting and macOS
set -u

RC="scripts/machine-setup/reconcile-enabled-plugins.sh"

w="$(mktemp -d "${TMPDIR:?}/ev-scopes.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/u/.claude/himmel"
printf '{"enabledPlugins":{"keep@demo":true,"extra@demo":false}}\n' > "$w/template.json"

run() {
    local items="$1"
    printf '{"enabledPlugins":{"keep@demo":true,"extra@demo":true}}\n' > "$w/u/.claude/settings.json"
    node -e 'require("fs").writeFileSync(process.argv[1], JSON.stringify({schemaVersion:1,harness:"claude",targets:{user:{items:JSON.parse(process.argv[2])}}}) + "\n")' "$w/u/.claude/himmel/state.json" "$items"
    env -u CLAUDE_CONFIG_DIR HOME="$w/u" HIMMELCTL_CACHE_DIR="$w/u/.claude/himmel" bash "$RC" --template "$w/template.json" 2>&1 | sed "s|$w|<scratch>|g"
    after="$(jq -c .enabledPlugins "$w/u/.claude/settings.json")"
    echo "   settings after: $after"
}

bad=""
echo "1. the plugin set is recorded at user scope"
run '{"claude-plugins-pluginSet":{"enabled":true,"overrides":{}}}'
[ "$after" = '{"keep@demo":true,"extra@demo":false}' ] || bad="$bad recorded-set-not-reconciled"

echo "2. the plugin set is not recorded at user scope (removed by the user)"
run '{}'
[ "$after" = '{"keep@demo":true,"extra@demo":true}' ] || bad="$bad unrecorded-settings-rewritten"

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
