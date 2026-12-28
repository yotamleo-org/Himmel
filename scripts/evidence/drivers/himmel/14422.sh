#!/usr/bin/env bash
# evidence: the registry resolves lean-skills, the plugin with the test-first skills, as on for the six Claude builder profiles on the native lane and as off for the eval profile.
# not-shown: a Claude session that lists the skills, and a T3 settings file written again by provider-instances.sh --apply
# verify: feature
# mutate: scripts/lanes/plugin-profiles.mjs::for (const id of (registry.base ?? [])) enabledPlugins[id] = true;
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/lanes/plugin-profiles.mjs ] || { echo "setup: plugin-profiles.mjs absent"; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "setup: jq absent"; exit 2; }
command -v node >/dev/null 2>&1 || { echo "setup: node absent"; exit 2; }

lean() { node scripts/lanes/plugin-profiles.mjs "$1" 2>/dev/null | jq -r '.enabledPlugins["lean-skills@himmel"]'; }

echo "== lean-skills on the native lane"
for p in worker-impl maintainer-hooks worker-bus worker-vm worker-e2e worker-gcp; do
    got="$(lean "$p")"
    echo "$p: $got"
    [ "$got" = true ] || fail "$p does not carry lean-skills"
done
got="$(lean worker-eval)"
echo "worker-eval: $got"
[ "$got" = false ] || fail "worker-eval must stay without lean-skills, got ${got:-nothing}"
echo "EVIDENCE-CLAIM holds"
