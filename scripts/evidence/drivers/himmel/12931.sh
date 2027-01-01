#!/usr/bin/env bash
# evidence: coderabbit-local's judge disposition accepts a signed branch-scoped API judge GO for a head with no PR, and refuses it on another branch or with an edited question
# verify: fix
# mutate: scripts/cr/coderabbit-local.mjs::branch-disposition "$rel"
# not-shown: a live judge call and a live review by the CodeRabbit CLI (https://docs.coderabbit.ai/cli); the judge records are written by hand and signed with a fixture key, and the other refusals are in scripts/lib/test-verify-judge-route.sh
# billed-exempt: the driver signs hand-written judge records locally and makes no API call
set -u
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

src="${EVIDENCE_REPO:-$PWD}"
src="$(cd "$src" && pwd -P)" || fail "no checkout"
# shellcheck disable=SC1091
. "$src/scripts/lib/prim.sh" || fail "setup: prim.sh"
w="$(tmpdir)" || fail "no scratch directory"
trap 'rm -rf "$w"' EXIT
anchor="$w/himmel"
mkdir -p "$w/fh/.config/himmel" "$anchor" "$w/repo" "$w/cache/launch-logs" "$w/handover" "$w/tmp-root"
export HOME="$w/fh" GIT_CONFIG_GLOBAL="$w/fh/.gitconfig" GIT_CONFIG_NOSYSTEM=1
unset DBUS_SESSION_BUS_ADDRESS CR_LEDGER HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY HIMMEL_CONSOLE_JUDGE T3_THREAD_ID
git config --global user.name fixture
git config --global user.email fixture
git config --global init.defaultBranch main
printf '%064d\n' 1 > "$w/fh/.config/himmel/go-hmac.key"
chmod 600 "$w/fh/.config/himmel/go-hmac.key"
export HANDOVER_DIR="$w/handover" USER_SLUG=tuser HIMMELCTL_CACHE_DIR="$w/cache" HIMMEL_TMP_ROOT="$w/tmp-root"
export HIMMEL_ROUTE_LEDGER="$w/routes" HIMMEL_REPO="$w/repo" CR_LEDGER="$w/repo/.git/cr-critic-scores.jsonl"
export HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$w/fh/policy.json"
logs="$w/cache/launch-logs"
judge_session=11111111-2222-3333-4444-555555555555

cp -R "$src/scripts/." "$anchor/scripts/" || fail "setup: anchor copy"
git init -q "$anchor" || fail "setup: anchor repository"
# shellcheck disable=SC1091
. "$anchor/scripts/lib/himmel-tmp.sh" || fail "setup: himmel-tmp.sh"
jroot="$(himmel_judge_scratch_root)" || fail "setup: judge scratch root"
{ mkdir -p "$jroot" && chmod 700 "$jroot"; } || fail "setup: judge scratch dir"
jev="$(TMPDIR="$jroot" tmpdir)" || fail "setup: judge evidence dir"
trap 'rm -rf "$w" "$jev"' EXIT

git init -q "$w/repo" || fail "setup: repository"
cd "$w/repo" || fail "setup: cd"
git commit -q --allow-empty -m seed || fail "setup: seed"
git remote add origin https://example.org/Example/Himmel.git
git update-ref refs/remotes/origin/main HEAD
git checkout -q -b feat/cross || fail "setup: branch"
echo change > a.txt
git add a.txt || fail "setup: add"
git commit -q -m change || fail "setup: commit"
head="$(git rev-parse HEAD)"
bash "$anchor/scripts/handover/set-impl-family.sh" --model gpt-6.2-sol --source t3:author-1 --actor launcher --worktree "$w/repo" >/dev/null || fail "setup: author family"
judge_route="$(node "$anchor/scripts/lanes/route.mjs" ask --kind judge --phase first --delta-class trust --head "$head" --no-lanes --record | jq -er .route_id)" || fail "setup: route"
# shellcheck disable=SC1091
. "$anchor/scripts/lib/go-gate.sh" || fail "setup: go-gate.sh"
origin="$(go_origin_slug "$w/repo" --qualified | tr '[:upper:]' '[:lower:]')" || fail "setup: origin"

printf 'ruling\n' > "$jev/q1.md"
env CLAUDE_CODE_SESSION_ID="$judge_session" bash "$anchor/scripts/handover/chief-kit/write-verdict.sh" q1 GO "$head" \
    --branch feat/cross --base main --evidence-file "$jev/q1.md" --model gemini-4-carbon --effort high --provider gemini --route-id "$judge_route" >"$w/wv.out" 2>&1 ||
    fail "setup: write-verdict"
record="$(sed -n '$p' "$w/wv.out")"
[ -f "$record" ] || fail "setup: verdict record"
printf 'Is the change sound?\n' > "$logs/judge-question-q1.txt"
qsha="$(_go_sha256 < "$logs/judge-question-q1.txt")"
jq -nc --arg head "$head" --arg path "$record" --arg q "$qsha" --arg origin "$origin" \
    '{qid:"q1",pr:null,base:"main",branch:"feat/cross",head:$head,verdict_head:$head,status:"RECORDED",model:"gemini-4-carbon",verdict:"GO",verdict_path:$path,question_sha256:$q,origin:$origin}' \
    > "$logs/judge-call-q1.json"
line="lane=api-gemini role=judge session_id=$judge_session route_id=$judge_route model=gemini-4-carbon asked_effort=high provider=gemini repo=${origin#*/} scope=branch pr=- head=$head branch=feat/cross base=main qid=q1 verdict=GO verdict_sha256=$(_go_sha256 < "$record") artifact_sha256=$(_go_sha256 < "$logs/judge-call-q1.json") question_sha256=$qsha lane_verdict=none lane_sha256=none"
printf '%s mac=%s\n' "$line" "$(go_msg_mac himmel-api-judge-v2 "$line")" > "$logs/api-judge-q1.log"

ask() {
    # shellcheck disable=SC2016
    node --input-type=module -e '
const [mod, root, head, anchor] = process.argv.slice(2);
const { judgeDisposition } = await import(mod);
const out = judgeDisposition(root, head, anchor);
console.log(out.by ? `accepted ${out.by}` : `refused ${out.refused}`);
' -- /dev/null "$src/scripts/cr/coderabbit-local.mjs" "$w/repo" "$head" "$anchor" 2>&1
}

bad=""
expect() {
    local label=$1 want=$2 out
    out="$(ask)"
    # shellcheck disable=SC2254
    case "$out" in
        $want) echo "ok   $label" ;;
        *) echo "FAIL $label: ${out:0:200}"; bad="$bad $label" ;;
    esac
}

expect branch-go-accepted 'accepted judge:q1/*'
git checkout -q -b feat/other || fail "setup: other branch"
expect other-branch-refused 'refused q1/*is not bound to branch feat/other*'
git checkout -q feat/cross || fail "setup: back"
echo edited >> "$logs/judge-question-q1.txt"
expect edited-question-refused 'refused q1/*question*'

[ -z "$bad" ] || fail "${bad# }"
echo "EVIDENCE-CLAIM holds"
