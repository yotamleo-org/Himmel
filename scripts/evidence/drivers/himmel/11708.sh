#!/usr/bin/env bash
# evidence: the scheduled pipeline cadence takes each worker's model from the router, refuses to arm when the router gives none, and no one-shot cadence script keeps a pinned model
# verify: feature
# mutate: scripts/luna/pipeline-cadence.sh::HARVEST_MODEL="$(route_model draft)"
# not-shown: https://github.com/yotamleo-org/Himmel
set -u

fail() { echo "EVIDENCE-CLAIM fails: $(printf '%s' "$1" | tr '\n' ' ')"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
w="$(mktemp -d "${HOME:?}/ev-11708.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT

cadence="scripts/luna/pipeline-cadence.sh"
[ -f "$cadence" ] || fail "pipeline-cadence.sh missing from the checkout"
command -v node >/dev/null || fail "no node"
mkdir -p "$w/vault" "$w/bin" || fail "fixture folders"
printf 'process.stdout.write(JSON.stringify({ model: process.argv[4] === "draft" ? "opus" : "haiku" }));\n' > "$w/route-ok.mjs" || fail "fixture router"
printf 'process.exit(3);\n' > "$w/route-fail.mjs" || fail "fixture failing router"
printf '#!/bin/sh\nexit 0\n' > "$w/bin/claude" || fail "fixture claude"
chmod +x "$w/bin/claude" || fail "fixture claude mode"

export PATH="$w/bin:$PATH" PIPELINE_CRONTAB=true PIPELINE_BAT_DIR=$w/bat OSTYPE=linux-gnu

arm() {
    PIPELINE_ROUTE_MJS="$1" bash "$cadence" arm --vault "$w/vault" --dry-run 2>&1
}

echo "a router that names a model for each kind"
out="$(arm "$w/route-ok.mjs")" || fail "arm --dry-run failed with a working router: $out"
printf '%s\n' "$out" | grep -qF 'claude opus HIMMEL-Pipeline-Harvest' || fail "the harvest worker did not get the router's draft model"
printf '%s\n' "$out" | grep -qF 'claude haiku HIMMEL-Pipeline-Health' || fail "the health worker did not get the router's extract model"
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

echo "EVIDENCE-CLAIM holds"
