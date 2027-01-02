#!/usr/bin/env bash
# evidence: the router picks GPT-6.2 Sol for a codex-t3 implement call with no preference, and GPT-6.3 Astra once models.gpt names it
# not-shown: a live Codex T3 launch, the claude-codex launcher default and the max or persistent efforts
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
w="$(mktemp -d "${HOME:?}/ev-12733.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT
export HOME="$w" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$w/no-lane-policy.json"

route="scripts/lanes/route.mjs"
[ -f "$route" ] || fail "router missing from the checkout"
mkdir -p "$w/none" "$w/astra" || fail "fixture folders"
printf '{"models":{"gpt":"gpt-6.3-astra"}}\n' > "$w/astra/config.json" || fail "fixture config"

pick() {
    HIMMEL_CONFIG_DIR="$1" node "$route" ask --kind implement --lane codex-t3 --no-lanes \
        | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>process.stdout.write(JSON.parse(s).model))'
}

echo "control: no models.gpt preference"
m="$(pick "$w/none")" || fail "the router failed with no config"
echo "picked: $m"
[ "$m" = "gpt-6.2-sol" ] || fail "the default pick is $m, not gpt-6.2-sol"

echo "with models.gpt set to gpt-6.3-astra"
m="$(pick "$w/astra")" || fail "the router failed with the preference set"
echo "picked: $m"
[ "$m" = "gpt-6.3-astra" ] || fail "the preference did not move the pick to gpt-6.3-astra (picked $m)"
echo "EVIDENCE-CLAIM holds"
exit 0
