#!/usr/bin/env bash
# verify: feature
# evidence: archify is pinned in the himmel marketplace to a full 40-hex sha on the explicit HTTPS git-subdir url https://github.com/tt-a1i/archify.git with path archify, is enabled only by the design-diagram and creative profiles (never the design core) and ships disabled by default in the settings template, and the dev-graph page's cited line for the design profile still holds its text.
# not-shown: a live install of the skill and a diagram render (needs a signed-in station and Chrome); the archify.si update-awareness call, which runs only on a delivery
# mutate: docs/guide/dev-graph/graph.json::"file": "scripts/lanes/plugin-profiles.json",::+1
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

mp="marketplace/.claude-plugin/marketplace.json"
pp="scripts/lanes/plugin-profiles.json"
st="docs/setup/settings-template.json"
for f in "$mp" "$pp" "$st"; do
    [ -f "$f" ] || fail "$f is absent at this commit"
done
bad=""

echo "1. marketplace pin"
src="$(jq -c '.plugins[] | select(.name == "archify") | .source | [.source, .url, .path, .sha]' "$mp" 2>/dev/null)"
echo "   source: ${src:-none}"
case "$src" in
    '["git-subdir","https://github.com/tt-a1i/archify.git","archify","'*'"]') ;;
    *) bad="$bad source-shape" ;;
esac
sha="$(jq -r '.plugins[] | select(.name == "archify") | .source.sha' "$mp" 2>/dev/null)"
grep -Eq '^[0-9a-f]{40}$' <<< "$sha" || bad="$bad sha-not-40-hex"

echo "2. profile membership"
inprof="$(jq -r '[.profiles | to_entries[] | select(.value.enable? // [] | index("archify@himmel")) | .key] | sort | join(",")' "$pp" 2>/dev/null)"
echo "   profiles enabling archify@himmel: ${inprof:-none}"
[ "$inprof" = "creative,design-diagram" ] || bad="$bad profiles"

echo "3. settings template default"
dflt="$(jq -c '.enabledPlugins["archify@himmel"]' "$st" 2>/dev/null)"
echo "   enabledPlugins[archify@himmel]: ${dflt:-none}"
[ "$dflt" = "false" ] || bad="$bad template-default"

echo "4. dev-graph page citations"
if bash scripts/docs/test-workflow-page-drift.sh > /dev/null 2>&1; then
    echo "   test-workflow-page-drift.sh: passes"
else
    echo "   test-workflow-page-drift.sh: fails"
    bad="$bad page-drift"
fi

[ -z "$bad" ] || fail "$bad"
echo "EVIDENCE-CLAIM holds"
