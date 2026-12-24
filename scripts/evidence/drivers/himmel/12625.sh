#!/usr/bin/env bash
# evidence: write-verdict.sh --verify-route refuses a forged T3 judge GO (a same-family judge, a launch bound to another head) before it is written, and writes a valid cross-family GO that go.sh --trust-reviewed accepts.
# not-shown: a real T3 Claude judge thread (a recording stub answers thread show), the live proof owed to the ticket and the --bind path
# not-shown: the missing route id, model mismatch, non-T3 session and NO-GO rows (test-write-verdict-t3.sh) and macOS
set -u

repo="$PWD"
w="$(mktemp -d "${TMPDIR:?}/ev-wv.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/handover" "$w/cache/launch-logs" "$w/disktmp" "$w/t3threads" "$w/bin" "$w/jd" "$w/fx" || { echo "EVIDENCE-CLAIM fails: no scratch tree"; exit 1; }

export HOME="$w/home" HANDOVER_DIR="$w/handover" HIMMELCTL_CACHE_DIR="$w/cache" HIMMEL_TMP_ROOT="$w/disktmp" HIMMEL_ROUTE_LEDGER="$w/route-ledger.jsonl" USER_SLUG=tuser
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_NAMESPACE
export GIT_AUTHOR_DATE="2026-01-01T00:00:00Z" GIT_COMMITTER_DATE="2026-01-01T00:00:00Z"
at=@
export GIT_AUTHOR_NAME=fixture GIT_COMMITTER_NAME=fixture GIT_AUTHOR_EMAIL="fixture${at}fixture.invalid" GIT_COMMITTER_EMAIL="fixture${at}fixture.invalid"
unset CLAUDE_CODE_SESSION_ID HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_JUDGE HIMMEL_CONSOLE_RELAY HIMMEL_OPEN_FAMILIES HIMMEL_TEST_FIXTURE HIMMEL_BANK_STATUS_FILE

fx="$w/fx"
origin_url="$(git -C "$repo" remote get-url origin 2>/dev/null)" || origin_url=https://example.test/org/himmel.git
(
    cd "$fx" \
        && git -c init.defaultBranch=main init -q \
        && git config commit.gpgsign false \
        && git remote add origin "$origin_url" \
        && printf 'base\n' > app.sh \
        && git add app.sh \
        && git commit -qm "chore: base" \
        && git update-ref refs/remotes/origin/main HEAD || exit 1
    for br in feat/codex-work feat/other-work; do
        git checkout -q -b "$br" main \
            && printf '# %s\n' "$br" >> app.sh \
            && git commit -qam "feat: $br" || exit 1
    done
    git checkout -q feat/codex-work
) || { echo "EVIDENCE-CLAIM fails: no fixture repository"; exit 1; }
cp -R "$repo/scripts" "$fx/scripts" || { echo "EVIDENCE-CLAIM fails: no harness copy in the fixture"; exit 1; }
repo="$fx"
WV="$repo/scripts/handover/chief-kit/write-verdict.sh"
sha_codex="$(git -C "$fx" rev-parse feat/codex-work)"
sha_other="$(git -C "$fx" rev-parse feat/other-work)"
export CR_LEDGER="$fx/.git/cr-critic-scores.jsonl" HIMMEL_REPO="$fx"

cat > "$w/bin/t3" <<'EOF'
#!/usr/bin/env bash
if [ "$#" -eq 6 ] && [ "${1:-}" = "thread" ] && [ "${2:-}" = "show" ] && [ "${4:-}" = "--messages" ]; then
    case "${3:-}" in ""|*/*|*..*) exit 1 ;; esac
    [ -f "$T3_FIXTURE_DIR/${3}.json" ] || exit 1
    cat "$T3_FIXTURE_DIR/${3}.json"
    exit 0
fi
exit 2
EOF
chmod +x "$w/bin/t3"
export T3_SEND_BIN="$w/bin/t3" T3_FIXTURE_DIR="$w/t3threads"

mk_thread() {
    printf '{"thread":{"threadId":"%s","providerInstanceId":"%s","model":"%s","options":[{"id":"reasoningEffort","value":"high"}],"createdBy":"agent"},"error":null}\n' \
        "$1" "$2" "$3" > "$T3_FIXTURE_DIR/$1.json"
}
mk_route() {
    node "$repo/scripts/lanes/route.mjs" ask --kind judge --phase first --delta-class trust --head "$1" --no-lanes --record | jq -er .route_id
}
launch() {
    bash "$repo/scripts/handover/launch-record.sh" "$1" bare "$2" judge "t3:$3" "$5" "$6" high --provider "$4" --head "$7" --branch feat/codex-work --pr 101 >/dev/null
}
wv() {
    local qid="$1" ans="$2" sha="$3" tid="$4" prov="$5" model="$6" route="$7" ev
    if [ ! -s "$w/jd/$tid" ]; then
        bash "$repo/scripts/judge-dir.sh" --t3 "$tid" > "$w/jd/$tid.new" && mv "$w/jd/$tid.new" "$w/jd/$tid" || return 1
    fi
    ev="$(cat "$w/jd/$tid")/ev-$qid.md" # read-sink-ok: the judge scratch path this driver just created
    printf 'checked diff at %s\n' "$sha" > "$ev"
    (cd "$fx" && bash "$WV" "$qid" "$ans" "$sha" --pr 101 --branch feat/codex-work \
        --evidence-file "$ev" --model "$model" --effort high \
        --provider "$prov" --thread-id "$tid" --route-id "$route" --verify-route 2>&1)
}
unlaunch() { rm -f "$w/cache/launch-logs/$1.log"; }
written() { find "$HANDOVER_DIR" -path "*/verdicts/$1/*.md" 2>/dev/null | head -n 1; }
first_line() { printf '%s\n' "${1//"$w"/<scratch>}" | head -n 1 | cut -c1-200; }

(
    # shellcheck source=/dev/null
    . "$repo/scripts/lib/go-gate.sh" && go_key_ensure
) >/dev/null 2>&1 || { echo "EVIDENCE-CLAIM fails: no signing key fixture"; exit 1; }
bash "$repo/scripts/cr/set-impl-family.sh" --model gpt-6.2-sol --source "t3:author-codex-1" --actor launcher --worktree "$fx" >/dev/null \
    || { echo "EVIDENCE-CLAIM fails: no author family fixture"; exit 1; }

bad=""
model_for() { node "$repo/scripts/lanes/route.mjs" ask --kind judge --phase first --delta-class trust --head "$1" --no-lanes | jq -er 'select(.provider == "anthropic") | .model'; }
judge_model="$(model_for "$sha_codex")" || { echo "EVIDENCE-CLAIM fails: the route names no Claude model"; exit 1; }
other_model="$(model_for "$sha_other")" || { echo "EVIDENCE-CLAIM fails: the route names no Claude model for the other head"; exit 1; }
r_codex="$(mk_route "$sha_codex")" || { echo "EVIDENCE-CLAIM fails: no route for the author head"; exit 1; }
r_other="$(mk_route "$sha_other")" || { echo "EVIDENCE-CLAIM fails: no route for the other head"; exit 1; }

echo "1. a forged GO from a judge of the author's own family, with --verify-route"
mk_thread judge-codex-1 codex gpt-6.2-sol
launch f1 codex-t3 judge-codex-1 codex gpt-6.2-sol "$r_codex" "$sha_codex"
out="$(wv f1 GO "$sha_codex" judge-codex-1 codex gpt-6.2-sol "$r_codex")"
rc=$?
echo "   writer exit code: $rc"
echo "   refusal: $(first_line "$out")"
echo "   verdict file written: $([ -n "$(written f1)" ] && echo yes || echo no)"
[ "$rc" -eq 2 ] || bad="$bad same-family-exit-$rc"
case "$out" in *"matches author family"*) ;; *) bad="$bad same-family-not-judged" ;; esac
[ -z "$(written f1)" ] || bad="$bad same-family-written"
unlaunch f1

echo "2. a forged GO for a head the judge launch is not bound to, with --verify-route"
mk_thread judge-claude-2 claudeAgent_console-judge "$other_model"
launch f2 claude-t3 judge-claude-2 claudeAgent_console-judge "$other_model" "$r_other" "$sha_codex"
out="$(wv f2 GO "$sha_other" judge-claude-2 claudeAgent_console-judge "$other_model" "$r_other")"
rc=$?
echo "   writer exit code: $rc"
echo "   refusal: $(first_line "$out")"
echo "   verdict file written: $([ -n "$(written f2)" ] && echo yes || echo no)"
[ "$rc" -eq 2 ] || bad="$bad wrong-head-exit-$rc"
case "$out" in *"does not match verdict head"*) ;; *) bad="$bad wrong-head-not-judged" ;; esac
[ -z "$(written f2)" ] || bad="$bad wrong-head-written"
unlaunch f2

echo "3. a valid cross-family GO (a T3 Claude judge launched for this head), with --verify-route"
mk_thread judge-claude-3 claudeAgent_console-judge "$judge_model"
launch f3 claude-t3 judge-claude-3 claudeAgent_console-judge "$judge_model" "$r_codex" "$sha_codex"
out="$(wv f3 GO "$sha_codex" judge-claude-3 claudeAgent_console-judge "$judge_model" "$r_codex")"
rc=$?
echo "   writer exit code: $rc"
v="$(written f3)"
echo "   verdict file written: $([ -n "$v" ] && echo yes || echo no)"
[ "$rc" -eq 0 ] || bad="$bad valid-exit-$rc"
[ -n "$v" ] || bad="$bad valid-not-written"
if [ -n "$v" ]; then
    grep -q "route_id: $r_codex" "$v" || bad="$bad valid-route-id-missing"
    (
        cd "$fx" || exit 2
        # shellcheck source=/dev/null
        . "$repo/scripts/lib/go-gate.sh"
        go_trust_verdict "$HANDOVER_DIR" f3 "$sha_codex" "$repo" 101 "" >/dev/null 2>&1
    )
    trc=$?
    echo "   go.sh --trust-reviewed check on the verdict: exit $trc"
    [ "$trc" -eq 0 ] || bad="$bad valid-not-trusted"
fi

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
