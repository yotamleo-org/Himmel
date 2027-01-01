#!/usr/bin/env bash
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
WRITE_VERDICT="$REPO/scripts/handover/chief-kit/write-verdict.sh"
LAUNCH_RECORD="$REPO/scripts/handover/launch-record.sh"
JUDGE_DIR="$REPO/scripts/judge-dir.sh"
SET_FAMILY="$REPO/scripts/handover/set-impl-family.sh"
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

second_record() {
    local real="$HIMMELCTL_CACHE_DIR"
    HIMMELCTL_CACHE_DIR="$TMP/second" "$@"
    cp "$TMP/second/launch-logs/"*.log "$real/launch-logs/"
    rm -rf "$TMP/second"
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

second_record bash "$LAUNCH_RECORD" j1dup bare antigravity-t3 judge "t3:judge-gem-dup" gemini-4-carbon "$R1" high --provider antigravity --head "$SHA_CODEX" --branch feat/codex-work --pr 101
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
    local model="$1" mode="${2:-}" effort="${3-high}"
    (
        cd "$FX" || exit 2
        # shellcheck source=scripts/lib/go-gate.sh
        . "$GO_GATE"
        local snap
        snap=$(printf "writer-session: 11111111-2222-3333-4444-555555555555\n\n## Verdict\n\n**GO** for head \`%s\`.\n\npr: 101\n%s%sroute_id: none\n\nreview\n" "$SHA_CODEX" "${model:+model: $model$'\n'}" "${effort:+effort: $effort$'\n'}")
        go_check_verdict_route "$snap" "$REPO" "$SHA_CODEX" j20 "$mode"
    )
}
out="$(legacy_route_check '')"; rc=$?
check "20a. missing legacy declared model is refused" "$rc" 2
out="$(legacy_route_check unknown)"; rc=$?
check "20b. unknown legacy declared model is refused" "$rc" 2
out="$(legacy_route_check claude-opus-5-5 cross-family)"; rc=$?
check "20c. legacy declared Claude verdict is not strict cross-family evidence" "$rc" 2
out="$(legacy_route_check claude-opus-5-5)"; rc=$?
check "20d. legacy declared Claude verdict at high is accepted (rc 0)" "$rc" 0
out="$(legacy_route_check claude-opus-5-5 '' medium)"; rc=$?
check "20e. legacy declared Claude verdict at medium on an unreadable change is refused (rc 2)" "$rc" 2
has "20e. refusal names the effort" "$out" "below the effort"
out="$(legacy_route_check claude-opus-5-5 '' '')"; rc=$?
check "20f. legacy declared Claude verdict without an effort is refused (rc 2)" "$rc" 2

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
out="$(node "$REPO/scripts/lib/verify-judge-route.mjs" "$R22" "$SHA_CODEX" "$NAT22_SID" --model claude-opus-5-6 --effort medium --trust-change true --branch feat/codex-work 2>&1)"; rc=$?
check "22e. native medium on a trust route of a protected change is refused (rc 2)" "$rc" 2
has "22e. refusal names the effort" "$out" "below the effort"
out="$(node "$REPO/scripts/lib/verify-judge-route.mjs" "$R22" "$SHA_CODEX" "$NAT22_SID" --model claude-opus-5-6 --branch feat/codex-work 2>&1)"; rc=$?
check "22f. native record without an effort is refused (rc 2)" "$rc" 2
has "22f. refusal names the missing effort" "$out" "effort absent"
R22N="$(mk_route "$SHA_CODEX" first non-trust)"
bash "$LAUNCH_RECORD" j22-ord bare native judge "$NAT22_SID" opus "$R22N" medium || exit 1
out="$(node "$REPO/scripts/lib/verify-judge-route.mjs" "$R22N" "$SHA_CODEX" "$NAT22_SID" --model claude-opus-5-6 --effort medium --branch feat/codex-work 2>&1)"; rc=$?
check "22g. native medium on an ordinary route is accepted (rc 0)" "$rc" 0
out="$(node "$REPO/scripts/lib/verify-judge-route.mjs" "$R22N" "$SHA_CODEX" "$NAT22_SID" --model claude-opus-5-6 --effort medium --trust-change true --branch feat/codex-work 2>&1)"; rc=$?
check "22h. native medium on a protected change is refused (rc 2)" "$rc" 2
bash "$LAUNCH_RECORD" j22-tr bare native judge "$NAT22_SID" opus "$R22" medium || exit 1
out="$(node "$REPO/scripts/lib/verify-judge-route.mjs" "$R22" "$SHA_CODEX" "$NAT22_SID" --model claude-opus-5-6 --effort medium --branch feat/codex-work 2>&1)"; rc=$?
check "22i. native medium on a trust route of an ordinary change is accepted (rc 0)" "$rc" 0
rm -f "$HIMMELCTL_CACHE_DIR/launch-logs/j22-nat.log" "$HIMMELCTL_CACHE_DIR/launch-logs/j22-ord.log" "$HIMMELCTL_CACHE_DIR/launch-logs/j22-tr.log"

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
out="$(dj_verify aaaaaaaaaaa1 "$SHA_GEMINI" dj-sonnet-g claudeAgent claude-sonnet-5-5 medium claude-t3 feat/gemini-work 102 --delta-verified "$DJ_J")"; rc=$?
check "DJ1m. the same re-judge of an ordinary change at medium is admitted" "$rc" 0
out="$(dj_verify aaaaaaaaaaa1 "$SHA_GEMINI" dj-sonnet-g claudeAgent claude-sonnet-5-5 medium claude-t3 feat/gemini-work 102 --delta-verified "$DJ_J" --trust-change true)"; rc=$?
check "DJ1t. the same at medium on a protected change is refused" "$rc" 2
has "DJ1t. refusal names the high floor" "$out" "below the required high effort"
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

cat > "$TMP/bin/gh" <<'EOF'
#!/usr/bin/env bash
[ "$1 $2" = "pr view" ] || exit 1
jq -nc --arg h "$GH_HEAD" --arg b "$GH_BRANCH" '{state:"OPEN",headRefOid:$h,headRefName:$b,baseRefName:"main",isCrossRepository:false}'
EOF
chmod +x "$TMP/bin/gh"
export PATH="$TMP/bin:$PATH" GH_HEAD="$SHA_CODEX" GH_BRANCH=feat/codex-work
LOGS="$HIMMELCTL_CACHE_DIR/launch-logs"
BGROOT="$TMP/handover"
RB="$(mk_route "$SHA_CODEX")"
VJR="$REPO/scripts/lib/verify-judge-route.mjs"
SHA_X=0000000000000000000000000000000000000001
ORIGIN="$(bash -c '. "$1" && go_origin_slug "$2" --qualified' _ "$GO_GATE" "$FX")"
branch_go() {
    local qid="$1" tid="$2" prov="$3" ans="${4:-GO}" sha="${5:-$SHA_CODEX}" br="${6:-feat/codex-work}" model="${7:-claude-opus-5-5}" eff="${8:-high}" route="${9:-$RB}" jd
    shift "$(($# < 9 ? $# : 9))"
    [ -s "$TMP/jd-$tid" ] || bash "$JUDGE_DIR" --t3 "$tid" > "$TMP/jd-$tid" || return 1
    jd="$(cat "$TMP/jd-$tid")"
    printf 'class: other\nclass-reason: test\n\nchecked diff %s\n' "$RANDOM" > "$jd/ev-$qid.md"
    (cd "$FX" && bash "$WRITE_VERDICT" "$qid" "$ans" "$sha" --branch "$br" --evidence-file "$jd/ev-$qid.md" \
        --model "$model" --effort "$eff" --provider "$prov" --thread-id "$tid" --route-id "$route" "$@" 2>&1)
}
launch() {
    local tid="$1" prov="$2"
    shift 2
    bash "$LAUNCH_RECORD" "$tid" bare claude-t3 judge "t3:$tid" claude-opus-5-5 "${LAUNCH_ROUTE:-$RB}" high --provider "$prov" "$@"
}
relaunch() { rm -f "$LOGS"/*.log; launch "$@"; }
bind_go() { (cd "$FX" && bash "$WRITE_VERDICT" "$1" GO "$SHA_CODEX" --bind --pr 101 2>&1); }
direct() { (cd "$FX" && node "$VJR" "${ASKED:-$RB}" "$SHA_CODEX" "t3:${JUDGE:-judge-br}" --branch feat/codex-work --pr 101 --repo "${AS_REPO:-$ORIGIN}" "$@" 2>&1); }
row() {
    local name="$1" want="$2" text="$3" got=0 said
    shift 3
    said="$("$@" 2>&1)" || got=$?
    check "$name" "$got" "$want"
    has "$name: the reason" "$said" "$text"
    case "$said" in *API*) bad "$name: speaks of an API judge ($said)" ;; esac
}
AT=(--head "$SHA_CODEX" --branch feat/codex-work)
mk_thread judge-br claudeAgent_console-judge claude-opus-5-5 high
relaunch judge-br claudeAgent_console-judge "${AT[@]}"
out="$(branch_go bg1 judge-br claudeAgent_console-judge)" || bad "BG setup: $out"
veto="$(find "$BGROOT" -path '*/verdicts/j14/judge.md')"
row "BG0. the NO-GO of another judge at this head stops the bind" 6 "j14 holds a NO-GO" bind_go bg1
rm "$veto"
row "BG1. a launch without pr= is refused outside a bind" 2 "launch binding PR is missing" direct
row "BG2. --bound-from by hand, no such record" 2 "bg0/judge.md is missing or unreadable" direct --bound-from bg0/judge.md
row "BG3. --bound-from that climbs out" 2 "does not name a verdict record" direct --bound-from ../bg1/judge.md
row "BG4. a T3 branch GO binds" 0 "bind-pr101-$SHA_CODEX.md" bind_go bg1
row "BG5. ...and passes the merge check" 0 "" check_trust bg1 "$SHA_CODEX" 101
row "BG6. ...for that PR only" 2 "names PR #101" check_trust bg1 "$SHA_CODEX" 102
row "BG7. a bound record is no proof" 2 "is no plain branch GO" direct --bound-from "bg1/bind-pr101-$SHA_CODEX.md"
GH_HEAD=$SHA_X row "BG8. the PR is at another head" 6 "must be open" bind_go bg1
GH_BRANCH=feat/x row "BG9. the PR is open from another branch" 6 "must be open" bind_go bg1
src="$(find "$BGROOT" -path '*/verdicts/bg1/judge.md')"
cp "$src" "$TMP/bg1.save"
echo edit >> "$src"
row "BG10. the branch GO changed after the bind" 2 "no valid mac" check_trust bg1 "$SHA_CODEX" 101
row "BG10. ...also for the verifier" 2 "carries no valid mac" direct --bound-from bg1/judge.md
row "BG11. the branch GO changed before the bind" 6 "invalid source mac" bind_go bg1
rm "$src"
row "BG12. the branch GO is gone after the bind" 2 "is missing or unreadable" check_trust bg1 "$SHA_CODEX" 101
cp "$TMP/bg1.save" "$src"
relaunch judge-br claudeAgent_console-judge "${AT[@]}" --pr 102
row "BG13. the launch names another PR" 6 "launch binding PR does not match" bind_go bg1
relaunch judge-br claudeAgent_console-judge --head "$SHA_CODEX" --branch feat/other
row "BG14. the launch names another branch" 6 "launch binding branch" bind_go bg1
relaunch judge-br claudeAgent_console-judge --head "$SHA_X" --branch feat/codex-work
row "BG15. the launch names another head" 6 "launch binding head" bind_go bg1
rm -f "$LOGS"/*.log
row "BG16. no launch line" 6 "no authoritative T3 launch binding" bind_go bg1
relaunch judge-br claudeAgent_console-judge "${AT[@]}" --pr 101
row "BG17. a launch that names the PR binds" 0 "bind-pr101-$SHA_CODEX.md" bind_go bg1
row "BG18. ...and passes the merge check" 0 "" check_trust bg1 "$SHA_CODEX" 101
relaunch judge-br claudeAgent_console-judge "${AT[@]}"
second_record launch judge-br2 claudeAgent_console-judge "${AT[@]}"
row "BG19. two judges under one route number" 6 "exactly one T3 judge launch record" bind_go bg1
row "BG20. ...also after the bind" 2 "exactly one T3 judge launch record" check_trust bg1 "$SHA_CODEX" 101
mk_thread judge-odd mystery_judge claude-opus-5-5 high
relaunch judge-odd mystery_judge "${AT[@]}"
out="$(branch_go bg2 judge-odd mystery_judge)" || bad "BG21 setup: $out"
row "BG21. an unknown provider" 6 "no configured judge instance" bind_go bg2
relaunch judge-br claudeAgent_console-judge "${AT[@]}"
row "BG22. the signed GO of another judge is no proof" 2 "writer-session does not match" direct --bound-from bg2/judge.md

n=23
for prov in claudeAgent_worker-impl claudeAgent_made-up; do
    mk_thread judge-x "$prov" claude-opus-5-5 high
    out="$(branch_go "bg$n" judge-x "$prov")" || bad "BG$n setup: $out"
    relaunch judge-x "$prov" "${AT[@]}"
    row "BG$n. $prov is no judge, launch without pr=" 6 "no configured judge instance" bind_go "bg$n"
    relaunch judge-x "$prov" "${AT[@]}" --pr 101
    row "BG$n. ...nor with pr=" 6 "no configured judge instance" bind_go "bg$n"
    JUDGE=judge-x row "BG$n. ...nor at the merge check" 2 "no configured judge instance" direct --bound-from "bg$n/judge.md"
    JUDGE=judge-x row "BG$n. ...outside a bind it passes this check, as before" 0 "" direct
    n=$((n + 1))
done
mk_thread judge-aud claudeAgent_auditor claude-opus-5-5 high
relaunch judge-aud claudeAgent_auditor "${AT[@]}"
out="$(branch_go bg25 judge-aud claudeAgent_auditor)" || bad "BG25 setup: $out"
row "BG25. the second configured judge instance binds" 0 "bind-pr101-$SHA_CODEX.md" bind_go bg25
mk_thread judge-bare claudeAgent claude-opus-5-5 high
relaunch judge-bare claudeAgent "${AT[@]}" --pr 101
out="$(branch_go bg26 judge-bare claudeAgent)" || bad "BG26 setup: $out"
row "BG26. the bare claudeAgent binds with pr=, as before" 0 "bind-pr101-$SHA_CODEX.md" bind_go bg26
row "BG26. ...and passes the merge check" 0 "" check_trust bg26 "$SHA_CODEX" 101
lane_go() { branch_go "$1" "$2" "$3" GO "$SHA_CODEX" feat/codex-work claude-opus-5-5 high "$RB" --lane --base main; }
lane_bind() { (cd "$FX" && bash "$WRITE_VERDICT" lane-pr101 GO "$SHA_CODEX" --lane --bind --source-qid "$1" --pr 101 2>&1); }
out="$(lane_go bg41 judge-bare claudeAgent)" || bad "BG41 setup: $out"
row "BG41. a lane GO of the bare claudeAgent, launch with pr=, binds as before" 0 "/lane-pr101/bind-pr101-$SHA_CODEX.md" lane_bind bg41
relaunch judge-br claudeAgent_console-judge "${AT[@]}" --pr 101
out="$(lane_go bg41c judge-br claudeAgent_console-judge)" || bad "BG41 setup: $out"
row "BG41. ...of a configured instance stays refused" 6 "a lane GO of this T3 judge cannot be bound" lane_bind bg41c
relaunch judge-bare claudeAgent "${AT[@]}"
row "BG27. the bare claudeAgent without pr=" 6 "no configured judge instance" bind_go bg26
row "BG27. ...also at the merge check of an earlier bind" 2 "no configured judge instance" check_trust bg26 "$SHA_CODEX" 101
bare_branch() { (cd "$FX" && node "$VJR" "$RB" "$SHA_CODEX" t3:judge-bare --branch feat/codex-work --repo "$ORIGIN" --bound-from bg26/judge.md "$@" 2>&1); }
row "BG27. ...nor in a branch call without the disposition option" 2 "no configured judge instance" bare_branch
row "BG27. ...nor in such a call with the disposition option" 2 "no configured judge instance" bare_branch --branch-disposition true --base main

relaunch judge-br claudeAgent_console-judge "${AT[@]}"
second_record launch judge-br2 claudeAgent_console-judge "${AT[@]}" --pr 101
row "BG28. a second judge launched with pr=: the GO of the second" 2 "launch binding PR is missing" \
    node "$VJR" "$RB" "$SHA_CODEX" t3:judge-br2 --branch feat/codex-work --pr 101
row "BG28. ...and the bind of the first" 6 "exactly one T3 judge launch record" bind_go bg1
RJ="$(mk_route "$SHA_CODEX" re-judge)"
check "BG29. --phase re-judge gives another route number" "$([ "$RJ" != "$RB" ] && echo yes)" yes
mk_thread judge-br2 claudeAgent_console-judge claude-opus-5-5 high
relaunch judge-br claudeAgent_console-judge "${AT[@]}"
LAUNCH_ROUTE="$RJ" launch judge-br2 claudeAgent_console-judge "${AT[@]}" --pr 101
row "BG29. ...then the second judge's GO counts" 0 "" \
    node "$VJR" "$RJ" "$SHA_CODEX" t3:judge-br2 --branch feat/codex-work --pr 101
row "BG29. ...and the first still binds" 0 "bind-pr101-$SHA_CODEX.md" bind_go bg1

relaunch judge-br claudeAgent_console-judge "${AT[@]}"
other() {
    local n="$1" what="$2" text="$3"
    shift 3
    out="$(branch_go "bg$n" judge-br "$@")" || bad "BG$n setup: $out"
    row "BG$n. the signed record $what" 2 "$text" direct --bound-from "bg$n/judge.md"
}
CJ=claudeAgent_console-judge
other 30 "names another branch" "branch does not match" "$CJ" GO "$SHA_CODEX" feat/other
other 31 "names another model" "model does not match" "$CJ" GO "$SHA_CODEX" feat/codex-work claude-sonnet-5-5
other 32 "names another effort" "effort does not match" "$CJ" GO "$SHA_CODEX" feat/codex-work claude-opus-5-5 xhigh
other 33 "names another provider" "provider does not match" claudeAgent_auditor
other 34 "names another route number" "route_id does not match" "$CJ" GO "$SHA_CODEX" feat/codex-work claude-opus-5-5 high "$RJ"
other 35 "is for another head" "is no GO for head" "$CJ" GO "$SHA_GEMINI"
other 36 "is a NO-GO" "is no GO for head" "$CJ" NO-GO
rm "$(find "$BGROOT" -path '*/verdicts/bg36/judge.md')"

out="$(branch_go bg1 judge-br "$CJ")" || bad "BG37 setup: $out"
check "BG37. the same judge signs its GO again" "$(cmp -s "$src" "$TMP/bg1.save" && echo same || echo new)" new
row "BG37. ...and the bound record still counts" 0 "" check_trust bg1 "$SHA_CODEX" 101
out="$(branch_go bg1 judge-br "$CJ" NO-GO)" || bad "BG38 setup: $out"
row "BG38. a NO-GO replaces the branch GO" 2 "is no GO for head" check_trust bg1 "$SHA_CODEX" 101
row "BG38. ...also for the verifier" 2 "is no GO for head" direct --bound-from bg1/judge.md

BG_NWO="$(bash -c '. "$1" && go_origin_slug "$2"' _ "$GO_GATE" "$FX")"
bind_repo() { (cd "$FX" && bash "$WRITE_VERDICT" "$1" GO "$SHA_CODEX" --bind --pr 101 --repo "$BG_NWO" 2>&1); }
trust_repo() {
    # shellcheck source=scripts/lib/go-gate.sh
    (cd "$FX" && . "$GO_GATE" && go_trust_verdict "$BGROOT" "$1" "$SHA_CODEX" "$REPO" 101 "$BG_NWO")
}
relaunch judge-bare claudeAgent "${AT[@]}" --pr 101
out="$(branch_go bg39 judge-bare claudeAgent GO "$SHA_CODEX" feat/codex-work claude-opus-5-5 high "$RB" --repo "$BG_NWO")" || bad "BG39 setup: $out"
row "BG39. a GO with repo: and a launch with pr= binds, as before" 0 "bind-pr101-$SHA_CODEX.md" bind_repo bg39
row "BG39. ...and passes the merge check" 0 "" trust_repo bg39
relaunch judge-br "$CJ" "${AT[@]}"
out="$(branch_go bg40 judge-br "$CJ" GO "$SHA_CODEX" feat/codex-work claude-opus-5-5 high "$RB" --repo "$BG_NWO")" || bad "BG40 setup: $out"
row "BG40. a GO with repo: and a launch without pr=" 6 "is missing or unreadable" bind_repo bg40

verdicts="${src%/bg1/judge.md}"
scope="${verdicts#"$BGROOT/"}"; scope="${scope%/verdicts}"
forge() {
    mkdir -p "$verdicts/$1"
    sed '$d' "$TMP/bg1.save" | awk "$2" > "$verdicts/$1/judge.md"
    bash -c '. "$1" && printf "mac: %s\n" "$(go_verdict_mac "$2" "$3" judge)"' _ "$GO_GATE" "$scope" "$1" < "$verdicts/$1/judge.md" > "$TMP/mac"
    cat "$TMP/mac" >> "$verdicts/$1/judge.md"
}
forge bg42 1
row "BG42. a signed copy of the branch GO is proof" 0 "" direct --bound-from bg42/judge.md
forge bg43 '/^model: / { print "base: main\nprior: NO-GO\nflipped: y" } 1'
row "BG43. ...also with its base and its prior answer" 0 "" direct --bound-from bg43/judge.md
n=44
for line in 'pr: 101' 'repo: acme/fork' 'delta: no-op' 'lane-rubric: R1-R4' 'bound-from: bg1/judge.md' 'made-up: x' 'delta-scope: test-only' "delta-from: $SHA_X" "reviewed-head: $SHA_X"; do
    case "$line" in
        pr:*) at='/^branch: / { print line } 1' ;;
        repo:*|delta:*) at='1; /^branch: / { print line }' ;;
        delta-*|reviewed-*) at='1; END { print line }' ;;
        *) at='1; /^route_id: / { print line }' ;;
    esac
    forge "bg$n" "BEGIN { line = \"$line\" } $at"
    row "BG$n. a record with ${line%% *} is no proof" 2 "is no plain branch GO" direct --bound-from "bg$n/judge.md"
    n=$((n + 1))
done
forge bg92 '1; /^route_id: / { print "tests-by-github: yes" }'
row "PV1. a signed branch GO with tests-by-github: yes after its route number is proof" 0 "" direct --bound-from bg92/judge.md
n=93
for at in '1; /^route_id: / { print "tests-by-github: no" }' '1; /^route_id: / { print "tests-by-github: yes"; print "tests-by-github: yes" }' \
    '/^route_id: / { print "tests-by-github: yes" } 1' '1; /^route_id: / { print "tests-by-github: yes"; print "made-up: x" }'; do
    forge "bg$n" "$at"
    row "PV1. another line, another place or a second one is no proof ($n)" 2 "is no plain branch GO" direct --bound-from "bg$n/judge.md"
    n=$((n + 1))
done
forge bg97 '1; /^route_id: / { print "tests-by-github: yes"; print "suite-skip: scripts/a/test-a.sh"; print "suite-skip: scripts/b/test-b.sh" }'
row "RV1. a signed branch GO with two suite-skip lines after tests-by-github: yes is proof" 0 "" direct --bound-from bg97/judge.md
n=98
for at in '1; /^route_id: / { print "suite-skip: scripts/a/test-a.sh" }' '1; /^route_id: / { print "suite-skip: scripts/a/test-a.sh"; print "tests-by-github: yes" }' \
    '/^route_id: / { print "suite-skip: scripts/a/test-a.sh" } 1' '1; /^route_id: / { print "tests-by-github: yes"; print "suite-skip: scripts/a/test-a.sh and more" }'; do
    forge "bg$n" "$at"
    row "RV1. the line in another place or of another form is no proof ($n)" 2 "is no plain branch GO" direct --bound-from "bg$n/judge.md"
    n=$((n + 1))
done
row "BG53. the bind refuses a lane GO in the trust folder" 6 "is a lane GO, which is no merge trust" bind_go bg47
bind_check() { (cd "$FX" && node "$VJR" --bind-check "$RB" "$SHA_CODEX" 101 "$ORIGIN" feat/codex-work main "$1" 2>&1); }
mkdir -p "$BGROOT/tuser/acme--fork/verdicts/bg1"
cp "$TMP/bg1.save" "$src"
cp "$verdicts/bg45/judge.md" "$BGROOT/tuser/acme--fork/verdicts/bg1/judge.md"
row "BG54. the GO of another repository under the same name" 2 "is not the one in the verdict folder" bind_check "$BGROOT/tuser/acme--fork/verdicts/bg1/judge.md"
row "BG54. ...our own" 0 "" bind_check "$src"
bound_line() { grep -c '^tests-by-github: yes$' "$verdicts/$1/bind-pr101-$SHA_CODEX.md"; }
out="$(branch_go pw4 judge-br "$CJ" GO "$SHA_CODEX" feat/codex-work claude-opus-5-5 high "$RB" --tests-by-github)" || bad "PW4 setup: $out"
row "PW4. a branch GO with the line binds" 0 "bind-pr101-$SHA_CODEX.md" bind_go pw4
check "PW4. ...the bound record has the line" "$(bound_line pw4)" 1
row "PW4. ...and passes the merge check" 0 "" check_trust pw4 "$SHA_CODEX" 101
out="$(branch_go pw4n judge-br "$CJ")" || bad "PW4 setup: $out"
row "PW4. a branch GO without the line binds" 0 "bind-pr101-$SHA_CODEX.md" bind_go pw4n
check "PW4. ...the bound record has no line" "$(bound_line pw4n)" 0
forge rv2 '1; /^route_id: / { print "tests-by-github: yes"; print "suite-skip: scripts/b/test-b.sh"; print "suite-skip: scripts/a/test-a.sh" }'
row "RV2. a branch GO with two suite-skip lines binds" 0 "bind-pr101-$SHA_CODEX.md" bind_go rv2
check "RV2. ...the bound record has both, in order, before the judge's session" "$(sed -n '/^tests-by-github:/,/^route-session:/p' "$verdicts/rv2/bind-pr101-$SHA_CODEX.md" | sed '$d')" "tests-by-github: yes
suite-skip: scripts/b/test-b.sh
suite-skip: scripts/a/test-a.sh"
row "RV2. ...and passes the merge check" 0 "" check_trust rv2 "$SHA_CODEX" 101
AS_REPO=github.com/acme/fork row "BG55. a merge check for another repository" 2 "is no proof for another repository" direct --bound-from bg1/judge.md
row "BG55. ...for no named repository" 2 "is no proof for another repository" \
    node "$VJR" "$RB" "$SHA_CODEX" t3:judge-br --branch feat/codex-work --pr 101 --bound-from bg1/judge.md
forge bg56 '/^writer-session: / { print "writer-session: 01234567-89ab-cdef-0123-456789abcdef"; next } 1'
row "BG56. the GO of a session that is no T3 judge" 2 "names no T3 judge session" bind_check "$verdicts/bg56/judge.md"
row "BG57. a branch check that names no PR, as before" 0 "" node "$VJR" "$RB" "$SHA_CODEX" t3:judge-br --branch feat/codex-work
relaunch judge-br "$CJ" "${AT[@]}" --pr 101
sed 's/ pr=101/ pr=x1/' "$LOGS/judge-br.log" > "$TMP/log" && cp "$TMP/log" "$LOGS/judge-br.log"
row "BG57. ...a launch with a broken number stays refused" 2 "launch binding PR does not match" node "$VJR" "$RB" "$SHA_CODEX" t3:judge-br --branch feat/codex-work

RG="$(mk_route "$SHA_GEMINI")"
mk_thread judge-cdx codex gpt-6.2-sol high
codex_launch() { rm -f "$LOGS"/*.log; bash "$LAUNCH_RECORD" cdx bare codex-t3 judge t3:judge-cdx gpt-6.2-sol "$RG" high --provider codex --head "$SHA_GEMINI" --branch feat/gemini-work "$@"; }
codex_bind() { (cd "$FX" && GH_HEAD=$SHA_GEMINI GH_BRANCH=feat/gemini-work bash "$WRITE_VERDICT" bg58 GO "$SHA_GEMINI" --bind --pr 101 2>&1); }
codex_launch --pr 101
out="$(branch_go bg58 judge-cdx codex GO "$SHA_GEMINI" feat/gemini-work gpt-6.2-sol high "$RG")" || bad "BG58 setup: $out"
row "BG58. codex binds with pr=, as before" 0 "bind-pr101-$SHA_GEMINI.md" codex_bind
row "BG58. ...and passes the merge check" 0 "" check_trust bg58 "$SHA_GEMINI" 101
codex_launch
row "BG59. codex without pr=" 6 "no configured judge instance" codex_bind
row "BG59. ...also at the merge check of an earlier bind" 2 "no configured judge instance" check_trust bg58 "$SHA_GEMINI" 101

relaunch judge-br "$CJ" "${AT[@]}"
twin() {
    git clone -q "$FX" "$TMP/$1/twin" && mkdir "$TMP/$1/twin/scripts" \
        && cp -R "$REPO/scripts/cr" "$REPO/scripts/guardrails" "$REPO/scripts/lib" "$REPO/scripts/lanes" "$REPO/scripts/handover" \
            "$REPO/scripts/hooks" "$REPO/scripts/judge-dir.sh" "$REPO/scripts/chokepoints.json" "$TMP/$1/twin/scripts/" \
        && git -C "$TMP/$1/twin" remote set-url origin "https://github.com/$2.git"
}
in_twin() {
    local t="$TMP/$1/twin"
    shift
    FX="$t" REPO="$t" HIMMEL_REPO="$t" GO_GATE="$t/scripts/lib/go-gate.sh" WRITE_VERDICT="$t/scripts/handover/chief-kit/write-verdict.sh" "$@"
}
{ mkdir "$TMP/c1" "$TMP/c2" && twin c1 acme/one && twin c2 acme/two; } || bad "BG60 setup: two clones"
two_clones() {
    local q="$1" how="$2"
    out="$(in_twin c1 branch_go "$q" judge-br "$CJ")" || bad "BG60 setup: $out"
    row "BG60. $how: a GO signed in a clone of the same name with another origin" 6 "is no proof for another repository" in_twin c2 bind_go "$q"
    check "BG60. $how: ...no bind file" "$(find "$BGROOT/tuser/twin/verdicts/$q" -name 'bind-pr101-*')" ""
    row "BG60. $how: ...it binds in its own clone" 0 "bind-pr101-$SHA_CODEX.md" in_twin c1 bind_go "$q"
    row "BG60. $how: ...and passes the merge check there" 0 "" in_twin c1 check_trust "$q" "$SHA_CODEX" 101
    row "BG60. $how: ...but not the merge check of the other clone" 2 "is no proof for another repository" in_twin c2 check_trust "$q" "$SHA_CODEX" 101
}
two_clones bg60 "launch without pr="
relaunch judge-br "$CJ" "${AT[@]}" --pr 101
two_clones bg60p "launch with pr="
relaunch judge-br "$CJ" "${AT[@]}"
git -C "$TMP/c2/twin" remote set-url origin https://github.com/acme/one.git
row "BG60. a second clone of the same origin binds it" 0 "bind-pr101-$SHA_CODEX.md" in_twin c2 bind_go bg60
row "BG60. ...and passes its merge check" 0 "" in_twin c2 check_trust bg60 "$SHA_CODEX" 101

forge bg61 '!/^origin: /'
row "BG61. a GO that names no origin is no proof" 2 "names no origin" direct --bound-from bg61/judge.md
row "BG61. ...nor does it bind without pr=" 6 "names no origin" bind_go bg61
relaunch judge-br "$CJ" "${AT[@]}" --pr 101
row "BG61. ...nor with pr=" 6 "names no origin" bind_go bg61
row "BG61. ...nor at the merge check with pr=" 2 "names no origin" direct --bound-from bg61/judge.md
relaunch judge-br "$CJ" "${AT[@]}"
out="$(branch_go bg61 judge-br "$CJ")" || bad "BG61 setup: $out"
row "BG61. ...and without pr= once its judge signs again" 0 "bind-pr101-$SHA_CODEX.md" bind_go bg61

asked() {
    rm -f "$LOGS"/*.log
    LAUNCH_ROUTE="$1" launch judge-br "$CJ" "${AT[@]}"
    out="$(branch_go "$2" judge-br "$CJ" GO "$SHA_CODEX" feat/codex-work claude-opus-5-5 high "$1")" || bad "$2 setup: $out"
}
RP="$(node "$ROUTE_JS" ask --kind judge --delta-class trust --head "$SHA_CODEX" --no-lanes --record | jq -er .route_id)"
asked "$RP" bg62
WHOLE="only for a judge asked with --phase first"
row "BG62. an ask that names no phase" 6 "$WHOLE" bind_go bg62
ASKED="$RP" row "BG62. ...nor at the merge check" 2 "$WHOLE" direct --bound-from bg62/judge.md
launch judge-br "$CJ" "${AT[@]}"
row "BG62. ...the same judge after a new ask and a new launch, under the old qid" 4 "under a new qid" branch_go bg62 judge-br "$CJ"
row "BG62. ...under a new qid it signs" 0 "" branch_go bg62q judge-br "$CJ"
row "BG62. ...and that GO binds" 0 "bind-pr101-$SHA_CODEX.md" bind_go bg62q
row "BG62. ...and passes the merge check" 0 "" check_trust bg62q "$SHA_CODEX" 101
RN="$(mk_route "$SHA_CODEX" first non-trust)"
asked "$RN" bg62n
row "BG62. a first ask of the class non-trust binds" 0 "bind-pr101-$SHA_CODEX.md" bind_go bg62n
ask_row bbbbbbbbbb01 standard re-judge finding "$SHA_CODEX"
ask_row bbbbbbbbbb02 deep first finding "$SHA_CODEX"
ask_row bbbbbbbbbb03 deep rejudge trust "$SHA_CODEX"
ask_row bbbbbbbbbb04 deep re-judge trust "$SHA_CODEX"
ask_row bbbbbbbbbb05 deep first delta "$SHA_CODEX"
ask_row bbbbbbbbbb06 deep first none "$SHA_CODEX"
ask_row bbbbbbbbbb07 deep first "" "$SHA_CODEX"
for n in 1 2 3 4 5 6 7; do
    asked "bbbbbbbbbb0$n" "bg63$n"
    row "BG63. ask $n, a finding, a re-judge or no known whole review, without pr=" 6 "$WHOLE" bind_go "bg63$n"
    ASKED="bbbbbbbbbb0$n" row "BG63. ...nor at the merge check" 2 "$WHOLE" direct --bound-from "bg63$n/judge.md"
done
LAUNCH_ROUTE=bbbbbbbbbb04 relaunch judge-br "$CJ" "${AT[@]}" --pr 101
row "BG63. a re-judge whose launch names the PR binds" 0 "bind-pr101-$SHA_CODEX.md" bind_go bg634
row "BG63. ...and passes the merge check" 0 "" check_trust bg634 "$SHA_CODEX" 101
LAUNCH_ROUTE=bbbbbbbbbb04 relaunch judge-br "$CJ" "${AT[@]}"
row "BG63. ...not when that launch line no longer names it" 2 "$WHOLE" check_trust bg634 "$SHA_CODEX" 101

relaunch judge-br "$CJ" "${AT[@]}" --pr 101
forge bg64 '!/^provider: /'
row "BG64. a GO that names no provider, launch with pr=" 6 "names no route_id or no provider" bind_go bg64
check "BG64. ...no bind file" "$(find "$verdicts/bg64" -name 'bind-*')" ""

relaunch judge-br "$CJ" "${AT[@]}"
mark() {
    forge "bg$1" "1; END { print \"$2\" }"
    row "BG$1. $4: no proof" 2 "is no plain branch GO" direct --bound-from "bg$1/judge.md"
    row "BG$1. ...the bind names the line" 2 "bg$1/judge carries $3" bind_go "bg$1"
}
mark 65 'delta-scope: test-only\r' delta-scope: "a partial review, line end CRLF"
mark 66 '  delta-scope: test-only' delta-scope: "...indented"
mark 67 '\tdelta-scope: test-only' delta-scope: "...indented with a tab"
mark 68 "Delta-From: $SHA_X" Delta-From: "...in capitals"
mark 69 "reviewed-head : $SHA_X" reviewed-head: "...a space before the colon"
mark 70 "delta-\\rfrom: $SHA_X" delta-from: "...a carriage return in the name"
mark 71 "delta-judged : $SHA_X" delta-judged: "...delta-judged"
mark 72 '  bound-from: bg1/judge.md' bound-from: "...bound-from"
row "BG73. the bind names an exact line too" 2 "bg50/judge carries delta-scope:" bind_go bg50
row "BG73. ...and a delta: line" 2 "bg46/judge carries delta:" bind_go bg46
row "BG73. ...and another repository" 2 "bg45/judge names the repo 'acme/fork'" bind_go bg45
forge bg74 '1; END { print "Delta: three files\nno delta-scope: line here" }'
row "BG74. prose about a delta is no such line" 0 "" direct --bound-from bg74/judge.md
row "BG74. ...and binds" 0 "bind-pr101-$SHA_CODEX.md" bind_go bg74
grammar='^[ \t]*(delta-scope|delta-from|delta-judged|bound-from|reviewed-head)[ \t]*:'
check "BG75. the bind and the verifier hold the same grammar" "$(grep -cF -- "$grammar" "$WRITE_VERDICT") $(grep -cF -- "$grammar" "$VJR")" "1 1"

row "BG76. a file name with something behind .md" 2 "does not name a verdict record" direct --bound-from bg1/judge.md.x
sed '/^## Verdict$/d' "$TMP/bg1.save" > "$TMP/bg77.md"
row "BG77. a record without the verdict heading" 2 "has no verdict line" bind_check "$TMP/bg77.md"
sed '/^## Verdict$/q' "$TMP/bg1.save" > "$TMP/bg78.md"
row "BG78. a record that ends at that heading" 2 "has no verdict line" bind_check "$TMP/bg78.md"
forge bg79 '1; /^route_id: / { exit }'
row "BG79. a header that ends with the signature line" 2 "is no plain branch GO" direct --bound-from bg79/judge.md
printf '%s' "$(cat "$verdicts/bg79/judge.md")" > "$TMP/bg79" && cp "$TMP/bg79" "$verdicts/bg79/judge.md"
row "BG79. ...the same without a last line break" 2 "is no plain branch GO" direct --bound-from bg79/judge.md
forge bg80 '/^model: / { print "prior: NO-GO" } 1'
row "BG80. a prior answer without flipped:" 2 "is no plain branch GO" direct --bound-from bg80/judge.md
forge bg81 '/^model: / { print "flipped: y" } 1'
row "BG81. flipped: without the prior answer" 2 "is no plain branch GO" direct --bound-from bg81/judge.md

relaunch judge-br "$CJ" "${AT[@]}" --pr 101
forge bg82 '{ sub(/^route_id: .*/, "route_id: none") } 1'
row "BG82. a T3 GO without a route number" 6 "names no route_id or no provider" bind_go bg82
forge bg83 '!/^provider: / { sub(/^route_id: .*/, "route_id: none"); print }'
row "BG83. a T3 GO without route number and provider" 6 "names no route_id or no provider" bind_go bg83
check "BG83. ...no bind file" "$(find "$verdicts/bg82" "$verdicts/bg83" -name 'bind-*')" ""
forge bg84 '!/^(provider|origin): / { sub(/^route_id: .*/, "route_id: none"); sub(/^writer-session: .*/, "writer-session: 01234567-89ab-cdef-0123-456789abcdef"); print }'
row "BG84. the same of a native judge binds, as before" 0 "bind-pr101-$SHA_CODEX.md" bind_go bg84
row "BG84. ...and passes the merge check" 0 "" check_trust bg84 "$SHA_CODEX" 101

forge bg85 1
row "BG85. a source that is a file binds" 0 "bind-pr101-$SHA_CODEX.md" bind_go bg85
rm "$verdicts/bg85/bind-pr101-$SHA_CODEX.md"
mv "$verdicts/bg85/judge.md" "$TMP/bg85.md" && ln -s "$TMP/bg85.md" "$verdicts/bg85/judge.md"
row "BG85. ...a link to the same file does not" 6 "is a link or no regular file; nothing written" bind_go bg85
row "BG85. ...nor is it proof" 2 "is a link or no regular file" direct --bound-from bg85/judge.md
forge bg86 1
mv "$verdicts/bg86" "$TMP/bg86" && ln -s "$TMP/bg86" "$verdicts/bg86"
row "BG86. a folder that is a link" 6 "is a link or no regular file; nothing written" bind_go bg86
row "BG86. ...nor is it proof" 2 "is a link or no regular file" direct --bound-from bg86/judge.md
mkdir -p "$verdicts/bg87/judge.md"
row "BG87. a folder with the name of the file" 6 "is a link or no regular file" bind_go bg87
row "BG87. ...nor is it proof" 2 "is a link or no regular file" direct --bound-from bg87/judge.md
forge bg88 1
row "BG88. a bind" 0 "bind-pr101-$SHA_CODEX.md" bind_go bg88
mv "$verdicts/bg88/judge.md" "$TMP/bg88.md" && ln -s "$TMP/bg88.md" "$verdicts/bg88/judge.md"
row "BG88. ...no longer counts when its source has become a link" 2 "is a link or no regular file" check_trust bg88 "$SHA_CODEX" 101

unsigned() { check "BG89. ...nothing is signed" "$(find "$BGROOT" -path "*/verdicts/$1/*.md")" ""; }
home_url="$(git -C "$FX" remote get-url origin)"
git -C "$FX" remote set-url origin "$TMP/elsewhere"
row "BG89. a T3 branch GO in a checkout whose origin names no repository" 2 "does not name exactly one" branch_go bg89 judge-br "$CJ"
unsigned bg89
row "BG89. ...a NO-GO is still written" 0 "" branch_go bg89n judge-br "$CJ" NO-GO
git -C "$FX" remote set-url origin "$home_url"
git -C "$FX" remote set-url --add origin https://github.com/acme/other.git
row "BG90. ...an origin with two addresses" 2 "does not name exactly one" branch_go bg90 judge-br "$CJ"
unsigned bg90
git -C "$FX" config --unset-all remote.origin.url
git -C "$FX" config remote.origin.url "twin:acme/three.git"
git -C "$FX" config url.https://github.com/.insteadOf twin:
check "BG91. the signed origin is the address after git's rewrite" "$(bash -c '. "$1" && go_origin_slug "$2" --qualified' _ "$GO_GATE" "$FX")" github.com/acme/three
git -C "$FX" config --unset url.https://github.com/.insteadOf
git -C "$FX" config remote.origin.url "$home_url"
rm "$(find "$BGROOT" -path '*/verdicts/bg89n/judge.md')"

mk_thread judge-me claudeAgent_console-judge claude-opus-5-5 medium
mk_thread judge-lo claudeAgent_console-judge claude-opus-5-5 low
eff_thread() {
    local tid="$1" route="$2" eff="$3"
    shift 3
    rm -f "$LOGS"/*.log
    bash "$LAUNCH_RECORD" me bare claude-t3 judge "t3:$tid" claude-opus-5-5 "$route" "$eff" --provider claudeAgent_console-judge "${AT[@]}" --pr 101 || return 1
    (cd "$FX" && node "$VJR" "$route" "$SHA_CODEX" "t3:$tid" --branch feat/codex-work --pr 101 "$@" 2>&1)
}
eff_api() { (cd "$FX" && node "$VJR" --api-preflight "$1" "$SHA_CODEX" anthropic claude-opus-5-5 "$2" feat/codex-work "q-eff-$2" t3:judge-me 2>&1); }
R3="$(mk_route "$SHA_CODEX" first non-trust)"
R0="$(mk_route "$SHA_CODEX" first trust)"
R1J="$(mk_route "$SHA_CODEX" re-judge non-trust)"
ask_row cccccccccc01 deep first non-trust "$SHA_CODEX"
ask_row cccccccccc01 deep first trust "$SHA_CODEX"
rm -f "$LOGS"/*.log
row "EF1. a J3 thread judge at medium" 0 "" eff_thread judge-me "$R3" medium
rm -f "$LOGS"/*.log
row "EF2. a J3 paid-interface judge at medium" 0 "" eff_api "$R3" medium
rm -f "$LOGS"/*.log
row "EF3. ...the thread judge, change said protected" 2 "below the required high effort" eff_thread judge-me "$R3" medium --trust-change true
row "EF4. a J0 route at medium" 2 "below the required high effort" eff_thread judge-me "$R0" medium
row "EF5. a J1 route at medium" 2 "below the required high effort" eff_thread judge-me "$R1J" medium
row "EF6. a route with one J3 and one J0 ask" 2 "below the required high effort" eff_thread judge-me cccccccccc01 medium
row "EF7. a J3 route at low" 2 "below the required" eff_thread judge-lo "$R3" low
rm -f "$LOGS"/*.log
row "EF8. a paid-interface judge on a J0 route at medium" 2 "below the effort" eff_api "$R0" medium

echo "PASS: $pass FAIL: $fail"
[ "$fail" -eq 0 ]
