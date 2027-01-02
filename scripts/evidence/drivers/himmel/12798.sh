#!/usr/bin/env bash
# evidence: the local CodeRabbit adapter clears a major finding only on a signed cross-family judge GO at the exact head
# verify: fix
# mutate: scripts/cr/coderabbit-local.mjs::go_verdict_mac_ok_text "$snap" "$scope" "$qid" "$name" || { why="$qid/$name carries no valid mac"; continue; }
set -u
# not-shown: a live CodeRabbit CLI review (https://docs.coderabbit.ai/cli/reference.md) or a live T3 judge thread; both are stubbed

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR LUNA_VAULT LUNA_VAULT_PATH CLAUDE_CODE_SESSION_ID HIMMEL_OPEN_FAMILIES
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_JUDGE HIMMEL_CONSOLE_JUDGE_QID HIMMEL_CONSOLE_JUDGE_NOVERDICT HIMMEL_CONSOLE_RELAY
tree="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-12798.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
. "$tree/scripts/lib/himmel-tmp.sh" || fail "no scratch library"
scratch="$(himmel_judge_scratch_root)" || scratch="$(himmel_judge_scratch_legacy_root)" || fail "no judge scratch root"
[ -d "$scratch" ] || (umask 077 && mkdir -p "$scratch") || fail "no judge scratch root"
evd="$(mktemp -d "$scratch/ev-12798.XXXXXX")" || fail "no evidence directory" # prim-ok: the writer requires this root
trap 'rm -rf "$w" "$evd"' EXIT
own="$w/own"
mkdir -p "$w/bin" "$w/h/.config/himmel" "$w/handover" "$w/cache" "$own/scripts" || fail "fixture folders"
export HOME="$w/h" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$w/h/no-lane-policy.json" HANDOVER_DIR="$w/handover" HIMMELCTL_CACHE_DIR="$w/cache" HIMMEL_ROUTE_LEDGER="$w/route.jsonl"
export HIMMEL_REPO="$own" CR_LEDGER="$own/.git/cr-critic-scores.jsonl" USER_SLUG=tuser T3_SEND_BIN="$w/bin/t3" PATH="$w/bin:$PATH"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$HOME/.config/himmel/go-hmac.key"
cp -R "$tree/scripts/cr" "$tree/scripts/guardrails" "$tree/scripts/lib" "$tree/scripts/lanes" "$tree/scripts/models" "$tree/scripts/handover" "$tree/scripts/hooks" "$own/scripts/" || fail "fixture copy"

cat > "$w/bin/coderabbit" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = usage ]; then
    echo '{"type":"status","phase":"usage","includedReviews":{"state":"available","remaining":5}}'
    exit 0
fi
echo '{"type":"finding","severity":"major","fileName":"a.txt","title":"t","codegenInstructions":"fix it"}'
echo '{"type":"complete","status":"review_completed","findings":1,"gate":{"status":"blocked"}}'
exit 2
STUB
cat > "$w/bin/t3" <<'STUB'
#!/usr/bin/env bash
echo '{"thread":{"threadId":"judge-1","providerInstanceId":"claudeAgent_console-judge","model":"claude-opus-5-6","options":[{"id":"reasoningEffort","value":"high"}],"createdBy":"agent"},"error":null}'
STUB
chmod +x "$w/bin/coderabbit" "$w/bin/t3" || fail "fixture stubs"

g() { git -C "$own" -c user.name=t -c user.email=t "$@"; }
{ git init -q -b main "$own" && g add -A && g commit -qm base && g checkout -qb feat; } || fail "fixture repo"
echo change > "$own/a.txt"
{ g add a.txt && g commit -qm change; } || fail "fixture commit"
g remote add origin "https://github.com/yotamleo-org/Himmel.git" || fail "fixture origin"  # env-literal-ok: fixture identity of the one repo the adapter accepts
g update-ref refs/remotes/origin/main main || fail "fixture origin ref"
head=$(g rev-parse HEAD) || fail "fixture head"

adapter="$own/scripts/cr/coderabbit-local.mjs"
[ -f "$adapter" ] || fail "no local CLI adapter"
review() {
    rc=0
    out=$(cd "$own" && node "$adapter" --base main 2>&1) || rc=$?
    echo "$1: exit $rc"
    echo "$out" | grep -v '^{' || true
}

review "no record"
[ "$rc" = 2 ] || fail "an unadjudicated major finding did not exit 2"

bash "$own/scripts/handover/set-impl-family.sh" --model gpt-6.2-sol --source t3:author-1 --actor launcher --worktree "$own" >/dev/null || fail "author lineage"
route=$(node "$own/scripts/lanes/route.mjs" ask --kind judge --phase first --delta-class trust --head "$head" --no-lanes --record | sed -n 's/.*"route_id": *"\([0-9a-f]*\)".*/\1/p') || fail "judge route"
bash "$own/scripts/handover/launch-record.sh" w1 bare claude-t3 judge t3:judge-1 claude-opus-5-6 "$route" high --provider claudeAgent_console-judge --head "$head" --branch feat || fail "launch record"
echo adjudicated > "$evd/ev.md"
record=$(cd "$own" && bash "$own/scripts/handover/write-verdict.sh" q1 GO "$head" --branch feat --evidence-file "$evd/ev.md" \
    --model claude-opus-5-6 --effort high --provider claudeAgent_console-judge --thread-id judge-1 --route-id "$route") || fail "the judge GO was not written"

review "signed GO at head"
[ "$rc" = 0 ] && [[ $out == *DISPOSITIONED* ]] && [[ $out == *'major a.txt'* ]] || fail "a signed judge GO did not clear the printed finding"

cp "$record" "$w/signed" || fail "record copy"
sed 's/^adjudicated$/rewritten/' "$w/signed" > "$record" || fail "record edit"
review "edited record"
[ "$rc" = 2 ] || fail "an edited record cleared the finding"
cp "$w/signed" "$record" || fail "record restore"

g commit -qm more --allow-empty || fail "fixture commit"
review "stale head"
[ "$rc" = 2 ] || fail "a GO for an earlier head cleared the finding"
echo "EVIDENCE-CLAIM holds"
