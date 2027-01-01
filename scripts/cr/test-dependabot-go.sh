#!/usr/bin/env bash
# shellcheck disable=SC2015  # A && B || C is intentional in check()/contains(), as in test-cr-disposition.sh
# test-dependabot-go.sh - suite for dependabot-go.sh: every refusal leaves the ledger untouched.
# Platform guard: POSIX bash 3.2+.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
WRITER="$HERE/dependabot-go.sh"
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY GH_CMD 2>/dev/null || true

tmp="$(mktemp -d "${TMPDIR:-/tmp}/dependabot-go-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
tmp="$(cd "$tmp" && pwd)"
export HOME="$tmp/home"; mkdir -p "$HOME/.config/himmel"
export HIMMEL_ROUTE_LEDGER="$tmp/route-ledger.jsonl"
mkdir -p "$tmp/ghr-root"; export GH_READ_ENV_ROOT="$tmp/ghr-root" HIMMEL_SECRETS_KEYRING=off GH_READ_QUIET=1
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$HOME/.config/himmel/go-hmac.key"

mkdir -p "$tmp/bin"
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
[ -z "${STUB_GHLOG:-}" ] || printf '%s\n' "$*" >> "$STUB_GHLOG"
case "$*" in
    "pr view"*"--repo"*"state,headRefOid,baseRefName"*)
        [ -z "${STUB_RS_FAIL:-}" ] || exit 1
        n=$(cat "$STUB_RS_COUNT" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$STUB_RS_COUNT"
        l=$(sed -n "${n}p" "$STUB_RS_FILE" 2>/dev/null); [ -n "$l" ] || l=$(tail -n 1 "$STUB_RS_FILE" 2>/dev/null)
        printf '%s\n' "$l" ;;
    "pr view"*"--json baseRefName")
        v=${STUB_BASE-main}
        case "${STUB_BASE_FLIP:-}" in
            check) [ ! -e "${STUB_CHECKED:-}" ] || v=${STUB_BASE_NOW-$v} ;;
            call) [ ! -s "${STUB_GATELOG:-}" ] || v=${STUB_BASE_NOW-$v} ;;
        esac
        if [ -n "${STUB_BASELOG:-}" ]; then
            if [ -s "${STUB_GATELOG:-}" ]; then echo after-call >> "$STUB_BASELOG"; else echo before-call >> "$STUB_BASELOG"; fi
        fi
        [ "$v" != FAIL ] || exit 1
        printf '{"baseRefName":"%s"}\n' "$v" ;;
    "pr view"*)
        [ -z "${STUB_PR_FAIL:-}" ] || exit 1
        n=$(cat "$STUB_COUNT" 2>/dev/null || echo 0); echo $((n + 1)) > "$STUB_COUNT"
        # STUB_PR_JSON_LATER is what every read after the first sees (a head that moved)
        if [ -n "${STUB_DIFF_MOVES:-}" ] && [ -e "$STUB_DIFF_MOVES" ]; then printf '%s\n' "$STUB_PR_JSON_LATER"
        elif [ -z "${STUB_DIFF_MOVES:-}" ] && [ "$n" -ge 1 ] && [ -n "${STUB_PR_JSON_LATER:-}" ]; then printf '%s\n' "$STUB_PR_JSON_LATER"; else printf '%s\n' "$STUB_PR_JSON"; fi ;;
    "repo view"*) printf '%s\n' "${STUB_NWO:-o/r}" ;;
    "api --paginate"*"/files"*previous_filename*) printf '%s\n' "${STUB_PREV:-}" ;;
    "api --paginate"*"/files"*) [ -z "${STUB_CHECKED:-}" ] || : > "$STUB_CHECKED"; printf '%s\n' "$STUB_FILES" ;;
    "pr list"*) printf '%s\n' "${STUB_LIST:-}" ;;
    "pr checks"*) printf '%s\n' "${STUB_CHECKS:-}"; exit "${STUB_CHECKS_RC:-0}" ;;
    "pr diff"*) [ -z "${STUB_DIFF_MOVES:-}" ] || : > "$STUB_DIFF_MOVES"; printf '%s\n' "${STUB_DIFF:-+numpy==2.5.4}" ;;
    "pr merge"*) printf '%s\n' "$*" >> "$STUB_MERGED"; [ -z "${STUB_MERGE_OUT:-}" ] || printf '%s\n' "$STUB_MERGE_OUT"; exit "${STUB_MERGE_RC:-0}" ;;
    *) exit 91 ;;
esac
STUB
chmod +x "$tmp/bin/gh"
export GH_CMD="$tmp/bin/gh"

REPO="$tmp/repo"
git init -q "$REPO"
cd "$REPO" || { echo "FAIL: cd $REPO" >&2; exit 1; }
LEDGER="$(git rev-parse --path-format=absolute --git-common-dir)/cr-critic-scores.jsonl"

fails=0
check()    { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
contains() { grep -qF -e "$3" <<< "$2" && echo "ok - $1" || { echo "FAIL - $1: output does not contain [$3]"; fails=$((fails+1)); }; }

export USER_SLUG=u
VBUCKET="$(basename "$(dirname "$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir)")" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')"
VSCOPE="u/$VBUCKET"
HDIR="$tmp/root"; mkdir -p "$HDIR"
export HANDOVER_DIR="$HDIR"
verdict() {
    local vf="$HDIR/$VSCOPE/verdicts/$1/ACME-7572-judge-$1.md" vmac
    mkdir -p "$HDIR/$VSCOPE/verdicts/$1"
    printf '# VERDICT %s - judge\n\nwriter-session: native-fixture\n\n## Reason (scope asked)\n\nq\n\n## Verdict\n\n%s\n\npr: %s\nmodel: claude-opus-5-6\neffort: high\n\nreason\n\n## Evidence checked\n\ne\n' "$1" "$2" "$3" > "$vf"
    # shellcheck disable=SC2094  # the read finishes before the append below
    vmac="$(bash -c '. "$1"; go_verdict_mac "$2" "$3" "$4"' _ "$HERE/../lib/go-gate.sh" "$VSCOPE" "$1" "$(basename "$vf" .md)" < "$vf")" || return 1  # read-sink-ok: the test's own verdict fixture under its temp dir
    printf 'mac: %s\n' "$vmac" >> "$vf"
}

PR=3861
SHA=9d87a2790a6b7d12146a113a17ad8a612446fba1
OTHER=1111111111111111111111111111111111111111
BRANCH=dependabot/pip/marketplace/plugins/obsidian-triage/tools/numpy-2.5.4
FILE=marketplace/plugins/obsidian-triage/tools/requirements-whisper.txt
pr_json() {
    printf '{"author":{"is_bot":true,"login":"%s"},"baseRefName":"%s","changedFiles":%s,"headRefName":"%s","headRefOid":"%s","mergeStateStatus":"%s","state":"%s"}' "$1" "${STUB_BASE-main}" "$4" "$BRANCH" "$3" "${5:-CLEAN}" "$2"
}
reset() {
    export STUB_PR_JSON; STUB_PR_JSON="$(pr_json app/dependabot OPEN "$SHA" 1)"
    export STUB_FILES="$FILE" STUB_PREV="" STUB_COUNT="$tmp/pr-view-count"; unset STUB_PR_FAIL STUB_PR_JSON_LATER STUB_DIFF_MOVES STUB_BASE_NOW STUB_BASE_FLIP
    rm -f "$STUB_COUNT"
    : > "$LEDGER"
}
writer() { rc=0; out="$(bash "$WRITER" "$@" 2>&1)" || rc=$?; }
rows() { grep -c . "$LEDGER" 2>/dev/null || true; }

verdict j1 "**GO** for head \`$SHA\`." "$PR"

reset
writer "$PR" "$SHA" --judge j1
check    "1: dependency-only PR with a judge GO -> exit 0" "$rc" "0"
check    "1: one row appended" "$(rows)" "1"
contains "1: the row is a dependabot-go row" "$(cat "$LEDGER")" '"kind":"dependabot-go"'
contains "1: the row names the PR's branch" "$(cat "$LEDGER")" "\"branch\":\"$BRANCH\""
contains "1: the row names the head" "$(cat "$LEDGER")" "\"head\":\"$SHA\",\"status\":\"ok\",\"source\":\"judge:j1\""
check    "1: the row parses as JSON" "$(jq -r '.pr' "$LEDGER")" "$PR"
check    "1: the row's pr is a JSON number" "$(jq -r '.pr | type' "$LEDGER")" "number"
writer "$PR" "$SHA" --judge j1
check    "1: a second run is a no-op" "$(rows)" "1"

reset
printf '{"kind":"judge-go","ts":"t","branch":"%s","head":"%s","status":"ok","source":"judge:j1","pr":%s}\n' "$BRANCH" "$SHA" "$PR" > "$LEDGER"
printf '{"kind":"dependabot-go","ts":"t","branch":"other/branch","head":"%s","status":"ok","source":"judge:j1","pr":%s}\n' "$SHA" "$PR" >> "$LEDGER"
writer "$PR" "$SHA" --judge j1
check    "1: other-kind and other-branch rows do not suppress the row" "$(rows)" "3"
contains "1: the new row is the PR's own" "$(tail -n 1 "$LEDGER")" "\"kind\":\"dependabot-go\",\"ts\""

reset; STUB_PR_JSON="$(pr_json yotamleo OPEN "$SHA" 1)"
writer "$PR" "$SHA" --judge j1
check    "2: a human author -> exit 2" "$rc" "2"
contains "2: a human author says why" "$out" "not app/dependabot"
check    "2: a human author appends nothing" "$(rows)" "0"

reset; STUB_FILES="$FILE
scripts/x/run.sh"; STUB_PR_JSON="$(pr_json app/dependabot OPEN "$SHA" 2)"
writer "$PR" "$SHA" --judge j1
check    "2: a non-manifest file -> exit 2" "$rc" "2"
contains "2: names the file" "$out" "scripts/x/run.sh"
check    "2: a non-manifest file appends nothing" "$(rows)" "0"

reset; STUB_FILES=".github/workflows/ci.yml"
writer "$PR" "$SHA" --judge j1
check    "2: a workflow file -> exit 2" "$rc" "2"

reset; STUB_PREV="scripts/hooks/guard.sh"
writer "$PR" "$SHA" --judge j1
check    "2: a rename out of a non-manifest (old name listed) -> exit 2" "$rc" "2"
check    "2: a rename out of a non-manifest appends nothing" "$(rows)" "0"

reset; STUB_PREV="old/package.json"; STUB_PR_JSON="$(pr_json app/dependabot OPEN "$SHA" 2)"
writer "$PR" "$SHA" --judge j1
check    "2: an old name does not make up a truncated list -> exit 2" "$rc" "2"
contains "2: says it was truncated (old names uncounted)" "$out" "truncated"

reset; STUB_FILES="package.json.sh"
writer "$PR" "$SHA" --judge j1
check    "2: a name that only starts like a manifest -> exit 2" "$rc" "2"

reset
writer "$PR" "$OTHER" --judge j1
check    "2: a head other than the PR's -> exit 2" "$rc" "2"
check    "2: a moved head appends nothing" "$(rows)" "0"

reset; STUB_PR_JSON="$(pr_json app/dependabot CLOSED "$SHA" 1)"
writer "$PR" "$SHA" --judge j1
check    "2: a closed PR -> exit 2" "$rc" "2"

reset; export STUB_PR_JSON_LATER; STUB_PR_JSON_LATER="$(pr_json app/dependabot OPEN "$OTHER" 1)"
writer "$PR" "$SHA" --judge j1
check    "2: a head that moves while the files are read -> exit 2" "$rc" "2"
contains "2: says the head moved" "$out" "head moved"
check    "2: a moved head appends nothing (late)" "$(rows)" "0"

reset; STUB_PR_JSON="$(pr_json app/dependabot OPEN "$SHA" 3)"
writer "$PR" "$SHA" --judge j1
check    "2: a file list shorter than changedFiles -> exit 2" "$rc" "2"
contains "2: says it was truncated" "$out" "truncated"

reset; STUB_FILES=""
writer "$PR" "$SHA" --judge j1
check    "2: an empty file list -> exit 2" "$rc" "2"

reset; STUB_PR_FAIL=1; export STUB_PR_FAIL
writer "$PR" "$SHA" --judge j1
check    "2: an unreadable PR -> exit 2" "$rc" "2"
check    "2: an unreadable PR appends nothing" "$(rows)" "0"
unset STUB_PR_FAIL

reset
writer "$PR" "$SHA" --judge nojudge
check    "3: no verdict under the qid -> exit 2" "$rc" "2"
check    "3: no verdict appends nothing" "$(rows)" "0"

verdict j2 "**NO-GO** for head \`$SHA\`." "$PR"
writer "$PR" "$SHA" --judge j2
check    "3: a NO-GO verdict -> exit 2" "$rc" "2"

verdict j3 "**GO** for head \`$OTHER\`." "$PR"
writer "$PR" "$SHA" --judge j3
check    "3: a GO for another head -> exit 2" "$rc" "2"

verdict j4 "**GO** for head \`$SHA\`." 9999
writer "$PR" "$SHA" --judge j4
check    "3: a GO naming another PR -> exit 2" "$rc" "2"
check    "3: no refused verdict appends anything" "$(rows)" "0"

writer "$PR" "$SHA"
check    "4: no --judge -> exit 2" "$rc" "2"
writer abc "$SHA" --judge j1
check    "4: a non-numeric PR -> exit 2" "$rc" "2"
writer "$PR" abc123 --judge j1
check    "4: a short head -> exit 2" "$rc" "2"
ALLOW='(^|/)(package\.json|package-lock\.json|bun\.lock|requirements[A-Za-z0-9._-]*\.txt)$'
check    "4: ready-check.sh holds the same allowlist" "$(grep -cF -e "$ALLOW" "$HERE/../handover/chief-kit/ready-check.sh")" "1"
check    "4: dependabot-go.sh holds the same allowlist" "$(grep -cF -e "$ALLOW" "$WRITER")" "1"

cat > "$tmp/bin/judge-call" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$STUB_JUDGED"
while [ "$#" -gt 0 ]; do case "$1" in --qid) q=$2 ;; --pr) p=$2 ;; --head) h=$2 ;; esac; shift 2; done
d="$HANDOVER_DIR/$VSCOPE/verdicts/$q"; f="$d/api-judge.md"; mkdir -p "$d"
printf '# VERDICT %s - judge\n\nwriter-session: native-fixture\n\n## Verdict\n\n**%s** for head `%s`.\n\npr: %s\nmodel: claude-opus-5-6\neffort: high\n\nreason\n' "$q" "$STUB_JUDGE" "$h" "$p" > "$f"
printf 'mac: %s\n' "$(bash -c '. "$1"; go_verdict_mac "$2" "$3" api-judge' _ "$GO_GATE" "$VSCOPE" "$q" < "$f")" >> "$f"
STUB
chmod +x "$tmp/bin/judge-call"
export DEPENDABOT_JUDGE_CALL="$tmp/bin/judge-call" GO_GATE="$HERE/../lib/go-gate.sh" VSCOPE
export CR_PROFILE=none; unset CR_MERGE_GATE_OK
export STUB_JUDGED="$tmp/judged" STUB_MERGED="$tmp/merged"
export ROUTE_ASK_LOG="$tmp/route-asks"
cat > "$tmp/route-ok.mjs" <<'JS'
import { appendFileSync } from 'node:fs';
appendFileSync(process.env.ROUTE_ASK_LOG, `${process.argv.slice(2).join(' ')}\n`);
process.stdout.write(JSON.stringify({ model: 'stub-routed-model', effort_sent: 'stub-effort' }));
JS
cat > "$tmp/route-fail.mjs" <<'JS'
process.stderr.write('router down\n');
process.exit(3);
JS
export DEPENDABOT_ROUTE_MJS="$tmp/route-ok.mjs"
GREEN='pass
pass'
sreset() {
    reset; rm -rf "$HDIR/$VSCOPE/verdicts/dbot-"*
    rm -rf "$STUB_JUDGED" "$STUB_MERGED" "$tmp/moved" "$(dirname "$LEDGER")/dependabot-judged"
    export STUB_LIST="$PR $SHA false" STUB_CHECKS="$GREEN" STUB_CHECKS_RC=0 STUB_JUDGE=GO
}
sweep() { rc=0; out="$(bash "$WRITER" --sweep 2>&1)" || rc=$?; }
merged() { cat "$STUB_MERGED" 2>/dev/null; }
judged() { grep -c . "$STUB_JUDGED" 2>/dev/null || echo 0; }

sreset
sweep
check    "5: sweep exits 0" "$rc" "0"
check    "5: a green dependency-only PR is judged once" "$(judged)" "1"
contains "5: the judge runs on the routed model with a 0.50 budget" "$(cat "$STUB_JUDGED")" "--model stub-routed-model --max-budget-usd 0.50"
contains "5: the judge runs on the routed effort" "$(cat "$STUB_JUDGED")" "--effort stub-effort"
check    "5: the sweep asks for its own kind and records the ask" "$(cat "$ROUTE_ASK_LOG")" "ask --kind dependabot-judge --no-lanes --record"
check    "5: the dependabot-go row is recorded" "$(jq -r 'select(.kind=="dependabot-go") | "\(.pr) \(.head)"' "$LEDGER")" "$PR $SHA"
check    "5: it is merged now at the judged head, never left on auto-merge" "$(merged)" "pr merge $PR --squash --match-head-commit $SHA"
contains "5: the summary counts it" "$out" "dependabot-go sweep: merged=1 skipped=0"
sweep
check    "5: a second sweep does not judge the head again" "$(judged)" "1"

sreset; STUB_FILES="$FILE
scripts/x/run.sh"; STUB_PR_JSON="$(pr_json app/dependabot OPEN "$SHA" 2)"
sweep
check    "5: a non-manifest file is never merged" "$(merged)" ""
check    "5: a non-manifest file spends no judge" "$(judged)" "0"
contains "5: the summary counts the skip" "$out" "merged=0 skipped=1"

printf '{\n' > "$tmp/critics-bad.json"
sreset; export CR_PROFILE="" CRITICS_JSON="$tmp/critics-bad.json"
sweep
export CR_PROFILE=none; unset CRITICS_JSON
check    "5: a PR the CR merge gate holds is never merged" "$(merged)" ""
contains "5: the gate's hold is logged" "$out" "the CR merge gate did not allow the merge (rc=2): cr-reviewer-gate: config error"

mkdir -p "$tmp/gatebin"
# shellcheck disable=SC2016  # the stub's own text, expanded when the stub runs
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >> "$STUB_GATE_ARGS"\nexit 1\n' > "$tmp/gatebin/gh"
chmod +x "$tmp/gatebin/gh"
sreset; rm -f "$tmp/gate-args"; export CR_PROFILE="" CRITICS_JSON="$HERE/../handover/critics.json" STUB_GATE_ARGS="$tmp/gate-args"
PATH="$tmp/gatebin:$PATH" sweep
export CR_PROFILE=none; unset CRITICS_JSON
contains "5: the gate reads this PR through the stub" "$(cat "$tmp/gate-args" 2>&1)" "pr view $PR --json"
check    "5: a PR the CR merge gate cannot read is never merged" "$(merged)" ""
contains "5: the unread gate is logged" "$out" "the CR merge gate did not allow the merge (rc=3)"

sreset; STUB_CHECKS='pass
pending'
sweep
check    "5: a pending required check is never merged" "$(merged)" ""
check    "5: a pending required check spends no judge" "$(judged)" "0"

sreset; STUB_CHECKS='pass
fail'
sweep
check    "5: a failed required check is never merged" "$(merged)" ""

sreset; STUB_CHECKS=''
sweep
check    "5: no required checks read is never merged" "$(merged)" ""
contains "5: no required checks read is refused at the checks guard" "$out" "a required check is not pass"

sreset; STUB_CHECKS_RC=1
sweep
check    "5: a checks read that fails with only pass buckets printed is never merged" "$(merged)" ""

sreset; STUB_PR_JSON="$(pr_json app/dependabot OPEN "$SHA" 1 BLOCKED)"
sweep
check    "5: a merge state other than CLEAN is never merged" "$(merged)" ""

sreset; STUB_JUDGE=NO-GO
sweep
check    "5: a judge NO-GO is never merged" "$(merged)" ""
check    "5: a judge NO-GO records no row" "$(rows)" "0"
sweep
check    "5: a NO-GO head is not judged again" "$(judged)" "1"

sreset; export DEPENDABOT_ROUTE_MJS="$tmp/route-fail.mjs"
sweep
check    "5: a router failure runs no judge call (fail closed)" "$(judged)" "0"
check    "5: a router failure merges nothing" "$(merged)" ""
contains "5: a router failure says so" "$out" "route.mjs gave no model"
check    "5: a router failure leaves no claim held" "$(find "$(dirname "$LEDGER")/dependabot-judged" -mindepth 1 2>/dev/null | wc -l | tr -d ' ')" "0"

sreset; export DEPENDABOT_ROUTE_MJS="$HERE/../lanes/route.mjs"
HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$tmp/no-lane-policy.json" sweep
contains "5: the real row gives the model and effort the site used before the row" "$(cat "$STUB_JUDGED")" "--model $(node "$HERE/../lib/supported-models.cjs" resolve --model sonnet) --max-budget-usd 0.50 --effort medium"
check    "5: the ledger names the site's row" "$(jq -r 'select(.event=="ask") | "\(.rule) \(.asked.kind)"' "$HIMMEL_ROUTE_LEDGER")" "O1 dependabot-judge"
export DEPENDABOT_ROUTE_MJS="$tmp/route-ok.mjs"

sreset; export DEPENDABOT_JUDGE_CALL="$tmp/bin/no-such-judge"
sweep
check    "5: a judge that records nothing is never merged" "$(merged)" ""
export DEPENDABOT_JUDGE_CALL="$tmp/bin/judge-call"

# shellcheck disable=SC2016  # the stub's own text, expanded when the stub runs
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "$STUB_JUDGED"\necho "judge-call: HIMMEL_API_LANE is off" >&2\nexit 3\n' > "$tmp/bin/judge-fail"
chmod +x "$tmp/bin/judge-fail"
sreset; export DEPENDABOT_JUDGE_CALL="$tmp/bin/judge-fail"
sweep
contains "5: a failed judge call logs its error" "$out" "HIMMEL_API_LANE is off"
sweep
check    "5: a failed judge call releases the head for one retry" "$(judged)" "2"
sweep
check    "5: a head whose retry failed too is not judged again" "$(judged)" "2"
check    "5: a failed judge call is never merged" "$(merged)" ""
export DEPENDABOT_JUDGE_CALL="$tmp/bin/judge-call"

# shellcheck disable=SC2016  # the stub's own text, expanded when the stub runs
printf '#!/usr/bin/env bash\ncat > "$STUB_STDIN"\nexec "$STUB_JUDGE_CALL" "$@"\n' > "$tmp/bin/judge-stdin"
chmod +x "$tmp/bin/judge-stdin"
sreset; export DEPENDABOT_JUDGE_CALL="$tmp/bin/judge-stdin" STUB_JUDGE_CALL="$tmp/bin/judge-call" STUB_STDIN="$tmp/stdin"
STUB_LIST="$PR $SHA false
$PR $SHA true"
sweep
contains "5: a judge reading stdin leaves the next PR to the sweep" "$out" "merged=1 skipped=1"
check    "5: the judge reads no PR list on its stdin" "$(cat "$tmp/stdin" 2>&1)" ""
export DEPENDABOT_JUDGE_CALL="$tmp/bin/judge-call"

sreset; rm -f "$LEDGER"; mkdir "$LEDGER"
sweep
check    "5: a GO with no dependabot-go row is never merged" "$(merged)" ""
check    "5: the GO head is judged before the row write fails" "$(judged)" "1"
contains "5: a GO with no row is refused at the row guard" "$out" "no dependabot-go row"
rmdir "$LEDGER"

sreset; : > "$(dirname "$LEDGER")/dependabot-judged"
sweep
check    "5: an unrecordable judged head spends no judge" "$(judged)" "0"
check    "5: an unrecordable judged head is never merged" "$(merged)" ""
rm -f "$(dirname "$LEDGER")/dependabot-judged"

sreset; mkdir -p "$(dirname "$LEDGER")/dependabot-judged/dbot-$PR-$(printf '%.12s' "$SHA")"
sweep
check    "5: a head another sweep claimed spends no judge" "$(judged)" "0"
check    "5: a claimed head with no verdict is never merged" "$(merged)" ""

# shellcheck source=scripts/lib/testlib-late-mkdir.sh
. "$HERE/../lib/testlib-late-mkdir.sh"
for mode in once late; do
    sreset
    race="$tmp/race-$mode"
    late_mkdir "$race" "dbot-$PR-$(printf '%.12s' "$SHA")" "$mode" || check "5: $mode: fixture" no yes
    for n in 1 2; do PATH="$race:$PATH" bash "$WRITER" --sweep > "$race/out$n" 2>&1 & done
    wait
    check    "5: $mode: two sweeps at once judge a head once" "$(judged)" "1"
    contains "5: $mode: the other sweep says the head is claimed" "$(cat "$race/out1" "$race/out2")" "the head is claimed by another sweep"
done

sreset; export STUB_DIFF_MOVES="$tmp/moved" STUB_PR_JSON_LATER; STUB_PR_JSON_LATER="$(pr_json app/dependabot OPEN "$OTHER" 1)"
sweep
check    "5: a head that moves while its diff is read spends no judge" "$(judged)" "0"
check    "5: a head that moves while its diff is read is never merged" "$(merged)" ""

sreset; STUB_LIST="$PR $OTHER false"
sweep
check    "5: a listed head that is not the PR's head is never merged" "$(merged)" ""

sreset; STUB_PR_JSON="$(pr_json yotamleo OPEN "$SHA" 1)"
sweep
check    "5: a human PR is never merged" "$(merged)" ""

sreset; STUB_LIST="$PR $SHA true"
sweep
check    "5: an already-armed PR is left alone" "$(merged)" ""
check    "5: an already-armed PR spends no judge" "$(judged)" "0"

sreset; export STUB_DIFF; STUB_DIFF="$(head -c 70000 /dev/zero | tr '\0' x)"
sweep
check    "5: a diff too big for one judge question is never merged" "$(merged)" ""
check    "5: a diff too big spends no judge" "$(judged)" "0"
unset STUB_DIFF

sreset; STUB_LIST=""
sweep
check    "5: no open Dependabot PR -> exit 0" "$rc" "0"
contains "5: no open Dependabot PR summary" "$out" "merged=0 skipped=0"

echo "== DG: interaction gate before the sweep's merge =="
IG_LIVE=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa; export IG_LIVE
DGDIR="$(basename "$(dirname "$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir)")")"
DGROOT="$tmp/dgfx"; DGA="$DGROOT/$DGDIR"; DGW="$DGA/scripts/cr/dependabot-go.sh"
GL="$HDIR/.locks/interaction/gate.log"
export STUB_GHLOG="$tmp/ghlog" STUB_RS_FILE="$tmp/rs" STUB_RS_COUNT="$tmp/rs-count"
dg_gate_stub() {
    cat > "$1/scripts/lib/interaction-gate.sh" <<'GATE'
INTERACTION_GATE=enforce
INTERACTION_AUDIT="" INTERACTION_REASON="" INTERACTION_NEXT=""
interaction_gate() {
    [ "${IG_SLEEP:-0}" = 0 ] || sleep "$IG_SLEEP"
    case "${IG_MODE:-pass}" in
        pass) INTERACTION_AUDIT="INTERACTION ok class=DISJOINT live=$IG_LIVE proof=-"; return 0 ;;
        garbage) echo junk; return 0 ;;
        *) INTERACTION_REASON=$IG_MODE
           if [ "$INTERACTION_GATE" = enforce ]; then INTERACTION_AUDIT="INTERACTION refused reason=$IG_MODE"; return 30; fi
           INTERACTION_AUDIT="INTERACTION shadow reason=$IG_MODE"; return 0 ;;
    esac
}
GATE
}
dg_build() {
    rm -rf "$DGROOT"; mkdir -p "$DGA/scripts/handover/chief-kit"
    cp -R "$HERE/../lib" "$DGA/scripts/lib"; cp -R "$HERE" "$DGA/scripts/cr"
    cp "$HERE/../handover/critics.json" "$DGA/scripts/handover/"
    : > "$DGA/scripts/handover/chief-kit/go.sh"
    dg_gate_stub "$DGA"
    git init -q "$DGA"; git -C "$DGA" remote add origin https://github.com/o/r.git
    git -C "$DGA" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
}
dg_phase() { sed -i.bak "s/^INTERACTION_GATE=.*/INTERACTION_GATE=$1/" "$DGA/scripts/lib/interaction-gate.sh"; rm -f "$DGA/scripts/lib/interaction-gate.sh.bak"; }
dgreset() {
    sreset; rm -rf "$HDIR/.locks"; : > "$STUB_GHLOG"; rm -f "$STUB_RS_COUNT"
    printf 'MERGED %s main\n' "$SHA" > "$STUB_RS_FILE"
    unset STUB_MERGE_RC STUB_MERGE_OUT STUB_BASE IG_MODE IG_SLEEP INTERACTION_CALL_TIMEOUT STUB_NWO
}
dgsweep() { rc=0; out="$(PATH="$tmp/bin:$PATH" HIMMEL_TEST=1 INTERACTION_TEST_CONFIRM_GAP=0.1 bash "${DGSCRIPT:-$DGW}" --sweep 2>&1)" || rc=$?; }
glf() { awk -F'\t' -v c="$1" -v f="$2" '$5 == c { v = $f } END { print v }' "$GL" 2>/dev/null; }
glchecks() { if [ -f "$GL" ]; then cut -f5 "$GL" | tr '\n' ' ' | sed 's/ $//'; fi; }
pvbase() { grep '^pr view' "$STUB_GHLOG" | grep -vc -- '--repo'; }
pvrecv() { grep '^pr view' "$STUB_GHLOG" | grep -c -- '--repo'; }
dg_build

dg_phase enforce; dgreset
dgsweep
check    "DG1 control: a pass merges" "$(merged)" "pr merge $PR --squash --match-head-commit $SHA"
check    "DG1 control: checks in order" "$(glchecks)" "call outcome"
DG_PV_BASE=$(pvbase)
dgreset; IG_MODE=fail; export IG_MODE; dgsweep; unset IG_MODE
check    "DG1 enforce refusal merges nothing" "$(merged)" ""
contains "DG1 enforce refusal is a skip naming the reason" "$out" "skipped - interaction gate: fail"
check    "DG1 one outcome line" "$(glchecks)" "call outcome"
check    "DG1 outcome result" "$(glf outcome 10)/$(glf outcome 11)/$(glf outcome 18)" "not-merged/interaction-refused/-"
check    "DG1 no pr view follows the refusal beyond the base run's" "$(pvbase)" "$((DG_PV_BASE - 1))"
check    "DG1 no confirmation read" "$(pvrecv)" "0"

dg_phase shadow; dgreset; IG_MODE=fail; export IG_MODE; dgsweep; unset IG_MODE
check    "DG2 shadow merges as today" "$(merged)" "pr merge $PR --squash --match-head-commit $SHA"
contains "DG2 shadow prints the audit" "$out" "INTERACTION shadow reason=fail"
check    "DG2 gate log call then outcome" "$(glchecks)" "call outcome"
check    "DG2 outcome merged" "$(glf outcome 10)" "merged"
check    "DG2 one run id" "$(cut -f3 "$GL" | sort -u | wc -l | tr -d ' ')" "1"

dg_phase enforce; dgreset
mv "$DGA/scripts/lib/interaction-call.sh" "$DGA/scripts/lib/interaction-call.sh.off"
dgsweep
check    "DG3 library unloadable on a harness anchor merges nothing" "$(merged)" ""
contains "DG3 skip says the gate is unavailable" "$out" "interaction gate unavailable"
check    "DG3 no gate log" "$(glchecks)" ""
mv "$DGA/scripts/handover/chief-kit/go.sh" "$DGA/scripts/handover/chief-kit/go.sh.off"
dgreset; dgsweep
check    "DG3 library unloadable on a non-harness anchor is handled as on base" "$(merged)" "pr merge $PR --squash --match-head-commit $SHA"
check    "DG3 no receipt" "$(pvrecv)" "0"
mv "$DGA/scripts/handover/chief-kit/go.sh.off" "$DGA/scripts/handover/chief-kit/go.sh"
mv "$DGA/scripts/lib/interaction-call.sh.off" "$DGA/scripts/lib/interaction-call.sh"

dg_phase enforce; dgreset; export INTERACTION_CALL_TIMEOUT=2 IG_SLEEP=10; dgsweep; unset INTERACTION_CALL_TIMEOUT IG_SLEEP
check    "DG5 enforce slow helper merges nothing" "$(merged)" ""
contains "DG5 enforce skip names the timeout" "$out" "interaction gate: blocked-retry:gate-timeout"
dg_phase shadow; dgreset; export INTERACTION_CALL_TIMEOUT=2 IG_SLEEP=10; dgsweep; unset INTERACTION_CALL_TIMEOUT IG_SLEEP
check    "DG5 shadow slow helper merges" "$(merged)" "pr merge $PR --squash --match-head-commit $SHA"
contains "DG5 shadow prints the audit" "$out" "INTERACTION shadow reason=blocked-retry:gate-timeout"

dg_phase enforce; dgreset; export IG_MODE=garbage; dgsweep; unset IG_MODE
check    "DG6 abnormal helper output merges nothing" "$(merged)" ""
contains "DG6 abnormal helper output is named" "$out" "interaction gate: blocked-retry:gate-abnormal"
git -C "$DGA" remote remove origin
dgreset; dgsweep
check    "DG6 unreadable anchor origin merges nothing" "$(merged)" ""
contains "DG6 unreadable origin is target-unknown" "$out" "interaction gate: blocked-retry:target-unknown"
git -C "$DGA" remote add origin https://github.com/o/r.git

dg_phase shadow; dgreset; export IG_MODE=garbage; dgsweep; unset IG_MODE
check    "DG6 shadow: abnormal helper output still merges" "$(merged)" "pr merge $PR --squash --match-head-commit $SHA"
git -C "$DGA" remote remove origin
dgreset; dgsweep
check    "DG6 shadow: unreadable anchor origin still merges" "$(merged)" "pr merge $PR --squash --match-head-commit $SHA"
git -C "$DGA" remote add origin https://github.com/o/r.git

mkdir -p "$tmp/slowgit"
printf '#!/usr/bin/env bash\ncase " $* " in *" remote.origin.url "*) sleep 10 ;; esac\nexec "%s" "$@"\n' "$(command -v git)" > "$tmp/slowgit/git"
chmod +x "$tmp/slowgit/git"
dgreset; PATH="$tmp/slowgit:$PATH" dgsweep
check    "DG6 shadow: a preflight git read over its limit still merges" "$(merged)" "pr merge $PR --squash --match-head-commit $SHA"
contains "DG6 shadow: slow preflight audit" "$out" "INTERACTION shadow reason=blocked-retry:target-unknown"
dg_phase enforce; dgreset; PATH="$tmp/slowgit:$PATH" dgsweep
check    "DG6 enforce: a preflight git read over its limit merges nothing" "$(merged)" ""
contains "DG6 enforce: slow preflight reason" "$out" "interaction gate: blocked-retry:target-unknown"

dg_phase enforce
dgreset; STUB_MERGE_RC=0; printf 'OPEN %s main\n' "$SHA" > "$STUB_RS_FILE"; export STUB_MERGE_RC; dgsweep
contains "DG8 rc 0 still OPEN: the sweep still says merged" "$out" "#$PR merged at $SHA"
check    "DG8 rc 0 still OPEN: unconfirmed open" "$(glf outcome 10)/$(glf outcome 11)" "unconfirmed/open"
dgreset; STUB_MERGE_RC=1; export STUB_MERGE_RC; dgsweep
contains "DG8 rc 1 and MERGED: the sweep skips as on base" "$out" "GitHub refused the merge"
check    "DG8 rc 1 and MERGED: outcome merged" "$(glf outcome 10)" "merged"
dgreset; STUB_MERGE_RC=1 STUB_MERGE_OUT="HTTP 502"; printf 'OPEN %s main\n' "$SHA" > "$STUB_RS_FILE"; export STUB_MERGE_RC STUB_MERGE_OUT; dgsweep
check    "DG8 rc 1 HTTP 502 and OPEN: unconfirmed open" "$(glf outcome 10)/$(glf outcome 11)" "unconfirmed/open"
dgreset; STUB_MERGE_RC=1 STUB_MERGE_OUT="Required status check"; printf 'OPEN %s main\n' "$SHA" > "$STUB_RS_FILE"; export STUB_MERGE_RC STUB_MERGE_OUT; dgsweep
check    "DG8 rc 1 required check and OPEN: not-merged refused" "$(glf outcome 10)/$(glf outcome 11)" "not-merged/refused"
check    "DG8 rejected verdict" "$(glf outcome 18 | cut -d@ -f1)" "rejected"
dgreset; STUB_MERGE_RC=1 STUB_MERGE_OUT="HTTP 502"; printf 'OPEN %s main\nMERGED %s main\n' "$SHA" "$SHA" > "$STUB_RS_FILE"; export STUB_MERGE_RC STUB_MERGE_OUT; dgsweep
contains "DG8 HTTP 502 then MERGED: the sweep skips as on base" "$out" "GitHub refused the merge"
check    "DG8 HTTP 502 then MERGED: outcome merged" "$(glf outcome 10)" "merged"
case "$(glf outcome 18)" in uncertain@[0-9]*) ok=1 ;; *) ok=0 ;; esac
check    "DG8 verdict field is uncertain at an epoch" "$ok" "1"
dgreset; STUB_BASE=release; export STUB_BASE; STUB_PR_JSON="$(pr_json app/dependabot OPEN "$SHA" 1)"; dgsweep
check    "DG8 non-default base still merges" "$(merged)" "pr merge $PR --squash --match-head-commit $SHA"
check    "DG8 non-default base: only the skip line" "$(glchecks)/$(glf call 10)" "call/skip"
check    "DG8 non-default base: no receipt read" "$(pvrecv)" "0"
unset STUB_MERGE_RC STUB_MERGE_OUT STUB_BASE

echo "== DG9-DG13 the sweep's base check =="
export STUB_GATELOG="$GL" STUB_CHECKED="$tmp/checked" STUB_BASELOG="$tmp/baselog"
dg_base() {
    dg_phase "$1"; dgreset; rm -f "$STUB_CHECKED" "$STUB_BASELOG"
    export STUB_BASE="$2" STUB_BASE_NOW="$3" STUB_BASE_FLIP="$4"
    STUB_PR_JSON="$(pr_json app/dependabot OPEN "$SHA" 1)"; dgsweep
    unset STUB_BASE STUB_BASE_NOW STUB_BASE_FLIP
}
skipline() { grep -F 'skipped -' <<< "$out"; }
moved_line() { echo "dependabot-go sweep: #$PR skipped - the base changed from $1 to $2 during the merge checks; the next sweep tries again"; }
UNREAD_LINE="dependabot-go sweep: #$PR skipped - the base could not be read; the next sweep tries again"
outcome() { echo "$(glf outcome 10)/$(glf outcome 11)/$(glf outcome 18)"; }
before_merge() { awk '/^pr merge/ { print prev; exit } { prev = $0 }' "$STUB_GHLOG"; }
for ph in shadow enforce; do
    dg_base "$ph" release main call
    check    "DG9 $ph release->main after a skip: merges nothing" "$(merged)" ""
    check    "DG9 $ph release->main: the skip line" "$(skipline)" "$(moved_line release main)"
    check    "DG9 $ph release->main: no outcome line" "$(glchecks)" "call"
    dg_base "$ph" main release call
    check    "DG9 $ph main->release after a pass: merges nothing" "$(merged)" ""
    check    "DG9 $ph main->release: the skip line" "$(skipline)" "$(moved_line main release)"
    check    "DG9 $ph main->release: outcome refused, no verdict" "$(outcome)" "not-merged/interaction-refused/-"
    dg_base "$ph" main release check
    check    "DG10 $ph main->release between --check and the gate call: merges nothing" "$(merged)" ""
    dg_base "$ph" release main check
    check    "DG10 $ph release->main between --check and the gate call: merges nothing" "$(merged)" ""
done
dg_base shadow FAIL main check
check    "DG11 shadow first read fails: merges nothing" "$(merged)" ""
check    "DG11 shadow first read fails: the skip line" "$(skipline)" "$UNREAD_LINE"
for ph in shadow enforce; do
    dg_base "$ph" main FAIL call
    check    "DG11 $ph last read fails: merges nothing" "$(merged)" ""
    check    "DG11 $ph last read fails: the skip line" "$(skipline)" "$UNREAD_LINE"
done
for b in main release; do
    dg_base enforce "$b" "$b" call
    check    "DG12 unchanged base $b: merges as before" "$(merged)" "pr merge $PR --squash --match-head-commit $SHA"
    check    "DG12 unchanged base $b: a base read after the gate call is the last call before pr merge" \
        "$(before_merge | grep -c -- '--json baseRefName')/$(tail -n 1 "$STUB_BASELOG")" "1/after-call"
done
mv "$DGA/scripts/handover/chief-kit/go.sh" "$DGA/scripts/handover/chief-kit/go.sh.off"
dg_base enforce release main call
check    "DG13 non-harness anchor: merges although the base changed" "$(merged)" "pr merge $PR --squash --match-head-commit $SHA"
check    "DG13 non-harness anchor: no added base read" "$(grep -c . "$STUB_BASELOG")" "1"
mv "$DGA/scripts/handover/chief-kit/go.sh.off" "$DGA/scripts/handover/chief-kit/go.sh"
dg_phase enforce; dgreset; rm -f "$STUB_CHECKED" "$STUB_BASELOG"
export STUB_NWO=x/y STUB_BASE=release STUB_BASE_NOW=main STUB_BASE_FLIP=call
STUB_PR_JSON="$(pr_json app/dependabot OPEN "$SHA" 1)"; dgsweep
check    "DG13 another repository: merges although the base changed" "$(merged)" "pr merge $PR --squash --match-head-commit $SHA"
check    "DG13 another repository: no added base read" "$(grep -c . "$STUB_BASELOG")" "1"
unset STUB_NWO STUB_BASE STUB_BASE_NOW STUB_BASE_FLIP STUB_GATELOG STUB_CHECKED STUB_BASELOG

echo "== DG7 real helper =="
DG7="$tmp/dg7"; DG7_SEED="$DG7/seed"; DG7_ORIGIN="$DG7/origin.git"; DG7_A="$DG7/$DGDIR"
rg7() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -C "$DG7_SEED" "$@"; }
dg7_build() {
    local f
    rm -rf "$DG7"; mkdir -p "$DG7_SEED/scripts/ci" "$DG7_SEED/scripts/hooks" "$DG7_SEED/scripts/handover/chief-kit" "$DG7_SEED/scripts/lint"
    cp -R "$HERE/../lib" "$DG7_SEED/scripts/lib"; cp -R "$HERE" "$DG7_SEED/scripts/cr"
    cp "$HERE/../handover/critics.json" "$DG7_SEED/scripts/handover/"
    for f in ci/home-canary.sh ci/live-witness.sh ci/run-shell-tests.sh handover/suite-coverage.sh handover/chief-kit/current-base-interaction.sh; do
        mkdir -p "$DG7_SEED/scripts/$(dirname "$f")"; cp "$HERE/../$f" "$DG7_SEED/scripts/$f"
    done
    : > "$DG7_SEED/scripts/handover/chief-kit/go.sh"
    printf 'scripts/lint/test-scan.sh\t^scripts/cfg/.*\\.json$\n' > "$DG7_SEED/scripts/ci/tree-invariant-suites.txt"
    printf '# suite\treason\n' > "$DG7_SEED/scripts/ci/interaction-x3-exclusions.txt"
    printf '# suite\tseconds\n' > "$DG7_SEED/scripts/ci/suite-durations.tsv"
    printf '# suite\ttier\treason\n' > "$DG7_SEED/scripts/ci/suite-tiers.tsv"
    # shellcheck disable=SC2016
    printf '#!/usr/bin/env bash\nMAX=3\nROW a1\nROW a2\nn=$(grep -c "^ROW " "$0")\n[ "$n" -le "$MAX" ]\n' > "$DG7_SEED/scripts/hooks/test-inv.sh"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$DG7_SEED/scripts/lint/test-scan.sh"
    sed -i.bak 's/^INTERACTION_GATE=.*/INTERACTION_GATE=enforce/' "$DG7_SEED/scripts/lib/interaction-gate.sh"; rm -f "$DG7_SEED/scripts/lib/interaction-gate.sh.bak"
    git init -q -b main "$DG7_SEED"; rg7 add -A; rg7 commit -q -m base
    git init -q --bare -b main "$DG7_ORIGIN"; rg7 remote add origin "$DG7_ORIGIN"; rg7 push -q origin main
    git clone -q "$DG7_ORIGIN" "$DG7_A"
    git -C "$DG7_A" remote set-url origin https://github.com/acme/repo.git
    git config --global "url.$DG7_ORIGIN.insteadOf" https://github.com/acme/repo.git
    rg7 checkout -q -B pr1
    printf 'ROW h\n' >> "$DG7_SEED/scripts/hooks/test-inv.sh"; rg7 add -A; rg7 commit -q -m "pr 1"
    DG7_H=$(rg7 rev-parse HEAD); rg7 push -q -f origin HEAD:refs/pull/1/head
    rg7 checkout -q main
    printf 'ROW b\n' >> "$DG7_SEED/scripts/hooks/test-inv.sh"; rg7 add -A; rg7 commit -q -m "main moves"; rg7 push -q origin HEAD:main
    git -C "$DG7_A" fetch -q origin; git -C "$DG7_A" merge -q --ff-only origin/main 2>/dev/null
}
dg7_build
dgreset; STUB_NWO=acme/repo; export STUB_NWO
STUB_LIST="1 $DG7_H false"; STUB_PR_JSON="$(pr_json app/dependabot OPEN "$DG7_H" 1)"; export STUB_LIST STUB_PR_JSON
printf 'MERGED %s main\n' "$DG7_H" > "$STUB_RS_FILE"
DG7_SNAP="$(git -C "$DG7_A" for-each-ref | cksum)$(git -C "$DG7_A" count-objects -v | cksum)"
DGSCRIPT="$DG7_A/scripts/cr/dependabot-go.sh" dgsweep
check    "DG7 real helper: enforce skip is the gate's refusal" "$(merged)" ""
contains "DG7 real helper: skip names an interaction reason" "$out" "interaction gate: conflict"
DG7_SID="$(glf call 18 | cut -d/ -f1)"
SL="$HDIR/.locks/interaction/status.log"
check    "DG7 status log has a via=sweep line for this eval and sid" "$(awk -F'\t' -v e="$(glf call 4)" -v s="$DG7_SID" '$16 == "sweep" && $17 == e && $18 == s' "$SL" 2>/dev/null | grep -c .)" "1"
check    "DG7 anchor refs and objects unchanged" "$(git -C "$DG7_A" for-each-ref | cksum)$(git -C "$DG7_A" count-objects -v | cksum)" "$DG7_SNAP"
unset STUB_NWO STUB_LIST STUB_PR_JSON

TICK="$HERE/../handover/chief-kit/tick.sh"
# shellcheck disable=SC2016  # the literal tick.sh text, not an expansion
check    "6: tick.sh gates the sweep on DEPENDABOT_AUTOLAND=on" "$(grep -c '"${DEPENDABOT_AUTOLAND:-off}" = on' "$TICK")" "1"
check    "6: tick.sh launches dependabot-go.sh --sweep" "$(grep -c 'dependabot-go.sh" --sweep' "$TICK")" "1"
# shellcheck disable=SC2016  # the literal tick.sh text, not an expansion
check   "6: tick.sh keeps a failed sweep's output" "$(grep -c 'mv -f "$3" "$2.err"' "$TICK")" "1"
# shellcheck disable=SC2016  # the literal tick.sh text, not an expansion
check   "6: tick.sh shows err when the last sweep failed" "$(grep -c '\[ "$dbot_base.err" -nt "$dbot_base.log" \] && dbot_summary="$dbot_summary,err"' "$TICK")" "1"

echo "---"
if [ "$fails" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
else
    echo "$fails FAILED"
    exit 1
fi
