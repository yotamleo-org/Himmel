#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2034,SC2153,SC2154
KP=HIMMEL
set -uo pipefail
# shellcheck source=tests/testlib-ready-check.sh
. "$(cd "$(dirname "$0")" && pwd)/tests/testlib-ready-check.sh"

own="$tmp/own-checkout"
mkdir -p "$own/scripts/handover/chief-kit" "$own/scripts/lib"
cp "$SCRIPT" "$own/scripts/handover/chief-kit/ready-check.sh"
cp "$REPO_ROOT/scripts/lib/load-dotenv.sh" "$own/scripts/lib/load-dotenv.sh"
cp "$REPO_ROOT/scripts/lib/gh-pr-snapshot.sh" "$own/scripts/lib/gh-pr-snapshot.sh"
cp "$REPO_ROOT/scripts/lib/open-review-threads.sh" "$own/scripts/lib/open-review-threads.sh"
cp "$REPO_ROOT/scripts/lib/pr_user_summary.py" "$own/scripts/lib/"
cp "$REPO_ROOT/scripts/lib/go-gate.sh" "$own/scripts/lib/go-gate.sh"
cp "$REPO_ROOT/scripts/lib/model-family.cjs" "$own/scripts/lib/model-family.cjs"
mkdir -p "$own/scripts/ci"
cp "$REPO_ROOT/scripts/lib/ticket-id-internal.sh" "$own/scripts/lib/ticket-id-internal.sh"
cp "$REPO_ROOT/scripts/lib/outside-contributors.sh" "$own/scripts/lib/outside-contributors.sh"
cp "$REPO_ROOT/scripts/ci/ticket-id-internal-authors.txt" "$own/scripts/ci/ticket-id-internal-authors.txt"
mkdir -p "$own/scripts/cr"
cp "$REPO_ROOT/scripts/cr/clear-review-marker.sh" "$REPO_ROOT/scripts/cr/anchor-handoff.sh" "$REPO_ROOT/scripts/cr/ledger-amend-auth.js" "$REPO_ROOT/scripts/cr/review-round.sh" "$own/scripts/cr/"
cp "$REPO_ROOT/scripts/cr/claude-floor.mjs" "$own/scripts/cr/"
cp "$REPO_ROOT/scripts/lib/station-id.cjs" "$REPO_ROOT/scripts/lib/policy-home.cjs" "$own/scripts/lib/"
cp "$REPO_ROOT/scripts/lib/chokepoint-seam-guard.sh" "$own/scripts/lib/chokepoint-seam-guard.sh"
cp "$REPO_ROOT/scripts/lib/git-clean.sh" "$REPO_ROOT/scripts/lib/gate-repo-resolver.sh" "$own/scripts/lib/"
cp "$REPO_ROOT/scripts/lib/attest-trailers.sh" "$own/scripts/lib/attest-trailers.sh"
cp "$REPO_ROOT/scripts/chokepoints.json" "$own/scripts/chokepoints.json"
printf 'JIRA_PROJECT_KEY=HIMMEL\n' > "$own/.env"

reset_stubs
STUB_COMMITS="$GREEN_COMMITS"
rc=0
out="$(cd "$REPO" && env -u TICKET_ID_PATTERN -u JIRA_PROJECT_KEY \
    HIMMEL_REPO="$REPO" STUB_NWO="$NWO" STUB_HEAD="$SHA" STUB_MSS=CLEAN \
    STUB_ROLLUP="$GREEN_ROLLUP" STUB_UNRESOLVED=0 \
    STUB_COMMITS="$STUB_COMMITS" STUB_FILES="$GREEN_FILES" \
    STUB_SUMMARY="$DEFAULT_SUMMARY" STUB_BODY="$GREEN_BODY" STUB_RED="$GREEN_RED" STUB_PR_BRANCH=feat/"$kpl"-100-thing JIRA_CMD="$tmp/bin/jira-stub" STUB_JIRA_DB="$JIRA_DB" \
    STUB_TRUST_LIST_FILE="$TRUST_LIST_FILE" \
    PATH="$PATH" GH_LOG="$GH_LOG" READY_CHECK_ANCHOR="$TP_ANCHOR" \
    bash "$own/scripts/handover/chief-kit/ready-check.sh" --observe "$PR" "$SHA")" || rc=$?
OWN_C25="[FAIL] 25. evidence: unread (no ticket-status.sh or jira-project.sh at $own/scripts/lib)"
OWN_C25E="[FAIL] 25e. unread keys"
OWN_C23="[FAIL] 23. core: unread (no ticket-status.sh at $own/scripts/lib)
$OWN_C25
$OWN_C25E"
check "own-checkout .env: only checks 23 and 25 fail" "$(printf '%s\n' "$out" | grep '^\[FAIL\]')" "$OWN_C23"

own_nohelper="$tmp/own-checkout-nohelper"
cp -R "$own" "$own_nohelper"
rm -f "$own_nohelper/scripts/lib/attest-trailers.sh"
rc=0
out="$(cd "$REPO" && env -u TICKET_ID_PATTERN -u JIRA_PROJECT_KEY \
    HIMMEL_REPO="$REPO" STUB_NWO="$NWO" STUB_HEAD="$SHA" STUB_MSS=CLEAN \
    STUB_ROLLUP="$GREEN_ROLLUP" STUB_UNRESOLVED=0 \
    STUB_COMMITS="$STUB_COMMITS" STUB_FILES="$GREEN_FILES" \
    STUB_SUMMARY="$DEFAULT_SUMMARY" STUB_BODY="$GREEN_BODY" STUB_RED="$GREEN_RED" STUB_PR_BRANCH=feat/"$kpl"-100-thing JIRA_CMD="$tmp/bin/jira-stub" STUB_JIRA_DB="$JIRA_DB" \
    STUB_TRUST_LIST_FILE="$TRUST_LIST_FILE" \
    PATH="$PATH" GH_LOG="$GH_LOG" READY_CHECK_ANCHOR="$TP_ANCHOR" \
    bash "$own_nohelper/scripts/handover/chief-kit/ready-check.sh" --observe "$PR" "$SHA")" || rc=$?
contains "helper missing: check 13 fails closed" "$out" "[FAIL] 13. cannot classify the PR files"

PLUG=marketplace/plugins/demo
ORIGIN="$tmp/origin.git"
WORK="$tmp/work"
CLONE="$tmp/clone"
git init -q --bare "$ORIGIN"
git init -q -b main "$WORK"
git -C "$WORK" config user.email t@example.com
git -C "$WORK" config user.name tester
git -C "$WORK" remote add origin "$ORIGIN"
write_plugin() {
    local w="${RB_WORK:-$WORK}"
    mkdir -p "$w/$PLUG/.claude-plugin"
    printf '{"name":"demo","version":"%s"}\n' "$1" > "$w/$PLUG/.claude-plugin/plugin.json"
    printf '%s\n' "$2" > "$w/$PLUG/body.txt"
    git -C "$w" add -A
    git -C "$w" commit -q -m "$3"
}
printf '1.0.0\n' > "$WORK/VERSION"
mkdir -p "$WORK/marketplace/.claude-plugin"
printf '{"plugins":[{"name":"demo","source":"./plugins/demo"}]}\n' > "$WORK/marketplace/.claude-plugin/marketplace.json"
write_plugin 0.4.70 base "chore: base"
git -C "$WORK" push -q origin main
BASE_OID=$(git -C "$WORK" rev-parse HEAD)
git clone -q "$ORIGIN" "$CLONE"
pr_head() {
    local w="${RB_WORK:-$WORK}"
    git -C "$w" checkout -q -B pr "${RB_BASE:-$BASE_OID}"
    [ -z "${3:-}" ] || printf '1.1.0\n' > "$w/VERSION"
    write_plugin "$1" "$2" "fix: pr"
    git -C "$w" rev-parse HEAD
}
PR_SAME=$(pr_head 0.4.71 from-pr)
PR_UNBUMPED=$(pr_head 0.4.70 from-pr)
PR_REL_SAME=$(pr_head 0.4.71 from-pr release)
PR_REL_AHEAD=$(pr_head 0.4.72 from-pr release)
PR_PRE=$(pr_head 0.4.71-alpha from-pr release)
PR_NEW_BUMP=$(pr_head 0.4.72 from-pr)
git -C "$WORK" checkout -q -B pr "$BASE_OID"
write_plugin 0.4.72 base "chore: pr bumps only the manifest"
PR_BUMP_ONLY=$(git -C "$WORK" rev-parse HEAD)
git -C "$WORK" checkout -q -B pr "$BASE_OID"
git -C "$WORK" rm -rq "$PLUG"
git -C "$WORK" commit -q -m "fix: pr removes the plugin, still listed"
PR_DEL_LISTED=$(git -C "$WORK" rev-parse HEAD)
printf '{"plugins":[]}\n' > "$WORK/marketplace/.claude-plugin/marketplace.json"
git -C "$WORK" add -A
git -C "$WORK" commit -q -m "fix: pr removes the plugin"
PR_DEL=$(git -C "$WORK" rev-parse HEAD)
git -C "$WORK" checkout -q -B pr "$BASE_OID"
mkdir -p "$WORK/docs"
git -C "$WORK" mv "$PLUG/body.txt" docs/body.txt
git -C "$WORK" commit -q -m "fix: pr moves a plugin file out, no bump"
PR_MOVE=$(git -C "$WORK" rev-parse HEAD)
printf '{"name":"demo","version":"0.4.72"}\n' > "$WORK/$PLUG/.claude-plugin/plugin.json"
git -C "$WORK" add -A
git -C "$WORK" commit -q -m "fix: pr moves a plugin file out and bumps"
PR_MOVE_BUMP=$(git -C "$WORK" rev-parse HEAD)
git -C "$WORK" checkout -q -B pr "$BASE_OID"
git -C "$WORK" rm -q "$PLUG/.claude-plugin/plugin.json"
git -C "$WORK" commit -q -m "fix: pr drops only the manifest"
PR_MANIFEST_DEL=$(git -C "$WORK" rev-parse HEAD)
pr_head 0.4.72 from-pr release >/dev/null
git -C "$WORK" rm -q "$PLUG/.claude-plugin/plugin.json"
git -C "$WORK" commit -q -m "fix: release cut drops only the manifest"
PR_REL_MANIFEST_DEL=$(git -C "$WORK" rev-parse HEAD)
BADP=marketplace/plugins/bad
pr_head 0.4.72 from-pr release >/dev/null
mkdir -p "$WORK/$BADP/.claude-plugin"
printf '{"name":"bad","version":"1.0.0"}\n' > "$WORK/$BADP/.claude-plugin/plugin.json"
git -C "$WORK" add -A
git -C "$WORK" commit -q -m "fix: pr touches bad"
PR_BAD=$(git -C "$WORK" rev-parse HEAD)
git -C "$WORK" checkout -q -B pr "$BASE_OID"
mkdir -p "$WORK/$BADP/.claude-plugin"
printf '{"name":"bad","version":"1.0.0"}\n' > "$WORK/$BADP/.claude-plugin/plugin.json"
printf 'x\n' > "$WORK/$BADP/body.txt"
git -C "$WORK" add -A
git -C "$WORK" commit -q -m "fix: pr introduces bad (not a release)"
PR_BAD_NEW=$(git -C "$WORK" rev-parse HEAD)
git -C "$WORK" checkout -q main
write_plugin 0.4.71 from-main "feat: main shipped 0.4.71"
MAIN_0471=$(git -C "$WORK" rev-parse HEAD)
mkdir -p "$WORK/$BADP/.claude-plugin"
printf '{"name":"bad"}\n' > "$WORK/$BADP/.claude-plugin/plugin.json"
git -C "$WORK" add -A
git -C "$WORK" commit -q -m "feat: main bad manifest"
git -C "$WORK" push -q origin main
git -C "$WORK" checkout -q -B pr "$PR_SAME"
git -C "$WORK" merge -q --no-edit "$MAIN_0471" >/dev/null 2>&1 || true
write_plugin 0.4.71 from-pr "merge: main into pr, keep 0.4.71"
PR_FWD_SAME=$(git -C "$WORK" rev-parse HEAD)
git -C "$WORK" checkout -q main

run_bump() {
    local w="${RB_WORK:-$WORK}" c="${RB_CLONE:-$CLONE}"
    git -C "$w" push -q -f origin "$1:refs/pull/$PR/head"
    local keep_sha="$SHA" keep_repo="$REPO" keep_ledger="$LEDGER"
    SHA="$1"; REPO="$c"; LEDGER="$c/.git/cr-critic-scores.jsonl"
    reset_stubs
    STUB_FILES="$2"
    STUB_RENAMES="${3:-}"
    STUB_RENAMES_FAIL="${4:-}"
    rc=0; out="$(run)" || rc=$?
    SHA="$keep_sha"; REPO="$keep_repo"; LEDGER="$keep_ledger"
}

p1() {
    local w="${RB_WORK:-$WORK}" c="${RB_CLONE:-$CLONE}" wt="$tmp/p1-wt" mb files crc=0 want=0 mark='[PASS] 9.'
    if [ "$3" = fail ]; then want=1; mark='[FAIL] 9.'; fi
    mb=$(git -C "$w" merge-base main "$2")
    files=$(git -C "$w" diff --name-only "$mb" "$2")
    run_bump "$2" "$files"
    contains "(11344-p1) $1: item 9 says $3" "$out" "$mark"
    git -C "$c" worktree add -q --detach "$wt" "$2"
    ck=$(cd "$wt" && bash "$REPO_ROOT/scripts/check-plugin-drift.sh" --bump-required refs/remotes/origin/main 2>&1) || crc=$?
    git -C "$c" worktree remove --force "$wt"
    if [ "$3" = fail ]; then
        contains "(11344-p1) $1: the checker refused on the version" "$ck" "is not above"
    else
        contains "(11344-p1) $1: the checker accepted the equal version" "$ck" "equals the base tip"
    fi
    check "(11344-p1) $1: checker rc agrees" "$crc" "$want"
}

run_bump "$PR_UNBUMPED" "$PLUG/body.txt"
check "plugin edit, version untouched: exit 1" "$rc" "1"
contains "plugin edit, version untouched: check 9 fails" "$out" "[FAIL] 9."
contains "plugin edit, version untouched: names the plugin" "$out" "demo"
p1 "unraised head" "$PR_UNBUMPED" fail

run_bump "$PR_SAME" "$PLUG/body.txt"
contains "(11344-b1) equal version the PR raised itself: check 9 passes" "$out" "[PASS] 9."
contains "(11344-b1) equal version: the PASS line names the plugin" "$out" "equal to current origin/main, raised from an older merge-base: demo 0.4.71"
notcontains "(11344-b1) equal version: no check fails" "$out" "[FAIL]"
p1 "equal raised head" "$PR_SAME" pass

run_bump "$PR_FWD_SAME" "$PLUG/body.txt"
contains "(11344-b4) merged forward at main's number: check 9 fails" "$out" "[FAIL] 9."
contains "(11344-b4) merged forward at main's number: says why" "$out" "bump above main"
p1 "merged-forward head" "$PR_FWD_SAME" fail

run_bump "$PR_NEW_BUMP" "$PLUG/body.txt"
contains "plugin edit bumped above main: check 9 passes" "$out" "[PASS] 9. every plugin the PR changes is bumped above current origin/main"
notcontains "plugin edit bumped above main: no check fails" "$out" "[FAIL]"

run_bump "$PR_BAD_NEW" "$BADP/.claude-plugin/plugin.json"
check "new plugin main already ships: exit 1" "$rc" "1"
contains "new plugin main already ships: check 9 fails" "$out" "[FAIL] 9."

run_bump "$PR_MOVE" "docs/body.txt" "docs/body.txt $PLUG/body.txt"
check "plugin file moved out, no bump: exit 1" "$rc" "1"
contains "plugin file moved out, no bump: check 9 fails" "$out" "[FAIL] 9."
contains "plugin file moved out, no bump: names the plugin" "$out" "demo"
run_bump "$PR_MOVE_BUMP" "docs/body.txt
$PLUG/.claude-plugin/plugin.json" "docs/body.txt $PLUG/body.txt"
contains "plugin file moved out and bumped: check 9 passes" "$out" "[PASS] 9. every plugin the PR changes is bumped above current origin/main"
run_bump "$PR_MOVE" "docs/body.txt" "docs/body.txt $PLUG/body.txt" 1
check "renamed-from paths unreadable: exit 1" "$rc" "1"
contains "renamed-from paths unreadable: check 9 fails closed" "$out" "[FAIL] 9."

run_bump "$PR_BUMP_ONLY" "$PLUG/.claude-plugin/plugin.json"
check "bump with no plugin change: exit 1" "$rc" "1"
contains "bump with no plugin change: check 9 fails" "$out" "[FAIL] 9."
contains "bump with no plugin change: says why" "$out" "no other file of demo changed"

run_bump "$PR_REL_SAME" "$PLUG/body.txt"
check "release cut same-version-as-main: exit 1" "$rc" "1"
contains "release cut same-version-as-main: check 9 fails" "$out" "[FAIL] 9."
contains "release cut same-version-as-main: names the plugin" "$out" "demo"

run_bump "$PR_REL_AHEAD" "$PLUG/body.txt"
contains "release cut ahead of main: check 9 passes" "$out" "[PASS] 9."
notcontains "release cut ahead of main: no check fails" "$out" "[FAIL]"

run_bump "$PR_PRE" "$PLUG/body.txt"
check "prerelease PR version: exit 1" "$rc" "1"
contains "prerelease PR version: check 9 fails" "$out" "[FAIL] 9."

run_bump "$PR_BAD" "$BADP/.claude-plugin/plugin.json"
check "unreadable main manifest: exit 1" "$rc" "1"
contains "unreadable main manifest: check 9 fails" "$out" "[FAIL] 9."

run_bump "$PR_DEL" "$PLUG/body.txt"
contains "plugin removed by the PR: check 9 passes" "$out" "[PASS] 9."

run_bump "$PR_MANIFEST_DEL" "$PLUG/.claude-plugin/plugin.json"
check "manifest dropped, plugin files left: exit 1" "$rc" "1"
contains "manifest dropped, plugin files left: check 9 fails" "$out" "[FAIL] 9."
run_bump "$PR_REL_MANIFEST_DEL" "$PLUG/.claude-plugin/plugin.json"
check "release cut drops the manifest, plugin files left: exit 1" "$rc" "1"
contains "release cut drops the manifest, plugin files left: check 9 fails" "$out" "[FAIL] 9."
run_bump "$PR_DEL_LISTED" "$PLUG/body.txt"
check "plugin removed but still listed in marketplace.json: exit 1" "$rc" "1"
contains "plugin removed but still listed in marketplace.json: check 9 fails" "$out" "[FAIL] 9."

run_bump "$PR_SAME" "README.md"
contains "no plugin touched: check 9 passes" "$out" "[PASS] 9."

FRESHP=marketplace/plugins/fresh
add_fresh() {
    mkdir -p "$RB_WORK/$FRESHP/.claude-plugin"
    printf '{"name":"fresh","version":"1.0.0"}\n' > "$RB_WORK/$FRESHP/.claude-plugin/plugin.json"
    printf 'x\n' > "$RB_WORK/$FRESHP/$1"
    printf '{"plugins":[{"name":"demo","source":"./plugins/demo"},{"name":"fresh","source":"./plugins/fresh"}]}\n' > "$RB_WORK/marketplace/.claude-plugin/marketplace.json"
    git -C "$RB_WORK" add -A
    git -C "$RB_WORK" commit -q -m "feat: add fresh ($1)"
}
RB_ORIGIN="$tmp/origin2.git" RB_WORK="$tmp/work2" RB_CLONE="$tmp/clone2"
git init -q --bare "$RB_ORIGIN"
git init -q -b main "$RB_WORK"
git -C "$RB_WORK" config user.email t@example.com
git -C "$RB_WORK" config user.name tester
git -C "$RB_WORK" remote add origin "$RB_ORIGIN"
printf '1.0.0\n' > "$RB_WORK/VERSION"
mkdir -p "$RB_WORK/marketplace/.claude-plugin"
printf '{"plugins":[{"name":"demo","source":"./plugins/demo"}]}\n' > "$RB_WORK/marketplace/.claude-plugin/marketplace.json"
write_plugin 0.4.70 base "chore: base"
git -C "$RB_WORK" push -q origin main
RB_BASE=$(git -C "$RB_WORK" rev-parse HEAD)
git clone -q "$RB_ORIGIN" "$RB_CLONE"
add_fresh main.txt
write_plugin 0.4.71 main-1 "feat: main 0.4.71"
write_plugin 0.4.72 main-2 "feat: main 0.4.72"
git -C "$RB_WORK" push -q origin main
PR_TWO=$(pr_head 0.4.72 from-pr)
git -C "$RB_WORK" checkout -q -B pr "$RB_BASE"
add_fresh pr.txt
PR_FRESH=$(git -C "$RB_WORK" rev-parse HEAD)
git -C "$RB_WORK" checkout -q main

run_bump "$PR_TWO" "$PLUG/body.txt"
contains "(11344-b7) equal through another number: check 9 fails" "$out" "[FAIL] 9."
contains "(11344-b7) equal through another number: says why" "$out" "bump above main"
p1 "two-step head" "$PR_TWO" fail
run_bump "$PR_FRESH" "$FRESHP/.claude-plugin/plugin.json"
contains "(11344-b8) new plugin at main's number: check 9 fails" "$out" "[FAIL] 9."
contains "(11344-b8) new plugin at main's number: says why" "$out" "bump above main"
p1 "new-plugin head" "$PR_FRESH" fail
unset RB_ORIGIN RB_WORK RB_CLONE RB_BASE

MAIN_KEEP=$(git -C "$WORK" rev-parse main)
git -C "$WORK" checkout -q main
printf '1.0.1\n' > "$WORK/VERSION"
git -C "$WORK" commit -q -am "chore: VERSION only"
git -C "$WORK" push -q origin main
run_bump "$PR_SAME" "$PLUG/body.txt"
contains "(11344-b6) equal after a VERSION change: check 9 fails" "$out" "[FAIL] 9."
contains "(11344-b6) equal after a VERSION change: says why" "$out" "bump above main"
p1 "equal head after a VERSION change" "$PR_SAME" fail
git -C "$WORK" reset -q --hard "$MAIN_KEEP"
git -C "$WORK" push -q -f origin "$MAIN_KEEP:main"
check "(11344-b6) fixture main restored" "$(git -C "$WORK" ls-remote origin refs/heads/main | cut -f1)" "$MAIN_KEEP"

reset_stubs
rc=0; out="$(run)" || rc=$?
check "trust: docs/script-only diff exit 0" "$rc" "0"
contains "trust: a non-trust diff prints no" "$out" "TRUST-PATH: no"
notcontains "trust: a non-trust diff never prints yes" "$out" "TRUST-PATH: yes"
trust_line_pos=$(printf '%s\n' "$out" | grep -n '^TRUST-PATH:' | cut -d: -f1)
verdict_pos=$(printf '%s\n' "$out" | grep -n '^READY-CHECK ' | cut -d: -f1)
check "trust: the line comes before the verdict" "$((trust_line_pos < verdict_pos))" "1"

reset_stubs
STUB_FILES="scripts/lib/fixtures/anything.txt"
rc=0; out="$(run)" || rc=$?
contains "trust: scripts/lib/fixtures diff (PR 2475 shape) prints yes" "$out" "TRUST-PATH: yes"
notcontains "trust: fixtures diff never prints no" "$out" "TRUST-PATH: no"
contains "trust: a yes line is not a failure of the check" "$out" "[PASS] 12."

reset_stubs
STUB_FILES="scripts/lib/status-marker.sh"
STUB_BODY='## Ticket coverage\n- ask: done\n\nTRUST PATH: none touched\n'
rc=0; out="$(run)" || rc=$?
contains "trust: scripts/lib/status-marker.sh diff (PR 2885 shape) prints yes whatever the body claims" "$out" "TRUST-PATH: yes"

reset_stubs
STUB_FILES="scripts/handover/chief-kit/cr-disposition.sh"
rc=0; out="$(run)" || rc=$?
contains "trust: cr-disposition.sh (go.sh signs and decides exit 9 through it) prints yes" "$out" "TRUST-PATH: yes"

for hook_suite in scripts/hooks/test-block-read-secrets.sh scripts/hooks/test-guard-pr-check-literal.sh \
    scripts/hooks/test-cadence-deny-background.sh scripts/hooks/test-auto-approve-safe-bash.sh \
    scripts/hooks/test-check-commit-msg.sh scripts/hooks/test-check-security-reviewed.sh; do
    reset_stubs
    STUB_FILES="$hook_suite"
    rc=0; out="$(run)" || rc=$?
    check "trust: $hook_suite exit 0" "$rc" "0"
    contains "trust: $hook_suite requires judge" "$out" "TRUST-PATH: yes"
done
for nontrust_suite in scripts/guardrails/test-lib.sh scripts/hooks/test-auto-arm-on-cap.sh; do
    reset_stubs
    STUB_FILES="$nontrust_suite"
    rc=0; out="$(run)" || rc=$?
    contains "trust: $nontrust_suite stays outside policy" "$out" "TRUST-PATH: no"
done

reset_stubs
STUB_TRUST_LIST_FAIL=1
rc=0; out="$(run)" || rc=$?
check "trust: unreadable list exits 1" "$rc" "1"
contains "trust: unreadable list fails check 12" "$out" "[FAIL] 12."
notcontains "trust: unreadable list never prints no" "$out" "TRUST-PATH: no"
contains "trust: unreadable list ends in FAIL" "$out" "READY-CHECK FAIL"

reset_stubs
STUB_DEFAULT_BRANCH_FAIL=1
rc=0; out="$(run)" || rc=$?
check "trust: unresolvable default branch exits 1" "$rc" "1"
contains "trust: unresolvable default branch fails check 12" "$out" "[FAIL] 12."
notcontains "trust: unresolvable default branch never prints no" "$out" "TRUST-PATH: no"

reset_stubs
rc=0; out=$(cd "$REPO" && STUB_BODY="$GREEN_BODY" STUB_TRUST_LIST_FILE="$TRUST_LIST_FILE" JIRA_CMD="$tmp/bin/jira-stub" STUB_JIRA_DB="$JIRA_DB" JIRA_PROJECT_KEY=HIMMEL HIMMEL_REPO="$REPO" STUB_HEAD="$SHA" bash "$SCRIPT" --only 7 "$PR" 2>&1) || rc=$?
notcontains "trust: --only 7 prints no TRUST-PATH line" "$out" "TRUST-PATH:"
reset_stubs

DEP_BRANCH="dependabot/pip/marketplace/plugins/obsidian-triage/tools/numpy-2.5.4"
DEP_FILES="marketplace/plugins/obsidian-triage/tools/requirements-whisper.txt"
DEP_COMMITS='[{"messageHeadline":"chore(deps): ['"$KP"'-7588] Bump numpy in /marketplace/plugins/obsidian-triage/tools","messageBody":"Bumps [numpy](https://github.com/numpy/numpy) from 2.5.3 to 2.5.4.\n- [Release notes](https://github.com/numpy/numpy/releases)\n\nSigned-off-by: dependabot[bot] <support@github.com>"}]'
# shellcheck disable=SC2016  # the backticks are Dependabot's literal body text
DEP_BODY='Bumps [numpy](https://github.com/numpy/numpy) from 2.5.3 to 2.5.4.\n\nDependabot will resolve any conflicts with this PR as long as you dont alter it yourself. You can also trigger a rebase manually by commenting `@dependabot rebase`.\n'
DEP_KEEP_SHA="$SHA"; DEP_KEEP_REPO="$REPO"; DEP_KEEP_LEDGER="$LEDGER"
git -C "$WORK" push -q -f origin "$PR_UNBUMPED:refs/pull/$PR/head"
SHA="$PR_UNBUMPED"; REPO="$CLONE"; LEDGER="$CLONE/.git/cr-critic-scores.jsonl"
dep_fixture() {
    reset_stubs
    STUB_AUTHOR="app/dependabot" STUB_PR_BRANCH="$DEP_BRANCH" STUB_FILES="$DEP_FILES"
    STUB_COMMITS="$DEP_COMMITS" STUB_BODY="$DEP_BODY"
}

dep_fixture
rc=0; out="$(run)" || rc=$?
check "dependabot: dependency-only PR exits 0" "$rc" "0"
contains "dependabot: READY-CHECK PASS" "$out" "READY-CHECK PASS"
notcontains "dependabot: no FAIL row" "$out" "[FAIL]"

dep_fixture
rc=0; out="$(RUN_MODE=only7 run)" || rc=$?
check "dependabot: --only 7 on a dependency-only PR exits 0" "$rc" "0"

dep_fixture; STUB_RED=
rc=0; out="$(run)" || rc=$?
contains "red-line: a Dependabot dependency-only PR is exempt from row 13" "$out" "[PASS] 13."
dep_fixture; STUB_RED=; STUB_FILES="$DEP_FILES
scripts/x/run.sh"
rc=0; out="$(run)" || rc=$?
contains "red-line: a Dependabot PR that also changes code is not exempt" "$out" "[FAIL] 13."
unset STUB_AUTHOR STUB_PR_BRANCH STUB_FILES STUB_COMMITS STUB_BODY
SHA="$DEP_KEEP_SHA"; REPO="$DEP_KEEP_REPO"; LEDGER="$DEP_KEEP_LEDGER"
reset_stubs

reset_stubs
rc=0; out="$(run)" || rc=$?
check "red-line: a code PR with a RED then GREEN line exits 0" "$rc" "0"
contains "red-line: the RED then GREEN line passes row 13" "$out" "[PASS] 13."

reset_stubs; STUB_RED=
rc=0; out="$(run)" || rc=$?
check "red-line: a code PR with no RED line exits 1" "$rc" "1"
contains "red-line: a code PR with no RED line fails row 13" "$out" "[FAIL] 13."
contains "red-line: the failure says what to write" "$out" "RED then GREEN"

reset_stubs; STUB_RED='\nGREEN first, then RED\n'
rc=0; out="$(run)" || rc=$?
contains "red-line: GREEN before RED is not a RED-then-GREEN line" "$out" "[FAIL] 13."

reset_stubs; STUB_RED='\nthe shared fixture is restored and greener\n'
rc=0; out="$(run)" || rc=$?
contains "red-line: RED and GREEN inside other words are not a line" "$out" "[FAIL] 13."

reset_stubs; STUB_RED='\nRED \xe2\x86\x92 GREEN: test-x.sh row 4\n'
rc=0; out="$(run)" || rc=$?
contains "red-line: RED arrow GREEN on one line passes row 13" "$out" "[PASS] 13."

reset_stubs; STUB_RED=; STUB_FILES="docs/handover/running-a-chief.md"
STUB_COMMITS='[{"messageHeadline":"docs: ['"$KP"'-1] note","messageBody":""}]'
rc=0; out="$(run)" || rc=$?
check "red-line: a doc-only PR with no RED line exits 0" "$rc" "0"
contains "red-line: a doc-only PR is exempt from row 13" "$out" "[PASS] 13."

reset_stubs; STUB_RED=; STUB_FILES="scripts/telegram/README.md"
STUB_COMMITS='[{"messageHeadline":"docs: ['"$KP"'-1] note","messageBody":""}]'
rc=0; out="$(run)" || rc=$?
contains "red-line: markdown under scripts/ is doc-only too" "$out" "[PASS] 13."

reset_stubs; STUB_RED=; STUB_FILES="docs/a.md
scripts/x/run.sh"
rc=0; out="$(run)" || rc=$?
contains "red-line: one code file among docs makes the PR a code PR" "$out" "[FAIL] 13."

reset_stubs; STUB_RED=; STUB_FILES_FAIL=1
rc=0; out="$(run)" || rc=$?
contains "red-line: unreadable PR files fail row 13 closed" "$out" "[FAIL] 13."

rc=0; out=$(cd "$REPO" && STUB_BODY="$GREEN_BODY" STUB_RED="" STUB_TRUST_LIST_FILE="$TRUST_LIST_FILE" JIRA_CMD="$tmp/bin/jira-stub" STUB_JIRA_DB="$JIRA_DB" JIRA_PROJECT_KEY=HIMMEL HIMMEL_REPO="$REPO" STUB_HEAD="$SHA" bash "$SCRIPT" --only 7 "$PR" 2>&1) || rc=$?
notcontains "red-line: --only 7 does not run row 13" "$out" "13."

last_line() { printf '%s\n' "$1" | tail -n 1; }

reset_stubs
CR_RC_ctl=0; CR_OUT_ctl="$(run)" || CR_RC_ctl=$?
CR_RC_rl=0; CR_OUT_rl="$(STUB_CR_DESC='Review rate limited' run)" || CR_RC_rl=$?
contains "cr rate-limited: names the state" "$CR_OUT_rl" '[WARN] 15. CodeRabbit rate-limited at head'
contains "cr rate-limited: says no review" "$CR_OUT_rl" 'NO CodeRabbit review here'
notcontains "cr rate-limited: no FAIL word on the line" "$(printf '%s\n' "$CR_OUT_rl" | grep -F '] 15. ' | tr '[:upper:]' '[:lower:]')" "fail"
check "cr rate-limited: exit code unmoved" "$CR_RC_rl" "$CR_RC_ctl"
check "cr rate-limited: last line unmoved" "$(last_line "$CR_OUT_rl")" "$(last_line "$CR_OUT_ctl")"
CR_OUT_ok="$(STUB_CR_DESC='Review completed' run || true)"
notcontains "cr control: a completed review prints no row 15" "$CR_OUT_ok" '] 15. '
CR_OUT_dis="$(STUB_CR_DESC='Review skipped: automatic reviews are disabled' run || true)"
notcontains "cr control: auto-reviews-disabled is not rate-limited" "$CR_OUT_dis" '] 15. '
notcontains "cr control: an unreadable status prints no row 15" "$CR_OUT_ctl" '] 15. '
CR_OUT_fail="$(STUB_CR_STATE=failure STUB_CR_DESC='Review rate limited' run || true)"
notcontains "cr control: rate-limit wording on a failure state prints no row 15" "$CR_OUT_fail" '] 15. '
CR_OUT_rl7="$(STUB_CR_DESC='Review rate limited' run7 || true)"
notcontains "cr rate-limited: --only 7 does not run row 15" "$CR_OUT_rl7" '] 15. '
case "$SHA" in *0) other_sha="${SHA%?}1" ;; *) other_sha="${SHA%?}0" ;; esac
cr_stub_rc=0; STUB_NWO="$NWO" STUB_HEAD="$SHA" STUB_CR_DESC='Review rate limited' GH_LOG="$GH_LOG" "$tmp/bin/gh" api "repos/$NWO/commits/$other_sha/statuses?per_page=100" >/dev/null 2>&1 || cr_stub_rc=$?
check "cr stub: a read of another head is refused" "$cr_stub_rc" "1"
cr_stub_rc=0; STUB_NWO="$NWO" STUB_HEAD="$SHA" STUB_CR_DESC='Review rate limited' GH_LOG="$GH_LOG" "$tmp/bin/gh" api "repos/other/repo/commits/$SHA/statuses?per_page=100" >/dev/null 2>&1 || cr_stub_rc=$?
check "cr stub: a read of another repository is refused" "$cr_stub_rc" "1"


echo "---"
if [ "$fails" -eq 0 ]; then
    echo "ALL PASS"
    exit 0
else
    echo "$fails FAILED"
    exit 1
fi
