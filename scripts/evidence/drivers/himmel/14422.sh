#!/usr/bin/env bash
# evidence: the registry resolves lean-skills, the plugin with the test-first skills, as on and as required by role for the six Claude builder profiles on the native lane, and as off for the eval profile.
# not-shown: a Claude session that lists the skills, and a T3 settings file written again by provider-instances.sh --apply
# verify: feature
# mutate: scripts/lanes/role-requires.mjs::'worker-impl': ['himmel-ops@himmel', 'lean-skills@himmel'],
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/lanes/plugin-profiles.mjs ] || { echo "setup: plugin-profiles.mjs absent"; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "setup: jq absent"; exit 2; }
command -v node >/dev/null 2>&1 || { echo "setup: node absent"; exit 2; }

lean() { node scripts/lanes/plugin-profiles.mjs "$1" 2>/dev/null | jq -r '.enabledPlugins["lean-skills@himmel"]'; }

required() { node --input-type=module -e 'import { ROLE_REQUIRES } from "./scripts/lanes/role-requires.mjs"; console.log((ROLE_REQUIRES[process.argv[1]] ?? []).includes("lean-skills@himmel"))' "$1" 2>/dev/null; }

echo "== lean-skills on the native lane"
for p in worker-impl maintainer-hooks worker-bus worker-vm worker-e2e worker-gcp; do
    got="$(lean "$p")"
    echo "$p: $got"
    [ "$got" = true ] || fail "$p does not carry lean-skills"
    [ "$(required "$p")" = true ] || fail "the role table does not require lean-skills for $p"
done
got="$(lean worker-eval)"
echo "worker-eval: $got"
[ "$got" = false ] || fail "worker-eval must stay without lean-skills, got ${got:-nothing}"
echo "EVIDENCE-CLAIM holds"
