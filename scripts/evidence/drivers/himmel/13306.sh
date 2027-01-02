#!/usr/bin/env bash
# evidence: the signed branch GO of our own T3 judge, launched before the pull request existed, binds to the pull request opened from that branch and head and passes the merge check. A launch without a pull request number still counts nowhere else, and a changed branch GO, another pull request or a made-up source is refused.
# not-shown: the live T3 and GitHub reads, for which fixed stubs stand in (https://github.com/yotamleo-org/Himmel)
# verify: fix
# mutate: scripts/lib/verify-judge-route.mjs::|| exit 5
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR LUNA_VAULT LUNA_VAULT_PATH CLAUDE_CODE_SESSION_ID HIMMEL_OPEN_FAMILIES
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_JUDGE HIMMEL_CONSOLE_JUDGE_QID HIMMEL_CONSOLE_JUDGE_NOVERDICT HIMMEL_CONSOLE_RELAY
tree="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-13306.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
own="$w/own"
mkdir -p "$w/bin" "$w/h/.config/himmel" "$w/handover" "$w/cache/launch-logs" "$w/disk" "$own/scripts" || fail "fixture folders"
export HOME="$w/h" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$w/h/no-lane-policy.json" HANDOVER_DIR="$w/handover" HIMMELCTL_CACHE_DIR="$w/cache" HIMMEL_ROUTE_LEDGER="$w/route.jsonl" HIMMEL_TMP_ROOT="$w/disk"
export HIMMEL_REPO="$own" CR_LEDGER="$own/.git/cr-critic-scores.jsonl" USER_SLUG=tuser T3_SEND_BIN="$w/bin/t3" PATH="$w/bin:$PATH"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$HOME/.config/himmel/go-hmac.key"
chmod 600 "$HOME/.config/himmel/go-hmac.key"
cp -R "$tree/scripts/cr" "$tree/scripts/guardrails" "$tree/scripts/lib" "$tree/scripts/lanes" "$tree/scripts/models" "$tree/scripts/handover" "$tree/scripts/hooks" "$tree/scripts/judge-dir.sh" "$tree/scripts/chokepoints.json" "$own/scripts/" || fail "fixture copy"
cat > "$w/bin/t3" <<'STUB'
#!/usr/bin/env bash
echo '{"thread":{"threadId":"judge-1","providerInstanceId":"claudeAgent_console-judge","model":"claude-opus-5-6","options":[{"id":"reasoningEffort","value":"high"}],"createdBy":"agent"},"error":null}'
STUB
cat > "$w/bin/gh" <<'STUB'
#!/usr/bin/env bash
[ "$1 $2" = "pr view" ] || exit 1
printf '{"state":"OPEN","headRefOid":"%s","headRefName":"feat","baseRefName":"main","isCrossRepository":false}\n' "$GH_HEAD"
STUB
chmod +x "$w/bin/t3" "$w/bin/gh" || fail "fixture stubs"

g() { git -C "$own" -c user.name=t -c user.email=t "$@"; }
{ git init -q -b main "$own" && g add -A && g commit -qm base && g checkout -qb feat; } || fail "fixture repo"
echo change > "$own/a.txt"
{ g add a.txt && g commit -qm change; } || fail "fixture commit"
g remote add origin "https://github.com/yotamleo-org/Himmel.git" || fail "fixture origin"  # env-literal-ok: fixture identity of the harness repo
g update-ref refs/remotes/origin/main main || fail "fixture origin ref"
head=$(g rev-parse HEAD) || fail "fixture head"
export GH_HEAD="$head"
cd "$own" || fail "fixture checkout"

bash scripts/handover/set-impl-family.sh --model gpt-6.2-sol --source t3:author-1 --actor launcher --worktree "$own" >/dev/null || fail "author lineage"
route=$(node scripts/lanes/route.mjs ask --kind judge --phase first --delta-class trust --head "$head" --no-lanes --record | jq -er .route_id) || fail "judge route"
launch() {
    rm -f "$w/cache/launch-logs/"*.log
    bash scripts/handover/launch-record.sh q1 bare claude-t3 judge t3:judge-1 claude-opus-5-6 "$route" high --provider claudeAgent_console-judge --head "$head" --branch feat "$@" || fail "launch record"
}
launch
jd=$(bash scripts/judge-dir.sh --t3 judge-1) || fail "judge folder"
echo checked > "$jd/ev.md"
src=$(bash scripts/handover/write-verdict.sh q1 GO "$head" --branch feat --evidence-file "$jd/ev.md" \
    --model claude-opus-5-6 --effort high --provider claudeAgent_console-judge --thread-id judge-1 --route-id "$route") || fail "the branch GO was not written"
echo "branch GO signed, launch without pr="

bind_go() { bash scripts/handover/write-verdict.sh q1 GO "$head" --bind --pr 7 2>&1; }
merge_check() { bash -c '. scripts/lib/go-gate.sh && go_trust_verdict "$HANDOVER_DIR" q1 "$1" "$2" 7 "" "$2"' _ "$head" "$own" 2>&1; }
alone() { node scripts/lib/verify-judge-route.mjs "$route" "$head" t3:judge-1 --branch feat --pr 7 "$@" 2>&1; }
refused() {
    local name="$1" text="$2" out rc=0
    shift 2
    out=$("$@") || rc=$?
    echo "$name: exit $rc"
    { [ "$rc" -ne 0 ] && [[ $out == *"$text"* ]]; } || fail "$name: $out"
}

refused "1. the launch alone, no bind" "launch binding PR" alone
out=$(bind_go) || fail "the branch GO does not bind: $out"
echo "2. bound to PR 7"
out=$(merge_check) || fail "the bound GO does not pass the merge check: $out"
echo "3. passes the merge check"
refused "4. a made-up source" "is missing or unreadable" alone --bound-from q9/judge.md
cp "$src" "$w/save" || fail "record copy"
echo edit >> "$src"
refused "5. the branch GO was changed" "no valid mac" merge_check
nwo=$(bash -c '. scripts/lib/go-gate.sh && go_origin_slug "$1" --qualified' _ "$own") || fail "fixture origin name"
refused "6. the same, the verifier alone" "carries no valid mac" alone --repo "$nwo" --bound-from q1/judge.md
cp "$w/save" "$src" || fail "record restore"
launch --pr 8
refused "7. the launch names PR 8" "launch binding PR does not match" bind_go
echo "EVIDENCE-CLAIM holds"
