#!/usr/bin/env bash
# evidence: Astra passes judge gate, policy reroutes to Sol, same-family opt-in works, guard blocks writes!
# not-shown: Live provider calls, signing and T3 transcripts.
# billed-exempt: the judge bridge stops at an invalid budget before any request
# mutate: scripts/lib/judge-calibration.mjs::Object.assign(entry, patch);
set -Euo pipefail
trap 'echo "fixture error at $LINENO"; exit 2' ERR
fail() { echo "EVIDENCE-CLAIM fails: $*"; exit 1; }
root=$PWD
w=$(mktemp -d "${TMPDIR:?}/lane-policy.XXXXXX") || exit 2 # prim-ok: isolated recorder scratch repository
trap 'rm -rf "$w"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export HOME=$w HIMMEL_TMP_ROOT=$w/disk HIMMELCTL_CACHE_DIR=$w/cache HIMMEL_ROUTE_LEDGER=$w/routes
export HIMMEL_REPO=$w/himmel CR_LEDGER=$w/himmel/.git/cr-critic-scores.jsonl
mkdir -p "$w/.config/himmel" "$w/cache/launch-logs" "$w/disk"
openssl rand -hex 32 > "$w/.config/himmel/go-hmac.key"
chmod 600 "$w/.config/himmel/go-hmac.key"
policy=$w/lane-policy.json
export HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH=$policy
git init -qb feat/example "$HIMMEL_REPO"
cd "$HIMMEL_REPO" || exit 2
git -c user.name=test -c user.email=test commit --allow-empty -qm example
head=$(git rev-parse HEAD)
bash "$root/scripts/handover/set-impl-family.sh" --model gpt-6.2-sol --source t3:author --actor launcher --worktree "$PWD" >/dev/null
route() {
    node "$root/scripts/lanes/route.mjs" ask --kind judge --phase first --delta-class trust --head "$head" --no-lanes --exclude-family anthropic "$@"
}
first=$(route --record) || fail "no cross-family judge for an Anthropic author"
jq -e '.model=="gpt-6.3-astra" and .effort=="high"' <<<"$first" || fail "Astra missing"
id=$(jq -er .route_id <<<"$first")
echo 'Review this change.' > "$w/question"
rc=0
out=$(bash "$root/scripts/api-lane/judge-call.sh" --qid example --pr 1 --head "$head" --question-file "$w/question" \
    --model gpt-6.3-astra --effort high --max-budget-usd 0 2>&1) || rc=$?
[[ $rc == 2 && $out == *"--max-budget-usd must be above 0"* ]] || fail "Astra did not reach the budget guard"
preflight() {
    node "$root/scripts/lib/verify-judge-route.mjs" --api-preflight "$id" "$head" openai gpt-6.3-astra high feat/example example 11111111-2222-3333-4444-555555555555
}
rc=0
out=$(preflight) || rc=$?
[[ $rc == 2 && $out == *"matches author family"* ]] || fail "same-family default"
opus=$(bash "$root/scripts/lib/supported-models.sh" list --family opus --lane claude) && [ -n "$opus" ] || fail "setup: the model list names no Opus"
jq -Rn '{models:([inputs|{key:("anthropic/"+.),value:{denied_kinds:["judge"]}}]|from_entries),
    judge_fallback:{order:[{provider:"openai",model:"gpt-6.3-astra"}],allow_same_family_fallback:true}}' <<<"$opus" > "$policy"
rc=0
out=$(preflight) || rc=$?
[[ $rc == 2 && $out == *"provenance"* ]] || fail "unmarked route was accepted"
id=$(node "$root/scripts/lanes/route.mjs" ask --kind judge --phase first --delta-class trust --head "$head" --no-lanes --api --record --exclude-family openai-codex | jq -er .route_id) || fail "no fallback route"
[[ $(preflight) == same_family_fallback=true ]] || fail "unmarked or refused opt-in"
echo '{"models":{"gpt-6.3-astra":{"denied_kinds":["judge"]}}}' > "$policy"
route | jq -e '.model=="gpt-6.2-sol"' || fail "operator denial did not select Sol"
rc=0
jq -nc --arg p "$policy" '{tool_name:"Write",tool_input:{file_path:$p}}' | bash "$root/scripts/hooks/block-himmel-config-writes.sh" 2>"$w/guard" || rc=$?
if [[ $rc != 2 ]] || ! grep -q lane-policy "$w/guard"; then fail "policy write guard"; fi
echo "EVIDENCE-CLAIM holds"
