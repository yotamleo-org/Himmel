#!/usr/bin/env bash
# evidence: gemini-helium is priced, resolves in the model ladder and takes the Gemini leaf and bounded standard routes, and gemini-4-hydrogen no longer takes a routed launch.
# verify: feature
# not-shown: a live Antigravity thread on gemini-helium (https://aistudio.google.com/docs/models/gemini-helium), or a run on macOS
# mutate: scripts/lanes/lanes.json::{ "id": "gemini-helium", "model_class": "standard", "class_efforts": { "leaf": ["low", "medium"], "standard": ["medium", "high", "xhigh"] }, "chains": ["impl", "think", "helper"], "denied_kinds": ["build", "ui-implement", "critic-spec", "critic-plan", "review", "judge", "audit", "spec", "design", "closure-round", "release-manager", "chief", "chief-coordination", "chief-judgement", "chief-operator", "hard-call"], "efforts": ["low", "medium", "high", "xhigh"], "evidence": "decision 2156", "quota": { "bank": "antigravity-gemini", "accessPaths": [{ "kind": "subscription", "windows": ["5h", "weekly"] }], "activeAccessPath": 0 } },
# billed-exempt: reads the local registry, price table and router; no model call is made
set -u

w="$(mktemp -d "${TMPDIR:?}/ev-13048.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
export HOME="$w" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$w/no-lane-policy.json"
export HIMMEL_ROUTE_LEDGER="$w/route-ledger.jsonl"
bad=""

echo "1. price per million tokens: input output cache-read batch-input batch-output"
price="$(node --input-type=module -e '
const { pathToFileURL } = await import("node:url");
const m = await import(pathToFileURL(process.cwd() + "/scripts/lanes/model-price.mjs").href);
const r = m.apiPriceFor("gemini", "gemini-helium", m.loadPrices());
console.log(r ? [r.input, r.output, r.cacheRead, r.api.batchInput, r.api.batchOutput].join(" ") : "UNPRICED");
' 2>&1)"
echo "   $price"
[ "$price" = "1.5 7.5 0.075 0.75 3.75" ] || bad="$bad price"

echo "2. the Gemini model of the same tier as Haiku"
same="$(node scripts/lanes/route.mjs ladder same claude-haiku-5-5 --family gemini 2>&1 | jq -r '.model // "none"' 2>&1)"
echo "   $same"
[ "$same" = "gemini-helium" ] || bad="$bad ladder"

verify() {
    local want="$1" kind="$2" model="$3" effort="$4" rc
    node scripts/lanes/route.mjs verify --helper --route-line "ROUTE: $kind" --model "$model" --effort "$effort" --instance antigravity >/dev/null 2>&1
    rc=$?
    echo "   ROUTE: $kind  $model $effort  exit $rc"
    [ "$rc" -eq "$want" ] || bad="$bad $kind-$model-exit-$rc"
}
echo "3. routed launches (exit 0 passes, exit 1 is refused)"
verify 0 extract gemini-helium medium
verify 0 implement gemini-helium medium
verify 1 build gemini-helium high
verify 1 extract gemini-4-hydrogen medium

if [ -n "$bad" ]; then
    echo "EVIDENCE-CLAIM fails:$bad"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
