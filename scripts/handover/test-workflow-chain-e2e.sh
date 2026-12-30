#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# Promise: one scratch PR walks the real ship chain (commit, CR ledger row, signed judge verdict, ready-check.sh, go.sh, merge-on-green.sh) and merges only when every stage agrees, while each stop-gate refuses with its own exit code and merges nothing.
# selector: tree-scan
# shellcheck disable=SC2015,SC2016,SC2034  # A && B || C is intentional in check(); MOG_LIB_ONLY is read by the sourced harness; fixture scripts hold literal text
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$HERE/../.." && pwd)"
CK="$HERE/chief-kit"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR

if [ -z "${CHAIN_E2E_GITIFIED:-}" ] && ! [ "$(git -C "$REPO_ROOT" rev-parse --show-toplevel 2>/dev/null)" -ef "$REPO_ROOT" ]; then
    GITIFIED=$(mktemp -d -t chain-e2e-repo.XXXXXX) || exit 1
    cp -a "$REPO_ROOT/." "$GITIFIED/" || exit 1
    git -C "$GITIFIED" init -q --initial-branch=main || exit 1
    git -C "$GITIFIED" add -A >/dev/null 2>&1 || exit 1
    git -C "$GITIFIED" -c user.name=chain -c user.email=chain@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q -m "chore: exported tree" || exit 1
    CHAIN_E2E_GITIFIED=1 bash "$GITIFIED/scripts/handover/test-workflow-chain-e2e.sh"
    GITIFIED_RC=$?
    chmod -R u+rwX "$GITIFIED"
    rm -rf "$GITIFIED"
    exit "$GITIFIED_RC"
fi

MOG_LIB_ONLY=1
# shellcheck source=scripts/handover/test-merge-on-green.sh
. "$HERE/test-merge-on-green.sh"
export ARMAUTOMERGE=1 USER_SLUG=u
# shellcheck source=scripts/handover/chief-kit/testlib-ready-pass.sh
. "$CK/testlib-ready-pass.sh"

echo "== workflow chain e2e =="

ROWS=0
row_ok()   { ROWS=$((ROWS + 1)); echo "ok - $1"; }
row_fail() { ROWS=$((ROWS + 1)); FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
check()    { if [ "$2" = "$3" ]; then row_ok "$1"; else row_fail "$1: [$2] != [$3]"; fi; }
contains() { case "$2" in *"$3"*) row_ok "$1" ;; *) row_fail "$1: output does not contain [$3]" ;; esac; }
absent()   { case "$2" in *"$3"*) row_fail "$1: output contains [$3]" ;; *) row_ok "$1" ;; esac; }
refused()  { if [ "$2" = 5 ] || [ "$2" = 10 ]; then row_ok "$1"; else row_fail "$1: exit $2, expected 5 or 10"; fi; }
no_file()  { if [ ! -e "$2" ]; then row_ok "$1"; else row_fail "$1: $2 exists"; fi; }
no_merge() { if [ "$(grep -c '^pr merge ' "$LAST_GH_LOG")" -eq 0 ]; then row_ok "$1"; else row_fail "$1: a merge call was made"; fi; }
harness_row() { if [ "$FAIL" = "$1" ]; then row_ok "$2"; else row_fail "$2 (harness row above)"; fi; }

SC="$MOG_SUITE_TMP/chain"
mkdir -p "$SC" || exit 1
G=(git -c user.name=chain -c user.email=chain@example.invalid -c commit.gpgsign=false -c push.gpgSign=false -c core.hooksPath=/dev/null)

echo "-- scratch git: bare origin, clone, worktree on the PR branch"
"${G[@]}" init -q --bare --initial-branch=main "$SC/origin.git" || exit 1
"${G[@]}" clone -q "$SC/origin.git" "$SC/clone" 2>/dev/null || exit 1
"${G[@]}" -C "$SC/clone" checkout -q -b main 2>/dev/null
printf 'seed\n' > "$SC/clone/README.md"
"${G[@]}" -C "$SC/clone" add README.md
"${G[@]}" -C "$SC/clone" commit -q -m "chore: seed" || exit 1
"${G[@]}" -C "$SC/clone" push -q origin main || exit 1
"${G[@]}" -C "$SC/clone" fetch -q origin || exit 1
BRANCH="feat/acme-1-chain"
"${G[@]}" -C "$SC/clone" worktree add -q -b "$BRANCH" "$SC/wt" origin/main || exit 1
WT="$SC/wt"
mkdir -p "$WT/docs"
printf 'the change under test\n' > "$WT/docs/chain-fixture.md"
"${G[@]}" -C "$WT" add docs/chain-fixture.md
"${G[@]}" -C "$WT" commit -q -m "feat(x): [$KP-1] chain fixture" -m "Platforms tested: linux
Security reviewed: manual" || exit 1
SHA=$("${G[@]}" -C "$WT" rev-parse HEAD)
"${G[@]}" -C "$WT" push -q origin "$BRANCH" || exit 1
STALE=$("${G[@]}" -C "$SC/clone" rev-parse origin/main)
check "git: the branch tip on the bare origin is the commit under test" "$("${G[@]}" -C "$SC/origin.git" rev-parse "refs/heads/$BRANCH")" "$SHA"
check "git: the worktree sits on the feature branch" "$("${G[@]}" -C "$WT" rev-parse --abbrev-ref HEAD)" "$BRANCH"
contains "git: the commit subject carries the ticket id" "$("${G[@]}" -C "$WT" log -1 --format=%s)" "[$KP-1]"
contains "git: the commit body carries the trailers" "$("${G[@]}" -C "$WT" log -1 --format=%B)" "Security reviewed: manual"
READY_STUB_COMMITS=$("${G[@]}" -C "$WT" log -1 --format='%H%x00%s%x00%b%x00%P' | jq -Rsc 'split("\u0000") | [{oid: .[0], messageHeadline: .[1], messageBody: (.[2] | rtrimstr("\n")), parents: {totalCount: (.[3] | rtrimstr("\n") | split(" ") | length)}}]')
"${G[@]}" -C "$WT" commit -q --allow-empty -m "feat(x): [$KP-1] a later commit" -m "Platforms tested: linux
Security reviewed: manual" || exit 1
NEWSHA=$("${G[@]}" -C "$WT" rev-parse HEAD)
"${G[@]}" -C "$WT" reset -q --hard "$SHA"

"${G[@]}" clone -q --shared "$REPO_ROOT" "$SC/anchor" 2>/dev/null || exit 1
export READY_CHECK_ANCHOR="$SC/anchor"
mkdir -p "$SC/jira-bin"
printf '#!/usr/bin/env bash\ncase "$1" in links) exit 0 ;; *) exit 1 ;; esac\n' > "$SC/jira-bin/jira-nolinks"
chmod +x "$SC/jira-bin/jira-nolinks"
export CHAIN_PLAN_JIRA_CMD="$SC/jira-bin/jira-nolinks"
mkdir -p "$SC/base"
cat > "$SC/base/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    *"--json headRefOid,state,title"*) jq -nc --arg h "$READY_STUB_HEAD" --arg t "$READY_STUB_TITLE" '{headRefOid:$h,state:"OPEN",title:$t}' ;;
    "repo view"*nameWithOwner*) printf 'owner/repo' ;;
    *) echo "chain base gh: unanswered: $*" >&2; exit 91 ;;
esac
STUB
chmod +x "$SC/base/gh"
export PATH="$SC/base:$PATH"
ready_pass_bin "$SC/bin"
cat > "$SC/jira-bin/jira-get" <<'STUB'
#!/usr/bin/env bash
[ "$1" = get ] && [ "$2" = "$OWN_KEY" ] || exit 1
case " $* " in *" --json "*) printf '{"key":"%s","fields":{"status":{"name":"To Do"},"labels":[]}}\n' "$2" ;; *) printf '%s\tTask\tTo Do\tt\n' "$2" ;; esac
STUB
chmod +x "$SC/jira-bin/jira-get"
export OWN_KEY="$KP-1" READY_PASS_JIRA_NEXT="$SC/jira-bin/jira-get"
unset READY_STUB_MSS
export READY_STUB_HEAD="$SHA" READY_STUB_NWO=owner/repo READY_STUB_BRANCH="$BRANCH" READY_STUB_GQL_BRANCH="$BRANCH"
export READY_STUB_COMMITS
export READY_STUB_TITLE="feat(x): [$KP-1] chain fixture"
export HIMMEL_REPO="$WT"
export HANDOVER_DIR="$SC/root"
mkdir -p "$HANDOVER_DIR"
export HOME="$SC/home"
mkdir -p "$HOME/.config/himmel"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$HOME/.config/himmel/go-hmac.key"
CHAIN_GH="$SC/bin"
LEDGER="$("${G[@]}" -C "$WT" rev-parse --path-format=absolute --git-common-dir)/cr-critic-scores.jsonl"
GO_FILE="$HANDOVER_DIR/.locks/go/77.$SHA"
GO_FILE_NEW="$HANDOVER_DIR/.locks/go/77.$NEWSHA"

rc_run() {
    local p="$1" out rc=0
    shift
    out=$("$@" 2>&1) || rc=$?
    printf -v "${p}_OUT" '%s' "$out"
    printf -v "${p}_RC" '%s' "$rc"
}
ready() { (cd "$WT" && PATH="$CHAIN_GH:$PATH" bash "$CK/ready-check.sh" --contract yes "$1" "$2"); }
go()    { (cd "$WT" && PATH="$CHAIN_GH:$PATH" bash "$CK/go.sh" --no-deliver --contract yes "$@"); }
JOBS=()
bg() {
    local n="$1"
    shift
    (
        out=$(GH_PR_SNAPSHOT_CACHE_DIR="$SC/snap.$n" "$@" 2>&1)
        rc=$?
        printf '%s' "$out" > "$SC/job.$n.out"
        printf '%s' "$rc" > "$SC/job.$n.rc"
    ) &
    JOBS+=("$n")
}
collect() {
    local n
    wait
    for n in "${JOBS[@]}"; do
        printf -v "${n}_OUT" '%s' "$(cat "$SC/job.$n.out" 2>/dev/null)"
        printf -v "${n}_RC" '%s' "$(cat "$SC/job.$n.rc" 2>/dev/null)"
    done
    JOBS=()
}

. "$REPO_ROOT/scripts/lib/himmel-tmp.sh"
EVD_ROOT=$(himmel_judge_scratch_root) || { echo "FAIL: no judge scratch root" >&2; exit 1; }
[ -d "$EVD_ROOT" ] || { mkdir -p "$EVD_ROOT" && chmod 700 "$EVD_ROOT"; } || { echo "FAIL: cannot create $EVD_ROOT" >&2; exit 1; }
EVD=$(mktemp -d "$EVD_ROOT/chain-e2e.XXXXXX") || exit 1
trap 'rm -rf "$EVD"; chmod -R u+rwX "$MOG_SUITE_TMP"; rm -rf "$MOG_SUITE_TMP"' EXIT
printf 'class: option-parsing\n\nThe scratch diff touches a trust path and no judge has cleared it.\n' > "$EVD/no-go.md"
printf 'The scratch PR touches only a fixture; every check named in the brief holds at this head.\n' > "$EVD/go.md"
wv() {
    env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_JUDGE -u HIMMEL_CONSOLE_RELAY -u HIMMEL_CONSOLE_JUDGE_NOVERDICT \
        PATH="$CHAIN_GH:$PATH" HIMMEL_VERDICT_MODEL="${4:-claude-opus-5-5}" HIMMEL_VERDICT_EFFORT=high \
        CLAUDE_CODE_SESSION_ID=chain-e2e HIMMEL_CEILINGS_LEDGER="$SC/no-ceilings.tsv" \
        bash "$CK/write-verdict.sh" "$1" "$2" "$SHA" --pr 77 --evidence-file "$3"
}

echo "-- review round: ledger-append.sh records a critic that answered at the head [${SECONDS}s]"
[ ! -s "$LEDGER" ] && row_ok "review: the ledger holds no row before the round" || row_fail "review: the ledger holds a row"
rc_run LA env CR_LEDGER="$LEDGER" bash "$REPO_ROOT/scripts/cr/ledger-append.sh" avail --branch "$BRANCH" --head "$SHA" --model codex --status ok
check "review: ledger-append.sh writes the avail row" "$LA_RC" "0"
check "review: the row binds the head, the model and status ok" "$(jq -r 'select(.kind=="avail") | "\(.head) \(.model) \(.status)"' "$LEDGER" 2>/dev/null)" "$SHA codex ok"
check "review: the later head has no row" "$(jq -r --arg h "$NEWSHA" 'select(.head==$h) | .head' "$LEDGER" 2>/dev/null)" ""

rc_run V_NOGO wv chain-nogo NO-GO "$EVD/no-go.md"
check "judge: write-verdict.sh writes a NO-GO" "$V_NOGO_RC" "0"

echo "-- independent refusals and the ready-check pass run side by side [${SECONDS}s]"
SELF_BODY=$'## Ticket coverage\n- ask: deferred -> '"$KP"$'-1\n\nRED then GREEN: the new row failed before the change\n'
TRUST_PATH=scripts/lib/env-alias.sh
READY_STUB_HEAD="$SHA" bg H_RC ready 77 "$SHA"
READY_STUB_HEAD="$NEWSHA" bg A_GO go 77 "$NEWSHA"
READY_STUB_BODY="$SELF_BODY" bg D_GO go 77 "$SHA"
READY_STUB_MSS=DIRTY bg F_GO go 77 "$SHA"
READY_STUB_TRUST_FILE="$TRUST_PATH" bg B_PLAIN go 77 "$SHA"
READY_STUB_TRUST_FILE="$TRUST_PATH" bg B_NONE go --trust-reviewed chain-judge 77 "$SHA"
READY_STUB_TRUST_FILE="$TRUST_PATH" bg B_NOGO go --trust-reviewed chain-nogo 77 "$SHA"
cp -R "$HIMMEL_JIRA_MIRROR" "$SC/mirror-journey"
printf 'E2E: browser nosuch\n' >> "$SC/mirror-journey/$KP-1.md"
HIMMEL_JIRA_MIRROR="$SC/mirror-journey" READY_STUB_HEAD="$SHA" bg J_RC ready 77 "$SHA"
twice() { (cd "$WT" && PATH="$CHAIN_GH:$PATH" bash "$CK/ready-check.sh" --target "$WT" --target "$WT" 77 "$SHA"); }
bg T_RC twice

remainder() { printf '%s' "$1" | python3 -I "$REPO_ROOT/scripts/lib/pr_remainder.py" "$KP-1" | cut -f1; }
check "d: pr_remainder.py reads a self-deferral as remaining work" "$(remainder "$SELF_BODY")" "remaining"
check "d: pr_remainder.py reads a hand-off to another ticket as handed-off" "$(remainder $'## Ticket coverage\n- ask: deferred -> '"$KP"$'-2\n')" "handed-off"
check "d: pr_remainder.py reads a complete body as none" "$(remainder $'## Ticket coverage\n- ask: done\n')" "none"
printf 'feat(x): [%s-1] chain fixture\n' "$KP" > "$SC/title.txt"
printf 'feat(x) chain fixture with no ticket id\n' > "$SC/title-bad.txt"
printf '## Ticket coverage\n- ask: done\n' > "$SC/body-bad.md"
pbl() { (cd "$WT" && bash "$REPO_ROOT/scripts/ci/check-pr-body-local.sh" "$1" "$2"); }
rc_run D_PB pbl "$SC/title.txt" "$SC/body-bad.md"
check "d: check-pr-body-local.sh refuses a body with no user summary (exit 1)" "$D_PB_RC" "1"
rc_run D_PT pbl "$SC/title-bad.txt" "$SC/body-bad.md"
check "d: check-pr-body-local.sh refuses a title with no ticket id (exit 1)" "$D_PT_RC" "1"
collect

echo "-- stop-gate a: the head has no CR review row [${SECONDS}s]"
check "a: go.sh refuses on the failed ready-check (exit 4)" "$A_GO_RC" "4"
contains "a: ready-check.sh printed READY-CHECK FAIL" "$A_GO_OUT" "READY-CHECK FAIL"
contains "a: the refusal is the CR ledger check" "$A_GO_OUT" "[FAIL] 4."
no_file "a: no GO file was written" "$GO_FILE_NEW"

echo "-- happy path: ready-check.sh"
check "happy: ready-check.sh PASSes (exit 0)" "$H_RC_RC" "0"
[ "$H_RC_RC" = 0 ] || printf '%s\n' "$H_RC_OUT" | cut -c1-300
contains "happy: ready-check.sh prints READY-CHECK PASS" "$H_RC_OUT" "READY-CHECK PASS"
absent "happy: no check printed FAIL" "$H_RC_OUT" "FAIL"

echo "-- stop-gate d: self-deferral [${SECONDS}s]"
check "d: go.sh refuses on the failed ready-check (exit 4)" "$D_GO_RC" "4"
contains "d: ready-check.sh printed READY-CHECK FAIL for the self-deferral body" "$D_GO_OUT" "READY-CHECK FAIL"
contains "d: the refusal names the ticket coverage check" "$D_GO_OUT" "[FAIL] 7."
contains "d: the refusal is the self-deferral" "$D_GO_OUT" "is the PR's own ticket"
check "d: exactly one check failed" "$(grep -c '^\[FAIL\] ' <<< "$D_GO_OUT")" "1"

echo "-- stop-gate f: the merge state is not clean"
check "f: go.sh refuses a head that is not clean (exit 4)" "$F_GO_RC" "4"
contains "f: the refusal is the merge-state check" "$F_GO_OUT" "[FAIL] 1."
contains "f: the refusal names the merge state" "$F_GO_OUT" "mergeStateStatus=DIRTY"
check "f: exactly one check failed" "$(grep -c '^\[FAIL\] ' <<< "$F_GO_OUT")" "1"

echo "-- stop-gate b: the judge verdict [${SECONDS}s]"
check "b: a plain GO on a trust-path PR is refused (exit 8)" "$B_PLAIN_RC" "8"
[ "$B_PLAIN_RC" = 8 ] || printf '%s\n' "$B_PLAIN_OUT" | grep -E 'FAIL|refus' | cut -c1-300
check "b: --trust-reviewed with no verdict file is refused (exit 5)" "$B_NONE_RC" "5"
refused "b: a NO-GO verdict does not satisfy --trust-reviewed" "$B_NOGO_RC"

no_file "no refusal wrote a GO file for the certified head" "$GO_FILE"
check "d: ready-check.sh fails a proof that names an unregistered browser journey" "$J_RC_RC" "1"
contains "d: the refusal names the journey check" "$J_RC_OUT" "[FAIL] 25e."
contains "d: the refusal names the unregistered journey" "$J_RC_OUT" "unknown browser journey nosuch"
check "target: ready-check.sh refuses --target given twice (exit 2)" "$T_RC_RC" "2"
contains "target: the refusal says why" "$T_RC_OUT" "--target is given once"
find "$HANDOVER_DIR/u" -type d -name chain-nogo -exec rm -rf {} +

echo "-- a first judge below the strong class [${SECONDS}s]"
rc_run V_SON wv chain-sonnet GO "$EVD/go.md" claude-sonnet-5-5
check "b: the first judge wrote a signed verdict" "$V_SON_RC" "0"
READY_STUB_TRUST_FILE="$TRUST_PATH" rc_run S_GO go --trust-reviewed chain-sonnet 77 "$SHA"
check "b: go.sh refuses a first judge below the strong class (exit 10)" "$S_GO_RC" "10"
[ "$S_GO_RC" = 10 ] || printf '%s\n' "$V_SON_OUT" "$S_GO_OUT" | grep -E 'FAIL|refus|go:' | cut -c1-300
find "$HANDOVER_DIR/u" -type d -name chain-sonnet -exec rm -rf {} +
no_file "b: refusing the first judge leaves no GO file" "$GO_FILE"

echo "-- codex out of quota: the same-model floor under the operator's policy [${SECONDS}s]"
mkdir -p "$HOME/.himmel" "${LEDGER%/*}/cr-floor"
printf '{"policy":{"CR_FLOOR_FALLBACK":"claude-only"}}\n' > "$HOME/.himmel/config.json"
floor_row() { CR_LEDGER="$LEDGER" bash "$REPO_ROOT/scripts/cr/ledger-append.sh" avail --branch "$BRANCH" --head "$NEWSHA" "$@" >/dev/null; }
floor_row --model claude-floor --status ok
floor_row --model codex --status unavailable --reason quota-long
printf '{"schema":2,"head":"%s","base":"%s","diff_hash":"%s","session_id":"s1","dispatch_id":"d1","findings":[]}\n' "$NEWSHA" "$STALE" "$("${G[@]}" -C "$WT" -c core.abbrev=10 diff --no-color --no-ext-diff "$STALE...$NEWSHA" | git hash-object --stdin)" > "$SC/floor.json"
printf '{"id":"d1","status":"completed","outcome":{"is_error":false,"session_id":"s1"}}\n' > "$SC/floor-reg.json"
export CR_FLOOR_KEY_DIR="$SC/floor-key"
node "$REPO_ROOT/scripts/cr/claude-floor.mjs" init-key >/dev/null
(cd "$WT" && node "$REPO_ROOT/scripts/cr/claude-floor.mjs" sign "$SC/floor.json" "$SC/floor-reg.json") > "${LEDGER%/*}/cr-floor/$NEWSHA.json"
HIMMEL_POLICY_FOLLOWS_HOME=1 READY_STUB_HEAD="$NEWSHA" rc_run F_RC ready 77 "$NEWSHA"
check "floor: ready-check.sh accepts the same-model floor under the operator's claude-only policy" "$F_RC_RC" "0"
[ "$F_RC_RC" = 0 ] || printf '%s\n' "$F_RC_OUT" | grep -E 'FAIL| 4\.' | cut -c1-300
rm -f "$HOME/.himmel/config.json"

echo "-- the merge guard without jq [${SECONDS}s]"
mkdir -p "$SC/nojq"
for t in node bash sh sed tr grep cat dirname basename readlink uname env date id mkdir mktemp rm head sleep git awk; do ln -s "$(type -P "$t")" "$SC/nojq/$t"; done
MERGE_HOOKS=$(jq -c '[.hooks.PreToolUse[].hooks[].command | select(contains("block-unresolved-cr-merge.sh") and (contains("--chain") | not))]' "$REPO_ROOT/marketplace/plugins/himmel-ops/hooks/hooks.json")
check "e: one hook command starts the merge guard alone" "$(jq length <<< "$MERGE_HOOKS")" "1"
MERGE_HOOK=$(jq -r 'if length == 1 then .[0] else "exit 99" end' <<< "$MERGE_HOOKS")
nojq() { printf '{"tool_name":"Bash","tool_input":{"command":"%s"},"cwd":"%s"}' "$1" "$WT" | env -u CI_MERGE_GATE_OK -u CR_MERGE_GATE_OK PATH="$SC/nojq" RUN_NODE_EXTRA_PATH_DIRS= HIMMEL_REPO="$REPO_ROOT" CLAUDE_PROJECT_DIR="$REPO_ROOT" CLAUDE_PLUGIN_ROOT="$REPO_ROOT/marketplace/plugins/himmel-ops" /bin/sh -c "$MERGE_HOOK"; }
rc_run NJ_M nojq "gh pr merge 77 --squash"
rc_run NJ_G nojq "git status"
check "e: the merge guard refuses a merge when jq is missing" "$NJ_M_RC" "2"
NJ_NAMED=$NJ_M_OUT
if env PATH="$SC/nojq" /bin/sh -c 'command -p sh -c "command -v jq"' >/dev/null 2>&1; then
    nojq_script() { printf '{"tool_name":"Bash","tool_input":{"command":"gh pr merge 77 --squash"},"cwd":"%s"}' "$WT" | env -u CI_MERGE_GATE_OK -u CR_MERGE_GATE_OK PATH="$SC/nojq" "$SC/nojq/bash" "$REPO_ROOT/scripts/hooks/block-unresolved-cr-merge.sh"; }
    rc_run NJ_S nojq_script
    check "e: the guard script itself refuses a merge without jq" "$NJ_S_RC" "2"
    contains "e: the wired refusal is the merge guard's own" "$NJ_M_OUT" "block-unresolved-cr-merge: "
    NJ_NAMED=$NJ_S_OUT
fi
contains "e: the refusal names jq" "$NJ_NAMED" "block-unresolved-cr-merge: jq is not on PATH"
check "e: the merge guard still lets git status through without jq" "$NJ_G_RC" "0"

echo "-- judge verdict: write-verdict.sh signs a GO [${SECONDS}s]"
rc_run V_GO wv chain-judge GO "$EVD/go.md"
check "judge: write-verdict.sh writes the signed GO" "$V_GO_RC" "0"
VFILE=$(find "$HANDOVER_DIR/u" -path '*verdicts/chain-judge/judge.md' 2>/dev/null | head -1)
contains "judge: the record rules GO on the exact head" "$(cat "$VFILE" 2>/dev/null)" "**GO** for head \`$SHA\`"
check "judge: the record carries one 64-hex mac line" "$(grep -cE '^mac: [0-9a-f]{64}$' "$VFILE" 2>/dev/null)" "1"
contains "judge: the record names the PR" "$(cat "$VFILE" 2>/dev/null)" "pr: 77"
verdict_rc() {
    (
        unset HIMMEL_CONSOLE_LEG
        . "$REPO_ROOT/scripts/lib/handover-path.sh" || exit 9
        . "$REPO_ROOT/scripts/lib/go-gate.sh" || exit 9
        r=$(go_resolve_root "$REPO_ROOT") || exit 8
        go_trust_verdict "$r" chain-judge "$SHA" "$REPO_ROOT" 77 "" "$WT" >/dev/null 2>&1
    )
}
if verdict_rc; then V_SEEN=accepted; else V_SEEN=refused; fi
check "judge: go-gate accepts the signed record for the head" "$V_SEEN" "accepted"
cp "$VFILE" "$SC/verdict.keep"
sed 's/chain-e2e/chain-forged/' "$SC/verdict.keep" > "$VFILE"
if verdict_rc; then V_SEEN=accepted; else V_SEEN=refused; fi
check "b: go-gate refuses a record edited after signing" "$V_SEEN" "refused"
READY_STUB_TRUST_FILE="$TRUST_PATH" rc_run T_GO go --trust-reviewed chain-judge 77 "$SHA"
refused "b: go.sh refuses --trust-reviewed over the edited record" "$T_GO_RC"
no_file "b: the edited record wrote no GO file" "$GO_FILE"
cp "$SC/verdict.keep" "$VFILE"

echo "-- the stale-head refusal, then the GO [${SECONDS}s]"
READY_STUB_TRUST_FILE="$TRUST_PATH" READY_STUB_HEAD="$NEWSHA" bg C_GO go --trust-reviewed chain-judge 77 "$SHA"
collect
no_file "c: the stale-head refusal wrote no GO file for the certified head" "$GO_FILE"
READY_STUB_TRUST_FILE="$TRUST_PATH" bg H_GO go --trust-reviewed chain-judge 77 "$SHA"
collect

echo "-- stop-gate c: the PR head moved after the verdict"
check "c: go.sh refuses a head that is no longer the PR head (exit 4)" "$C_GO_RC" "4"
contains "c: the refusal is the head check" "$C_GO_OUT" "[FAIL] 1."
[ "$C_GO_RC" = 4 ] || printf '%s\n' "$C_GO_OUT" | cut -c1-300

echo "-- happy path: go.sh"
check "happy: go.sh --trust-reviewed writes the GO (exit 0)" "$H_GO_RC" "0"
[ "$H_GO_RC" = 0 ] || printf '%s\n' "$H_GO_OUT" | head -12 | cut -c1-300
check "happy: go.sh prints the GO path last" "${H_GO_OUT##*$'\n'}" "$GO_FILE"
contains "happy: the GO file binds the head" "$(cat "$GO_FILE" 2>/dev/null)" "head=$SHA"
contains "happy: the GO file names the judge" "$(cat "$GO_FILE" 2>/dev/null)" "trust-reviewed=chain-judge"
check "happy: the GO file carries one 64-hex mac" "$(grep -cE '^mac=[0-9a-f]{64}$' "$GO_FILE" 2>/dev/null)" "1"

echo "-- merge stage: merge-on-green.sh over go.sh's GO [${SECONDS}s]"
worker_merge() {
    local exp="$1" name="$2" stub="$3"
    shift 3
    # shellcheck disable=SC2031  # HANDOVER_DIR is exported once at top level; the subshell hits are in the sourced harness
    MOG_ANCHOR_GIT=1 MOG_WRAP=_as_claude HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$HANDOVER_DIR" STUB_SHA="$stub" run_mog "$exp" "$name" "$@"
}
F0=$FAIL
worker_merge 17 "c: the PR head moved past the GO" "$STALE" -- --go "$GO_FILE"
harness_row "$F0" "c: merge-on-green.sh refuses a GO for another head (exit 17)"
no_merge "c: the stale head made no merge call"
contains "c: the refusal is audited as a missing GO for that head" "$(cat "$LAST_AUDIT" 2>/dev/null)" "REFUSED reason=policy-refused phase=chief-go repo=" # read-sink-ok: the suite's own scratch audit log
# shellcheck disable=SC2031  # same export as above
contains "c: the refusal names the GO path of the moved head" "$LAST_ERR" "has no chief GO ($HANDOVER_DIR/.locks/go/77.$STALE)"
F0=$FAIL
worker_merge 17 "e: a worker without --go" "$SHA"
harness_row "$F0" "e: merge-on-green.sh refuses a worker with no --go (exit 17)"
no_merge "e: the worker without --go made no merge call"
contains "e: the refusal is audited as a missing --go flag" "$(cat "$LAST_AUDIT" 2>/dev/null)" "phase=chief-go-flag" # read-sink-ok: the suite's own scratch audit log
F0=$FAIL
MOG_ANCHOR_SETUP=mog_judge_setup MOG_JUDGE_RECORD="$VFILE" worker_merge 0 "happy: a worker holding the GO for the certified head" "$SHA" -- --go "$GO_FILE"
harness_row "$F0" "happy: merge-on-green.sh merges over go.sh's GO (exit 0)"
contains "happy: the merge call pins the certified head" "$(grep -E '^pr merge' "$LAST_GH_LOG")" "--match-head-commit $SHA"
contains "happy: the merge is a squash" "$(grep -E '^pr merge' "$LAST_GH_LOG")" "--squash"
contains "happy: MERGED is audited" "$(cat "$LAST_AUDIT" 2>/dev/null)" "MERGED repo=" # read-sink-ok: the suite's own scratch audit log
contains "happy: the verified GO evidence is printed" "$LAST_ERR" "GO evidence: file=$GO_FILE pr=77 head=$SHA"

echo
echo "workflow chain e2e: $ROWS rows, $FAIL failed"
[ "$FAIL" -eq 0 ] || exit 1
echo "== workflow chain e2e passed =="
