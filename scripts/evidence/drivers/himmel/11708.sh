#!/usr/bin/env bash
# evidence: the scheduled pipeline cadence takes each worker's model from the router and refuses to arm when the router gives none, no one-shot cadence script keeps a pinned model, the default config writer asks the router for its cadence models and stops when it gets none, and the vault enrichment script has a pending router row that keeps its Haiku model
# verify: feature
# mutate: scripts/himmelctl/lib/luna-config.js::models: { harvest: routedModel('pipeline-harvest')
# not-shown: https://github.com/yotamleo-org/Himmel
set -u

fail() { echo "EVIDENCE-CLAIM fails: $(printf '%s' "$1" | tr '\n' ' ')"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
w="$(mktemp -d "${HOME:?}/ev-11708.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT
export HOME="$w" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$w/no-lane-policy.json"

cadence="scripts/luna/pipeline-cadence.sh"
[ -f "$cadence" ] || fail "pipeline-cadence.sh missing from the checkout"
command -v node >/dev/null || fail "no node"
mkdir -p "$w/vault" "$w/bin" || fail "fixture folders"
printf 'process.stdout.write(JSON.stringify({ model: process.argv[4] === "pipeline-harvest" ? "opus" : "haiku" }));\n' > "$w/route-ok.mjs" || fail "fixture router"
printf 'process.exit(3);\n' > "$w/route-fail.mjs" || fail "fixture failing router"
printf '#!/bin/sh\nexit 0\n' > "$w/bin/claude" || fail "fixture claude"
chmod +x "$w/bin/claude" || fail "fixture claude mode"

export PATH="$w/bin:$PATH" PIPELINE_CRONTAB=true PIPELINE_BAT_DIR=$w/bat OSTYPE=linux-gnu

arm() {
    PIPELINE_ROUTE_MJS="$1" bash "$cadence" arm --vault "$w/vault" --dry-run 2>&1
}

echo "a router that names a model for each kind"
out="$(arm "$w/route-ok.mjs")" || fail "arm --dry-run failed with a working router: $out"
printf '%s\n' "$out" | grep -qF 'claude opus HIMMEL-Pipeline-Harvest' || fail "the harvest worker did not get the router's pipeline-harvest model"
printf '%s\n' "$out" | grep -qF 'claude haiku HIMMEL-Pipeline-Health' || fail "the health worker did not get the router's pipeline-health model"
printf '%s\n' "$out" | grep -qF 'claude-sonnet-5-5' && fail "a pinned claude-sonnet-5-5 is still in the plan"

echo "a router that fails"
rc=0
out="$(arm "$w/route-fail.mjs")" || rc=$?
echo "rc=$rc"
[ "$rc" -ne 0 ] || fail "arm went ahead with no routed model"
printf '%s\n' "$out" | grep -qF 'route.mjs gave no model' || fail "the refusal does not name the router: $out"

echo "the pin scan over the six one-shot cadence scripts"
[ -f scripts/lanes/test-oneshot-cadence-router.sh ] || fail "the pin scan test is missing"
scan="$(bash scripts/lanes/test-oneshot-cadence-router.sh 2>&1)" || fail "a one-shot cadence script pins a model: $(printf '%s\n' "$scan" | grep '^FAIL' | head -3)"
printf '%s\n' "$scan" | tail -n 1

echo "the default config writer"
lc="scripts/himmelctl/lib/luna-config.js"
[ -f "$lc" ] || fail "luna-config.js missing from the checkout"
printf 'process.stdout.write(JSON.stringify({ model: "stub-" + process.argv[4] }));\n' > "$w/route-kind.mjs" || fail "fixture kind router"
models_of() {
    LUNA_CONFIG_ROUTE_MJS="$1" HOME="$w" node -e '
const m = require(require("path").resolve(process.argv[1])).defaultConfig().luna.cadence.models;
process.stdout.write(JSON.stringify(m));' "$lc" 2>&1
}
got="$(models_of "$w/route-kind.mjs")" || fail "the default config did not build with a working router: $got"
echo "$got"
[ "$got" = '{"harvest":"stub-pipeline-harvest","synthesize":"stub-pipeline-synthesize","health":"stub-pipeline-health"}' ] || fail "the default cadence models are not the router's answer for their own kinds: $got"
rc=0
got="$(models_of "$w/route-fail.mjs")" || rc=$?
echo "rc=$rc"
[ "$rc" -ne 0 ] || fail "the default config was written with no routed model: $got"
printf '%s\n' "$got" | grep -qF 'route.mjs gave no model' || fail "the refusal does not name the router: $got"

echo "the vault enrichment row"
row="$(node scripts/lanes/route.mjs ask --kind vault-enrich --no-lanes 2>&1)" || fail "the router has no vault-enrich row: $(printf '%s' "$row" | head -c 200)"
printf '%s' "$row" | node -e 'const a=JSON.parse(require("fs").readFileSync(0,"utf8"));if(a.alias!=="haiku"||!a.pending||!a.pending.class)process.exit(1)' || fail "the vault-enrich row does not keep Haiku with its class pending"
echo "vault-enrich keeps Haiku, class pending"

echo "EVIDENCE-CLAIM holds"
