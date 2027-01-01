#!/usr/bin/env bash
# Promise: write-verdict.sh --verify-route records a T3 judge GO only when verify-judge-route.mjs accepts its route, launch binding, head and family; else the chief finds out at write time, not at merge.
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
WRITE_VERDICT="$REPO/scripts/handover/chief-kit/write-verdict.sh"
LAUNCH_RECORD="$REPO/scripts/handover/launch-record.sh"
JUDGE_DIR="$REPO/scripts/judge-dir.sh"
SET_FAMILY="$REPO/scripts/handover/set-impl-family.sh"
ROUTE_JS="$REPO/scripts/lanes/route.mjs"
GO_GATE="$REPO/scripts/lib/go-gate.sh"

# shellcheck source=scripts/lib/himmel-tmp.sh
. "$REPO/scripts/lib/himmel-tmp.sh"
TMP="$(himmel_tmp_mkdir write-verdict-t3)" || exit 1
trap 'rm -rf "$TMP"' EXIT

pass=0 fail=0
ok() { pass=$((pass + 1)); echo "  ok   $1"; }
bad() { fail=$((fail + 1)); echo "  FAIL $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got [$2], want [$3])${4:+ :: $4}"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (missing [$3] in [$2])" ;; esac; }

export HOME="$TMP/home" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$TMP/home/no-lane-policy.json"
export HANDOVER_DIR="$TMP/handover"
export HIMMELCTL_CACHE_DIR="$TMP/cache"
export HIMMEL_TMP_ROOT="$TMP/disktmp"
export HIMMEL_ROUTE_LEDGER="$TMP/route-ledger.jsonl"
export USER_SLUG="tuser"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_NAMESPACE
unset CLAUDE_CODE_SESSION_ID HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_JUDGE HIMMEL_CONSOLE_RELAY HIMMEL_OPEN_FAMILIES HIMMEL_TEST_FIXTURE HIMMEL_BANK_STATUS_FILE

mkdir -p "$HOME/.config/himmel" "$HANDOVER_DIR" "$HIMMELCTL_CACHE_DIR/launch-logs" "$HIMMEL_TMP_ROOT" "$TMP/t3threads" "$TMP/bin"
printf '%s\n' "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" > "$HOME/.config/himmel/go-hmac.key"
chmod 600 "$HOME/.config/himmel/go-hmac.key"

ORIGIN_URL="$(git -C "$REPO" remote get-url origin)" || { echo "FATAL: the source checkout has no origin"; exit 1; }
FX="$TMP/himmel"
mkdir -p "$FX"
(
    cd "$FX" \
        && git -c init.defaultBranch=main init -q \
        && git config user.email test@example.test \
        && git config user.name test \
        && git config commit.gpgsign false \
        && git remote add origin "$ORIGIN_URL" \
        && printf 'base\n' > app.sh \
        && git add app.sh \
        && git commit -qm "chore: base" \
        && git update-ref refs/remotes/origin/main HEAD || exit 1
    for br in feat/codex-work feat/other-work; do
        git checkout -q -b "$br" main \
            && printf '# %s\n' "$br" >> app.sh \
            && git commit -qam "feat: $br" || exit 1
    done
) || { echo "FATAL: fixture git setup failed"; exit 1; }

SHA_CODEX="$(git -C "$FX" rev-parse feat/codex-work)"
SHA_OTHER="$(git -C "$FX" rev-parse feat/other-work)"
export CR_LEDGER="$FX/.git/cr-critic-scores.jsonl"
export HIMMEL_REPO="$FX"

cat > "$TMP/bin/t3" <<'EOF'
#!/usr/bin/env bash
if [ "$#" -eq 6 ] && [ "${1:-}" = "thread" ] && [ "${2:-}" = "show" ] && [ "${4:-}" = "--messages" ] && [ "${5:-}" = "0" ] && [ "${6:-}" = "--json" ]; then
    case "${3:-}" in ""|*/*|*..*) exit 1 ;; esac
    [ -f "$T3_FIXTURE_DIR/${3}.json" ] || exit 1
    cat "$T3_FIXTURE_DIR/${3}.json"
    exit 0
fi
exit 2
EOF
chmod +x "$TMP/bin/t3"
export T3_SEND_BIN="$TMP/bin/t3"
export T3_FIXTURE_DIR="$TMP/t3threads"

mk_thread() {
    printf '{"thread":{"threadId":"%s","providerInstanceId":"%s","model":"%s","options":[{"id":"reasoningEffort","value":"high"}],"createdBy":"agent"},"error":null}\n' \
        "$1" "$2" "$3" > "$T3_FIXTURE_DIR/$1.json"
}
mk_route() {
    node "$ROUTE_JS" ask --kind judge --phase first --delta-class trust --head "$1" --no-lanes --record | jq -er .route_id
}
launch() {
    bash "$LAUNCH_RECORD" "$@" > /dev/null && [ -s "$HIMMELCTL_CACHE_DIR/launch-logs/$1.log" ] || { echo "FATAL: launch-record $1"; exit 1; }
}

git -C "$FX" checkout -q feat/codex-work
bash "$SET_FAMILY" --model gpt-6.2-sol --source "t3:author-codex-1" --actor launcher --worktree "$FX" >/dev/null || { echo "FATAL: set-impl-family"; exit 1; }

check_trust() {
    (
        cd "$FX" || exit 2
        # shellcheck source=scripts/lib/go-gate.sh
        . "$GO_GATE"
        # shellcheck disable=SC2031
        go_trust_verdict "$HANDOVER_DIR" "$1" "$2" "$REPO" "$3" ""
    )
}

jdir() {
    mkdir -p "$TMP/jd"
    [ -s "$TMP/jd/$1" ] || {
        bash "$JUDGE_DIR" --t3 "$1" > "$TMP/jd/$1.new" && [ -s "$TMP/jd/$1.new" ] && mv "$TMP/jd/$1.new" "$TMP/jd/$1"
    } || return 1
    cat "$TMP/jd/$1"
}

wv() {
    local qid="$1" ans="$2" sha="$3" tid="$4" prov="$5" model="$6" route="$7" jd ev
    shift 7
    jd="$(jdir "$tid")" || return 1
    ev="$jd/ev-$qid.md"
    if [ "$ans" = "NO-GO" ]; then
        printf 'class: other\nclass-reason: test veto\n\nchecked diff at %s\n' "$sha" > "$ev"
    else
        printf 'checked diff at %s\n' "$sha" > "$ev"
    fi
    (cd "$FX" && bash "$WRITE_VERDICT" "$qid" "$ans" "$sha" --pr 101 --branch feat/codex-work \
        --evidence-file "$ev" --model "$model" --effort high \
        --provider "$prov" --thread-id "$tid" --route-id "$route" "$@" 2>&1)
}
written() {
    local found
    # shellcheck disable=SC2031
    found="$(find "$HANDOVER_DIR" -path "*/verdicts/$1/*.md" 2>&1)" || { echo SCAN-FAILED; return; }
    printf '%s\n' "$found" | head -n 1
}
none_written() { [ -z "$(written "$1")" ] && echo none || echo written; }

R1="$(mk_route "$SHA_CODEX")"
mk_thread "judge-gem-1" antigravity gemini-4-carbon
launch w1agy bare antigravity-t3 judge "t3:judge-gem-1" gemini-4-carbon "$R1" high --provider antigravity --head "$SHA_CODEX" --branch feat/codex-work --pr 101
out="$(wv w1agy GO "$SHA_CODEX" judge-gem-1 antigravity gemini-4-carbon "$R1" --verify-route)"; rc=$?
check "1a. --verify-route refuses a T3 Antigravity GO" "$rc" 2 "$out"
has "1a. ...naming the subscription restriction" "$out" "Antigravity subscription judges are disabled"
check "1a. ...and nothing is written" "$(none_written w1agy)" none
rm -f "$HIMMELCTL_CACHE_DIR/launch-logs/w1agy.log"

mk_thread "judge-claude-1" claudeAgent claude-opus-5-5
launch w1 bare claude-t3 judge "t3:judge-claude-1" claude-opus-5-5 "$R1" high --provider claudeAgent --head "$SHA_CODEX" --branch feat/codex-work --pr 101
out="$(wv w1 GO "$SHA_CODEX" judge-claude-1 claudeAgent claude-opus-5-5 "$R1" --verify-route)"; rc=$?
check "1b. a verified T3 Claude GO is written (rc 0)" "$rc" 0 "$out"
v1="$(written w1)"
check "1. ...and the verdict file exists" "$([ -f "$v1" ] && echo "${v1##*/}" || echo "$v1")" judge.md
check_trust w1 "$SHA_CODEX" 101 >/dev/null 2>&1; rc=$?
check "1. ...and go_trust_verdict (go.sh --trust-reviewed) accepts it" "$rc" 0
has "1. ...the signed header carries the route id" "$(cat "$(written w1)")" "route_id: $R1"
cat > "$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '{"state":"OPEN","headRefName":"feat/codex-work","headRefOid":"%s","baseRefName":"main","isCrossRepository":false}\n' "$BIND_HEAD"
EOF
chmod +x "$TMP/bin/gh"
export PATH="$TMP/bin:$PATH" BIND_HEAD="$SHA_CODEX"
t3bind() {
    (cd "$FX" && bash "$WRITE_VERDICT" "$1" GO "$SHA_CODEX" --bind --pr 101)
}
for provider in claudeAgent anthropic; do
    (cd "$FX" && bash "$WRITE_VERDICT" "branch-$provider" GO "$SHA_CODEX" --branch feat/codex-work \
        --evidence-file "$(jdir judge-claude-1)/ev-w1.md" --model claude-opus-5-5 --effort high \
        --provider "$provider" --thread-id judge-claude-1 --route-id "$R1") >/dev/null || exit 1
done
out=$(t3bind branch-claudeAgent 2>&1); rc=$?
check "1c. a verified T3 branch GO binds" "$rc" 0 "$out"
out=$(t3bind branch-anthropic 2>&1); rc=$?
check "1d. API provider cannot borrow a T3 launch" "$rc" 6 "$out"
rm -f "$HIMMELCTL_CACHE_DIR/launch-logs/w1.log"
out=$(t3bind branch-claudeAgent 2>&1); rc=$?
check "1e. missing T3 provenance cannot bind" "$rc" 6 "$out"

mk_thread "judge-gem-2" antigravity gemini-4-carbon
out="$(wv w2 GO "$SHA_CODEX" judge-gem-2 antigravity gemini-4-carbon none --verify-route)"; rc=$?
check "2. a T3 GO with no route id is refused (rc 2)" "$rc" 2 "$out"
has "2. ...naming the route id" "$out" "a T3 judge GO needs --route-id"
check "2. ...and nothing is written" "$(none_written w2)" none

R3="$(mk_route "$SHA_OTHER")"
mk_thread "judge-gem-3" antigravity gemini-4-carbon
launch w3 bare antigravity-t3 judge "t3:judge-gem-3" gemini-4-carbon "$R1" high --provider antigravity --head "$SHA_CODEX" --branch feat/codex-work --pr 101
out="$(wv w3 GO "$SHA_OTHER" judge-gem-3 antigravity gemini-4-carbon "$R3" --verify-route)"; rc=$?
check "3. a recorded route id that is not the launch's is refused (rc 2)" "$rc" 2 "$out"
has "3. ...naming the missing launch binding" "$out" "no authoritative T3 launch binding"
check "3. ...and nothing is written" "$(none_written w3)" none
out="$(wv w3b GO "$SHA_CODEX" judge-gem-3 antigravity gemini-4-carbon aaaaaaaaaaaa --verify-route)"; rc=$?
check "3b. an unrecorded route id is refused (rc 2)" "$rc" 2 "$out"
has "3b. ...with the verifier's refusal" "$out" "judge route refused"
check "3b. ...and nothing is written" "$(none_written w3b)" none
rm -f "$HIMMELCTL_CACHE_DIR/launch-logs/w3.log"

mk_thread "judge-gem-4" antigravity gemini-4-carbon
launch w4 bare antigravity-t3 judge "t3:judge-gem-4" gemini-4-carbon "$R3" high --provider antigravity --head "$SHA_CODEX" --branch feat/codex-work --pr 101
out="$(wv w4 GO "$SHA_OTHER" judge-gem-4 antigravity gemini-4-carbon "$R3" --verify-route)"; rc=$?
check "4. a GO for a head the launch is not bound to is refused (rc 2)" "$rc" 2 "$out"
has "4. ...with the verifier's refusal" "$out" "does not match verdict head"
check "4. ...and nothing is written" "$(none_written w4)" none
rm -f "$HIMMELCTL_CACHE_DIR/launch-logs/w4.log"

R6="$(mk_route "$SHA_CODEX")"
mk_thread "judge-gem-6" antigravity gemini-4-neon
launch w6 bare antigravity-t3 judge "t3:judge-gem-6" gemini-4-neon "$R6" high --provider antigravity --head "$SHA_CODEX" --branch feat/codex-work --pr 101
out="$(wv w6 GO "$SHA_CODEX" judge-gem-6 antigravity gemini-4-carbon "$R6" --verify-route)"; rc=$?
check "6. a verdict model that is not the thread's is refused (rc 2)" "$rc" 2 "$out"
has "6. ...with the verifier's refusal" "$out" "does not match T3 thread model"
check "6. ...and nothing is written" "$(none_written w6)" none
rm -f "$HIMMELCTL_CACHE_DIR/launch-logs/w6.log"

R5="$(mk_route "$SHA_CODEX")"
mk_thread "judge-codex-5" codex gpt-6.2-sol
launch w5 bare codex-t3 judge "t3:judge-codex-5" gpt-6.2-sol "$R5" high --provider codex --head "$SHA_CODEX" --branch feat/codex-work --pr 101
out="$(wv w5 GO "$SHA_CODEX" judge-codex-5 codex gpt-6.2-sol "$R5" --verify-route)"; rc=$?
check "5. a same-family judge GO is refused (rc 2)" "$rc" 2 "$out"
has "5. ...naming the family" "$out" "matches author family"
check "5. ...and nothing is written" "$(none_written w5)" none

out="$(wv w7 NO-GO "$SHA_CODEX" judge-codex-5 codex gpt-6.2-sol "$R5" --verify-route)"; rc=$?
check "7. a same-family NO-GO is still written (rc 0)" "$rc" 0 "$out"
v7="$(written w7)"
check "7. ...and the veto file exists" "$([ -f "$v7" ] && echo "${v7##*/}" || echo "$v7")" judge.md
has "7. ...and it records NO-GO" "$(cat "$v7" 2>&1)" "**NO-GO** for head"

jd="$(jdir judge-gem-1)" || exit 1
printf 'checked diff at %s\n' "$SHA_CODEX" > "$jd/ev-w8.md"
out="$(cd "$FX" && CLAUDE_CODE_SESSION_ID=01234567-0123-0123-0123-0123456789ab bash "$WRITE_VERDICT" w8 GO "$SHA_CODEX" --pr 101 --branch feat/codex-work --evidence-file "$jd/ev-w8.md" --model gemini-4-carbon --effort high --route-id "$R1" --verify-route 2>&1)"; rc=$?
check "8. --verify-route with no T3 thread is refused (rc 2)" "$rc" 2 "$out"
has "8. ...naming the flag" "$out" "--verify-route checks a T3 judge's verdict"
check "8. ...and nothing is written" "$(none_written w8)" none

printf 'class: other\nclass-reason: test veto\n\nchecked diff at %s\n' "$SHA_CODEX" > "$jd/ev-w8b.md"
out="$(cd "$FX" && CLAUDE_CODE_SESSION_ID=01234567-0123-0123-0123-0123456789ab bash "$WRITE_VERDICT" w8b NO-GO "$SHA_CODEX" --pr 101 --branch feat/codex-work --evidence-file "$jd/ev-w8b.md" --model gemini-4-carbon --effort high --verify-route 2>&1)"; rc=$?
check "8b. a NO-GO with --verify-route and no T3 thread is still written (rc 0)" "$rc" 0 "$out"
v8b="$(written w8b)"
check "8b. ...and the veto file exists" "$([ -f "$v8b" ] && echo "${v8b##*/}" || echo "$v8b")" judge.md
has "8b. ...and it records NO-GO" "$(cat "$v8b" 2>&1)" "**NO-GO** for head"

out="$(wv w9 GO "$SHA_CODEX" judge-codex-5 codex gpt-6.2-sol "$R5")"; rc=$?
check "9. without --verify-route a same-family GO is still written (go.sh stays the authority)" "$rc" 0 "$out"
check_trust w9 "$SHA_CODEX" 101 >/dev/null 2>&1; rc=$?
check "9. ...and go_trust_verdict refuses it" "$rc" 2

echo "PASS: $pass FAIL: $fail"
[ "$fail" -eq 0 ]
