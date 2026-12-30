#!/usr/bin/env bash
# evidence: each one-shot site has its own router row that answers the model and effort the site used before the row and names the site in the route ledger, the context probe and a bridge session start on the router's answer or not at all, the scheduled pipeline cadence takes each worker's model from the row of that worker and refuses to arm when the router gives none, no one-shot cadence script keeps a pinned model, the default config writer asks the router for its cadence models and stops when it gets none, the vault enrichment script has a pending router row that keeps its Haiku model, the graph batch client prints the model ids of the routing table, and the chief doc carries the helper table the router prints
# verify: feature
# mutate: scripts/lanes/route.mjs::rows.push(`| The one hard call |
# not-shown: https://github.com/yotamleo-org/Himmel
set -u

fail() { echo "EVIDENCE-CLAIM fails: $(printf '%s' "$1" | tr '\n' ' ')"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE HIMMEL_LANE_POLICY_PATH
w="$(mktemp -d "${HOME:?}/ev-11708.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT

cadence="scripts/luna/pipeline-cadence.sh"
[ -f "$cadence" ] || fail "pipeline-cadence.sh missing from the checkout"
command -v node >/dev/null || fail "no node"
mkdir -p "$w/vault" "$w/bin" || fail "fixture folders"
printf 'const m = "stub-" + process.argv[4]; process.stdout.write(JSON.stringify({ model: m, alias: m, effort_sent: "low", route_id: "0123456789ab" }));\n' > "$w/route-ok.mjs" || fail "fixture router"
printf 'process.exit(3);\n' > "$w/route-fail.mjs" || fail "fixture failing router"
printf '#!/bin/sh\nexit 0\n' > "$w/bin/claude" || fail "fixture claude"
chmod +x "$w/bin/claude" || fail "fixture claude mode"

export PATH="$w/bin:$PATH" PIPELINE_CRONTAB=true PIPELINE_BAT_DIR=$w/bat OSTYPE=linux-gnu

arm() {
    PIPELINE_ROUTE_MJS="$1" bash "$cadence" arm --vault "$w/vault" --dry-run 2>&1
}

echo "the site rows"
export HIMMEL_ROUTE_LEDGER="$w/route-ledger.jsonl" HIMMEL_POLICY_FOLLOWS_HOME=1
while read -r kind want; do
    got="$(HOME="$w" node scripts/lanes/route.mjs ask --kind "$kind" --no-lanes --record)" || fail "the router has no row for the site kind $kind"
    got="$(printf '%s' "$got" | node -e 'const a=JSON.parse(require("fs").readFileSync(0,"utf8"));process.stdout.write(a.alias+" "+a.effort_sent)')" || fail "the answer for $kind does not read"
    echo "$kind: $got"
    [ "$got" = "$want" ] || fail "$kind answers '$got', and the site used '$want' before the row"
done <<'ROWS'
dependabot-judge sonnet medium
steering-cull sonnet null
compound-distill sonnet null
pipeline-harvest sonnet null
pipeline-synthesize sonnet null
pipeline-health haiku null
clip-relevance sonnet null
graph-map sonnet high
telegram-run opus medium
context-probe haiku null
ROWS
named="$(node -e 'process.stdout.write(require("fs").readFileSync(process.argv[1],"utf8").trim().split("\n").map((l)=>JSON.parse(l).asked.kind).join(" "))' "$HIMMEL_ROUTE_LEDGER")" || fail "the route ledger does not read"
[ "$named" = "dependabot-judge steering-cull compound-distill pipeline-harvest pipeline-synthesize pipeline-health clip-relevance graph-map telegram-run context-probe" ] || fail "the ledger does not name each site: $named"

echo "the context probe"
probe() {
    PROBE="$PWD/scripts/lanes/profile-context-probe.mjs" CONTEXT_PROBE_ROUTE_MJS="$1" node --input-type=module -e 'const { routedModelArgs } = await import(process.env.PROBE); process.stdout.write(routedModelArgs().join(" "));' 2>"$w/probe.err"
}
got="$(probe "$w/route-ok.mjs")" || fail "the context probe takes no routed model: $(cat "$w/probe.err")"
echo "$got"
[ "$got" = "--model stub-context-probe --effort low" ] || fail "the context probe does not pass the router's answer: $got"
got="$(probe "$w/route-fail.mjs")" && fail "the context probe goes on with no routed model: $got"

echo "the bridge session"
command -v bun >/dev/null || fail "no bun"
bridge() {
    TELEGRAM_CLAUDE_MODEL="" TELEGRAM_ROUTE_MJS="$1" HOME="$w" bun -e 'const { spawnSpec } = await import(process.argv[1]); const s = await spawnSpec("p"); process.stdout.write([...s.cmd, s.env.CLAUDE_CODE_EFFORT_LEVEL, s.routeId].join(" "));' "$PWD/scripts/telegram/run.ts" 2>&1
}
got="$(bridge "$w/route-ok.mjs")" || fail "a bridge session does not start on the routed model: $got"
echo "$got"
[ "$got" = "claude --model stub-telegram-run p low 0123456789ab" ] || fail "a bridge session does not take the router's model, effort and route id: $got"
got="$(bridge "$w/route-fail.mjs")" && fail "a bridge session starts with no routed model: $got"

echo "a router that names a model for each kind"
out="$(arm "$w/route-ok.mjs")" || fail "arm --dry-run failed with a working router: $out"
printf '%s\n' "$out" | grep -qF 'claude stub-pipeline-harvest HIMMEL-Pipeline-Harvest' || fail "the harvest worker did not get the model of its own row"
printf '%s\n' "$out" | grep -qF 'claude stub-pipeline-health HIMMEL-Pipeline-Health' || fail "the health worker did not get the model of its own row"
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
[ "$got" = '{"harvest":"stub-pipeline-harvest","synthesize":"stub-pipeline-synthesize","health":"stub-pipeline-health"}' ] || fail "the default cadence models are not the router's answer for the pipeline workers: $got"
rc=0
got="$(models_of "$w/route-fail.mjs")" || rc=$?
echo "rc=$rc"
[ "$rc" -ne 0 ] || fail "the default config was written with no routed model: $got"
printf '%s\n' "$got" | grep -qF 'route.mjs gave no model' || fail "the refusal does not name the router: $got"

echo "the vault enrichment row"
row="$(node scripts/lanes/route.mjs ask --kind vault-enrich --no-lanes 2>&1)" || fail "the router has no vault-enrich row: $(printf '%s' "$row" | head -c 200)"
printf '%s' "$row" | node -e 'const a=JSON.parse(require("fs").readFileSync(0,"utf8"));if(a.alias!=="haiku"||!a.pending||!a.pending.class)process.exit(1)' || fail "the vault-enrich row does not keep Haiku with its class pending"
echo "vault-enrich keeps Haiku, class pending"

echo "the copies outside the table"
got="$(node scripts/graphify/semantic-batch.mjs models 2>&1)" || fail "the graph batch client prints no model map: $got"
echo "$got"
node -e 'const t=JSON.parse(require("fs").readFileSync("scripts/lanes/routing-table.json","utf8")).alias,m=JSON.parse(process.argv[1]);for(const a of ["haiku","sonnet","opus"])if(!m[a]||m[a]!==t[a])process.exit(1)' "$got" || fail "the graph batch client holds another model id than the routing table: $got"
node scripts/lanes/route.mjs table --helper-doc > "$w/helpers.md" 2>&1 || fail "the router prints no helper table: $(head -c 200 "$w/helpers.md")"
grep -qF "| \`general-purpose\` |" "$w/helpers.md" || fail "the helper table has no row for the one hard call"
sed -n '/<!-- helper-table:start -->/,/<!-- helper-table:end -->/p' docs/handover/running-a-chief.md | grep -v '<!-- helper-table:' > "$w/doc.md"
cmp -s "$w/helpers.md" "$w/doc.md" || fail "the helper table in running-a-chief.md is not the table the router prints"
echo "helper table: $(wc -l < "$w/helpers.md" | tr -d ' ') lines, equal"

echo "EVIDENCE-CLAIM holds"
