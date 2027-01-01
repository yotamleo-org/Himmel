#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2034,SC2059,SC2153,SC2154,SC2329
KP=HIMMEL
kp=$(printf '%s' "$KP" | tr '[:upper:]' '[:lower:]')
set -uo pipefail
# shellcheck source=tests/testlib-ready-check.sh
. "$(cd "$(dirname "$0")" && pwd)/tests/testlib-ready-check.sh"

REVHEAD=cafebabecafebabecafebabecafebabecafebabe
DISP_HOME="$tmp/disp-home"; mkdir -p "$DISP_HOME/.config/himmel"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$DISP_HOME/.config/himmel/go-hmac.key"
RUN_HOME="$DISP_HOME"
export HOME="$DISP_HOME" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$DISP_HOME/no-lane-policy.json"

L_CACHE="$tmp/l22-cache"; L_LOGS="$L_CACHE/launch-logs"
L_ROOT="$tmp/l22-root"; mkdir -p "$L_ROOT"
L_BR=feat/"$kp"-100-thing
L_SCOPE=tester/tp-anchor
L_DIR="$L_ROOT/lane/$L_SCOPE/verdicts/lane-pr$PR"
L_LOG=$KP-100-N7-thing.log
L_HDR=$'model: claude-opus-5-5\neffort: high\nlane-rubric: R1-R4'
L_CODEX="headed-arm-worker: profile=worker-impl lane=claudex model=gpt-6.1-sol role=worker session=$KP-100-N7-thing session_id=s1 branch=$L_BR repo=tp-anchor launched=2026-11-28T10:00:00Z"
l_reset() { chmod -R u+rwx "$L_CACHE" 2>/dev/null; rm -rf "$L_CACHE" "$L_ROOT/lane"; mkdir -p "$L_LOGS"; reset_stubs; }
l_line() { printf '%s\n' "$2" >> "$L_LOGS/$1"; }
l_run() {
    rc=0
    out="$(export HANDOVER_DIR="${L_HD:-$L_ROOT}" USER_SLUG="${L_SLUG:-tester}"; RUN_HOME="$DISP_HOME" RUN_LAUNCH_CACHE="$L_CACHE" run)" || rc=$?
}
l_verdict() {
    local f="$L_DIR/$1.md" mac
    mkdir -p "$L_DIR"
    {
        # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
        printf '# VERDICT lane-pr%s - %s\n\nwriter-session: s\nwritten-at: 2026-11-28T10:00:00Z\n\n## Verdict\n\n**%s** for head `%s`.\n\npr: %s\n' "$PR" "$1" "$2" "$3" "$PR"
        printf '%s\n\n' "$4"
        printf '%s\n' "${6:-R1-R4 read}"
    } > "$f"
    [ -z "${5:-}" ] || return 0
    mac=$(HOME="$DISP_HOME" bash -c '. "$1"; go_verdict_mac "$2" "$3" "$4"' _ "$TP_ANCHOR/scripts/lib/go-gate.sh" "$L_SCOPE" "lane-pr$PR" "$1" < "$f") || mac=x # read-sink-ok: $f is the fixture this function just wrote under the suite's temp dir
    printf 'mac: %s\n' "$mac" >> "$f"
}
L_FAIL="[FAIL] 22. lane gate: Codex-built (lane=claudex in $L_LOG)"

l_reset; l_line "$L_LOG" "$L_CODEX"
l_run
check "B-R1 a claudex launch line for the branch, no lane verdict: exit 1" "$rc" "1"
contains "B-R1 ...item 22 names the marker" "$out" "$L_FAIL"
contains "B-R1 ...and says that a judge's GO is needed" "$out" "it needs a judge's GO for $SHA from a T3 thread that wrote none of it"

l_reset; l_line "$L_LOG" "$L_CODEX"; l_verdict lane GO "$SHA" "$L_HDR"
l_run
check "B-G1 the same with a signed lane GO for the head: exit 0" "$rc" "0"
contains "B-G1 ...item 22 passes and names the declared model" "$out" "[PASS] 22. lane gate: Codex-built (lane=claudex in $L_LOG); lane verdict GO for $SHA, model claude-opus-5-5 as declared by its writer"

l_reset; l_line "$L_LOG" "$L_CODEX"; l_verdict lane GO "$SHA" $'model: claude-opus-5-5\neffort: medium\nlane-rubric: R1-R4'
l_run
check "B-G3 a signed lane GO at medium effort: exit 1" "$rc" "1"
contains "B-G3 ...item 22 names the effort" "$out" "$L_FAIL and the lane verdict for $SHA needs effort high or xhigh"

l_reset; l_line "$L_LOG" "$L_CODEX"; l_verdict lane GO "$SHA" $'model: claude-opus-5-5\nlane-rubric: R1-R4'
l_run
check "B-G4 a signed lane GO with no effort line: exit 1" "$rc" "1"
contains "B-G4 ...item 22 names the effort" "$out" "$L_FAIL and the lane verdict for $SHA needs effort high or xhigh"

L_G5="$tmp/l22-g5/tp-anchor"
mkdir -p "$L_G5/scripts/handover/chief-kit" "$L_G5/scripts/cr" "$L_G5/scripts/ci"
git init -q "$L_G5"
cp -R "$REPO_ROOT/scripts/lib" "$L_G5/scripts/lib"
for d in . handover handover/chief-kit cr ci; do
    for e in "$REPO_ROOT/scripts/$d"/*; do
        [ -e "$L_G5/scripts/$d/${e##*/}" ] || ln -s "$e" "$L_G5/scripts/$d/${e##*/}"
    done
done
rm -f "$L_G5/scripts/cr/impacted-suites.sh" "$L_G5/scripts/ci/core-paths.txt" "$L_G5/scripts/ci/ci-trust-paths.txt"
cp "$TP_ANCHOR/scripts/cr/impacted-suites.sh" "$L_G5/scripts/cr/impacted-suites.sh"
printf '^core/\n' > "$L_G5/scripts/ci/core-paths.txt"
printf '^trusted/\n' > "$L_G5/scripts/ci/ci-trust-paths.txt"
git -C "$L_G5" remote add origin https://example.invalid/tester/tp-anchor.git
git -C "$L_G5" fetch -q "$REPO" "$SHA"
for f in core-paths.txt ci-trust-paths.txt; do
    blob=$(git -C "$L_G5" hash-object -w "$L_G5/scripts/ci/$f")
    GIT_INDEX_FILE="$tmp/l22-g5/index" git -C "$L_G5" update-index --add --cacheinfo "100644,$blob,scripts/ci/$f"
done
g5_tree=$(GIT_INDEX_FILE="$tmp/l22-g5/index" git -C "$L_G5" write-tree)
g5_main=$(git -C "$L_G5" -c user.name=t -c user.email=t@t commit-tree "$g5_tree" -p "$SHA^" -m main)
git -C "$L_G5" update-ref refs/remotes/origin/main "$g5_main"
l_reset; l_line "$L_LOG" "$L_CODEX"; l_verdict lane GO "$SHA" $'model: claude-opus-5-5\neffort: medium\nlane-rubric: R1-R4'
RUN_SCRIPT="$L_G5/scripts/handover/chief-kit/ready-check.sh" READY_CHECK_ANCHOR="$L_G5" l_run
contains "B-G5 a signed lane GO at medium for an ordinary change passes item 22" "$out" "[PASS] 22. lane gate: Codex-built (lane=claudex in $L_LOG); lane verdict GO for $SHA"

L_G2="$tmp/l22-g2/tp-anchor"
mkdir -p "$L_G2/scripts/handover/chief-kit"
git init -q "$L_G2"
for e in "$REPO_ROOT"/scripts/*; do b="${e##*/}"; [ "$b" = handover ] || ln -s "$e" "$L_G2/scripts/$b"; done
for e in "$REPO_ROOT"/scripts/handover/*; do b="${e##*/}"; [ "$b" = chief-kit ] || ln -s "$e" "$L_G2/scripts/handover/$b"; done
for e in "$REPO_ROOT"/scripts/handover/chief-kit/*; do b="${e##*/}"; [ "$b" = write-verdict.sh ] || ln -s "$e" "$L_G2/scripts/handover/chief-kit/$b"; done
cp "$REPO_ROOT/scripts/handover/chief-kit/write-verdict.sh" "$L_G2/scripts/handover/chief-kit/write-verdict.sh"
L_SCRATCH="/tmp/claude-$(id -u)"
[ -d "$L_SCRATCH" ] || mkdir -m 700 "$L_SCRATCH"
L_EVD="$(mktemp -d "$L_SCRATCH/ready-check-b22.XXXXXX")" || { echo "FAIL: mktemp -d in $L_SCRATCH failed"; exit 1; }
trap 'rm -rf "$tmp" "$L_EVD"' EXIT
printf 'R1-R4 read at the head\n' > "$L_EVD/evidence.md"
l_reset; l_line "$L_LOG" "$L_CODEX"
wrc=0
wout=$(cd "$tmp" && env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_JUDGE -u HIMMEL_CONSOLE_RELAY -u HIMMEL_CONSOLE_JUDGE_NOVERDICT -u HIMMEL_CONSOLE_JUDGE_QID -u HIMMEL_REPO \
    HOME="$DISP_HOME" HANDOVER_DIR="$L_ROOT" USER_SLUG=tester HIMMEL_CEILINGS_LEDGER="$tmp/l22-ceilings.tsv" CLAUDE_CODE_SESSION_ID=sess-l22 \
    bash "$L_G2/scripts/handover/chief-kit/write-verdict.sh" "lane-pr$PR" GO "$SHA" --lane --pr "$PR" --evidence-file "$L_EVD/evidence.md" --model claude-opus-5-5 --effort high 2>&1) || wrc=$?
check "B-G2 the real write-verdict.sh --lane writes the lane GO: exit 0" "$wrc" "0"
check "B-G2 ...under the lane root item 22 reads" "${wout##*$'\n'}" "$L_DIR/lane.md"
l_run
check "B-G2 ...and ready-check passes on it: exit 0" "$rc" "0"
contains "B-G2 ...item 22 passes" "$out" "[PASS] 22. lane gate: Codex-built (lane=claudex in $L_LOG); lane verdict GO for $SHA"

l_reset; l_line "$L_LOG" "$L_CODEX"; l_verdict lane GO "$REVHEAD" "$L_HDR"
l_run
check "B-R2 a lane GO for another head only: exit 1" "$rc" "1"
contains "B-R2 ...item 22 fails" "$out" "$L_FAIL and no verdict under"

l_reset; l_line "$L_LOG" "$L_CODEX"; l_verdict lane NO-GO "$SHA" "$L_HDR"
l_run
check "B-R3 a lane NO-GO for the head: exit 1" "$rc" "1"
contains "B-R3 ...item 22 names the NO-GO" "$out" "is NO-GO for head $SHA"

l_reset; l_line "$L_LOG" "$L_CODEX"
l_verdict lane GO "$SHA" $'model: gpt-6.1-sol\neffort: high\nlane-rubric: R1-R4' "" $'model: claude-opus-5-5\nlane-rubric: R1-R4'
l_run
check "B-R4 a lane GO whose signed header declares a GPT model: exit 1" "$rc" "1"
contains "B-R4 ...read from the signed header, not the evidence body" "$out" "$L_FAIL and the lane verdict for $SHA declares model gpt-6.1-sol, not a Claude model"

l_reset; l_line "$L_LOG" "$L_CODEX"; l_verdict lane GO "$SHA" "$L_HDR" unsigned
l_run
check "B-R5 an unsigned lane GO: exit 1" "$rc" "1"
contains "B-R5 ...item 22 fails on the mac" "$out" "carries no valid mac"

l_reset; l_line "$L_LOG" "$L_CODEX"; l_verdict lane GO "$SHA" "$L_HDR"$'\ndelta: no-op'
l_run
check "B-R6 a delta: no-op lane record: exit 1" "$rc" "1"
contains "B-R6 ...a no-op carry is refused" "$out" "$L_FAIL and the record is a no-op carry"

l_reset; l_line "$L_LOG" "$L_CODEX"; l_verdict lane GO "$SHA" $'model: claude-opus-5-5\neffort: high'
l_run
check "B-R7 a signed GO with no lane-rubric line: exit 1" "$rc" "1"
contains "B-R7 ...item 22 names the missing line" "$out" "$L_FAIL and the record has no lane-rubric line"

l_reset
STUB_PR_BRANCH=codex/x l_run
check "B-R8 a codex/* head branch, no launch line, no verdict: exit 1" "$rc" "1"
contains "B-R8 ...item 22 names the branch marker" "$out" "[FAIL] 22. lane gate: Codex-built (branch codex/*)"

l_reset; l_line "$L_LOG" "$L_CODEX"
chmod 000 "$L_LOGS"
if [ "$(id -u)" = 0 ]; then
    echo "SKIP B-R9: an unreadable launch-logs dir (root reads it anyway)"
else
    STUB_PR_BRANCH=feat/x l_run
    check "B-R9 an unreadable launch-logs dir on an ordinary branch: exit 1" "$rc" "1"
    contains "B-R9 ...never read as no lines" "$out" "[FAIL] 22. lane gate: cannot read the launch records under $L_LOGS"
fi
chmod 755 "$L_LOGS"
l_reset; l_line "$L_LOG" "$L_CODEX"
chmod 000 "$L_CACHE"
if [ "$(id -u)" = 0 ]; then
    echo "SKIP B-R9b: an untraversable cache dir (root reads it anyway)"
else
    STUB_PR_BRANCH=feat/x l_run
    check "B-R9b a cache dir above launch-logs that cannot be searched: exit 1" "$rc" "1"
    contains "B-R9b ...never read as no launch-logs dir" "$out" "[FAIL] 22. lane gate: cannot read the launch records under $L_LOGS ($L_CACHE cannot be searched)"
fi
chmod 755 "$L_CACHE"
l_reset; rm -rf "$L_LOGS"; chmod 311 "$L_CACHE"
if [ "$(id -u)" = 0 ] || [ -r "$L_CACHE" ]; then
    echo "SKIP B-C5: a search-only cache dir is still readable here (e.g. root)"
else
    STUB_PR_BRANCH=feat/x l_run
    contains "B-C5 a search-only cache dir with no launch-logs dir: not owed" "$out" "[PASS] 22. lane gate: not owed — no worker launch record names branch feat/x"
fi
chmod 755 "$L_CACHE"
l_reset; rm -rf "$L_CACHE"; : > "$L_CACHE"
STUB_PR_BRANCH=feat/x l_run
check "B-R9c a cache path that is a regular file: exit 1" "$rc" "1"
contains "B-R9c ...never read as no launch-logs dir" "$out" "[FAIL] 22. lane gate: cannot read the launch records under $L_LOGS ($L_CACHE cannot be searched)"
rm -f "$L_CACHE"

L_T="$tmp/l22-tree"
mkdir -p "$L_T/scripts/handover/chief-kit" "$L_T/scripts/cr"
for e in "$REPO_ROOT"/scripts/*; do b="${e##*/}"; case "$b" in handover|cr) ;; *) ln -s "$e" "$L_T/scripts/$b" ;; esac; done
for e in "$REPO_ROOT"/scripts/handover/*; do b="${e##*/}"; [ "$b" = chief-kit ] || ln -s "$e" "$L_T/scripts/handover/$b"; done
for e in "$REPO_ROOT"/scripts/handover/chief-kit/*; do b="${e##*/}"; [ "$b" = ready-check.sh ] || ln -s "$e" "$L_T/scripts/handover/chief-kit/$b"; done
for e in "$REPO_ROOT"/scripts/cr/*; do b="${e##*/}"; [ "$b" = lane-classify.sh ] || ln -s "$e" "$L_T/scripts/cr/$b"; done
cp "$SCRIPT" "$L_T/scripts/handover/chief-kit/ready-check.sh"
l_reset; l_line "$L_LOG" "$L_CODEX"
RUN_SCRIPT="$L_T/scripts/handover/chief-kit/ready-check.sh" l_run
check "B-R10 a Codex line and no classifier to load: exit 1" "$rc" "1"
contains "B-R10 ...item 22 names the classifier" "$out" "[FAIL] 22. lane gate: cannot load the lane classifier"
l_reset
RUN_SCRIPT="$L_T/scripts/handover/chief-kit/ready-check.sh" l_run
contains "B-C2 no launch record, in the tree with no classifier: not owed (nothing was loaded)" "$out" "[PASS] 22. lane gate: not owed — no worker launch record names branch $L_BR, so it reads as Claude-built"

l_reset; l_line "$L_LOG" "$L_CODEX"; l_verdict lane GO "$SHA" "$L_HDR"
L_SLUG='../x' l_run
check "B-R11 a passing lane GO but an invalid USER_SLUG: exit 1" "$rc" "1"
contains "B-R11 ...the scope refusal" "$out" "$L_FAIL and cannot resolve this repo's"

l_reset; l_line "$L_LOG" "$L_CODEX"; l_verdict lane GO "$SHA" "$L_HDR"
: > "$tmp/l22-not-a-dir"
L_HD="$tmp/l22-not-a-dir" l_run
check "B-R12 a go root that is a regular file: exit 1" "$rc" "1"
contains "B-R12 ...item 22 names the go root" "$out" "$L_FAIL and the go root cannot be resolved"

l_reset
l_run; rc0=$rc; out0=$(grep -v '^\[PASS\] 22\. ' <<< "$out")
l_reset; l_line "$L_LOG" "${L_CODEX/lane=claudex/lane=native}"
l_run
check "B-C1 a native launch line for the branch: the exit is the no-log run's" "$rc" "$rc0"
contains "B-C1 ...item 22 is not owed and names the lane" "$out" "[PASS] 22. lane gate: not owed — worker launch record(s) for branch $L_BR name lane(s) native"
check "B-C1 ...every other line is the no-log run's" "$(grep -v '^\[PASS\] 22\. ' <<< "$out")" "$out0"

l_c3() {
    l_reset; l_line "$L_LOG" "$2"
    l_run
    contains "B-C3 $1: not owed" "$out" "[PASS] 22. lane gate: not owed"
}
l_c3 "a longer branch (prefix)" "${L_CODEX/branch=$L_BR/branch=$L_BR-2}"
l_c3 "a role=judge line" "${L_CODEX/role=worker/role=judge}"
l_c3 "a headed-arm: role=chief line" "headed-arm: profile=chief lane=claudex model=m role=chief session=c branch=$L_BR repo=tp-anchor launched=2026-11-28T10:00:00Z"
l_c3 "a repo=other line" "${L_CODEX/repo=tp-anchor/repo=other}"
l_c3 "the prefix not at the line start" "note: $L_CODEX"

l_reset
python3 -I -c 'import os, sys
d = sys.argv[1]
for i in range(9000):
    with open(os.path.join(d, ("%05d-" % i) + "x" * 234 + ".log"), "w") as f:
        f.write("headed-arm-worker: lane=native role=worker session=s branch=other repo=tp-anchor\n")' "$L_LOGS"
l_line "$L_LOG" "$L_CODEX"
check "B-C4 the fixture holds the 9000 long-named logs plus the Codex one" "$(find "$L_LOGS" -name '*.log' | wc -l | tr -d ' ')" "9001"
l_run
check "B-C4 9000 launch logs with long names, one Codex line: exit 1" "$rc" "1"
contains "B-C4 ...the Codex FAIL, not a read error" "$out" "$L_FAIL"
l_reset
printf '{invalid-json\n' >> "$LEDGER" || exit 1
l_run
check "B-Q4a malformed lineage data refuses readiness (exit 1)" "$rc" "1"
contains "B-Q4a ...refusal names unreadable lineage" "$out" "cannot read signed author lineage"
l_reset
git -C "$REPO" checkout -q -B "$L_BR" "$SHA"
HOME="$DISP_HOME" bash "$REPO_ROOT/scripts/handover/set-impl-family.sh" --model gpt-6.2-sol --source "t3:codex-w22" --actor launcher --worktree "$REPO" >/dev/null || exit 1
l_run
check "B-Q4a signed openai lineage without worker log triggers Codex lane gate (exit 1)" "$rc" "1"
contains "B-Q4a ...identifies Codex-built via lineage=openai" "$out" "[FAIL] 22. lane gate: Codex-built (lineage=openai)"

l_verdict lane GO "$SHA" "model: gemini-4-carbon
effort: high
provider: antigravity
route_id: none
lane-rubric: R1-R4"
l_run
check "B-Q4b non-Claude lane verdict refused when Claude bank is not closed (exit 1)" "$rc" "1"
contains "B-Q4b ...refusal names not a Claude model" "$out" "not a Claude model"

c22_bank="$tmp/c22-bank-closed.json"
printf '{"claude_closed":true,"open_families":["google","openai"]}\n' > "$c22_bank"
HIMMEL_BANK_STATUS_FILE="$c22_bank" l_run
check "B-Q4c non-Claude lane verdict with route_id none refused despite unverified bank evidence (exit 1)" "$rc" "1"
contains "B-Q4c ...refusal names unavailable verified closure" "$out" "not a Claude model"

c22_rled="$tmp/c22-route-ledger.jsonl"
c22_rid="$(HIMMEL_ROUTE_LEDGER="$c22_rled" node "$REPO_ROOT/scripts/lanes/route.mjs" ask --kind judge --phase first --delta-class trust --head "$SHA" --no-lanes --record | jq -er .route_id)"
c22_t3dir="$tmp/c22-t3threads"; mkdir -p "$c22_t3dir" "$tmp/c22-t3bin"
printf '{"thread":{"threadId":"lane-gem-22","providerInstanceId":"antigravity","model":"gemini-4-carbon","options":[{"id":"thought_level","value":"high"}]}}\n' > "$c22_t3dir/lane-gem-22.json"
cat > "$tmp/c22-t3bin/t3" <<EOF
#!/usr/bin/env bash
[ "\${1:-}" = thread ] && [ "\${2:-}" = show ] && cat "$c22_t3dir/\${3}.json"
EOF
chmod +x "$tmp/c22-t3bin/t3"
l_reset
git -C "$REPO" checkout -q -B "$L_BR" "$SHA"
HOME="$DISP_HOME" bash "$REPO_ROOT/scripts/handover/set-impl-family.sh" --model gpt-6.2-sol --source "t3:codex-w22" --actor launcher --worktree "$REPO" >/dev/null || exit 1
mkdir -p "$L_DIR"
{
    # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
    printf '# VERDICT lane-pr%s - lane\n\nwriter-session: t3:lane-gem-22\nwritten-at: 2026-11-28T10:00:00Z\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: %s\nmodel: gemini-4-carbon\neffort: high\nprovider: antigravity\nroute_id: %s\nlane-rubric: R1-R4\n\nR1-R4 read\n' "$PR" "$SHA" "$PR" "$c22_rid"
} > "$L_DIR/lane.md"
c22_mac=$(HOME="$DISP_HOME" bash -c '. "$1"; go_verdict_mac "$2" "$3" "$4"' _ "$TP_ANCHOR/scripts/lib/go-gate.sh" "$L_SCOPE" "lane-pr$PR" lane < "$L_DIR/lane.md")
printf 'mac: %s\n' "$c22_mac" >> "$L_DIR/lane.md"
HOME="$DISP_HOME" HIMMELCTL_CACHE_DIR="$L_CACHE" bash "$REPO_ROOT/scripts/handover/launch-record.sh" lane-j22 bare antigravity-t3 judge "t3:lane-gem-22" gemini-4-carbon "$c22_rid" high --provider antigravity --head "$SHA" --branch "$L_BR" --pr "$PR"
HIMMEL_ROUTE_LEDGER="$c22_rled" T3_SEND_BIN="$tmp/c22-t3bin/t3" HIMMEL_BANK_STATUS_FILE="$c22_bank" l_run
check "B-Q4d independently routed cross-family Gemini lane verdict requires verified bank closure" "$rc" "1"
contains "B-Q4d ...refusal names unavailable verified closure" "$out" "not a Claude model"
c22_crid="$(HIMMEL_ROUTE_LEDGER="$c22_rled" node "$REPO_ROOT/scripts/lanes/route.mjs" ask --kind judge --phase re-judge --delta-class trust --head "$SHA" --no-lanes --record | jq -er .route_id)" || exit 1
[ "$c22_crid" != "$c22_rid" ] || exit 1
printf '{"thread":{"threadId":"lane-claude-22","providerInstanceId":"claudeAgent","model":"claude-opus-5-5","options":[{"id":"effort","value":"high"}]}}\n' > "$c22_t3dir/lane-claude-22.json" || exit 1
HOME="$DISP_HOME" HIMMELCTL_CACHE_DIR="$L_CACHE" bash "$REPO_ROOT/scripts/handover/launch-record.sh" lane-c22 bare claude-t3 judge "t3:lane-claude-22" claude-opus-5-5 "$c22_crid" high --provider claudeAgent --head "$SHA" --branch "$L_BR" --pr "$PR" || exit 1
# shellcheck disable=SC2016
printf '# VERDICT lane-pr%s - lane\n\nwriter-session: t3:lane-claude-22\nwritten-at: 2026-11-28T10:00:00Z\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: %s\nmodel: claude-opus-5-5\neffort: high\nprovider: claudeAgent\nroute_id: %s\nlane-rubric: R1-R4\n\nR1-R4 read\n' "$PR" "$SHA" "$PR" "$c22_crid" > "$L_DIR/lane.md" || exit 1
c22_cmac=$(HOME="$DISP_HOME" bash -c '. "$1"; go_verdict_mac "$2" "$3" "$4"' _ "$TP_ANCHOR/scripts/lib/go-gate.sh" "$L_SCOPE" "lane-pr$PR" lane < "$L_DIR/lane.md") || exit 1
printf 'mac: %s\n' "$c22_cmac" >> "$L_DIR/lane.md" || exit 1
HIMMEL_ROUTE_LEDGER="$c22_rled" T3_SEND_BIN="$tmp/c22-t3bin/t3" l_run
check "B-Q4d independently routed T3 Claude lane verdict passes check 22" "$rc" "0"
contains "B-Q4d ...PASS line names claude-opus-5-5" "$out" "[PASS] 22. lane gate: Codex-built (lineage=openai); lane verdict GO for $SHA, model claude-opus-5-5"
c22_j3() {
    local eff="$1" tid="lane-j3-$1" rid mac
    rid="$(HIMMEL_ROUTE_LEDGER="$c22_rled" node "$REPO_ROOT/scripts/lanes/route.mjs" ask --kind judge --phase first --delta-class non-trust --head "$SHA" --no-lanes --record | jq -er .route_id)" || exit 1
    printf '{"thread":{"threadId":"%s","providerInstanceId":"claudeAgent","model":"claude-opus-5-5","options":[{"id":"effort","value":"%s"}]}}\n' "$tid" "$eff" > "$c22_t3dir/$tid.json" || exit 1
    rm -f "$L_LOGS"/lane-j3-*.log
    HOME="$DISP_HOME" HIMMELCTL_CACHE_DIR="$L_CACHE" bash "$REPO_ROOT/scripts/handover/launch-record.sh" "$tid" bare claude-t3 judge "t3:$tid" claude-opus-5-5 "$rid" "$eff" --provider claudeAgent --head "$SHA" --branch "$L_BR" --pr "$PR" || exit 1
    # shellcheck disable=SC2016
    printf '# VERDICT lane-pr%s - lane\n\nwriter-session: t3:%s\nwritten-at: 2026-11-28T10:00:00Z\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: %s\nmodel: claude-opus-5-5\neffort: %s\nprovider: claudeAgent\nroute_id: %s\nlane-rubric: R1-R4\n\nR1-R4 read\n' "$PR" "$tid" "$SHA" "$PR" "$eff" "$rid" > "$L_DIR/lane.md" || exit 1
    mac=$(HOME="$DISP_HOME" bash -c '. "$1"; go_verdict_mac "$2" "$3" "$4"' _ "$TP_ANCHOR/scripts/lib/go-gate.sh" "$L_SCOPE" "lane-pr$PR" lane < "$L_DIR/lane.md") || exit 1
    printf 'mac: %s\n' "$mac" >> "$L_DIR/lane.md" || exit 1
    HIMMEL_ROUTE_LEDGER="$c22_rled" T3_SEND_BIN="$tmp/c22-t3bin/t3" l_run
}
c22_j3 medium
check "B-Q4f a lane verdict at medium on a J3 route fails check 22 (exit 1)" "$rc" "1"
contains "B-Q4f ...refusal names the effort" "$out" "below the required high effort"
c22_j3 high
check "B-Q4g ...the same at high passes" "$rc" "0"
c22_nat_sid="33333333-3333-4333-8333-333333333333"
mkdir -p "$DISP_HOME/.claude/projects/c22-nat" || exit 1
printf '{"type":"assistant","message":{"model":"gpt-5.4"}}\n' > "$DISP_HOME/.claude/projects/c22-nat/$c22_nat_sid.jsonl" || exit 1
HOME="$DISP_HOME" HIMMELCTL_CACHE_DIR="$L_CACHE" bash "$REPO_ROOT/scripts/handover/launch-record.sh" lane-j22-nat bare native judge "$c22_nat_sid" gpt-5.4 "$c22_rid" high || exit 1
{
    # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
    printf '# VERDICT lane-pr%s - lane\n\nwriter-session: %s\nwritten-at: 2026-11-28T10:05:00Z\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: %s\nmodel: gpt-5.4\neffort: high\nprovider: codex\nroute_id: %s\nlane-rubric: R1-R4\n\nR1-R4 read\n' "$PR" "$c22_nat_sid" "$SHA" "$PR" "$c22_rid"
} > "$L_DIR/lane.md" || exit 1
c22_nmac=$(HOME="$DISP_HOME" bash -c '. "$1"; go_verdict_mac "$2" "$3" "$4"' _ "$TP_ANCHOR/scripts/lib/go-gate.sh" "$L_SCOPE" "lane-pr$PR" lane < "$L_DIR/lane.md") || exit 1
printf 'mac: %s\n' "$c22_nmac" >> "$L_DIR/lane.md" || exit 1
HIMMEL_ROUTE_LEDGER="$c22_rled" T3_SEND_BIN="$tmp/c22-t3bin/t3" HIMMEL_BANK_STATUS_FILE="$c22_bank" l_run
check "B-Q4e non-Claude lane verdict with native session is refused despite unverified bank evidence (exit 1)" "$rc" "1"
contains "B-Q4e ...refusal names unavailable verified closure" "$out" "not a Claude model"

j_dir="$L_ROOT/$L_SCOPE/verdicts"
j_verdict() {
    local f="$j_dir/$1/judge.md" mac
    mkdir -p "${f%/*}"
    # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
    printf '# VERDICT %s - judge\n\nwriter-session: %s\nwritten-at: 2026-11-28T10:00:00Z\n\n## Verdict\n\n**%s** for head `%s`.\n\npr: %s\n%s\n\nread\n' "$1" "$4" "$2" "$3" "$PR" "$5" > "$f"
    mac=$(HOME="$DISP_HOME" bash -c '. "$1"; go_verdict_mac "$2" "$3" "$4"' _ "$TP_ANCHOR/scripts/lib/go-gate.sh" "$L_SCOPE" "$1" judge < "$f") || mac=x # read-sink-ok: $f is the fixture this function just wrote under the suite's temp dir
    printf 'mac: %s\n' "$mac" >> "$f"
}
mixed() {
    l_reset; rm -rf "$j_dir"
    j_launch lane-claude-22 claude-opus-5-5 "$c22_crid"
    j_launch lane-mix-22 "$j_model" "$j_rid"
    git -C "$REPO" checkout -q -B "$L_BR" "$SHA"
    HOME="$DISP_HOME" bash "$REPO_ROOT/scripts/handover/set-impl-family.sh" --model gpt-6.2-sol --source "t3:${1:-codex-w22}" --actor launcher --worktree "$REPO" >/dev/null || exit 1
    [ -n "${1:-}" ] || HOME="$DISP_HOME" bash "$REPO_ROOT/scripts/handover/set-impl-family.sh" --model claude-opus-5-5 --source "t3:claude-w22" --actor launcher --worktree "$REPO" >/dev/null || exit 1
}
jq '[.lanes[] | select(.provider // "anthropic" | IN("google-antigravity", "openai-codex", "grok-harness")) as $l | $l.models[]? | {key: "\($l.provider)/\(.id)", value: {denied_kinds: ["judge"]}}]
    | {models: from_entries, judge_fallback: {allow_same_family_fallback: true}}' "$REPO_ROOT/scripts/lanes/lanes.json" > "$tmp/j-policy.json" || exit 1
j_env=(HIMMEL_ROUTE_LEDGER="$c22_rled" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$tmp/j-policy.json")
j_ask=$(env HOME="$DISP_HOME" "${j_env[@]}" node "$REPO_ROOT/scripts/lanes/route.mjs" ask --kind judge --phase re-judge --delta-class trust --head "$SHA" --no-lanes --exclude-family anthropic --record) || exit 1
jq -e '.same_family_fallback and .provider == "anthropic"' <<< "$j_ask" >/dev/null || exit 1
j_rid=$(jq -er .route_id <<< "$j_ask") && j_model=$(jq -er .model <<< "$j_ask") || exit 1
printf '{"thread":{"threadId":"lane-mix-22","providerInstanceId":"claudeAgent","model":"%s","options":[{"id":"effort","value":"high"}]}}\n' "$j_model" > "$c22_t3dir/lane-mix-22.json" || exit 1
j_launch() { HOME="$DISP_HOME" HIMMELCTL_CACHE_DIR="$L_CACHE" bash "$REPO_ROOT/scripts/handover/launch-record.sh" "$1" bare claude-t3 judge "t3:$1" "$2" "$3" high --provider claudeAgent --head "$SHA" --branch "$L_BR" --pr "$PR" || exit 1; }
j_run() { local -x "${j_env[@]}" T3_SEND_BIN="$tmp/c22-t3bin/t3"; l_run; }
j_mix=$'effort: high\nprovider: claudeAgent\nmodel: '"$j_model"$'\nroute_id: '"$j_rid"
j_one=$'model: claude-opus-5-5\neffort: high\nprovider: claudeAgent\nroute_id: '"$c22_crid"
j_fail="[FAIL] 22. lane gate: Codex-built (lineage=openai)"
ln -s "$REPO_ROOT/scripts/lib/verify-judge-route.mjs" "$TP_ANCHOR/scripts/lib/" || exit 1
mixed; j_run
check "B-J1 built by Codex and Claude, no judge's GO: exit 1" "$rc" "1"
contains "B-J1 ...item 22 refuses" "$out" "$j_fail"
j_verdict jmix GO "$SHA" t3:lane-mix-22 "$j_mix"; j_run
check "B-J2 the same with a judge's GO at the head: exit 0" "$rc" "0"
contains "B-J2 ...item 22 names the judge" "$out" "[PASS] 22. lane gate: Codex-built (lineage=openai); judge jmix ruled GO for $SHA"
j_verdict jno NO-GO "$SHA" t3:lane-claude-22 "$j_one"; j_run
contains "B-J10 another judge's NO-GO at the head outweighs the GO" "$out" "$j_fail"
rm -rf "$j_dir/jno"; l_verdict lane NO-GO "$SHA" "$L_HDR"; j_run
contains "B-J3 a lane NO-GO at the head outweighs the judge's GO" "$out" "$j_fail"
mixed; j_verdict jmix GO "$REVHEAD" t3:lane-mix-22 "$j_mix"; j_run
contains "B-J4 a judge's GO at another head does not count" "$out" "$j_fail"
j_verdict jmix NO-GO "$SHA" t3:lane-mix-22 "$j_mix"; j_run
contains "B-J5 a judge's NO-GO does not count" "$out" "$j_fail"
j_verdict jmix GO "$SHA" t3:lane-mix-22 "$j_mix"; printf 'x\n' >> "$j_dir/jmix/judge.md"; j_run
contains "B-J6 a GO whose signature does not fit does not count" "$out" "$j_fail"
j_verdict jmix GO "$SHA" t3:lane-mix-22 "$j_mix"$'\ndelta: no-op'; j_run
contains "B-J7 a carried GO does not count" "$out" "$j_fail"
j_verdict jmix GO "$SHA" 44444444-4444-4444-8444-444444444444 $'model: claude-opus-5-5\neffort: high'; j_run
contains "B-J11 a GO from a session that is no thread does not count: it may be an author" "$out" "$j_fail"
mixed codex-w22; j_verdict jt3 GO "$SHA" t3:lane-claude-22 "$j_one"; j_run
contains "B-J8 built by Codex alone, a GO from a judge's thread passes" "$out" "judge jt3 ruled GO for $SHA"
mixed lane-claude-22; j_verdict jt3 GO "$SHA" t3:lane-claude-22 "$j_one"; j_run
contains "B-J9 the same thread as author: refused" "$out" "$j_fail"
rm -rf "$j_dir" "$TP_ANCHOR/scripts/lib/verify-judge-route.mjs"
l_reset


echo "---"
if [ "$fails" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
else
    echo "$fails FAILED"
    exit 1
fi
