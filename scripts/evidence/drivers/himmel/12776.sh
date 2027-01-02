#!/usr/bin/env bash
# evidence: a single mocked Claude review binds to the matching open PR, passes item 22 and passes the shared trust check. Drift, tampering, ineligible judges and branch vetoes fail closed.
# not-shown: live providers, GitHub, delivery, unrelated readiness items, predecessor and disposition checks
# billed-exempt: Check 25 evidence driver exercises stubbed judge-call.sh locally with no live API spend
set -uo pipefail
export HIMMEL_SECRETS_KEYRING=off
fail() { echo "EVIDENCE-CLAIM fails: $*"; exit 1; }
trap 'fail "fixture setup or assertion at line $LINENO"' ERR
refuse() {
    local rc=0 out expected=$1 reason=$2
    shift 2
    out=$("$@" 2>&1) || rc=$?
    [ "$rc" = "$expected" ] && [[ $out == *"$reason"* ]] || fail "expected $expected ($reason), got $rc: $out"
    echo "refused ($rc): $reason"
}
unset HIMMEL_REPO GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY CLAUDE_CODE_SESSION_ID T3_THREAD_ID
w=$(mktemp -d "$HOME/branch-review.XXXXXX") || fail "scratch directory" # prim-ok: the sandbox provides a private disk-backed HOME
trap 'rm -rf "$w"' EXIT
export HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH=$w/lane-policy.json
export HOME=$w TMPDIR=$w HIMMEL_TMP_ROOT=$w/disk HANDOVER_DIR=$w/records HIMMELCTL_CACHE_DIR=$w/cache
export PATH="$w/bin:$PATH" USER_SLUG=tester HIMMEL_ROUTE_LEDGER=$w/routes CR_LEDGER=$w/réview/himmel/.git/cr-critic-scores.jsonl
export T3_THREAD_ID=11111111-2222-3333-4444-555555555555
logs=$w/cache/launch-logs
mkdir -p "$logs" "$w/bin" "$w/disk" "$w/records" "$w/.config/himmel" "$w/réview/himmel/scripts/"{api-lane,handover/chief-kit}
openssl rand -hex 32 > "$w/.config/himmel/go-hmac.key"
chmod 600 "$w/.config/himmel/go-hmac.key"
kit=scripts/handover/chief-kit
cp -R scripts/{lib,lanes,models,cr,guardrails,hooks,chokepoints.json,judge-dir.sh} "$w/réview/himmel/scripts/"
cp scripts/handover/set-impl-family.sh "$w/réview/himmel/scripts/handover/"
cp scripts/api-lane/{judge-call.sh,judge-result.mjs} "$w/réview/himmel/scripts/api-lane/"
cp "$kit"/{write-verdict.sh,residual-lines.sh} "$w/réview/himmel/$kit/"
cp scripts/handover/{write-verdict.sh,residual-lines.sh} "$w/réview/himmel/scripts/handover/"
cat > "$w/réview/himmel/$kit/ready-check.sh" <<'STUB'
SELF_DIR=$(dirname "$0")
PR=7 SHA=$REVIEW_HEAD
snapshot='[{"headRefName":"feat/review"}]'
anchor_primary() { pwd; }
mark_fail() { exit 1; }
STUB
sed -n '/^C22_LINES=/,/^check_lane_gate$/p' "$kit/ready-check.sh" >> "$w/réview/himmel/$kit/ready-check.sh"
printf 'echo "TRUST-PATH: yes"\n' >> "$w/réview/himmel/$kit/ready-check.sh"
cd "$w/réview/himmel" || fail "fixture checkout"
kit="$PWD/$kit"
for f in "$kit/reply-readback.sh" "$kit/cr-disposition.sh" "$kit/chain-plan-core.sh" scripts/api-lane/model-gate.sh; do
    echo 'exit 0' > "$f"
done
cat > "$w/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
    "pr list") case " $* " in
        *" --repo example.org/example/himmel --head feat/review --state all "*) cat "$HOME/list" ;;
        *) exit 1 ;;
    esac ;;
    "pr view") case " $* " in *" --json title "*) echo 'feat(x): [TKT-1] review' ;; *" --json title,body "*) echo '{"title":"feat(x): [TKT-1] review","body":""}' ;; *) cat "$HOME/pr" ;; esac ;;
    "repo view") echo example/himmel ;;
    *) exit 1 ;;
esac
STUB
cat > "$w/bin/jira" <<'STUB'
#!/usr/bin/env bash
case " $* " in *" --json "*) printf '{"key":"%s","fields":{"labels":[]}}\n' "$2"; exit 0 ;; esac
[ "$1" = get ] && printf '%s\tTask\tIn Review\tt\n' "$2"
STUB
chmod +x "$w/bin/gh" "$w/bin/jira"
export JIRA_CMD="$w/bin/jira"
cat > scripts/api-lane/claude-api.sh <<'STUB'
printf '%s\n' "$2" >> "$HOME/prompts"
[ -z "${DIRTY:-}" ] || echo edit >> app
jq -nc --arg h "$REVIEW_HEAD" --arg v "${TRUST:-GO}" --arg l "${STUB_LANE:-GO}" '
    {type:"result",is_error:false,result:("**"+$v+"** for head `"+$h+"`.\nChecked app:1.\n"+
      (if $v=="NO-GO" then "class: shell-parsing\n" else "" end)+
      "**LANE "+$l+"** for head `"+$h+"`.\nR1: scope\nR2: claims\nR3: style\n"+
      (if $l=="NO-GO" then "class: shell-parsing\n" else "" end)+"R4: report")}'
STUB
git init -q -b main
git remote add origin https://example.org/Example/Himmel.git
echo base > app
git add app
git -c user.name=test -c user.email=t@localhost commit -qm base
git update-ref refs/remotes/origin/main HEAD
git checkout -qb feat/review
echo review >> app
git -c user.name=test -c user.email=t@localhost commit -qam review
REVIEW_HEAD=$(git rev-parse HEAD)
export REVIEW_HEAD
h=$REVIEW_HEAD
bash scripts/handover/set-impl-family.sh --model gpt-6.2-sol --source t3:author --actor launcher --worktree "$PWD" >/dev/null
echo 'Review app and check the report.' > "$w/q"
echo '[{"state":"CLOSED","isCrossRepository":true},{"state":"MERGED","isCrossRepository":false}]' > "$w/list"
route() { node scripts/lanes/route.mjs ask --kind judge --phase "$1" --delta-class trust --head "$h" --no-lanes --record | jq -er .route_id; }
r=$(route first)
judge() {
    bash scripts/api-lane/judge-call.sh --branch feat/review --qid "$1" --head "$h" --route-id "$2" --lane-rubric \
        --question-file "$w/q" --model claude-opus-5-6 --effort "${EFFORT:-high}" --max-budget-usd 0.10 "${@:3}"
}
bind_trust() { bash "$kit/../write-verdict.sh" good GO "$h" --bind --pr 7; }
bind_lane() { bash "$kit/../write-verdict.sh" lane-pr7 GO "$h" --lane --bind --source-qid good --pr 7; }
ready() { bash "$kit/ready-check.sh"; }
trust() { bash -c '. scripts/lib/go-gate.sh && go_trust_verdict "$1" good "$2" "$PWD" 7 ""' _ "$HANDOVER_DIR" "$h"; }
art=$(judge good "$r") || { [ ! -f "$art" ] || cat "$art"; fail "branch review refused"; }
jq -e '.status=="RECORDED" and .pr==null and .base=="main" and .branch=="feat/review" and .lane_status=="RECORDED"' "$art" >/dev/null || fail "missing branch or lane evidence"
src=$(jq -r .verdict_path "$art")
lane="$w/records/lane/tester/himmel/verdicts/good/lane.md"
[ -f "$lane" ] || fail "missing lane record"
! grep -q '^R1:' "$src" || fail "separate lane evidence"
[ "$(stat -c %a "$logs/judge-question-good.txt" 2>/dev/null || stat -f %Lp "$logs/judge-question-good.txt")" = 600 ] || fail "question mode"
cmp "$w/q" "$logs/judge-question-good.txt"
grep -q 'repo=example/himmel scope=branch pr=-' "$logs/api-judge-good.log" || fail "origin or scope"
echo 'recorded branch GO and independent lane GO'
git update-ref refs/remotes/origin/feat/review "$h"
echo '[{"state":"OPEN","isCrossRepository":false}]' > "$w/list"
jq -nc --arg h "$h" '{state:"OPEN",headRefName:"feat/review",headRefOid:$h,baseRefName:"main",isCrossRepository:false}' > "$w/open"
for edit in '.state="CLOSED"' '.isCrossRepository=true' '.headRefOid="0000000000000000000000000000000000000000"' '.headRefName="wrong"' '.baseRefName="other"'; do
    echo "$edit"
    jq "$edit" "$w/open" > "$w/pr"
    refuse 6 'must be open in this repo' bind_trust
done
echo '{"headRefName":"feat/review"}' > "$w/pr"
refuse 7 'incomplete PR snapshot' bind_trust
cp "$w/open" "$w/pr"
git remote set-url origin https://example.org/other/himmel.git
refuse 6 'artifact origin does not match' bind_trust
git remote set-url origin https://other.example.org/example/himmel.git
refuse 6 'artifact origin does not match' bind_trust
git remote set-url origin https://example.org/example/himmel.git
mv "$src" "${src%/*}/other.md"
refuse 6 'invalid source mac' bind_trust
mv "${src%/*}/other.md" "$src"
for f in "$logs/judge-call-good.json" "$logs/judge-question-good.txt" "$src"; do
    cp "$f" "$w/save"
    echo edit >> "$f"
    case "$f" in *.json) reason='artifact is missing or was changed' ;; *.txt) reason='question is missing or was changed' ;; *) reason='invalid source mac' ;; esac
    refuse 6 "$reason" bind_trust
    cp "$w/save" "$f"
done
echo 'role=worker branch=feat/review model=claude-opus-5-6' > "$logs/author.log"
refuse 6 'matches author family' bind_trust
echo "role=worker branch=feat/review session_id=$T3_THREAD_ID" > "$logs/author.log"
refuse 6 'written by an author session' bind_trust
rm "$logs/author.log"
cp "$w/routes" "$w/save"
jq -c '.tool_use_id="unresolved"' "$w/save" > "$w/routes"
refuse 6 'unresolved judge run' bind_trust
cp "$w/save" "$w/routes"
refuse 1 'no verdict under' ready
bind_trust >/dev/null || fail "trust bind"
echo "bound trust to PR 7"
ready | grep -F '[PASS] 22.' | grep -F 'judge good ruled GO' || fail "item 22 with the judge's GO alone"
bind_lane >/dev/null || fail "lane bind"
echo "bound lane to PR 7"
ready | grep -F '[PASS] 22.' | grep -F 'lane verdict GO' || fail "item 22"
trust >/dev/null || fail "the shared trust check"
echo "the shared trust check takes the verdict"
git remote set-url origin https://mirror.example.org/example/himmel.git
refuse 2 'artifact origin does not match' trust
refuse 1 'artifact origin does not match' ready
git remote set-url origin https://example.org/example/himmel.git
[ "$(grep -c '^You are a judge' "$w/prompts")" = 1 ] || fail "extra judge call"
cp "$lane" "$w/lane"
echo edit >> "$lane"
ready | grep -F '[PASS] 22.' | grep -F 'judge good ruled GO' || fail "a changed lane record next to the judge's GO"
mv "${src%/*}/bind-pr7-$h.md" "$w/bound"
refuse 1 'lane GO is missing or was changed' ready
mv "$w/bound" "${src%/*}/bind-pr7-$h.md"
cp "$w/lane" "$lane"
echo edit >> "$logs/judge-question-good.txt"
refuse 2 'question is missing or was changed' trust
cp "$w/q" "$logs/judge-question-good.txt"
refuse 2 'an open PR exists' judge blocked "$r"
echo '[]' > "$w/list"
r2=$(route re-judge) || fail "second route"
rm "$w/list"
refuse 2 'PR list is unreadable' judge blocked "$r2"
echo '[{"state":"CLOSED","isCrossRepository":false}]' > "$w/list"
refuse 2 'closed PR' judge blocked "$r2"
echo '[]' > "$w/list"
echo edit >> app
refuse 2 'worktree must be clean' judge dirty "$r2"
git show HEAD:app > app
rc=0
stale=$(DIRTY=1 judge stale "$r2") || rc=$?
[ "$rc" = 3 ] || fail "dirty worktree after review"
jq -e '.status=="STALE" and .verdict_path==null' "$stale" >/dev/null
git show HEAD:app > app
refuse 2 'cannot be used with --pr' judge both "$r2" --base main --pr 7
refuse 2 'needs a routed anthropic judge' judge wrong "$r2" --model gemini-4-carbon
refuse 2 'branch does not resolve' judge wrong "$r2" --head "$(git rev-parse main)"
git remote set-url origin invalid
refuse 2 'cannot read the origin' judge wrong "$r2"
git remote set-url origin https://example.org/example/himmel.git
echo 'role=worker branch=feat/review model=claude-opus-5-6' > "$logs/author.log"
refuse 2 'matches author family' judge weak "$r2"
rm "$logs/author.log"
EFFORT=low refuse 2 'review effort low is below' judge weak "$r2"
export HIMMELCTL_CACHE_DIR=$w/other HANDOVER_DIR=$w/other-records
mkdir "$HANDOVER_DIR"
partial=$(STUB_LANE=bad judge partial "$r2") || fail "trust without a valid lane"
jq -e '.status=="RECORDED" and .lane_status=="MISSING"' "$partial" >/dev/null
[ ! -d "$HANDOVER_DIR/lane" ]
direct=$(judge direct "$r" --pr 7) || fail "PR-mode single pass"
jq -e '.status=="RECORDED" and .lane_status=="RECORDED" and .base==null' "$direct" >/dev/null
ready | grep -F '[PASS] 22.' | cut -d ';' -f 1 || fail "PR-mode item 22"
export HIMMELCTL_CACHE_DIR=$w/cache HANDOVER_DIR=$w/records
TRUST=NO-GO STUB_LANE=NO-GO judge veto "$r2" >/dev/null || fail "branch veto"
echo '[{"state":"OPEN","isCrossRepository":false}]' > "$w/list"
refuse 6 'holds a NO-GO for head' bind_trust
refuse 6 'holds a NO-GO for head' bind_lane
refuse 1 'NO-GO for head' ready
history=$(bash scripts/judge-dir.sh --branch feat/history) || fail "lane scratch"
umask 077
echo 'class: shell-parsing' > "$history/old"
printf 'R1: one\nR2: two\nR3: three\nR4: four\n' >> "$history/old"
old=$(git rev-parse main)
lane_write() {
    bash "$kit/../write-verdict.sh" history "$1" "$2" --lane --branch feat/history --base main --model claude-opus-5-6 --effort high --evidence-file "$history/old"
}
lane_write NO-GO "$old" >/dev/null || fail "earlier lane rejection"
corrected=$(lane_write GO "$h") || fail "corrected lane verdict"
[ "${corrected##*/}" = lane.md ] || fail "corrected lane path"
[ -f "${corrected%/*}/lane-$old.md" ] || fail "lost lane rejection"
echo 'EVIDENCE-CLAIM holds'
