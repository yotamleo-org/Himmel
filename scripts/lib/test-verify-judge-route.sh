#!/usr/bin/env bash
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
JUDGE_CALL="$REPO/scripts/api-lane/judge-call.sh"
VERIFY="$REPO/scripts/lib/verify-judge-route.mjs"
ROUTE_JS="$REPO/scripts/lanes/route.mjs"
GO_GATE="$REPO/scripts/lib/go-gate.sh"
SET_FAMILY="$REPO/scripts/handover/set-impl-family.sh"

[ "${HIMMEL_JS_JOBS_RUN:-}" = 1 ] || bash "$REPO/scripts/lib/js-tests-end.sh" -- node --test "$REPO/scripts/api-lane/readonly-tools.test.mjs" || exit 1

# shellcheck source=scripts/lib/himmel-tmp.sh
. "$HERE/himmel-tmp.sh"
TMP="$(himmel_tmp_mkdir verify-judge-route-api)" || exit 1
SERVER_PID=""
cleanup() {
    [ -z "$SERVER_PID" ] || kill "$SERVER_PID" 2>/dev/null
    rm -rf "$TMP"
}
trap cleanup EXIT

pass=0 fail=0
ok() { pass=$((pass + 1)); echo "  ok   $1"; }
bad() { fail=$((fail + 1)); echo "  FAIL $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got [$2], want [$3])"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (missing [$3] in [$2])" ;; esac; }

export HOME="$TMP/home"
unset HIMMEL_POLICY_FOLLOWS_HOME HIMMEL_LANE_POLICY_PATH
export FAKE_ACCOUNT_HOME="$TMP/account" NODE_OPTIONS="--require=\"$REPO/scripts/evidence/fixtures/fake-account-home.cjs\""
if [ "$(node -p 'require("os").userInfo().homedir')" != "$TMP/account" ]; then
    echo "FAIL: 0. the account home is not the scratch one, so nothing else runs" >&2
    exit 1
fi
ok "0. the account home is the scratch one"
export HANDOVER_DIR="$TMP/handover"
export HIMMELCTL_CACHE_DIR="$TMP/cache"
export HIMMEL_TMP_ROOT="$TMP/disktmp"
export TMPDIR="$TMP"
export HIMMEL_ROUTE_LEDGER="$TMP/route-ledger.jsonl"
export USER_SLUG="tuser"
export CLAUDE_CODE_SESSION_ID="11111111-2222-3333-4444-555555555555"
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_JUDGE HIMMEL_CONSOLE_JUDGE_NOVERDICT HIMMEL_CONSOLE_RELAY HIMMEL_SIGNER \
    HIMMEL_ROUTE_ID T3_THREAD_ID HIMMEL_API_CHAIN HIMMEL_API_FALLBACK ANTHROPIC_API_KEY ANTHROPIC_BASE_URL HIMMEL_TEST_FIXTURE

LOGS="$HIMMELCTL_CACHE_DIR/launch-logs"
mkdir -p "$HOME/.config/himmel" "$HOME/.claude/himmel" "$HANDOVER_DIR" "$LOGS" "$HIMMEL_TMP_ROOT"
: > "$HOME/.claude/himmel/.env"
printf '%s\n' "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" > "$HOME/.config/himmel/go-hmac.key"
chmod 600 "$HOME/.config/himmel/go-hmac.key"

FX="$TMP/himmel"
mkdir -p "$FX"
(
    cd "$FX" \
        && git -c init.defaultBranch=main init -q \
        && git config user.email test@example.test \
        && git config user.name test \
        && git config commit.gpgsign false \
        && git remote add origin "$(git -C "$REPO" remote get-url origin)" \
        && printf 'base\n' > app.sh \
        && git add app.sh \
        && git commit -qm "chore: base" \
        && git update-ref refs/remotes/origin/main HEAD || exit 1
    for br in feat/codex-work feat/gemini-work; do
        git checkout -q -b "$br" main \
            && printf '# %s\n' "$br" >> app.sh \
            && git commit -qam "feat: $br" || exit 1
    done
) || { echo "FATAL: fixture git setup failed"; exit 1; }

SHA="$(git -C "$FX" rev-parse feat/codex-work)"
SHA_GEMINI="$(git -C "$FX" rev-parse feat/gemini-work)"
export CR_LEDGER="$FX/.git/cr-critic-scores.jsonl"
export HIMMEL_REPO="$FX"
git -C "$FX" checkout -q feat/codex-work
bash "$SET_FAMILY" --model gpt-6.2-sol --source "t3:author-codex-1" --actor launcher --worktree "$FX" >/dev/null || { echo "FATAL: set-impl-family codex"; exit 1; }
git -C "$FX" checkout -q feat/gemini-work
bash "$SET_FAMILY" --model gemini-4-neon --source "t3:author-gemini-1" --actor launcher --worktree "$FX" >/dev/null || { echo "FATAL: set-impl-family gemini"; exit 1; }

cat > "$TMP/server.mjs" <<'EOF'
import { createServer } from 'node:http';
import { writeFileSync } from 'node:fs';
const server = createServer((req, res) => {
  let raw = '';
  req.on('data', c => { raw += c; });
  req.on('end', () => {
    const body = JSON.parse(raw);
    if (body.tools?.[0]?.functionDeclarations.map(t => t.name).join(',') !== 'Read,Glob,Grep') {
      res.writeHead(400).end();
      return;
    }
    const head = /head ([0-9a-f]{40})/.exec(body.contents[0].parts[0].text)[1];
    const veto = raw.includes('VETO-FIXTURE');
    const text = `**${veto ? 'NO-GO' : 'GO'}** for head \`${head}\`.\n\n${veto ? 'class: option-parsing\n\n' : ''}Checked the diff.\n`;
    res.writeHead(200, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify({ candidates: [{ content: { role: 'model', parts: [{ text }] }, finishReason: 'STOP' }],
      usageMetadata: { promptTokenCount: 1000, candidatesTokenCount: 400, totalTokenCount: 1400 },
      modelVersion: 'gemini-4-carbon', responseId: 'resp_1' }));
  });
});
server.listen(0, '127.0.0.1', () => writeFileSync(process.argv[2], String(server.address().port)));
EOF
node "$TMP/server.mjs" "$TMP/port" &
SERVER_PID=$!
for _ in $(seq 1 100); do [ -s "$TMP/port" ] && break; sleep 0.1; done
[ -s "$TMP/port" ] || { echo "FATAL: fake provider did not start"; exit 1; }

printf '{"version":1,"ledger_path":"%s","enforce_budget":true,"accounts":{"A":{"organization_id":"org-test","cycle_id":"c1","cap_usd":"5.000000"}}}\n' \
    "$TMP/credit-ledger.json" > "$TMP/credit.json"
printf 'GEMINI_API_KEY=AIzaSyDUMMYdummyDUMMYdummyDUMMY0000000\n' > "$TMP/key-A.env"
chmod 600 "$TMP/key-A.env"
export HIMMEL_API_LANE=on HIMMEL_GEMINI_ACCOUNT=A HIMMEL_GEMINI_CREDIT_CONFIG="$TMP/credit.json"
HIMMEL_GEMINI_BASE_URL="http://127.0.0.1:$(cat "$TMP/port")/v1beta"
export HIMMEL_GEMINI_BASE_URL
printf 'Is the change sound? Rule.\n' > "$TMP/q.md"

mk_route() {
    node "$ROUTE_JS" ask --kind judge --phase first --delta-class trust --head "$1" --no-lanes --record | jq -er .route_id
}
judge() {
    local qid="$1" pr="$2" head="$3" br="$4" route="$5" effort="${6:-high}"
    ( cd "$FX" && bash "$JUDGE_CALL" --qid "$qid" --pr "$pr" --head "$head" --question-file "$TMP/q.md" --model gemini-4-carbon \
        --max-budget-usd 0.10 --effort "$effort" --branch "$br" ${route:+--route-id "$route"} 2>&1 )
}
trust() {
    (
        cd "$FX" || exit 2
        # shellcheck source=scripts/lib/go-gate.sh
        . "$GO_GATE"
        go_trust_verdict "$TMP/handover" "$1" "$2" "$REPO" "$3" ""
    )
}
verify() {
    ( cd "$FX" && node "$VERIFY" "$ROUTE" "$SHA" "$CLAUDE_CODE_SESSION_ID" --branch feat/codex-work \
        --model gemini-4-carbon --provider gemini --effort high --pr 201 --repo "$NWO" "$@" 2>&1 )
}

echo "== base shape: an API verdict with no route_id =="
out="$(judge noroute 200 "$SHA" feat/codex-work "")"; rc=$?
check "1. judge-call records a Gemini verdict without --route-id" "$rc" 0
[ "$rc" -eq 0 ] || echo "$out"
out="$(trust noroute "$SHA" 200)"; rc=$?
check "1b. go_trust_verdict refuses it (rc 2)" "$rc" 2
has "1c. the refusal names route_id" "$out" "requires a valid route_id"

echo "== preflight refusals, before any spend =="
OTHER="$(mk_route "$SHA_GEMINI")"
for model in gpt-6.3-astra gpt-6.2-sol; do
    (cd "$FX" && node "$VERIFY" --api-preflight "$OTHER" "$SHA_GEMINI" openai "$model" high feat/gemini-work astra "$CLAUDE_CODE_SESSION_ID" 202)
    check "cross-family $model passes API preflight at high" "$?" 0
done
spent="$(cat "$TMP/credit-ledger.json")"
out="$(judge bad 201 "$SHA" feat/codex-work 0123456789ab)"; rc=$?
check "2. a route with no ask row is refused" "$rc" 2
has "2b. names the judge route" "$out" "no unambiguous judge route"
out="$(judge bad 201 "$SHA" feat/codex-work "$OTHER")"; rc=$?
check "3. a route asked for another head is refused" "$rc" 2
out="$(CLAUDE_CODE_SESSION_ID='' T3_THREAD_ID=api-same-family-test HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$TMP/policy.json" \
    judge bad 202 "$SHA_GEMINI" feat/gemini-work "$OTHER")"; rc=$?
check "4. a same-family author and judge is refused" "$rc" 2
has "4b. names the author family" "$out" "matches author family"
ROUTE="$(mk_route "$SHA")"
out="$(judge bad 201 "$SHA" feat/codex-work "$ROUTE" low)"; rc=$?
check "5. an effort below the judge class is refused" "$rc" 2
out="$(HIMMEL_CONSOLE_LEG=1 judge bad 201 "$SHA" feat/codex-work "$ROUTE")"; rc=$?
check "6. a chief-spawned worker is refused" "$rc" 2
has "6b. names the worker" "$out" "chief-spawned worker"
check "6c. no refusal left a launch record" "$(find "$LOGS" -type f | wc -l | tr -d ' ')" 0
mkdir -p "$LOGS/api-route-0123456789ab.claim"
out="$(judge bad 201 "$SHA" feat/codex-work 0123456789ab)"; rc=$?
check "6d. a route another call has claimed is refused" "$rc" 2
has "6d. the claim is checked before the preflight" "$out" "holds route"
rmdir "$LOGS/api-route-0123456789ab.claim"
out="$(CLAUDE_CODE_SESSION_ID=not-a-session judge bad 201 "$SHA" feat/codex-work "$ROUTE")"; rc=$?
check "6e. a writer session the verifier would refuse is refused" "$rc" 2
has "6e. names the writer session" "$out" "writer session"
out="$(CLAUDE_CODE_SESSION_ID='' T3_THREAD_ID='a..b' judge bad 201 "$SHA" feat/codex-work "$ROUTE")"; rc=$?
check "6e2. a T3 writer session holding '..' is refused" "$rc" 2
has "6e2. names the writer session" "$out" "writer session"
check "6f. no refusal spent anything" "${spent:+$(cat "$TMP/credit-ledger.json")}" "$spent"
check "6g. the spend baseline was read" "${spent:+read}" read

# shellcheck source=scripts/lib/go-gate.sh
. "$GO_GATE"
NWO=$(go_origin_slug "$FX")
mkdir -p "$TMP/branch"
src="$TMP/branch/judge.md"
printf 'signed source bytes\n' > "$src"
printf 'question\n' > "$LOGS/judge-question-branch.txt"
question=$(_go_sha256 < "$LOGS/judge-question-branch.txt")
jq -n --arg head "$SHA" --arg path "$src" --arg question "$question" \
    '{qid:"branch",pr:null,base:"main",branch:"feat/codex-work",head:$head,verdict_head:$head,status:"RECORDED",model:"gemini-4-carbon",verdict:"GO",verdict_path:$path,question_sha256:$question}' > "$LOGS/judge-call-branch.json"
common="lane=api-gemini role=judge session_id=$CLAUDE_CODE_SESSION_ID route_id=$ROUTE model=gemini-4-carbon asked_effort=high provider=gemini"
digests="qid=branch verdict=GO verdict_sha256=$(_go_sha256 < "$src") artifact_sha256=$(_go_sha256 < "$LOGS/judge-call-branch.json")"
v2="$common repo=$NWO scope=branch pr=- head=$SHA branch=feat/codex-work base=main $digests question_sha256=$question lane_verdict=none lane_sha256=none"
sign_record() {
    printf '%s mac=%s\n' "$1" "$(go_msg_mac "himmel-api-judge-v$2" "$1")" > "$LOGS/api-judge-branch.log"
}
sign_record "$v2" 2
out=$(verify --bound-from branch/judge.md); check 'v2 bound branch GO' "$?" 0
out=$(verify); check 'no unbound branch trust' "$?" 2
has 'binding reason' "$out" 'bound-from'
out=$(verify --bound-from other/judge.md); check 'no transplanted branch trust' "$?" 2
has 'transplant reason' "$out" 'bound-from'
nopr() {
    ( cd "$FX" && node "$VERIFY" "$ROUTE" "$SHA" "$CLAUDE_CODE_SESSION_ID" --branch feat/codex-work \
        --model gemini-4-carbon --provider gemini --effort high --repo "$NWO" --bound-from branch/judge.md "$@" 2>&1 )
}
out=$(nopr); check 'a PR-less branch GO is refused without the disposition flag' "$?" 2
out=$(nopr --branch-disposition true); check 'the disposition flag without a base is refused' "$?" 2
out=$(nopr --branch-disposition true --base main); check 'a PR-less branch GO verifies under the disposition flag' "$?" 0
out=$(nopr --branch-disposition false --base main); check 'a disposition flag other than true is refused' "$?" 2
has 'disposition flag reason' "$out" 'invalid branch-disposition'
out=$(verify --bound-from branch/judge.md --branch-disposition true --base main); check 'the disposition flag with a PR is refused' "$?" 2
has 'disposition with PR reason' "$out" 'invalid branch-disposition'
DBRANCH=feat/codex-work
DREPO=$NWO
DBASE=main
disp() {
    ( cd "$FX" && node "$VERIFY" "$ROUTE" "$SHA" "$CLAUDE_CODE_SESSION_ID" --branch "$DBRANCH" \
        --model gemini-4-carbon --provider gemini --effort high --repo "$DREPO" --bound-from branch/judge.md --branch-disposition true --base "$DBASE" 2>&1 )
}
out=$(DREPO=github.com/nobody/other disp); check 'the disposition refuses another repo' "$?" 2
has 'other repo reason' "$out" 'origin does not match its launch record'
out=$(DBRANCH=feat/gemini-work disp); check 'the disposition refuses another branch' "$?" 2
has 'other branch reason' "$out" 'branch'
out=$(DBASE=other disp); check 'the disposition refuses another base' "$?" 2
has 'other base reason' "$out" 'base does not match'
cp "$src" "$TMP/src.bak"; echo x >> "$src"
out=$(disp); check 'the disposition refuses an edited verdict' "$?" 2
has 'edited verdict reason' "$out" 'recorded is missing or was changed'
cp "$TMP/src.bak" "$src"
cp "$LOGS/judge-question-branch.txt" "$TMP/q.bak"; echo x >> "$LOGS/judge-question-branch.txt"
out=$(disp); check 'the disposition refuses an edited question' "$?" 2
has 'edited question reason' "$out" 'question is missing or was changed'
cp "$TMP/q.bak" "$LOGS/judge-question-branch.txt"
sign_record "$common repo=$NWO scope=pr pr=201 head=$SHA branch=feat/codex-work base=- $digests question_sha256=$question lane_verdict=none lane_sha256=none" 2
out=$(disp); check 'the disposition refuses a PR-scoped record' "$?" 2
has 'PR-scoped reason' "$out" 'artifact pr does not match its launch record'
sign_record "$v2" 2
out=$(disp); check 'the restored branch record verifies' "$?" 0
out=$(cd "$FX" && node "$VERIFY" --bind-check "$ROUTE" "$SHA" 201 "$NWO" feat/codex-work main "$src")
check 'v2 bind-check' "$?" 0
sign_record "$v2" 1
out=$(verify --bound-from branch/judge.md); check 'wrong v2 domain refused' "$?" 2
has 'v2 domain reason' "$out" 'signature does not verify'
jq '.pr="201"' "$LOGS/judge-call-branch.json" > "$TMP/pr"
mv "$TMP/pr" "$LOGS/judge-call-branch.json"
v1="$common head=$SHA branch=feat/codex-work pr=201 ${digests% artifact*} artifact_sha256=$(_go_sha256 < "$LOGS/judge-call-branch.json")"
sign_record "$v1" 2
out=$(verify); check 'wrong v1 domain refused' "$?" 2
has 'v1 domain reason' "$out" 'signature does not verify'
sign_record "$v1" 1
out=$(verify); check 'legacy v1 still verifies' "$?" 0
rm "$LOGS/api-judge-branch.log"

echo "== routed API verdict =="
out="$(judge routed 201 "$SHA" feat/codex-work "$ROUTE")"; rc=$?
check "7. judge-call records a routed Gemini verdict" "$rc" 0
[ "$rc" -eq 0 ] || echo "$out"
REC="$LOGS/api-judge-routed.log"
ART="$LOGS/judge-call-routed.json"
VFILE="$(jq -r .verdict_path "$ART" 2>/dev/null)"
has "7b. the record names the API lane and route" "$(cat "$REC" 2>/dev/null)" "lane=api-gemini role=judge session_id=$CLAUDE_CODE_SESSION_ID route_id=$ROUTE"
out="$(trust routed "$SHA" 201)"; rc=$?
check "8. go_trust_verdict accepts the tool-enabled api-gemini verdict" "$rc" 0
[ "$rc" -eq 0 ] || echo "$out"
out="$(verify --require-cross-family true)"; rc=$?
check "8b. strict cross-family verification accepts it" "$rc" 0
[ "$rc" -eq 0 ] || echo "$out"
out="$(judge second 201 "$SHA" feat/codex-work "$ROUTE")"; rc=$?
check "9. a route holds one API judge record: a second qid is refused" "$rc" 2

echo "== tamper and disagreement =="
cp "$REC" "$TMP/rec.bak"; cp "$ART" "$TMP/art.bak"; cp "$VFILE" "$TMP/v.bak"
restore() { cp "$TMP/rec.bak" "$REC"; cp "$TMP/art.bak" "$ART"; cp "$TMP/v.bak" "$VFILE"; }
refused() {
    local label="$1" want="$2" out rc
    out="$(verify)"; rc=$?
    check "$label is refused" "$rc" 2
    has "$label reason" "$out" "$want"
    restore
}

sed 's/asked_effort=high/asked_effort=xhigh/' "$TMP/rec.bak" > "$REC"
refused "10. an edited record" "signature does not verify"
sed 's/ mac=.*//' "$TMP/rec.bak" > "$REC"
refused "11. an unsigned record" "malformed"
printf 'x\n' >> "$ART"
refused "12. an edited artifact" "artifact is missing or was changed"
rm -f "$ART"
refused "13. a missing artifact" "artifact is missing or was changed"
printf 'x\n' >> "$VFILE"
refused "14. an edited verdict" "verdict the API judge call recorded is missing or was changed"
printf 'headed-arm-worker: lane=native model=opus role=judge route_id=%s\n' "$ROUTE" > "$LOGS/extra.log"
refused "15. a second launch on the route" "exactly one API judge launch record"
rm -f "$LOGS/extra.log"
printf 'headed-arm-worker: lane=native model=opus role=worker session_id=%s branch=feat/codex-work\n' "$CLAUDE_CODE_SESSION_ID" > "$LOGS/author.log"
refused "16. an author session that wrote the record" "author session"
printf 'headed-arm-worker: lane=native model=gemini-4-neon role=worker branch=feat/codex-work\n' > "$LOGS/author.log"
export -n CLAUDE_CODE_SESSION_ID
export HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$TMP/policy.json"
refused "17. a later same-family author" "matches author family"
echo '{"judge_fallback":{"allow_same_family_fallback":true}}' > "$HIMMEL_LANE_POLICY_PATH"
refused "17b. opt-in cannot bless an unmarked artifact" "same_family_fallback"
rm "$HIMMEL_LANE_POLICY_PATH"
unset HIMMEL_POLICY_FOLLOWS_HOME HIMMEL_LANE_POLICY_PATH
export CLAUDE_CODE_SESSION_ID
rm -f "$LOGS/author.log"

other_arg() {
    local flag="$1" value="$2" out rc i
    local -a args=(--branch feat/codex-work --model gemini-4-carbon --provider gemini --effort high --pr 201)
    for i in 0 2 4 6 8; do [ "${args[$i]}" != "$flag" ] || args[i+1]=$value; done
    out="$(cd "$FX" && node "$VERIFY" "$ROUTE" "$SHA" "$CLAUDE_CODE_SESSION_ID" "${args[@]}" 2>&1)"; rc=$?
    check "18. a verdict naming another $flag is refused" "$rc" 2
    has "18. $flag reason" "$out" "does not match the verdict"
}
other_arg --branch feat/gemini-work
other_arg --model gemini-4-neon
other_arg --provider openai
other_arg --effort medium
other_arg --pr 202
out="$(cd "$FX" && node "$VERIFY" "$ROUTE" "$SHA" 99999999-2222-3333-4444-555555555555 --branch feat/codex-work \
    --model gemini-4-carbon --provider gemini --effort high --pr 201 2>&1)"; rc=$?
check "19. another writer session is refused" "$rc" 2
out="$(verify)"; rc=$?
check "20. the restored record verifies again" "$rc" 0
rm -f "$REC"
out="$(trust routed "$SHA" 201)"; rc=$?
check "21. a routed verdict whose record is gone is refused" "$rc" 2

echo "== API same-family fallback requires signed provenance and current consent =="
saved_sid="$CLAUDE_CODE_SESSION_ID"
unset CLAUDE_CODE_SESSION_ID
export T3_THREAD_ID=api-fallback-test HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$TMP/policy.json"
echo '{"judge_fallback":{"allow_same_family_fallback":true}}' > "$HIMMEL_LANE_POLICY_PATH"
out="$(cd "$FX" && node "$VERIFY" --api-preflight "$OTHER" "$SHA_GEMINI" gemini gemini-4-carbon high feat/gemini-work fallback "t3:$T3_THREAD_ID" 202)"
check "an unmarked route cannot authorize a same-family API call" "$?" 2
has "preflight names missing provenance" "$out" "same_family_fallback provenance"
echo '{"models":{"anthropic/claude-opus-5-6":{"denied_kinds":["judge"]},"anthropic/claude-opus-5-5":{"denied_kinds":["judge"]}},"judge_fallback":{"order":[{"provider":"gemini","model":"gemini-4-carbon"}],"allow_same_family_fallback":true}}' > "$HIMMEL_LANE_POLICY_PATH"
OTHER="$(node "$ROUTE_JS" ask --kind judge --phase first --delta-class trust --head "$SHA_GEMINI" --api --no-lanes --record --exclude-family google-antigravity | jq -er .route_id)"
out="$(judge fallback 202 "$SHA_GEMINI" feat/gemini-work "$OTHER")"; rc=$?
check "same-family API preflight admits opt-in" "$rc" 0
check "signed artifact marks the fallback" "$(jq -r '.same_family_fallback == true' "$LOGS/judge-call-fallback.json")" true
verify_fallback() {
    (cd "$FX" && node "$VERIFY" "$OTHER" "$SHA_GEMINI" "t3:$T3_THREAD_ID" --branch feat/gemini-work \
        --model gemini-4-carbon --provider gemini --effort high --pr 202 --repo "$NWO" "$@")
}
out="$(verify_fallback)"; check "marked API fallback verifies" "$?" 0
out="$(verify_fallback --require-cross-family true)"; check "strict API verification overrides opt-in" "$?" 2
echo '{"judge_fallback":{"allow_same_family_fallback":false}}' > "$HIMMEL_LANE_POLICY_PATH"
out="$(verify_fallback)"; check "revoking consent invalidates API fallback" "$?" 2
echo '{' > "$HIMMEL_LANE_POLICY_PATH"
out="$(verify_fallback)"; check "malformed policy fails closed" "$?" 2
has "clear policy error" "$out" "lane-policy"
rm "$HIMMEL_LANE_POLICY_PATH"
unset T3_THREAD_ID HIMMEL_POLICY_FOLLOWS_HOME HIMMEL_LANE_POLICY_PATH
export CLAUDE_CODE_SESSION_ID="$saved_sid"

echo "== a NO-GO from the API judge backs no GO =="
printf 'VETO-FIXTURE: rule.\n' > "$TMP/q.md"
VETO_ROUTE="$(node "$ROUTE_JS" ask --kind judge --phase re-judge --delta-class trust --head "$SHA" --no-lanes --record | jq -er .route_id)"
out="$(judge veto 201 "$SHA" feat/codex-work "$VETO_ROUTE")"; rc=$?
check "22. judge-call records the routed NO-GO" "$rc" 0
[ "$rc" -eq 0 ] || echo "$out"
jd="$(bash "$REPO/scripts/judge-dir.sh" 201 z)"
printf 'Hand-written ruling.\n' > "$jd/ev.md"
(
    cd "$FX" && bash "$REPO/scripts/handover/write-verdict.sh" borrowed GO "$SHA" --pr 201 --branch feat/codex-work \
        --evidence-file "$jd/ev.md" --model gemini-4-carbon --effort high --provider gemini --route-id "$VETO_ROUTE" >/dev/null
)
out="$(trust borrowed "$SHA" 201)"; rc=$?
check "23. a hand-written GO on the NO-GO route is refused" "$rc" 2
has "23b. the refusal names the NO-GO" "$out" "backs no GO"

echo "== pre-PR branch verdict through go_check_verdict_route =="
printf 'Is the change sound? Rule.\n' > "$TMP/q.md"
mkdir -p "$TMP/bin"
printf '#!/bin/sh\necho "[]"\n' > "$TMP/bin/gh"
chmod +x "$TMP/bin/gh"
PREPR="$(mk_route "$SHA")"
out="$(cd "$FX" && PATH="$TMP/bin:$PATH" bash "$JUDGE_CALL" --qid prepr --base main --head "$SHA" --question-file "$TMP/q.md" \
    --model gemini-4-carbon --max-budget-usd 0.10 --effort high --branch feat/codex-work --route-id "$PREPR" 2>&1)"; rc=$?
check "24. judge-call records a PR-less branch verdict" "$rc" 0
[ "$rc" -eq 0 ] || echo "$out"
PFILE="$(jq -r .verdict_path "$LOGS/judge-call-prepr.json" 2>/dev/null)"
PSNAP="$(cat "$PFILE" 2>/dev/null)"
route_check() {
    # shellcheck source=scripts/lib/go-gate.sh
    ( cd "$FX" && . "$GO_GATE" && go_check_verdict_route "$1" "$REPO" "$SHA" prepr cross-family "$FX" "${@:2}" 2>&1 )
}
out="$(route_check "$PSNAP" branch-disposition "prepr/${PFILE##*/}" main)"; rc=$?
check "25. the disposition accepts the PR-less branch GO" "$rc" 0
[ "$rc" -eq 0 ] || echo "$out"
out="$(route_check "$PSNAP" branch-disposition "prepr/${PFILE##*/}" feat/parent)"; rc=$?
check "25a. a review against another base is not cleared" "$rc" 2
has "25b. names the base" "$out" "base does not match"
out="$(route_check "$PSNAP" branch-disposition other/judge.md main)"; rc=$?
check "26. a verdict that is not the recorded source is refused" "$rc" 2
has "26b. names bound-from" "$out" "bound-from"
out="$(route_check "$PSNAP")"; rc=$?
check "27. without the disposition mode it stays refused" "$rc" 2
PWS="$(sed -n 's/^writer-session: //p' "$PFILE" | head -n 1)"
bound_snap() { SNAP_WS="$PWS" SNAP_FROM="$1" awk '{ print } /^branch: / { print "route-session: " ENVIRON["SNAP_WS"]; print "bound-from: " ENVIRON["SNAP_FROM"] }' "$PFILE"; }
out="$(route_check "$(bound_snap "prepr/${PFILE##*/}")" branch-disposition "prepr/${PFILE##*/}" main)"; rc=$?
check "27a. a verdict whose bound-from names itself verifies" "$rc" 0
[ "$rc" -eq 0 ] || echo "$out"
out="$(route_check "$(bound_snap other/judge.md)" branch-disposition "prepr/${PFILE##*/}" main)"; rc=$?
check "27b. a verdict whose bound-from names another record is refused" "$rc" 2
has "27c. names bound-from" "$out" "bound-from"
printf 'VETO-FIXTURE: rule.\n' > "$TMP/qveto.md"
rm -f "$LOGS/api-judge-prepr.log"
VPREPR="$(mk_route "$SHA")"
out="$(cd "$FX" && PATH="$TMP/bin:$PATH" bash "$JUDGE_CALL" --qid prepr-veto --base main --head "$SHA" --question-file "$TMP/qveto.md" \
    --model gemini-4-carbon --max-budget-usd 0.10 --effort high --branch feat/codex-work --route-id "$VPREPR" 2>&1)"; rc=$?
check "28. judge-call records a PR-less branch NO-GO" "$rc" 0
[ "$rc" -eq 0 ] || echo "$out"
VFILE="$(jq -r .verdict_path "$LOGS/judge-call-prepr-veto.json" 2>/dev/null)"
# shellcheck source=scripts/lib/go-gate.sh
out="$(cd "$FX" && . "$GO_GATE" && go_check_verdict_route "$(cat "$VFILE")" "$REPO" "$SHA" prepr-veto cross-family "$FX" branch-disposition "prepr-veto/${VFILE##*/}" main 2>&1)"; rc=$?
check "29. the disposition refuses a NO-GO" "$rc" 2
has "29b. names the NO-GO" "$out" "NO-GO"

# shellcheck source=scripts/lib/testlib-late-mkdir.sh
. "$HERE/testlib-late-mkdir.sh"
for mode in once late; do
    rm -f "$LOGS"/api-judge-*.log
    RACE="$(mk_route "$SHA")"
    late_mkdir "$TMP/race-$mode" "api-route-$RACE.claim" "$mode" || bad "30. $mode: no fixture"
    for n in 1 2; do
        ( cd "$FX" && PATH="$TMP/race-$mode:$TMP/bin:$PATH" bash "$JUDGE_CALL" --qid "race-$mode-$n" --base main --head "$SHA" --question-file "$TMP/q.md" \
            --model gemini-4-carbon --max-budget-usd 0.10 --effort high --branch feat/codex-work --route-id "$RACE" > "$TMP/race-$mode/out$n" 2>&1 ) &
        racers[n]=$!
    done
    wait "${racers[1]}" "${racers[2]}"
    check "30. $mode: of two calls at once for one route, one is refused" "$(cat "$TMP/race-$mode/out1" "$TMP/race-$mode/out2" | grep -c 'holds route')" 1
    check "30b. $mode: the other one is recorded" "$(cat "$LOGS/judge-call-race-$mode-"[12].json | jq -r .status)" RECORDED
    check "30c. $mode: the route is free again" "$([ -e "$LOGS/api-route-$RACE.claim" ] && echo taken || echo free)" free
done

echo "pass=$pass fail=$fail"
[ "$fail" -eq 0 ]
