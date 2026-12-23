#!/usr/bin/env bash
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
WRITE_VERDICT="$REPO/scripts/handover/chief-kit/write-verdict.sh"
LAUNCH_RECORD="$REPO/scripts/handover/launch-record.sh"
JUDGE_DIR="$REPO/scripts/judge-dir.sh"
SET_FAMILY="$REPO/scripts/cr/set-impl-family.sh"
ROUTE_JS="$REPO/scripts/lanes/route.mjs"
GO_GATE="$REPO/scripts/lib/go-gate.sh"

# shellcheck source=scripts/lib/himmel-tmp.sh
. "$HERE/himmel-tmp.sh"
TMP="$(himmel_tmp_mkdir verify-judge-route-t3)" || exit 1
trap 'rm -rf "$TMP"' EXIT

pass=0 fail=0
ok() { pass=$((pass + 1)); echo "  ok   $1"; }
bad() { fail=$((fail + 1)); echo "  FAIL $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got [$2], want [$3])"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (missing [$3] in [$2])" ;; esac; }

export HOME="$TMP/home" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$TMP/policy.json"
export HANDOVER_DIR="$TMP/handover"
export HIMMELCTL_CACHE_DIR="$TMP/cache"
export HIMMEL_TMP_ROOT="$TMP/disktmp"
export HIMMEL_ROUTE_LEDGER="$TMP/route-ledger.jsonl"
export USER_SLUG="tuser"
unset CLAUDE_CODE_SESSION_ID HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_JUDGE HIMMEL_CONSOLE_RELAY HIMMEL_OPEN_FAMILIES HIMMEL_TEST_FIXTURE HIMMEL_BANK_STATUS_FILE

mkdir -p "$HOME/.config/himmel" "$HANDOVER_DIR" "$HIMMELCTL_CACHE_DIR/launch-logs" "$HIMMEL_TMP_ROOT" "$TMP/t3threads" "$TMP/bin"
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
    for br in feat/codex-work feat/gemini-work feat/no-prov feat/bad-lineage; do
        git checkout -q -b "$br" main \
            && printf '# %s\n' "$br" >> app.sh \
            && git commit -qam "feat: $br" || exit 1
    done
) || { echo "FATAL: fixture git setup failed"; exit 1; }

SHA_CODEX="$(git -C "$FX" rev-parse feat/codex-work)"
SHA_GEMINI="$(git -C "$FX" rev-parse feat/gemini-work)"
SHA_NOPROV="$(git -C "$FX" rev-parse feat/no-prov)"
SHA_BADLIN="$(git -C "$FX" rev-parse feat/bad-lineage)"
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
    local tid="$1" prov="$2" model="$3" eff="${4:-}"
    if [ -n "$eff" ]; then
        printf '{"thread":{"threadId":"%s","providerInstanceId":"%s","model":"%s","options":[{"id":"reasoningEffort","value":"%s"}],"createdBy":"agent"},"error":null}\n' \
            "$tid" "$prov" "$model" "$eff" > "$T3_FIXTURE_DIR/$tid.json"
    else
        printf '{"thread":{"threadId":"%s","providerInstanceId":"%s","model":"%s","createdBy":"agent"},"error":null}\n' \
            "$tid" "$prov" "$model" > "$T3_FIXTURE_DIR/$tid.json"
    fi
}

mk_route() {
    local head="$1" phase="${2:-first}" dclass="${3:-trust}"
    node "$ROUTE_JS" ask --kind judge --phase "$phase" --delta-class "$dclass" --head "$head" --no-lanes --record | jq -er .route_id
}

git -C "$FX" checkout -q feat/codex-work
bash "$SET_FAMILY" --model gpt-6.2-sol --source "t3:author-codex-1" --actor launcher --worktree "$FX" >/dev/null || { echo "FATAL: set-impl-family codex"; exit 1; }
git -C "$FX" checkout -q feat/gemini-work
bash "$SET_FAMILY" --model gemini-4-neon --source "t3:author-gemini-1" --actor launcher --worktree "$FX" >/dev/null || { echo "FATAL: set-impl-family gemini"; exit 1; }

BAD_LINEAGE_LEDGER="$TMP/bad-lineage.jsonl"
printf '{"kind":"lineage","branch":"feat/bad-lineage","kind_of":"model","family":"openai","model":"gpt-6.2-sol","source":"t3:author-bad","actor":"launcher","lineage_mac":"0000000000000000000000000000000000000000000000000000000000000000"}\n' > "$BAD_LINEAGE_LEDGER"

check_trust() {
    local qid="$1" sha="$2" pr="$3" hdir="$HANDOVER_DIR"
    (
        cd "$FX" || exit 2
        # shellcheck source=scripts/lib/go-gate.sh
        . "$GO_GATE"
        go_trust_verdict "$hdir" "$qid" "$sha" "$REPO" "$pr" ""
    )
}

write_t3_verdict() {
    local qid="$1" ans="$2" sha="$3" pr="$4" br="$5" tid="$6" prov="$7" model="$8" effort="$9" route="${10}"
    local jd ev
    jd="$(bash "$JUDGE_DIR" --t3 "$tid")" || return 1
    ev="$jd/ev-$qid.md"
    if [ "$ans" = "NO-GO" ]; then
        printf 'class: other\nclass-reason: test veto\n\nchecked diff at %s\n' "$sha" > "$ev"
    else
        printf 'checked diff at %s\n' "$sha" > "$ev"
    fi
    bash "$WRITE_VERDICT" "$qid" "$ans" "$sha" --pr "$pr" --branch "$br" \
        --evidence-file "$ev" --model "$model" --effort "$effort" \
        --provider "$prov" --thread-id "$tid" --route-id "$route" >/dev/null
}

R1="$(mk_route "$SHA_CODEX")"
mk_thread "judge-gem-1" "antigravity" "gemini-4-carbon"
bash "$LAUNCH_RECORD" j1 bare antigravity-t3 judge "t3:judge-gem-1" gemini-4-carbon "$R1" high --provider antigravity --head "$SHA_CODEX" --branch feat/codex-work --pr 101
write_t3_verdict j1 GO "$SHA_CODEX" 101 feat/codex-work "judge-gem-1" antigravity gemini-4-carbon high "$R1"
out="$(check_trust j1 "$SHA_CODEX" 101 2>&1)"; rc=$?
check "1. Codex author + Gemini Carbon subscription GO is refused" "$rc" 2
out="$(cd "$FX" && node "$REPO/scripts/lib/verify-judge-route.mjs" "$R1" "$SHA_CODEX" t3:judge-gem-1 --branch feat/codex-work --pr 101 --require-cross-family true 2>&1)"; rc=$?
check "1b. even a PR-bound cross-family Antigravity judge is refused" "$rc" 2
has "1b. refusal directs the caller to the API" "$out" "api-gemini"
out="$(cd "$FX" && node "$REPO/scripts/lib/verify-judge-route.mjs" "$R1" "$SHA_CODEX" t3:judge-gem-1 --branch feat/codex-work --unsupported-option value 2>&1)"; rc=$?
check "1c. unknown verifier option is refused" "$rc" 2
out="$(cd "$FX" && node "$REPO/scripts/lib/verify-judge-route.mjs" "$R1" "$SHA_CODEX" t3:judge-gem-1 --branch feat/codex-work --branch feat/codex-work 2>&1)"; rc=$?
check "1d. duplicate verifier option is refused" "$rc" 2
out="$(cd "$FX" && node "$REPO/scripts/lib/verify-judge-route.mjs" "$R1" "$SHA_CODEX" t3:judge-gem-1 --branch feat/codex-work --pr 404 2>&1)"; rc=$?
check "1e. verifier refuses a mismatched launch PR number" "$rc" 2
rm -f "$HIMMELCTL_CACHE_DIR/launch-logs/j1.log"
bash "$LAUNCH_RECORD" j1 bare antigravity-t3 judge "t3:judge-gem-1" gemini-4-carbon "$R1" high --provider antigravity --head "$SHA_CODEX" --branch feat/codex-work || exit 1
out="$(cd "$FX" && node "$REPO/scripts/lib/verify-judge-route.mjs" "$R1" "$SHA_CODEX" t3:judge-gem-1 --branch feat/codex-work --pr 101 --require-cross-family true 2>&1)"; rc=$?
check "1f. strict cross-family verifier refuses an omitted launch PR" "$rc" 2
has "1f. refusal names PR binding" "$out" "launch binding PR"
out="$(cd "$FX" && node "$REPO/scripts/lib/verify-judge-route.mjs" "$R1" "$SHA_CODEX" t3:judge-gem-1 --branch feat/codex-work --pr 101 2>&1)"; rc=$?
check "1g. verifier refuses an omitted launch PR whenever --pr is supplied" "$rc" 2
out="$(cd "$FX" && node "$REPO/scripts/lib/verify-judge-route.mjs" "$R1" "$SHA_CODEX" t3:judge-gem-1 --branch feat/codex-work 2>&1)"; rc=$?
check "1h. omitting the PR cannot admit an Antigravity judge" "$rc" 2
rm -f "$HIMMELCTL_CACHE_DIR/launch-logs/j1.log"

R2="$(mk_route "$SHA_GEMINI")"
mk_thread "judge-codex-1" "codex" "gpt-6.2-sol"
bash "$LAUNCH_RECORD" j2 bare codex-t3 judge "t3:judge-codex-1" gpt-6.2-sol "$R2" high --provider codex --head "$SHA_GEMINI" --branch feat/gemini-work --pr 102
write_t3_verdict j2 GO "$SHA_GEMINI" 102 feat/gemini-work "judge-codex-1" codex gpt-6.2-sol high "$R2"
out="$(check_trust j2 "$SHA_GEMINI" 102 2>&1)"; rc=$?
check "2. Gemini author + Codex gpt-6.2-sol high T3 judge GO verifies" "$rc" 0
echo '{"models":{"gpt-6.2-sol":{"denied_kinds":["judge"]}}}' > "$HIMMEL_LANE_POLICY_PATH"
out="$(check_trust j2 "$SHA_GEMINI" 102 2>&1)"; rc=$?
rm "$HIMMEL_LANE_POLICY_PATH"
check "2. operator-denied Codex judge is refused" "$rc" 2
has "2. refusal names unranked or unratified" "$out" "unranked or unratified"

mk_thread "judge-gem-3" "antigravity" "gemini-4-carbon"
write_t3_verdict j3 GO "$SHA_CODEX" 101 feat/codex-work "judge-gem-3" antigravity gemini-4-carbon high none
out="$(check_trust j3 "$SHA_CODEX" 101 2>&1)"; rc=$?
check "3. T3 judge GO with no route_id is refused (rc 2)" "$rc" 2
has "3. refusal names route_id" "$out" "requires a valid route_id"

mk_thread "judge-unbound" "antigravity" "gemini-4-neon"
write_t3_verdict j4 GO "$SHA_CODEX" 101 feat/codex-work "judge-unbound" antigravity gemini-4-neon high "$R1"
out="$(check_trust j4 "$SHA_CODEX" 101 2>&1)"; rc=$?
check "4. T3 judge GO without launch-record binding is refused (rc 2)" "$rc" 2
has "4. refusal names launch binding" "$out" "launch binding"

R5="$(mk_route "$SHA_CODEX")"
mk_thread "author-codex-1" "codex" "gpt-6.2-sol"
bash "$LAUNCH_RECORD" j5 bare codex-t3 judge "t3:author-codex-1" gpt-6.2-sol "$R5" high --provider codex --head "$SHA_CODEX" --branch feat/codex-work --pr 101
write_t3_verdict j5 GO "$SHA_CODEX" 101 feat/codex-work "author-codex-1" codex gpt-6.2-sol high "$R5"
out="$(HIMMEL_OPEN_FAMILIES=openai check_trust j5 "$SHA_CODEX" 101 2>&1)"; rc=$?
check "5. author judging its own thread is refused (rc 2)" "$rc" 2
has "5. refusal names author thread" "$out" "author thread"
rm -f "$HIMMELCTL_CACHE_DIR/launch-logs/j5.log"

R6="$(mk_route "$SHA_CODEX")"
mk_thread "judge-codex-same" "codex" "gpt-6.2-sol"
bash "$LAUNCH_RECORD" j6 bare codex-t3 judge "t3:judge-codex-same" gpt-6.2-sol "$R6" high --provider codex --head "$SHA_CODEX" --branch feat/codex-work --pr 101
write_t3_verdict j6 GO "$SHA_CODEX" 101 feat/codex-work "judge-codex-same" codex gpt-6.2-sol high "$R6"
out="$(check_trust j6 "$SHA_CODEX" 101 2>&1)"; rc=$?
check "6. same-family T3 judge is refused while another family may be open (rc 2)" "$rc" 2
has "6. refusal names author family" "$out" "matches author family"

out="$(HIMMEL_OPEN_FAMILIES=openai check_trust j6 "$SHA_CODEX" 101 2>&1)"; rc=$?
check "7a. bare HIMMEL_OPEN_FAMILIES without bank file or fixture flag stays refused (rc 2)" "$rc" 2
printf '{"open_families":["openai"]}\n' > "$TMP/bank-openai-only.json"
out="$(HIMMEL_BANK_STATUS_FILE="$TMP/bank-openai-only.json" check_trust j6 "$SHA_CODEX" 101 2>&1)"; rc=$?
check "7b. same-family distinct thread stays refused without verified bank authority" "$rc" 2
out="$(cd "$FX" && HIMMEL_BANK_STATUS_FILE="$TMP/bank-openai-only.json" node "$REPO/scripts/lib/verify-judge-route.mjs" "$R6" "$SHA_CODEX" t3:judge-codex-same --branch feat/codex-work --pr 101 --require-cross-family true 2>&1)"; rc=$?
check "7c. an explicitly cross-family route requires a different family" "$rc" 2
echo '{"judge_fallback":{"allow_same_family_fallback":true}}' > "$HIMMEL_LANE_POLICY_PATH"
out="$(check_trust j6 "$SHA_CODEX" 101 2>&1)"; rc=$?
check "7d. enabling fallback cannot bless an unmarked route" "$rc" 2
has "7d. missing fallback evidence" "$out" "same_family_fallback"
rm -f "$HIMMELCTL_CACHE_DIR/launch-logs/j6.log"
echo '{"models":{"claude-opus-5-6":{"denied_kinds":["judge"]},"claude-opus-5-5":{"denied_kinds":["judge"]},"grok-4.7":{"denied_kinds":["judge"]}},"judge_fallback":{"allow_same_family_fallback":true,"order":[{"provider":"openai","model":"gpt-6.2-sol"}]}}' > "$HIMMEL_LANE_POLICY_PATH"
fallback="$(node "$ROUTE_JS" ask --kind judge --phase first --delta-class trust --head "$SHA_CODEX" --no-lanes --record --exclude-family openai-codex | jq -er .route_id)"
bash "$LAUNCH_RECORD" j7 bare codex-t3 judge t3:judge-codex-same gpt-6.2-sol "$fallback" high --provider codex --head "$SHA_CODEX" --branch feat/codex-work --pr 101
verify_fallback() {
    (cd "$FX" && node "$REPO/scripts/lib/verify-judge-route.mjs" "$fallback" "$SHA_CODEX" t3:judge-codex-same --branch feat/codex-work --pr 101 "$@")
}
out="$(verify_fallback)"; check "7e. marked fallback verifies" "$?" 0
out="$(verify_fallback --require-cross-family true)"; check "7f. strict verification overrides opt-in" "$?" 2
rm "$HIMMEL_LANE_POLICY_PATH"
out="$(verify_fallback)"; check "7g. removing opt-in invalidates fallback" "$?" 2
rm -f "$HIMMELCTL_CACHE_DIR/launch-logs/j7.log"

R8="$(mk_route "$SHA_NOPROV")"
mk_thread "judge-gem-8" "antigravity" "gemini-4-neon"
bash "$LAUNCH_RECORD" j8 bare antigravity-t3 judge "t3:judge-gem-8" gemini-4-neon "$R8" high --provider antigravity --head "$SHA_NOPROV" --branch feat/no-prov --pr 108
write_t3_verdict j8 GO "$SHA_NOPROV" 108 feat/no-prov "judge-gem-8" antigravity gemini-4-neon high "$R8"
out="$(check_trust j8 "$SHA_NOPROV" 108 2>&1)"; rc=$?
check "8. missing author provenance fails closed (rc 2)" "$rc" 2
has "8. refusal names missing author provenance" "$out" "author provenance"

R9="$(mk_route "$SHA_BADLIN")"
mk_thread "judge-gem-9" "antigravity" "gemini-4-neon"
bash "$LAUNCH_RECORD" j9 bare antigravity-t3 judge "t3:judge-gem-9" gemini-4-neon "$R9" high --provider antigravity --head "$SHA_BADLIN" --branch feat/bad-lineage --pr 109
write_t3_verdict j9 GO "$SHA_BADLIN" 109 feat/bad-lineage "judge-gem-9" antigravity gemini-4-neon high "$R9"
out="$(CR_LEDGER="$BAD_LINEAGE_LEDGER" check_trust j9 "$SHA_BADLIN" 109 2>&1)"; rc=$?
check "9. unverified lineage row fails closed (rc 2)" "$rc" 2
has "9. refusal names unverified lineage" "$out" "unverified lineage"

R10="$(mk_route "$SHA_CODEX")"
mk_thread "judge-mismatch" "antigravity" "gemini-4-hydrogen"
bash "$LAUNCH_RECORD" j10 bare antigravity-t3 judge "t3:judge-mismatch" gemini-4-carbon "$R10" high --provider antigravity --head "$SHA_CODEX" --branch feat/codex-work --pr 101
write_t3_verdict j10 GO "$SHA_CODEX" 101 feat/codex-work "judge-mismatch" antigravity gemini-4-carbon high "$R10"
out="$(check_trust j10 "$SHA_CODEX" 101 2>&1)"; rc=$?
check "10. mismatched T3 thread model vs launch binding is refused (rc 2)" "$rc" 2
has "10. refusal names mismatch" "$out" "does not match launch binding"
rm -f "$HIMMELCTL_CACHE_DIR/launch-logs/j10.log"

R11="$(mk_route "$SHA_CODEX")"
mk_thread "judge-copilot-auto" "acpRegistry_github_copilot" "auto"
bash "$LAUNCH_RECORD" j11 bare copilot-t3 judge "t3:judge-copilot-auto" auto "$R11" high --provider acpRegistry_github_copilot --head "$SHA_CODEX" --branch feat/codex-work --pr 101 || { bad "11. launch-record setup failed"; exit 1; }
write_t3_verdict j11 GO "$SHA_CODEX" 101 feat/codex-work "judge-copilot-auto" acpRegistry_github_copilot auto high "$R11" || { bad "11. verdict fixture write failed"; exit 1; }
out="$(check_trust j11 "$SHA_CODEX" 101 2>&1)"; rc=$?
check "11. Copilot auto unmapped model is refused (rc 2)" "$rc" 2
has "11. refusal names unrecognized model family" "$out" "no recognized model family"
rm -f "$HIMMELCTL_CACHE_DIR/launch-logs/j11.log"

R12="$(mk_route "$SHA_CODEX")"
mk_thread "judge-hydrogen" "antigravity" "gemini-4-hydrogen"
bash "$LAUNCH_RECORD" j12 bare antigravity-t3 judge "t3:judge-hydrogen" gemini-4-hydrogen "$R12" high --provider antigravity --head "$SHA_CODEX" --branch feat/codex-work --pr 101
write_t3_verdict j12 GO "$SHA_CODEX" 101 feat/codex-work "judge-hydrogen" antigravity gemini-4-hydrogen high "$R12"
out="$(check_trust j12 "$SHA_CODEX" 101 2>&1)"; rc=$?
check "12. below-class gemini-4-hydrogen on trust route is refused (rc 2)" "$rc" 2
has "12. Hydrogen is explicitly denied the judge role" "$out" "unranked or unratified"
rm -f "$HIMMELCTL_CACHE_DIR/launch-logs/j12.log"

R13="$(mk_route "$SHA_CODEX")"
mk_thread "judge-med-effort" "antigravity" "gemini-4-carbon"
bash "$LAUNCH_RECORD" j13 bare antigravity-t3 judge "t3:judge-med-effort" gemini-4-carbon "$R13" medium --provider antigravity --head "$SHA_CODEX" --branch feat/codex-work --pr 101
write_t3_verdict j13 GO "$SHA_CODEX" 101 feat/codex-work "judge-med-effort" antigravity gemini-4-carbon medium "$R13"
out="$(check_trust j13 "$SHA_CODEX" 101 2>&1)"; rc=$?
check "13. medium effort on deep trust route is refused (rc 2)" "$rc" 2
has "13. refusal names high effort" "$out" "below the required high effort"
rm -f "$HIMMELCTL_CACHE_DIR/launch-logs/j13.log"

mk_thread "judge-gem-14" "antigravity" "gemini-4-carbon"
write_t3_verdict j14 NO-GO "$SHA_CODEX" 101 feat/codex-work "judge-gem-14" antigravity gemini-4-carbon high "$R1"
out="$(check_trust j14 "$SHA_CODEX" 101 2>&1)"; rc=$?
check "14. NO-GO from Gemini judge at head blocks (rc 2)" "$rc" 2
has "14. refusal names NO-GO" "$out" "NO-GO"

out="$(bash "$REPO/scripts/handover/chief-kit/go.sh" --trust-reviewed go-pr-101 101 "$SHA_CODEX" 2>&1)"; rc=$?
check "15. go-pr-* qid is refused by go.sh --trust-reviewed (rc 2)" "$rc" 2
has "15. refusal names persisted chief GO" "$out" "persisted chief GO"

j16_dir="$(bash "$JUDGE_DIR" 101 c)" || { bad "16. judge-dir setup failed"; exit 1; }
printf 'chief persisted audit at %s\n' "$SHA_CODEX" > "$j16_dir/ev.md" || exit 1
CLAUDE_CODE_SESSION_ID="11111111-2222-3333-4444-555555555555" \
    bash "$WRITE_VERDICT" go-pr-101 GO "$SHA_CODEX" --pr 101 --evidence-file "$j16_dir/ev.md" --model claude-opus-5-5 --effort high >/dev/null || { bad "16. go-pr-101 fixture write failed"; exit 1; }
out="$(check_trust go-pr-101 "$SHA_CODEX" 101 2>&1)"; rc=$?
check "16. go_trust_verdict directly refuses signed go-pr-* qid as merge trust (rc 2)" "$rc" 2
has "16. refusal names chief persistence audit record" "$out" "chief persistence audit record"
out="$( (
    cd "$FX" || exit 2
    # shellcheck source=scripts/lib/go-gate.sh
    . "$GO_GATE"
    go_trust_verdict --allow-audit "$TMP/handover" go-pr-101 "$SHA_CODEX" "$REPO" 101 ""
) 2>&1 )"; rc=$?
check "16b. go_trust_verdict --allow-audit accepts the same signed go-pr-* record" "$rc" 0

R17="$(mk_route "$SHA_CODEX")"
mk_thread "judge-runtime-low" "antigravity" "gemini-4-carbon" "medium"
bash "$LAUNCH_RECORD" j17 bare antigravity-t3 judge "t3:judge-runtime-low" gemini-4-carbon "$R17" high --provider antigravity --head "$SHA_CODEX" --branch feat/codex-work --pr 101
write_t3_verdict j17 GO "$SHA_CODEX" 101 feat/codex-work "judge-runtime-low" antigravity gemini-4-carbon high "$R17"
out="$(check_trust j17 "$SHA_CODEX" 101 2>&1)"; rc=$?
check "17. T3 runtime effort lower than launch binding is refused (rc 2)" "$rc" 2
has "17. refusal names runtime effort mismatch" "$out" "runtime effort medium"
rm -f "$HIMMELCTL_CACHE_DIR/launch-logs/j17.log"

R18="$(mk_route "$SHA_CODEX")"
mk_thread "judge-agy-claude" "antigravity" "claude-opus-5-5"
bash "$LAUNCH_RECORD" j18 bare antigravity-t3 judge "t3:judge-agy-claude" claude-opus-5-5 "$R18" high --provider antigravity --head "$SHA_CODEX" --branch feat/codex-work --pr 101
write_t3_verdict j18 GO "$SHA_CODEX" 101 feat/codex-work "judge-agy-claude" antigravity claude-opus-5-5 high "$R18"
out="$(check_trust j18 "$SHA_CODEX" 101 2>&1)"; rc=$?
check "18. unratified provider/model combo antigravity+claude-opus-5-5 is refused (rc 2)" "$rc" 2
has "18. refusal names unranked or unratified" "$out" "unranked or unratified"
rm -f "$HIMMELCTL_CACHE_DIR/launch-logs/j18.log"

BAD_LEDGER="$TMP/bad-cr.jsonl"
printf '{not valid json\n' > "$BAD_LEDGER"
bash "$LAUNCH_RECORD" j1 bare antigravity-t3 judge "t3:judge-gem-1" gemini-4-carbon "$R1" high --provider antigravity --head "$SHA_CODEX" --branch feat/codex-work --pr 101
out="$(CR_LEDGER="$BAD_LEDGER" check_trust j1 "$SHA_CODEX" 101 2>&1)"; rc=$?
check "19. malformed CR_LEDGER fails closed (rc 2)" "$rc" 2
has "19. refusal names malformed JSON" "$out" "malformed JSON"

bash "$LAUNCH_RECORD" j1dup bare antigravity-t3 judge "t3:judge-gem-dup" gemini-4-carbon "$R1" high --provider antigravity --head "$SHA_CODEX" --branch feat/codex-work --pr 101
out="$(check_trust j1 "$SHA_CODEX" 101 2>&1)"; rc=$?
check "19b. duplicate distinct judge launch records for same route_id are refused (rc 2)" "$rc" 2
has "19b. refusal names unique launch record" "$out" "exactly one T3 judge launch record"
rm -f "$HIMMELCTL_CACHE_DIR/launch-logs/j1.log" "$HIMMELCTL_CACHE_DIR/launch-logs/j1dup.log"

j20_dir="$(bash "$JUDGE_DIR" 101)"
printf 'legacy native claude review at %s\n' "$SHA_CODEX" > "$j20_dir/ev.md"
CLAUDE_CODE_SESSION_ID="11111111-2222-3333-4444-555555555555" \
    bash "$WRITE_VERDICT" j20 GO "$SHA_CODEX" --pr 101 --evidence-file "$j20_dir/ev.md" --model claude-opus-5-5 --effort high >/dev/null
out="$(check_trust j20 "$SHA_CODEX" 101 2>&1)"; rc=$?
check "20. legacy native Claude verdict with route_id: none stays accepted" "$rc" 0

legacy_route_check() {
    local model="$1" mode="${2:-}"
    (
        cd "$FX" || exit 2
        # shellcheck source=scripts/lib/go-gate.sh
        . "$GO_GATE"
        local snap
        snap=$(printf "writer-session: 11111111-2222-3333-4444-555555555555\n\n## Verdict\n\n**GO** for head \`%s\`.\n\npr: 101\n%sroute_id: none\n\nreview\n" "$SHA_CODEX" "${model:+model: $model$'\n'}")
        go_check_verdict_route "$snap" "$REPO" "$SHA_CODEX" j20 "$mode"
    )
}
out="$(legacy_route_check '')"; rc=$?
check "20a. missing legacy declared model is refused" "$rc" 2
out="$(legacy_route_check unknown)"; rc=$?
check "20b. unknown legacy declared model is refused" "$rc" 2
out="$(legacy_route_check claude-opus-5-5 cross-family)"; rc=$?
check "20c. legacy declared Claude verdict is not strict cross-family evidence" "$rc" 2

j21_dir="$(bash "$JUDGE_DIR" 101 b)" || { bad "21. judge-dir setup failed"; exit 1; }
printf 'non-claude unknown model at %s\n' "$SHA_CODEX" > "$j21_dir/ev.md" || exit 1
CLAUDE_CODE_SESSION_ID="11111111-2222-3333-4444-555555555555" \
    bash "$WRITE_VERDICT" j21 GO "$SHA_CODEX" --pr 101 --evidence-file "$j21_dir/ev.md" --model mystery-x-1 --effort high >/dev/null || { bad "21. verdict fixture write failed"; exit 1; }
out="$(check_trust j21 "$SHA_CODEX" 101 2>&1)"; rc=$?
check "21. positive native-Claude predicate refuses non-Claude model with route_id: none (rc 2)" "$rc" 2
has "21. refusal names route_id requirement" "$out" "requires a valid route_id"

R22="$(mk_route "$SHA_CODEX")"
NAT22_SID="44444444-4444-4444-8444-444444444444"
mkdir -p "$HOME/.claude/projects/nat22" || exit 1
bash "$LAUNCH_RECORD" j22-nat bare native judge "$NAT22_SID" opus "$R22" high || exit 1
printf '{"type":"assistant","message":{"model":"claude-opus-5-5"}}\n' > "$HOME/.claude/projects/nat22/$NAT22_SID.jsonl" || exit 1
out="$(node "$REPO/scripts/lib/verify-judge-route.mjs" "$R22" "$SHA_CODEX" "$NAT22_SID" --model gpt-5.4 --provider codex --effort high --branch feat/codex-work 2>&1)"; rc=$?
check "22a. native route refuses non-Claude declared provider/model (rc 2)" "$rc" 2
has "22a. refusal names non-Claude provider" "$out" "refuses non-Claude provider"
out="$(node "$REPO/scripts/lib/verify-judge-route.mjs" "$R22" "$SHA_CODEX" "$NAT22_SID" --model gpt-5.4 --effort high --branch feat/codex-work 2>&1)"; rc=$?
check "22b. native route refuses non-Claude declared model (rc 2)" "$rc" 2
has "22b. refusal names non-Claude model" "$out" "refuses non-Claude model"
printf '{"type":"assistant","message":{"model":"gpt-5.4"}}\n' > "$HOME/.claude/projects/nat22/$NAT22_SID.jsonl" || exit 1
out="$(node "$REPO/scripts/lib/verify-judge-route.mjs" "$R22" "$SHA_CODEX" "$NAT22_SID" --model claude-opus-5-6 --effort high --branch feat/codex-work 2>&1)"; rc=$?
check "22c. native route refuses non-Anthropic transcript effective model (rc 2)" "$rc" 2
has "22c. refusal names not an Anthropic model" "$out" "not an Anthropic model"
printf '{"type":"assistant","message":{"model":"claude-opus-5-6"}}\n' > "$HOME/.claude/projects/nat22/$NAT22_SID.jsonl" || exit 1
out="$(node "$REPO/scripts/lib/verify-judge-route.mjs" "$R22" "$SHA_CODEX" "$NAT22_SID" --model claude-opus-5-6 --effort high --branch feat/codex-work 2>&1)"; rc=$?
check "22d. native route still accepts native Claude Opus transcript (rc 0)" "$rc" 0
rm -f "$HIMMELCTL_CACHE_DIR/launch-logs/j22-nat.log"

VJR="$REPO/scripts/lib/verify-judge-route.mjs"
DJ_J="1111111111111111111111111111111111111111"
DJ_J2="2222222222222222222222222222222222222222"
git -C "$FX" checkout -q -b feat/claude-work main && printf '# claude\n' >> "$FX/app.sh" && git -C "$FX" commit -qam "feat: claude-work" || exit 1
SHA_CLAUDE="$(git -C "$FX" rev-parse feat/claude-work)"
bash "$SET_FAMILY" --model claude-opus-5-5 --source "t3:author-claude-1" --actor launcher --worktree "$FX" >/dev/null || { echo "FATAL: set-impl-family claude"; exit 1; }

ask_row() {
    jq -nc --arg r "$1" --arg c "$2" --arg ph "$3" --arg dc "$4" --arg h "$5" --arg j "${6:-}" --arg q "${7:-}" \
        '{v:1,event:"ask",kind:"ask",route_id:$r,rule:"J2",class:$c,asked:({kind:"judge",phase:$ph,delta_class:$dc,head:$h}
          + (if $j != "" then {judged_head:$j} else {} end) + (if $q != "" then {prior_qid:$q} else {} end))}' >> "$HIMMEL_ROUTE_LEDGER"
}
dj_verify() {
    local route="$1" head="$2" tid="$3" prov="$4" model="$5" effort="$6" lane="$7" br="$8" pr="$9"
    shift 9
    mk_thread "$tid" "$prov" "$model"
    rm -f "$HIMMELCTL_CACHE_DIR/launch-logs/dj-$tid.log"
    bash "$LAUNCH_RECORD" "dj-$tid" bare "$lane" judge "t3:$tid" "$model" "$route" "$effort" --provider "$prov" --head "$head" --branch "$br" --pr "$pr" >/dev/null || return 99
    (cd "$FX" && node "$VJR" "$route" "$head" "t3:$tid" --branch "$br" --pr "$pr" --model "$model" --effort "$effort" "$@" 2>&1)
}

ask_row 0a0a0a0a0a0a deep first trust "$SHA_CODEX"
ask_row aaaaaaaaaaa1 standard re-judge finding "$SHA_GEMINI" "$DJ_J" dj-q1
ask_row aaaaaaaaaaa1 standard re-judge finding "$SHA_GEMINI" "$DJ_J" dj-q1
ask_row 0b0b0b0b0b0b deep first trust "$SHA_CLAUDE"

out="$(dj_verify aaaaaaaaaaa1 "$SHA_GEMINI" dj-sonnet-g claudeAgent claude-sonnet-5-5 high claude-t3 feat/gemini-work 102 --delta-verified "$DJ_J")"; rc=$?
check "DJ1. standard Sonnet/high T3 verdict of a Gemini-authored PR admitted with --delta-verified J" "$rc" 0
out="$(dj_verify aaaaaaaaaaa1 "$SHA_GEMINI" dj-sonnet-g claudeAgent claude-sonnet-5-5 high claude-t3 feat/gemini-work 102)"; rc=$?
check "DJ6. the same standard verdict without the option is refused" "$rc" 2
has "DJ6. refusal names the deep floor" "$out" "below the required deep"

ask_row aaaaaaaaaaa2 standard re-judge finding "$SHA_GEMINI" "$DJ_J" dj-q1
out="$(dj_verify aaaaaaaaaaa2 "$SHA_GEMINI" dj-codex-g codex gpt-6.2-sol high codex-t3 feat/gemini-work 102)"; rc=$?
check "DJ1c. Codex high meets the deep floor without the option" "$rc" 0
ask_row aaaaaaaaaaa3 standard re-judge finding "$SHA_GEMINI" "$DJ_J" dj-q1
out="$(dj_verify aaaaaaaaaaa3 "$SHA_GEMINI" dj-codex-g2 codex gpt-6.2-sol high codex-t3 feat/gemini-work 102 --delta-verified "$DJ_J")"; rc=$?
check "DJ1d. Codex high also meets the verified delta floor" "$rc" 0

ask_row aaaaaaaaaaa4 standard re-judge finding "$SHA_CODEX" "$DJ_J" dj-q2
out="$(dj_verify aaaaaaaaaaa4 "$SHA_CODEX" dj-sonnet-c claudeAgent claude-sonnet-5-5 high claude-t3 feat/codex-work 101 --delta-verified "$DJ_J")"; rc=$?
check "DJ2. standard Sonnet judge of a Codex author admitted with --delta-verified J" "$rc" 0

out="$(cd "$FX" && node "$VJR" --delta-ask aaaaaaaaaaa1 "$SHA_GEMINI" 2>&1)"; rc=$?
check "DJ3. --delta-ask prints J Q for a finding route" "$out" "$DJ_J dj-q1"
check "DJ3. --delta-ask exit 0" "$rc" 0
ask_row aaaaaaaaaab1 standard re-judge finding "$SHA_GEMINI" "$DJ_J" dj-q1
ask_row aaaaaaaaaab1 standard re-judge finding "$SHA_GEMINI" "$DJ_J2" dj-q1
out="$(cd "$FX" && node "$VJR" --delta-ask aaaaaaaaaab1 "$SHA_GEMINI" 2>&1)"; rc=$?
check "DJ3. disagreeing judged_head exits 2" "$rc" 2
has "DJ3. disagreeing judged_head named" "$out" "asks disagree on judged_head"
ask_row aaaaaaaaaab2 standard re-judge finding "$SHA_GEMINI" "$DJ_J"
out="$(cd "$FX" && node "$VJR" --delta-ask aaaaaaaaaab2 "$SHA_GEMINI" 2>&1)"; rc=$?
check "DJ3. an ask without prior_qid exits 2" "$rc" 2
has "DJ3. missing prior_qid named" "$out" "ask lacks prior_qid"

out="$(dj_verify aaaaaaaaaaa1 "$SHA_GEMINI" dj-sonnet-g claudeAgent claude-sonnet-5-5 high claude-t3 feat/gemini-work 102 --delta-verified "$DJ_J2")"; rc=$?
check "DJ4. a --delta-verified J differing from the asks exits 2" "$rc" 2
has "DJ4. refusal names judged_head mismatch" "$out" "judged_head mismatch"

ask_row aaaaaaaaaaf1 standard re-judge finding "$SHA_GEMINI" "$DJ_J" dj-q1
ask_row aaaaaaaaaaf1 standard re-judge finding "$SHA_GEMINI" "$DJ_J" dj-q2
out="$(dj_verify aaaaaaaaaaf1 "$SHA_GEMINI" dj-sonnet-g claudeAgent claude-sonnet-5-5 high claude-t3 feat/gemini-work 102 --delta-verified "$DJ_J")"; rc=$?
check "DJ10. asks disagreeing on prior_qid refuse --delta-verified at the final verifier" "$rc" 2
has "DJ10. refusal names the prior_qid disagreement" "$out" "asks disagree on prior_qid"

ask_row aaaaaaaaaac1 deep re-judge trust "$SHA_GEMINI" "$DJ_J" dj-q1
ask_row aaaaaaaaaac2 deep first trust "$SHA_GEMINI"
ask_row aaaaaaaaaac3 deep re-judge none "$SHA_GEMINI" "$DJ_J" dj-q1
for r in c1 c2 c3; do
    out="$(dj_verify "aaaaaaaaaa$r" "$SHA_GEMINI" "dj-g-$r" antigravity gemini-4-carbon high antigravity-t3 feat/gemini-work 102 --delta-verified "$DJ_J")"; rc=$?
    check "DJ5. --delta-verified on a $r route exits 2" "$rc" 2
    has "DJ5. $r refusal names not a re-judge finding route" "$out" "not a re-judge finding route"
done

ask_row aaaaaaaaaad0 deep first trust "$SHA_CODEX"
out="$(dj_verify aaaaaaaaaad0 "$SHA_CODEX" dj-sub antigravity_worker gemini-4-carbon high t3 feat/codex-work 101)"; rc=$?
check "DJ6. generic T3 lane cannot admit an Antigravity instance" "$rc" 2
has "DJ6. refusal names API alternative" "$out" "api-gemini"

ask_row aaaaaaaaaad1 standard re-judge finding "$SHA_CODEX" "$DJ_J" dj-q2
out="$(dj_verify aaaaaaaaaad1 "$SHA_CODEX" dj-opus-c claudeAgent claude-opus-5-5 high claude-t3 feat/codex-work 101)"; rc=$?
check "DJ7. a deep verdict without the option is admitted" "$rc" 0
ask_row aaaaaaaaaad2 standard re-judge finding "$SHA_CODEX"
out="$(dj_verify aaaaaaaaaad2 "$SHA_CODEX" dj-opus-h claudeAgent claude-opus-5-5 high claude-t3 feat/codex-work 101)"; rc=$?
check "DJ9. a historical ask row (no judged_head) verifies identically" "$rc" 0

ask_row aaaaaaaaaae1 deep first trust "$SHA_CLAUDE"
out="$(dj_verify aaaaaaaaaae1 "$SHA_CLAUDE" dj-opus-cl claudeAgent claude-opus-5-5 high claude-t3 feat/claude-work 110)"; rc=$?
check "DJ8a. deep same-family T3 judge without the option is refused" "$rc" 2
has "DJ8a. refusal names the family" "$out" "matches author family"
ask_row aaaaaaaaaae2 standard re-judge finding "$SHA_CLAUDE" "$DJ_J" dj-q3
out="$(dj_verify aaaaaaaaaae2 "$SHA_CLAUDE" dj-sonnet-cl claudeAgent claude-sonnet-5-5 high claude-t3 feat/claude-work 110 --delta-verified "$DJ_J")"; rc=$?
check "DJ8b. a same-family standard judge under --delta-verified is refused" "$rc" 2
has "DJ8b. refusal names the same family reason" "$out" "matches author family"

LONG_TID="thread:delegated-task:command%3Amcp%3Ajudge%3A$(printf 'a%.0s' $(seq 1 110))"
mk_thread "$LONG_TID" "claudeAgent" "claude-opus-5-5" high
RL="$(mk_route "$SHA_CODEX")"
bash "$LAUNCH_RECORD" jlong bare claude-t3 judge "t3:$LONG_TID" claude-opus-5-5 "$RL" high --provider claudeAgent --head "$SHA_CODEX" --branch feat/codex-work --pr 101
check "L1. launch-record accepts the long encoded T3 judge id" "$?" 0
write_t3_verdict jlong GO "$SHA_CODEX" 101 feat/codex-work "$LONG_TID" claudeAgent claude-opus-5-5 high "$RL"
check "L2. write-verdict accepts the long encoded T3 judge id" "$?" 0
out="$(cd "$FX" && node "$REPO/scripts/lib/verify-judge-route.mjs" "$RL" "$SHA_CODEX" "t3:$LONG_TID" --branch feat/codex-work --pr 101 --require-cross-family true 2>&1)"; rc=$?
check "L3. the verifier passes the long encoded id verbatim to t3 thread show" "$rc" 0
out="$(cd "$FX" && node "$REPO/scripts/lib/verify-judge-route.mjs" "$RL" "$SHA_CODEX" "t3:$LONG_TID" --branch feat/codex-work 2>&1)"; rc=$?
check "L3b. an allowed judge still verifies when --pr is omitted" "$rc" 0
out="$(check_trust jlong "$SHA_CODEX" 101 2>&1)"; rc=$?
check "L4. go_trust_verdict accepts the long encoded T3 judge GO" "$rc" 0
for bad_tid in "$(printf 'a%.0s' $(seq 1 257))" 'a%ZZb' 'a%2eb' 'a%2Eb' 'a%2fb' 'a%5cb' 'a%00b' 'a%' 'a/b' 'a\b' 'a b' 'a;b' 'a%2e%2e' 'a..b'; do
    out="$(cd "$FX" && node "$REPO/scripts/lib/verify-judge-route.mjs" "$RL" "$SHA_CODEX" "t3:$bad_tid" --branch feat/codex-work --pr 101 2>&1)"; rc=$?
    check "L5. the verifier refuses a bad T3 writer id [${bad_tid:0:24}]" "$rc" 2
    has "L5. ...as no valid judge session" "$out" "names no native or T3 judge session"
done

echo "PASS: $pass FAIL: $fail"
[ "$fail" -eq 0 ]
