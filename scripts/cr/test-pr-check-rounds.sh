#!/usr/bin/env bash
# Focused acceptance tests for the branch-scoped /pr-check round cap.
# Bash 3.2-safe; no network or paid critic calls.
# Platform guard: requires POSIX Bash 3.2+; on Windows, run under Git Bash.
set -uo pipefail
rounds_part=a
if [ "${1:-}" = --part ]; then
    case "${2:-}" in
        a|b|c) rounds_part="$2" ;;
        *) echo "test-pr-check-rounds.sh: --part takes a, b or c" >&2; exit 2 ;;
    esac
    shift 2
fi
_rounds_part() { [ "$rounds_part" = "$1" ]; }
_TK='HIMMEL-'

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/fixture-tempdir.sh
# shellcheck disable=SC1091
. "$HERE/../lib/fixture-tempdir.sh"
tmp="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$tmp"' EXIT
fails=0
# the fixture's verdict writer refuses a verdict without the judge's model and effort
export HIMMEL_VERDICT_MODEL=claude-opus-5-5 HIMMEL_VERDICT_EFFORT=high
export HIMMEL_CEILINGS_LEDGER="$tmp/no-ceilings-ledger.tsv"
case "${HIMMEL_CEILINGS_LEDGER:-}" in "$tmp"/*) ;; *) echo "FAIL: the ceilings ledger is not pinned inside the temp dir"; exit 1 ;; esac
pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1" >&2; fails=$((fails + 1)); }
assert_has() {
    case "$1" in *"$2"*) pass "$3" ;; *) fail "$3 (missing '$2'; got: $1)" ;; esac
}
assert_lacks() {
    case "$1" in *"$2"*) fail "$3 (unexpected '$2'; got: $1)" ;; *) pass "$3" ;; esac
}
assert_eq() {
    if [ "$1" = "$2" ]; then pass "$3"; else fail "$3 (got '$1', want '$2')"; fi
}

fx="$tmp/fx"
mkdir -p "$fx/scripts/cr" "$fx/scripts/guardrails" "$fx/scripts/lib"
cp "$HERE/panel-first-pass.sh" "$fx/scripts/cr/panel-first-pass.sh"
cp "$HERE/pr-check-step0-head.sh" "$fx/scripts/cr/pr-check-step0-head.sh"
cp "$HERE/anchor-handoff.sh" "$fx/scripts/cr/anchor-handoff.sh"
cp "$HERE/base-resolver.sh" "$fx/scripts/cr/base-resolver.sh"
cp "$HERE/review-round.sh" "$fx/scripts/cr/review-round.sh"
cp "$HERE/note-polish.sh" "$fx/scripts/cr/note-polish.sh"
cp "$HERE/ledger-append.sh" "$fx/scripts/cr/ledger-append.sh"
cp "$HERE/write-verdicts.sh" "$fx/scripts/cr/write-verdicts.sh"
cp "$HERE/clear-review-marker.sh" "$fx/scripts/cr/clear-review-marker.sh"
# Gate 4f reads its scope from blast-scope.cjs beside the script; without it the gate refuses closed.
cp "$HERE/blast-scope.cjs" "$fx/scripts/cr/blast-scope.cjs"
cp "$HERE/ledger-amend-auth.js" "$fx/scripts/cr/ledger-amend-auth.js"
cp "$HERE/known-findings.sh" "$HERE/known-findings.json" "$HERE/critic-pre-existing-tag.py" "$fx/scripts/cr/"
# Every chokepoint fails closed without its seam-guard lib.
cp "$HERE/../lib/chokepoint-seam-guard.sh" "$fx/scripts/lib/chokepoint-seam-guard.sh"
cp "$HERE/../guardrails/lib.sh" "$fx/scripts/guardrails/lib.sh"
cp "$HERE/../lib/load-dotenv.sh" "$fx/scripts/lib/load-dotenv.sh"
cp "$HERE/../lib/shared-branch-lock.sh" "$fx/scripts/lib/shared-branch-lock.sh"
cp "$HERE/../lib/go-gate.sh" "$fx/scripts/lib/go-gate.sh"
# review-round reads GitHub through the second, read-only token. The
# fixture carries the router and a fixture .env root; only that token is visible.
cp "$HERE/../lib/gh-read.sh" "$fx/scripts/lib/gh-read.sh"
for fx_lib in project-mode.sh ticket-status.sh required-checks.sh prim.sh status-marker.sh; do
    cp "$HERE/../lib/$fx_lib" "$fx/scripts/lib/$fx_lib"
done
export HIMMEL_CONFIG_DIR="$tmp/config"
unset JIRA_PROJECT_KEY TRACKER
mkdir -p "$tmp/ghr-root"
printf 'himmel_github_token_vm2=%s\n' ghp_ROUNDSREADTOKEN > "$tmp/ghr-root/.env"
export GH_READ_ENV_ROOT="$tmp/ghr-root" HIMMEL_SECRETS_KEYRING=off
unset GH_TOKEN GITHUB_TOKEN himmel_github_token_vm2 CREDENTIALS_DIRECTORY
chmod +x "$fx/scripts/cr/panel-first-pass.sh" "$fx/scripts/cr/ledger-append.sh" "$fx/scripts/cr/clear-review-marker.sh"
SCRIPT="$fx/scripts/cr/panel-first-pass.sh"

PANEL_CALLS="$tmp/panel-calls"
PANEL_ROUNDS="$tmp/panel-rounds"
CLEAR_CALLS="$tmp/clear-calls"
export PANEL_CALLS PANEL_ROUNDS CLEAR_CALLS
cat > "$fx/scripts/cr/critic-panel.sh" <<'STUB'
#!/usr/bin/env bash
head_sha=""
branch=""
while [ $# -gt 0 ]; do
    case "$1" in
        --head) head_sha="$2"; shift 2 ;;
        --branch) branch="$2"; shift 2 ;;
        *) shift ;;
    esac
done
if [ -n "${PANEL_DIFF_LAST:-}" ]; then cat > "$PANEL_DIFF_LAST"; else cat >/dev/null; fi
printf '%s\n' "$head_sha" >> "$PANEL_CALLS"
printf '%s\n' "${CR_REVIEW_ROUND:-<absent>}" >> "$PANEL_ROUNDS"
[ "${PANEL_MODE:-clean}" = "fail" ] && exit 1
# pin-abort: the checkout or base moved, so nothing is reviewed or recorded.
[ "${PANEL_MODE:-clean}" = "pin-abort" ] && exit 7
ledger="$(git rev-parse --git-common-dir)/cr-critic-scores.jsonl"
CR_LEDGER="$ledger" bash "$(dirname "$0")/ledger-append.sh" avail \
    --branch "$branch" --head "$head_sha" --model stub --status ok || exit $?
case "${PANEL_MODE:-clean}" in
    suggestion-on)
        CR_LEDGER="$ledger" bash "$(dirname "$0")/ledger-append.sh" finding \
            --branch "$branch" --head "$head_sha" --model stub --id stub-1 \
            --severity sug --file f.txt --line 2 --verdict "" \
            --artifact spec --perspective on || exit $?
        printf '# Critic Panel Review\n\n## Critical Issues (0 found)\n\n## Important Issues (0 found)\n\n## Suggestions (1 found)\n- [stub-1]: inspect the specification [f.txt:2]\n'
        ;;
    suggestion)
        CR_LEDGER="$ledger" bash "$(dirname "$0")/ledger-append.sh" finding \
            --branch "$branch" --head "$head_sha" --model stub --id stub-1 \
            --severity sug --file f.txt --line 2 --verdict "" || exit $?
        printf '# Critic Panel Review\n\n## Critical Issues (0 found)\n\n## Important Issues (0 found)\n\n## Suggestions (1 found)\n- [stub-1]: tidy the fixture [f.txt:2]\n'
        ;;
    important)
        CR_LEDGER="$ledger" bash "$(dirname "$0")/ledger-append.sh" finding \
            --branch "$branch" --head "$head_sha" --model stub --id stub-1 \
            --severity imp --file f.txt --line 2 --verdict "" || exit $?
        printf '# Critic Panel Review\n\n## Critical Issues (0 found)\n\n## Important Issues (1 found)\n- [stub-1]: important fixture defect [f.txt:2]\n\n## Suggestions (0 found)\n'
        ;;
    critical)
        CR_LEDGER="$ledger" bash "$(dirname "$0")/ledger-append.sh" finding \
            --branch "$branch" --head "$head_sha" --model stub --id stub-1 \
            --severity crit --file f.txt --line 2 --verdict "" || exit $?
        printf '# Critic Panel Review\n\n## Critical Issues (1 found)\n- [stub-1]: critical fixture defect [f.txt:2]\n\n## Important Issues (0 found)\n\n## Suggestions (0 found)\n'
        ;;
    *)
        printf '# Critic Panel Review\n\n## Critical Issues (0 found)\n\n## Important Issues (0 found)\n\n## Suggestions (0 found)\n'
        ;;
esac
STUB
mkdir -p "$tmp/bin"
cat > "$tmp/bin/gh" <<'STUB'
#!/usr/bin/env bash
# GH_CALL_LOG records which token each call carried; GH_MAIN_SPENT=1
# makes every call on any token but the fixture read token fail as a spent main token.
if [ "${GH_TOKEN:-}" = ghp_ROUNDSREADTOKEN ]; then _tok=read; else _tok=main; fi
[ -z "${GH_CALL_LOG:-}" ] || printf '%s %s\n' "$_tok" "$*" >> "$GH_CALL_LOG"
if [ "${GH_MAIN_SPENT:-}" = 1 ] && [ "$_tok" = main ]; then
    echo "gh: HTTP 403: API rate limit exceeded for user" >&2
    exit 1
fi
# review-round.sh resolves the branch's PR by --head to bind a
# judge record (`--json number`; clear-cr-marker asks for number,headRefOid).
if [ "${1:-}" = pr ] && [ "${2:-}" = list ] && [ "${3:-}" = --head ]; then
    # GH_PR_JSON is the open-PR list itself: the caller's own -q filter runs on
    # it, as gh would, so "two open PRs" is answered by the real query.
    if [ -n "${GH_PR_JSON:-}" ]; then
        q=""
        while [ $# -gt 0 ]; do
            [ "$1" = -q ] && q="$2"
            shift
        done
        printf '%s' "$GH_PR_JSON" | jq -r "$q"
        exit $?
    fi
    for arg in "$@"; do
        if [ "$arg" = number ]; then
            [ "${GH_PR_RC:-0}" = 0 ] || exit "$GH_PR_RC"
            [ -z "${GH_PR_NONE:-}" ] || exit 0
            printf '%s\n' "${GH_PR_NUMBER:-1}"
            exit 0
        fi
        if [ "$arg" = title ]; then
            [ "${GH_PR_RC:-0}" = 0 ] || exit "$GH_PR_RC"
            [ -z "${GH_PR_NONE:-}" ] || exit 0
            printf '%s\n' "${GH_PR_TITLE:-}"
            exit 0
        fi
    done
fi
# review-round.sh reads the last reviewed head's check-runs through
# `gh api`; the stub prints the fixture's "<status> <conclusion> <name>" rows.
if [ "${1:-}" = api ] && [ "${2:-}" = --paginate ]; then
    case "${3:-}" in
        repos/*/commits/*/check-runs)
            [ "${GH_CHECKRUNS_RC:-0}" = 0 ] || exit "$GH_CHECKRUNS_RC"
            [ -z "${GH_CHECKRUNS_FILE:-}" ] || cat "$GH_CHECKRUNS_FILE"
            exit 0 ;;
    esac
fi
# review-round.sh reads the remote default branch name, then asks
# the remote how --base-sha relates to it
# (`gh api repos/<o>/<r>/compare/<sha>...<branch> --jq .status`). The stub
# HONOURS the branch argument: only the remote default ($GH_REMOTE_DEFAULT, main)
# gets the fixture's verdict; any other branch is "identical" (a pushed PR branch
# trivially contains its own head), which is what a retargeted local
# origin/HEAD used to be able to exploit.
# An early close asks for the repo and default branch, then trust_path_check
# reads the default branch's trust list and the PR's head and file listing.
if [ "${1:-}" = repo ] && [ "${2:-}" = view ]; then
    printf '%s main\n' "${GH_NWO:-o/r}"
    exit 0
fi
if [ "${1:-}" = api ]; then
    case "${2:-}" in
        repos/*/contents/scripts/ci/ci-trust-paths.txt*)
            cat "$GH_TRUST_LIST"
            exit 0 ;;
        repos/*/pulls/*/files)
            printf '%s\n' "$GH_PR_FILES" | sed 's/$/\t/'
            exit 0 ;;
        repos/*/pulls/*)
            printf '%s|%s\n' "$GH_PR_HEAD" "$(printf '%s\n' "$GH_PR_FILES" | wc -l | tr -d ' ')"
            exit 0 ;;
        repos/*/compare/*)
            [ "${GH_COMPARE_RC:-0}" = 0 ] || exit "$GH_COMPARE_RC"
            _br="${2##*...}"
            if [ "$_br" = "${GH_REMOTE_DEFAULT:-main}" ]; then
                printf '%s\n' "${GH_COMPARE_STATUS:-ahead}"
            else
                printf 'identical\n'
            fi
            exit 0 ;;
        'repos/{owner}/{repo}')
            [ "${GH_DEFAULT_RC:-0}" = 0 ] || exit "$GH_DEFAULT_RC"
            printf '%s\n' "${GH_REMOTE_DEFAULT:-main}"
            exit 0 ;;
    esac
fi
for arg in "$@"; do
    [ "$arg" = "--head" ] && exit 0
done
printf 'unexpected gh invocation\n' >&2
exit 1
STUB
chmod +x "$tmp/bin/gh" "$fx/scripts/cr/critic-panel.sh"
PATH="$tmp/bin:$PATH"
export PATH

install_clear_stub() {
    cat > "$fx/scripts/cr/clear-review-marker.sh" <<'STUB'
#!/usr/bin/env bash
branch="$1"
printf '%s\n' "$branch" >> "$CLEAR_CALLS"
rm -f "$(git rev-parse --git-common-dir)/cr-pending/$branch"
printf 'clear-cr-marker: CR clean — marker cleared for %s.\n' "$branch"
STUB
    chmod +x "$fx/scripts/cr/clear-review-marker.sh"
}

write_real_marker() {
    marker_branch="$1"
    marker_sha="$2"
    marker_base="$(git -C "$repo" rev-parse refs/remotes/origin/main)"
    mkdir -p "$git_dir/cr-pending/$(dirname "$marker_branch")"
    printf '2026-09-07T20:00:00Z | %s | full | origin | refs/heads/%s | %s | %s\n' \
        "$marker_sha" "$marker_branch" "$tmp/origin.git" "$marker_base" \
        > "$git_dir/cr-pending/$marker_branch"
}
if _rounds_part a; then

# Removing residual creation, choosing the wrong parent/class, or clearing the
# marker after a failed create must fail these recovery checks.
install_clear_stub
mkdir -p "$fx/scripts/jira/dist"
cp "$HERE/deferred-ticket-body.md" "$fx/scripts/cr/deferred-ticket-body.md"
cat > "$fx/scripts/jira/dist/index.js" <<'STUB'
const fs = require('fs');
fs.appendFileSync(process.env.RECOVERY_JIRA_LOG, JSON.stringify(process.argv.slice(2)) + '\n');
if (process.argv[2] === 'comment') {
    fs.writeFileSync(process.env.RECOVERY_JIRA_LOG + '.comment', fs.readFileSync(process.argv[process.argv.indexOf('--comment-file') + 1]));
    process.exit(process.env.RECOVERY_JIRA_COMMENT_FAIL === '1' ? 1 : 0);
}
if (process.argv[2] === 'comments') {
    if (process.env.RECOVERY_JIRA_COMMENTS) process.stdout.write(fs.readFileSync(process.env.RECOVERY_JIRA_COMMENTS));
    process.exit(0);
}
fs.writeFileSync(process.env.RECOVERY_JIRA_LOG + '.body', fs.readFileSync(process.argv[process.argv.indexOf('--desc-file') + 1]));
// a CLI build from before --fu-override (dist/ is rebuilt at station update) rejects the flag.
if (process.env.RECOVERY_JIRA_OLD === '1' && process.argv.includes('--fu-override')) {
    console.error("error: unknown option '--fu-override'");
    process.exit(1);
}
if (process.env.RECOVERY_JIRA_FAIL === '1') process.exit(1);
// the create.ts duplicate refusal: an open residual of the parent refuses a create with no --new-reason.
if (process.argv[2] === 'create' && !process.argv.includes('--new-reason')) {
    const sibling = process.env.RECOVERY_JIRA_SIBLING;
    const parent = process.argv[process.argv.indexOf('--residual-of') + 1];
    const earlier = fs.readFileSync(process.env.RECOVERY_JIRA_LOG, 'utf8').split('\n').filter(Boolean).slice(0, -1)
        .map((l) => JSON.parse(l))
        .some((a) => a[0] === 'create' && a[a.indexOf('--residual-of') + 1] === parent);
    if (sibling === '1' || (sibling === 'log' && earlier)) {
        console.error('Refused: HIMMEL-9499 is an open residual linked to ' + parent + ', so this create would repeat it. Nothing was filed. Pass --new-reason to file it anyway.');
        process.exit(1);
    }
}
console.log('Created HIMMEL-9500');
STUB
recovery_repo="$tmp/residual-repo"
mkdir -p "$recovery_repo"
(
    fixture_enter_git_init_dir "$recovery_repo" || exit 1
    git -c init.defaultBranch=recovery init -q
    git config user.email t@t.test
    git config user.name tester
    git config commit.gpgsign false
    printf 'recovery\n' > f.txt
    git add f.txt
    git commit -q -m recovery
) || exit 1
recovery_head="$(git -C "$recovery_repo" rev-parse HEAD)"
recovery_git="$recovery_repo/.git"
mkdir -p "$recovery_git/cr-review-rounds" "$recovery_git/cr-pending"
printf '4\n' > "$recovery_git/cr-review-rounds/recovery.round"
printf '%s %s fix\n' "$recovery_head" "$recovery_head" > "$recovery_git/cr-review-rounds/recovery.delta"
recovery_log="$tmp/residual-jira.log"
# A hardening finding with no recorded fu_why fails closed: no ticket is filed, the marker stays pending.
printf '{"kind":"finding","branch":"recovery","head":"%s","finding_id":"critic-1","severity":"imp","fu_class":"hardening","class":"reader-allowlist","artifact":"spec","perspective":"on"}\n' \
    "$recovery_head" > "$recovery_git/cr-critic-scores.jsonl"
printf 'pending\n' > "$recovery_git/cr-pending/recovery"
: > "$recovery_log"
nowhy_rc=0
nowhy_out="$(cd "$recovery_repo" && GH_PR_TITLE='fix: [HIMMEL-123] follow-up' \
    RECOVERY_JIRA_LOG="$recovery_log" bash "$fx/scripts/cr/review-round.sh" defer \
    --branch recovery --head "$recovery_head" 2>&1)" || nowhy_rc=$?
assert_eq "$nowhy_rc" 6 "hardening recovery without fu_why fails closed"
assert_has "$nowhy_out" "--fu-why <" "hardening recovery without fu_why names the --fu-why recovery"
assert_eq "$(cat "$recovery_log")" "" "hardening recovery without fu_why files nothing"
if [ -e "$recovery_git/cr-pending/recovery" ]; then pass "hardening recovery without fu_why leaves the marker pending"; else fail "hardening recovery without fu_why leaves the marker pending"; fi
# with a valid fu_why but no named override, hardening files nothing either.
printf '{"kind":"finding","branch":"recovery","head":"%s","finding_id":"critic-1","severity":"imp","fu_class":"hardening","fu_why":"no-check","class":"reader-allowlist","artifact":"spec","perspective":"on"}\n' \
    "$recovery_head" > "$recovery_git/cr-critic-scores.jsonl"
printf 'pending\n' > "$recovery_git/cr-pending/recovery"
: > "$recovery_log"
noov_rc=0
noov_out="$(cd "$recovery_repo" && GH_PR_TITLE='fix: [HIMMEL-123] follow-up' \
    RECOVERY_JIRA_LOG="$recovery_log" bash "$fx/scripts/cr/review-round.sh" defer \
    --branch recovery --head "$recovery_head" 2>&1)" || noov_rc=$?
assert_eq "$noov_rc" 6 "9498 hardening recovery without --fu-override fails closed"
assert_has "$noov_out" "--fu-override <" "9498 hardening recovery without --fu-override names the flag"
assert_eq "$(cat "$recovery_log")" "" "9498 hardening recovery without --fu-override files nothing"
assert_lacks "$(cat "$recovery_git/cr-critic-scores.jsonl")" '"verdict":"deferred"' "9498 hardening recovery without --fu-override writes no deferral"
if [ -e "$recovery_git/cr-pending/recovery" ]; then pass "9498 hardening recovery without --fu-override leaves the marker pending"; else fail "9498 hardening recovery without --fu-override leaves the marker pending"; fi
noov_bad_rc=0
(cd "$recovery_repo" && GH_PR_TITLE='fix: [HIMMEL-123] follow-up' \
    RECOVERY_JIRA_LOG="$recovery_log" bash "$fx/scripts/cr/review-round.sh" defer \
    --branch recovery --head "$recovery_head" --fu-override 'because I said so' >/dev/null 2>&1) || noov_bad_rc=$?
assert_eq "$noov_bad_rc" 6 "9498 hardening recovery with an unnamed override fails closed"
assert_eq "$(cat "$recovery_log")" "" "9498 hardening recovery with an unnamed override files nothing"
assert_has "$noov_out" "jira link <PR ticket> <plain ticket>" "9498 the refusal names the jira link recovery for a plain ticket"
for bad_override in because-i-said-so decision-abc decision-762x judge-1 DU-j3603 du-j3603-4; do
    bad_rc=0
    bad_out="$(cd "$recovery_repo" && GH_PR_TITLE='fix: [HIMMEL-123] follow-up' \
        RECOVERY_JIRA_LOG="$recovery_log" bash "$fx/scripts/cr/review-round.sh" defer \
        --branch recovery --head "$recovery_head" --fu-override "$bad_override" 2>&1)" || bad_rc=$?
    assert_eq "$bad_rc" 6 "9498 an override of the wrong shape ($bad_override) fails closed"
    assert_has "$bad_out" "jira link <PR ticket> <plain ticket>" "9498 the refusal for $bad_override names the jira link recovery"
    assert_eq "$(cat "$recovery_log")" "" "9498 an override of the wrong shape ($bad_override) files nothing"
done
# A CLI build from before --fu-override rejects the flag: defer fails closed with the CLI's message, once.
: > "$recovery_log"
old_rc=0
old_out="$(cd "$recovery_repo" && GH_PR_TITLE='fix: [HIMMEL-123] follow-up' RECOVERY_JIRA_OLD=1 \
    RECOVERY_JIRA_LOG="$recovery_log" bash "$fx/scripts/cr/review-round.sh" defer \
    --branch recovery --head "$recovery_head" --fu-override decision-762 2>&1)" || old_rc=$?
assert_eq "$old_rc" 6 "9498 an older CLI build that rejects --fu-override fails closed, it does not loop"
assert_has "$old_out" "unknown option '--fu-override'" "9498 the older CLI's own refusal reaches the worker"
assert_has "$old_out" "--defer-to <ticket>" "9498 the older-CLI failure names the --defer-to recovery"
assert_eq "$(wc -l < "$recovery_log" | tr -d ' ')" 1 "9498 the older CLI is asked once"
assert_lacks "$(cat "$recovery_git/cr-critic-scores.jsonl")" '"verdict":"deferred"' "9498 the older-CLI failure writes no deferral"
if [ -e "$recovery_git/cr-pending/recovery" ]; then pass "9498 the older-CLI failure leaves the marker pending"; else fail "9498 the older-CLI failure leaves the marker pending"; fi
# An invalid recorded fu_why yields to a valid supplied --fu-why.
printf '{"kind":"finding","branch":"recovery","head":"%s","finding_id":"critic-1","severity":"imp","fu_class":"hardening","fu_why":"bogus","class":"reader-allowlist","artifact":"spec","perspective":"on"}\n' \
    "$recovery_head" > "$recovery_git/cr-critic-scores.jsonl"
printf 'pending\n' > "$recovery_git/cr-pending/recovery"
: > "$recovery_log"
badwhy_rc=0
(cd "$recovery_repo" && GH_PR_TITLE='fix: [HIMMEL-123] follow-up' \
    RECOVERY_JIRA_LOG="$recovery_log" bash "$fx/scripts/cr/review-round.sh" defer \
    --branch recovery --head "$recovery_head" --fu-why no-check --fu-override decision-762 >/dev/null 2>&1) || badwhy_rc=$?
assert_eq "$badwhy_rc" 0 "hardening recovery with an invalid recorded fu_why takes the supplied --fu-why"
assert_has "$(cat "$recovery_log")" '"--fu-why","no-check"' "invalid recorded fu_why is replaced by the supplied one"
for recovery_spec in 'sug polish' 'imp hardening'; do
    recovery_severity="${recovery_spec%% *}"
    recovery_class="${recovery_spec#* }"
    recovery_why=()
    if [ "$recovery_class" = hardening ]; then recovery_why=(--fu-why no-check --fu-override decision-762); fi
    printf '{"kind":"finding","branch":"recovery","head":"%s","finding_id":"critic-1","severity":"%s","fu_class":"%s","class":"reader-allowlist","artifact":"spec","perspective":"on"}\n' \
        "$recovery_head" "$recovery_severity" "$recovery_class" > "$recovery_git/cr-critic-scores.jsonl"
    printf 'pending\n' > "$recovery_git/cr-pending/recovery"
    : > "$recovery_log"
    recovery_rc=0
    recovery_out="$(cd "$recovery_repo" && GH_PR_TITLE='fix: [HIMMEL-123] follow-up [HIMMEL-456]' \
        RECOVERY_JIRA_LOG="$recovery_log" bash "$fx/scripts/cr/review-round.sh" defer \
        --branch recovery --head "$recovery_head" ${recovery_why[@]+"${recovery_why[@]}"} 2>&1)" || recovery_rc=$?
    assert_eq "$recovery_rc" 0 "$recovery_class recovery dispositions without a supplied ticket"
    recovery_args="$(cat "$recovery_log")"
    if [ "$recovery_class" = hardening ]; then
        assert_has "$recovery_args" '"--fu-why","no-check"' "hardening recovery passes --fu-why to the residual verb"
        assert_has "$recovery_args" '"--fu-override","decision-762"' "9498 hardening recovery passes the named override to the residual verb"
        assert_has "$(cat "$recovery_git/cr-critic-scores.jsonl")" '"fu_why":"no-check"' "hardening recovery records fu_why on the amend"
        assert_has "$recovery_args" '"--residual-of","HIMMEL-123"' "$recovery_class recovery uses the first PR-title key"
        assert_has "$recovery_args" "\"--fu-class\",\"$recovery_class\"" "$recovery_class recovery delegates follow-up routing"
        assert_has "$recovery_args" '"--class","reader-allowlist"' "$recovery_class recovery preserves the finding class"
        assert_has "$(cat "$recovery_git/cr-critic-scores.jsonl")" '"deferred_to":"HIMMEL-9500"' "$recovery_class recovery records the created ticket"
    else
        # a polish Suggestion files nothing. The row is amended deferred with no ticket and the marker clears.
        assert_eq "$recovery_args" "" "9498 polish recovery asks the residual verb for nothing"
        assert_has "$(cat "$recovery_git/cr-critic-scores.jsonl")" '"verdict":"deferred"' "9498 polish recovery records a deferred verdict"
        assert_has "$(cat "$recovery_git/cr-critic-scores.jsonl")" '"fu_class":"polish"' "9498 polish recovery records the polish class"
        assert_has "$(cat "$recovery_git/cr-critic-scores.jsonl")" 'Polish finding noted in the PR body: no ticket filed' "9498 polish recovery records the noted reason"
        assert_lacks "$(cat "$recovery_git/cr-critic-scores.jsonl")" 'deferred_to' "9498 polish recovery names no ticket"
    fi
    if [ -e "$recovery_git/cr-pending/recovery" ]; then fail "$recovery_class recovery clears the marker"; else pass "$recovery_class recovery clears the marker"; fi
    assert_lacks "$recovery_out" 'create --type Task' "$recovery_class recovery does not print a raw-create command"
done
# A noted polish row is already dispositioned: a rerun after the amend persisted is idempotent and still clears.
printf '{"kind":"finding","branch":"recovery","head":"%s","finding_id":"critic-1","severity":"sug","fu_class":"polish","class":"reader-allowlist","artifact":"spec","perspective":"on"}\n' \
    "$recovery_head" > "$recovery_git/cr-critic-scores.jsonl"
printf 'pending\n' > "$recovery_git/cr-pending/recovery"
for note_pass in first rerun; do
    printf 'pending\n' > "$recovery_git/cr-pending/recovery"
    : > "$recovery_log"
    note_rc=0
    (cd "$recovery_repo" && GH_PR_TITLE='fix: [HIMMEL-123] follow-up' RECOVERY_JIRA_LOG="$recovery_log" \
        bash "$fx/scripts/cr/review-round.sh" defer --branch recovery --head "$recovery_head" >/dev/null 2>&1) || note_rc=$?
    assert_eq "$note_rc" 0 "9498 a polish-only round finishes on the $note_pass defer"
    if [ -e "$recovery_git/cr-pending/recovery" ]; then fail "9498 the $note_pass polish-only defer clears the marker"; else pass "9498 the $note_pass polish-only defer clears the marker"; fi
    assert_eq "$(wc -c < "$recovery_log" | tr -d ' ')" 0 "9498 the $note_pass polish-only defer never reaches Jira"
done
assert_eq "$(grep -c '"kind":"amend"' "$recovery_git/cr-critic-scores.jsonl" | tr -d ' ')" 1 "9498 the rerun of a polish-only defer adds no second amend"
# A hand-written polish amend with any other reason does not count as noted: in a delta round the Suggestion still blocks.
printf '{"kind":"finding","branch":"recovery","head":"%s","finding_id":"critic-1","severity":"sug","fu_class":"polish","class":"reader-allowlist","artifact":"spec","perspective":"on"}\n' \
    "$recovery_head" > "$recovery_git/cr-critic-scores.jsonl"
CR_LEDGER="$recovery_git/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" amend \
    --branch recovery --head "$recovery_head" --id critic-1 --artifact spec --perspective on \
    --set verdict=deferred --set fu_class=polish --set class=unattributed --set 'reason=hand-written note' \
    --reason 'hand-written polish amend' >/dev/null 2>&1 || fail "9498 seed a hand-written polish amend"
printf 'pending\n' > "$recovery_git/cr-pending/recovery"
hand_rc=0
(cd "$recovery_repo" && GH_PR_TITLE='fix: [HIMMEL-123] follow-up' RECOVERY_JIRA_LOG="$recovery_log" \
    bash "$fx/scripts/cr/review-round.sh" defer --branch recovery --head "$recovery_head" >/dev/null 2>&1) || hand_rc=$?
assert_eq "$hand_rc" 4 "9498 a hand-written polish amend with another reason still blocks in a delta round"
if [ -e "$recovery_git/cr-pending/recovery" ]; then pass "9498 the hand-written polish amend leaves the marker pending"; else fail "9498 the hand-written polish amend leaves the marker pending"; fi
delta_row() {
    printf '{"kind":"finding","branch":"recovery","head":"%s","finding_id":"critic-1","severity":"%s","fu_class":"%s","fu_why":"no-check","class":"reader-allowlist","artifact":"spec","perspective":"on"}\n' \
        "$recovery_head" "$2" "$3" > "$recovery_git/cr-critic-scores.jsonl"
    CR_LEDGER="$recovery_git/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" amend \
        --branch recovery --head "$recovery_head" --id critic-1 --artifact spec --perspective on \
        --set verdict="$4" --reason "9892 $1 fixture" >/dev/null 2>&1 || fail "9892 $1 seed the $4 amend"
    printf 'pending\n' > "$recovery_git/cr-pending/recovery"
    delta_rc=0
    (cd "$recovery_repo" && GH_PR_TITLE='fix: [HIMMEL-123] follow-up' RECOVERY_JIRA_LOG="$recovery_log" \
        bash "$fx/scripts/cr/review-round.sh" defer --branch recovery --head "$recovery_head" >/dev/null 2>&1) || delta_rc=$?
    delta_amends="$(grep -c '"kind":"amend"' "$recovery_git/cr-critic-scores.jsonl" || true)"
}
delta_row C3 crit escape fixed
assert_eq "$delta_rc" 4 "9892 C3 a fixed Critical still blocks the delta round"
delta_row C3b imp hardening fixed
assert_eq "$delta_rc" 0 "9892 C3b a fixed hardening-class Important in the delta round exits 0"
assert_eq "$delta_amends" 1 "9892 C3b writes nothing beyond the seeded amend"
delta_row C3c imp escape fixed
assert_eq "$delta_rc" 4 "9892 C3c a fixed escape-class Important still blocks the delta round"
delta_row C3d crit escape disproved
assert_eq "$delta_rc" 0 "9892 C3d the same Critical disproved exits 0"
assert_eq "$delta_amends" 1 "9892 C3d writes nothing beyond the seeded amend"
delta_row C3e imp escape disproved
assert_eq "$delta_rc" 0 "9892 C3e the same escape-class Important disproved exits 0"
assert_eq "$delta_amends" 1 "9892 C3e writes nothing beyond the seeded amend"
# A missing class is recorded in the body, never invented as a class label.
printf '{"kind":"finding","branch":"recovery","head":"%s","finding_id":"critic-unclassified","severity":"imp","fu_class":"hardening","fu_why":"no-check","text":"- [critic-unclassified]: a gap [a.sh:3]"}\n' \
    "$recovery_head" > "$recovery_git/cr-critic-scores.jsonl"
printf 'pending\n' > "$recovery_git/cr-pending/recovery"
: > "$recovery_log"
recovery_rc=0
recovery_out="$(cd "$recovery_repo" && GH_PR_TITLE='fix: [HIMMEL-123] recovery' \
    RECOVERY_JIRA_LOG="$recovery_log" bash "$fx/scripts/cr/review-round.sh" defer \
    --branch recovery --head "$recovery_head" --fu-override decision-762 2>&1)" || recovery_rc=$?
assert_eq "$recovery_rc" 0 "classless recovery files without inventing a class label"
assert_lacks "$(cat "$recovery_log")" '"--class"' "classless recovery omits the class option"
assert_has "$(cat "$recovery_log.body")" 'class: unclassified' "classless recovery records classification in the body"
assert_has "$(cat "$recovery_log.body")" '- [critic-unclassified]: a gap [a.sh:3]' "8425 a per-finding residual body carries the finding's text and location"
assert_has "$(cat "$recovery_git/cr-critic-scores.jsonl")" '"deferred_to":"HIMMEL-9500"' "classless recovery records the created ticket"
if [ -e "$recovery_git/cr-pending/recovery" ]; then fail "classless recovery clears the marker"; else pass "classless recovery clears the marker"; fi

for recovery_failure in create-failed no-parent; do
    recovery_class_id=reader-allowlist
    recovery_title='fix: [HIMMEL-123] recovery'
    recovery_create_fail=0
    case "$recovery_failure" in
        create-failed) recovery_create_fail=1 ;;
        no-parent) recovery_title='fix: recovery without a ticket' ;;
    esac
    printf '{"kind":"finding","branch":"recovery","head":"%s","finding_id":"critic-1","severity":"imp","fu_class":"hardening","fu_why":"no-check","class":"%s"}\n' \
        "$recovery_head" "$recovery_class_id" > "$recovery_git/cr-critic-scores.jsonl"
    printf 'pending\n' > "$recovery_git/cr-pending/recovery"
    : > "$recovery_log"
    recovery_rc=0
    recovery_out="$(cd "$recovery_repo" && GH_PR_TITLE="$recovery_title" \
        RECOVERY_JIRA_FAIL="$recovery_create_fail" RECOVERY_JIRA_LOG="$recovery_log" \
        bash "$fx/scripts/cr/review-round.sh" defer --branch recovery --head "$recovery_head" --fu-override decision-762 2>&1)" || recovery_rc=$?
    assert_eq "$recovery_rc" 6 "$recovery_failure recovery refuses unsafe disposition"
    assert_lacks "$(cat "$recovery_git/cr-critic-scores.jsonl")" '"verdict":"deferred"' "$recovery_failure recovery writes no terminal amend"
    if [ -e "$recovery_git/cr-pending/recovery" ]; then pass "$recovery_failure recovery keeps the marker"; else fail "$recovery_failure recovery keeps the marker"; fi
    case "$recovery_failure" in
        no-parent) assert_eq "$(wc -c < "$recovery_log" | tr -d ' ')" 0 "missing parent never invokes Jira" ;;
    esac
done
: > "$recovery_log"
printf 'pending\n' > "$recovery_git/cr-pending/recovery"
for recovery_sib_id in critic-1 critic-2; do
    printf '{"kind":"finding","branch":"recovery","head":"%s","finding_id":"%s","severity":"imp","fu_class":"hardening","fu_why":"no-check","class":"reader-allowlist"}\n' \
        "$recovery_head" "$recovery_sib_id"
done > "$recovery_git/cr-critic-scores.jsonl"
recovery_rc=0
recovery_out="$(cd "$recovery_repo" && GH_PR_TITLE='fix: [HIMMEL-123] recovery' RECOVERY_JIRA_SIBLING=log \
    RECOVERY_JIRA_LOG="$recovery_log" bash "$fx/scripts/cr/review-round.sh" defer \
    --branch recovery --head "$recovery_head" --fu-override decision-762 2>&1)" || recovery_rc=$?
assert_eq "$recovery_rc" 0 "11016 per-finding sibling files both findings ($recovery_out)"
assert_eq "$(grep -c '"create"' "$recovery_log" | tr -d ' ')" 2 "11016 per-finding sibling files exactly two residuals"
assert_has "$(cat "$recovery_log")" "\"--new-reason\",\"review-round: deferred finding critic-1 on recovery at $recovery_head; one residual per finding\"" "11016 per-finding sibling reason names critic-1"
assert_has "$(cat "$recovery_log")" "\"--new-reason\",\"review-round: deferred finding critic-2 on recovery at $recovery_head; one residual per finding\"" "11016 per-finding sibling reason names critic-2"
assert_eq "$(grep '"verdict":"deferred"' "$recovery_git/cr-critic-scores.jsonl" | grep -c '"deferred_to":"')" 2 "11016 per-finding sibling records a deferred_to row per finding"
if [ -e "$recovery_git/cr-pending/recovery" ]; then fail "11016 per-finding sibling clears the marker"; else pass "11016 per-finding sibling clears the marker"; fi
recovery_lines="$(wc -l < "$recovery_git/cr-critic-scores.jsonl" | tr -d ' ')"
printf 'pending\n' > "$recovery_git/cr-pending/recovery"
recovery_rc=0
recovery_out="$(cd "$recovery_repo" && GH_PR_TITLE='fix: [HIMMEL-123] recovery' RECOVERY_JIRA_SIBLING=log \
    RECOVERY_JIRA_LOG="$recovery_log" bash "$fx/scripts/cr/review-round.sh" defer \
    --branch recovery --head "$recovery_head" --fu-override decision-762 2>&1)" || recovery_rc=$?
assert_eq "$recovery_rc" 0 "11016 per-finding sibling rerun succeeds ($recovery_out)"
assert_eq "$(grep -c '"create"' "$recovery_log" | tr -d ' ')" 2 "11016 per-finding sibling rerun files no further residual"
assert_eq "$(wc -l < "$recovery_git/cr-critic-scores.jsonl" | tr -d ' ')" "$recovery_lines" "11016 per-finding sibling rerun writes no new amend"
# The early close: a Suggestions-only count of 2 or 3 closes the loop on a
# PR whose diff touches no pattern in the default branch's ci-trust-paths.txt.
rm -f "$recovery_git/cr-review-rounds/recovery.delta"
GH_TRUST_LIST="$HERE/../ci/ci-trust-paths.txt" GH_PR_HEAD="$recovery_head"
export GH_TRUST_LIST GH_PR_HEAD
early_reason='Suggestion deferred: a Suggestions-only round 2 or later closes the review loop on a PR that touches no CI trust path.'
early_run() { # early_run <round> <pr files> <ledger rows> <env assignment>
    printf '%s\n' "$1" > "$recovery_git/cr-review-rounds/recovery.round"
    printf '%s' "$3" > "$recovery_git/cr-critic-scores.jsonl"
    printf 'pending\n' > "$recovery_git/cr-pending/recovery"
    early_rc=0
    early_out="$(cd "$recovery_repo" && env GH_PR_FILES="$2" "$4" \
        bash "$fx/scripts/cr/review-round.sh" defer --branch recovery --head "$recovery_head" --defer-to HIMMEL-9600 2>&1)" || early_rc=$?
    early_ledger="$(cat "$recovery_git/cr-critic-scores.jsonl")"
}
early_sug="$(printf '{"kind":"finding","branch":"recovery","head":"%s","finding_id":"critic-1","severity":"sug","class":"reader-allowlist"}' "$recovery_head")"$'\n'
early_imp="$(printf '{"kind":"finding","branch":"recovery","head":"%s","finding_id":"critic-2","severity":"imp","class":"reader-allowlist"}' "$recovery_head")"$'\n'
early_marker() { if [ -e "$recovery_git/cr-pending/recovery" ]; then printf kept; else printf cleared; fi; }
for early_round in 2 3; do
    early_run "$early_round" 'docs/guide/x.md' "$early_sug" GH_X=1
    assert_eq "$early_rc" 0 "7345 a non-trust PR at round $early_round with only Suggestions closes the loop ($early_out)"
    assert_has "$early_ledger" '"deferred_to":"HIMMEL-9600"' "7345 round $early_round early close defers the Suggestion to the follow-up ticket"
    assert_has "$early_ledger" "\"reason\":\"$early_reason\"" "7345 round $early_round early close records the early-close reason"
    assert_eq "$(early_marker)" cleared "7345 round $early_round early close clears the marker"
done
# the early close reads the PR (gh pr list --head) and the repo; with the main
# token spent both ride the read token. The trust list read inside lib/go-gate.sh
# (trust_path_check, `api .../contents/scripts/ci/ci-trust-paths.txt`) is the merge gate's
# own and still uses the main token (a follow-up ticket), so the close itself may end refused here:
# the row pins review-round's reads, not the verdict.
spent_log="$tmp/spent-early.log"
: > "$spent_log"
GH_CALL_LOG="$spent_log"; export GH_CALL_LOG
early_run 2 'docs/guide/x.md' "$early_sug" GH_MAIN_SPENT=1
unset GH_CALL_LOG
assert_has "$(cat "$spent_log")" 'read pr list --head recovery' "8644 the early close resolves the PR on the read token"
assert_has "$(cat "$spent_log")" 'read repo view' "8644 the early close reads the repo on the read token"
assert_eq "$(grep '^main ' "$spent_log" | grep -v 'ci-trust-paths.txt' | cut -c1-120 | tr '\n' ';')" "" "8644 no early-close read of review-round ran on the main token"
# trust_path_check answers a hit only from an anchor checkout at its origin's
# HEAD, so the fixture anchor is one for this row.
git -C "$fx" -c init.defaultBranch=main init -q
git -C "$fx" -c user.email=t@t.test -c user.name=tester -c commit.gpgsign=false commit -q --allow-empty -m anchor
git -c init.defaultBranch=main init -q --bare "$tmp/fx-origin.git"
git -C "$fx" remote add origin "$tmp/fx-origin.git"
git -C "$fx" push -q origin main
early_run 2 $'docs/guide/x.md\nscripts/cr/review-round.sh' "$early_sug" GH_X=1
rm -rf "$fx/.git" "$tmp/fx-origin.git"
assert_eq "$early_rc" 2 "7345 a round-2 Suggestions-only PR touching a trust path does not close early"
assert_has "$early_out" 'a PR that touches no CI trust path, and PR #1 touches trust path scripts/cr/review-round.sh' "7345 the trust-path refusal comes from a trust-path hit and names the path ($early_out)"
assert_lacks "$early_out" 'refused anchor' "7345 the trust-path row reaches the hit, not an anchor refusal"
assert_lacks "$early_ledger" '"verdict":"deferred"' "7345 a trust-path PR at round 2 writes no deferral"
assert_eq "$(early_marker)" kept "7345 a trust-path PR at round 2 keeps the marker"
early_crit="$(printf '{"kind":"finding","branch":"recovery","head":"%s","finding_id":"critic-3","severity":"crit","class":"reader-allowlist"}' "$recovery_head")"$'\n'
early_run 2 'docs/guide/x.md' "$early_sug$early_imp" GH_X=1
assert_eq "$early_rc" 4 "7345 a round-2 non-trust PR with an open Important does not close early ($early_out)"
assert_lacks "$early_ledger" '"verdict":"deferred"' "7345 an open Important at round 2 defers nothing"
assert_eq "$(early_marker)" kept "7345 an open Important at round 2 keeps the marker"
early_run 2 'docs/guide/x.md' "$early_sug$early_crit" GH_X=1
assert_eq "$early_rc" 4 "7345 a round-2 non-trust PR with an open Critical does not close early ($early_out)"
assert_lacks "$early_ledger" '"verdict":"deferred"' "7345 an open Critical at round 2 defers nothing"
assert_eq "$(early_marker)" kept "7345 an open Critical at round 2 keeps the marker"
# 8425: with no open PR the local trust mode answers; this repo has no main
# branch to read the list from, so the check refuses and the cap holds.
early_run 2 'docs/guide/x.md' "$early_sug" GH_PR_NONE=1
assert_eq "$early_rc" 2 "8425 a no-PR branch whose default branch has no trust list does not close early"
assert_has "$early_out" 'a trust-path answer of none for branch recovery, and the check said: refused list cannot read branch main' "8425 the no-PR refusal comes from the local trust check ($early_out)"
assert_eq "$(early_marker)" kept "8425 a no-PR branch the local check refuses keeps the marker"
early_run 2 'docs/guide/x.md' "$early_sug" GH_PR_HEAD=0000000000000000000000000000000000000000
assert_eq "$early_rc" 2 "7345 a PR whose head is not the reviewed head does not close early"
assert_eq "$(early_marker)" kept "7345 a PR whose head moved keeps the marker"
early_run 1 'docs/guide/x.md' "$early_sug" GH_X=1
assert_eq "$early_rc" 0 "8425 a non-trust PR at round 1 with only Suggestions closes the loop ($early_out)"
assert_eq "$(early_marker)" cleared "8425 the round-1 early close on a PR clears the marker"
early_run 0 'docs/guide/x.md' "$early_sug" GH_X=1
assert_eq "$early_rc" 2 "8425 a branch with no counted round never closes early"
assert_eq "$(early_marker)" kept "8425 a branch with no counted round keeps the marker"
early_ref="$(cat "$HERE/pr-check-ref/50-step5-decision.md")"
assert_has "$early_ref" 'Fix the whole round in ONE commit and ONE push' "7345 the pr-check decision step says one commit and one push per round"
assert_has "$(cat "$HERE/../../docs/handover/worker-preface.md")" 'One push per review round' "7345 the worker preface says one push per review round"
for early_ref_file in 40-step4-crosscheck.md 48-step4.8-threads.md 50-step5-decision.md; do
    assert_has "$(cat "$HERE/pr-check-ref/$early_ref_file")" 'closes at round 1' "8425 ref $early_ref_file says a Suggestions-only round closes at round 1"
    assert_lacks "$(cat "$HERE/pr-check-ref/$early_ref_file")" 'round 2 or later' "8425 ref $early_ref_file no longer says round 2 or later"
done
assert_has "$early_ref" 'ci-trust-paths.txt' "7345 the early close names the trust-path exclusion"

# A Suggestion-only first round closes early. Any gh answer
# but exactly one open PR takes trust_path_check's local-git mode, which reads
# the trust list from the default branch (main), never from the branch.
rl1_repo="$tmp/rl1-repo"
mkdir -p "$rl1_repo"
(
    fixture_enter_git_init_dir "$rl1_repo" || exit 1
    git -c init.defaultBranch=main init -q
    git config user.email t@t.test
    git config user.name tester
    git config commit.gpgsign false
    mkdir -p scripts/ci scripts/cr docs/guide
    cp "$HERE/../ci/ci-trust-paths.txt" scripts/ci/ci-trust-paths.txt
    printf 'base\n' > docs/guide/x.md
    printf 'base\n' > scripts/cr/review-round.sh
    git add -A
    git commit -q -m 'chore: [HIMMEL-1] base'
    git checkout -q -b feat/rl1
    printf 'one\n' >> docs/guide/x.md
    git commit -q -am 'feat: [HIMMEL-700] first change'
    printf 'two\n' >> docs/guide/x.md
    git commit -q -am 'fix: [HIMMEL-800] second change'
    git checkout -q -b feat/rl1-onekey main
    printf 'one\n' >> docs/guide/x.md
    git commit -q -am 'feat: [HIMMEL-900] the only key'
    git checkout -q -b feat/rl1-nokey main
    printf 'one\n' >> docs/guide/x.md
    git commit -q -am 'chore: no ticket key'
    git checkout -q -b feat/rl1-trust main
    printf 'one\n' >> scripts/cr/review-round.sh
    git commit -q -am 'feat: [HIMMEL-700] trust change'
    git checkout -q -b feat/rl1-exempt feat/rl1-trust
    grep -v -e '^\^scripts/ci/$' -e '^\^scripts/cr/(write-verdicts' scripts/ci/ci-trust-paths.txt > list.tmp
    mv list.tmp scripts/ci/ci-trust-paths.txt
    git commit -q -am 'feat: [HIMMEL-700] drop my own trust patterns'
) || { printf 'FAIL - rl1 fixture setup\n' >&2; exit 1; }
rl1_git="$rl1_repo/.git"
rl1_log="$tmp/rl1-jira.log"
: > "$rl1_log"
rl1_sug='{"kind":"finding","branch":"@BR@","head":"@HEAD@","finding_id":"critic-1","severity":"sug","class":"reader-allowlist","text":"- [critic-1]: the allowlist\nmisses a path [docs/guide/x.md:1]"}
{"kind":"finding","branch":"@BR@","head":"@HEAD@","finding_id":"critic-2","severity":"nit"}
'
rl1_crit='{"kind":"finding","branch":"@BR@","head":"@HEAD@","finding_id":"critic-3","severity":"crit","class":"reader-allowlist"}
'
rl1_flags=(--fu-override decision-762)
rl1_run() { # rl1_run <branch> <round> <ledger rows> [<env assignment>...]
    rl1_branch="$1"
    git -C "$rl1_repo" checkout -q "$rl1_branch"
    rl1_head="$(git -C "$rl1_repo" rev-parse HEAD)"
    mkdir -p "$rl1_git/cr-review-rounds/feat" "$rl1_git/cr-pending/feat"
    printf '%s\n' "$2" > "$rl1_git/cr-review-rounds/$rl1_branch.round"
    printf '%s' "$3" | sed "s#@HEAD@#$rl1_head#g; s#@BR@#$rl1_branch#g" > "$rl1_git/cr-critic-scores.jsonl"
    printf 'pending\n' > "$rl1_git/cr-pending/$rl1_branch"
    shift 3
    rl1_rc=0
    rl1_out="$(cd "$rl1_repo" && env RECOVERY_JIRA_LOG="$rl1_log" GH_PR_NONE=1 "$@" \
        bash "$fx/scripts/cr/review-round.sh" defer --branch "$rl1_branch" --head "$rl1_head" ${rl1_flags[@]+"${rl1_flags[@]}"} 2>&1 </dev/null)" || rl1_rc=$?
    rl1_ledger="$(cat "$rl1_git/cr-critic-scores.jsonl")"
}
rl1_marker() { if [ -e "$rl1_git/cr-pending/$rl1_branch" ]; then printf kept; else printf cleared; fi; }
rl1_creates() { grep -c '"create"' "$rl1_log" | tr -d ' '; }
rl1_key() { cat "$rl1_git/cr-review-rounds/$rl1_branch.deferred-to" 2>/dev/null; }

rl1_run feat/rl1 1 "$rl1_sug"
assert_eq "$rl1_rc" 0 "8425 a round-1 Suggestion-only close with no open PR succeeds ($rl1_out)"
assert_has "$rl1_ledger" '"verdict":"deferred"' "8425 the round-1 close writes a deferred row"
assert_has "$rl1_ledger" '"fu_class":"polish"' "9498 the round-1 close keeps the polish class"
assert_has "$rl1_ledger" '"reason":"Polish finding noted in the PR body: no ticket filed (decisions 746, 762)."' "9498 the round-1 close records the noted reason"
assert_lacks "$rl1_ledger" 'deferred_to' "9498 the round-1 close of polish Suggestions names no ticket"
assert_eq "$(rl1_marker)" cleared "8425 the round-1 close clears the marker"
assert_eq "$(rl1_creates)" 0 "9498 a polish-only round files no batch residual"
assert_eq "$(wc -c < "$rl1_log" | tr -d ' ')" 0 "9498 a polish-only round never reaches Jira"
assert_eq "$(rl1_key)" "" "9498 a polish-only round remembers no batch key"

rl1_run feat/rl1 2 "$(printf '%s' "$rl1_sug" | sed 's/critic-1/critic-4/g; s/critic-2/critic-5/g')"$'\n'
assert_eq "$rl1_rc" 0 "8425 a second early close on the branch succeeds ($rl1_out)"
assert_eq "$(rl1_creates)" 0 "9498 two polish-only closes on one branch file no ticket"
assert_eq "$(wc -c < "$rl1_log" | tr -d ' ')" 0 "9498 a second polish-only close does not comment on a ticket either"
assert_eq "$(rl1_marker)" cleared "9498 the second polish-only close clears the marker"
# A rerun after the amend persisted but the marker came back: the noted row is already dispositioned, and a non-delta round still clears.
printf 'pending\n' > "$rl1_git/cr-pending/$rl1_branch"
rl1_rerun_rc=0
(cd "$rl1_repo" && env RECOVERY_JIRA_LOG="$rl1_log" GH_PR_NONE=1 \
    bash "$fx/scripts/cr/review-round.sh" defer --branch "$rl1_branch" --head "$rl1_head" ${rl1_flags[@]+"${rl1_flags[@]}"} >/dev/null 2>&1 </dev/null) || rl1_rerun_rc=$?
assert_eq "$rl1_rerun_rc" 0 "9498 a rerun of a noted polish-only close succeeds in a non-delta round"
assert_eq "$(rl1_marker)" cleared "9498 a rerun of a noted polish-only close clears the marker in a non-delta round"

for rl1_gh in 'GH_PR_JSON=[{"number":1},{"number":2}]' GH_PR_RC=1; do
    rl1_run feat/rl1 1 "$rl1_sug" "$rl1_gh"
    assert_eq "$rl1_rc" 0 "8425 $rl1_gh takes the local trust mode and closes ($rl1_out)"
    assert_has "$rl1_ledger" '"verdict":"deferred"' "8425 $rl1_gh close writes a deferred row"
done

rl1_run feat/rl1 1 "$rl1_sug$rl1_crit"
assert_eq "$rl1_rc" 4 "8425 an open Critical at round 1 still blocks ($rl1_out)"
assert_has "$rl1_out" 'remain blocking at round 1' "8425 the round-1 Critical refusal says it remains blocking"
assert_lacks "$rl1_ledger" '"verdict":"deferred"' "8425 an open Critical at round 1 writes no deferred row"
assert_eq "$(rl1_marker)" kept "8425 an open Critical at round 1 keeps the marker"

rl1_v_imp() {
    printf '{"kind":"finding","branch":"@BR@","head":"@HEAD@","finding_id":"critic-6","severity":"imp","class":"reader-allowlist"}\n'
    [ -z "${1:-}" ] || printf '{"kind":"amend","branch":"@BR@","target_head":"@HEAD@","finding_id":"critic-6","artifact":"diff","perspective":"off","set":{"verdict":"%s"}}\n' "$1"
}
rl1_fixed_imp="$(rl1_v_imp fixed)"$'\n'
rl1_fixed_crit="$(rl1_v_imp fixed | sed 's/critic-6/critic-7/g; s/"imp"/"crit"/')"$'\n'
rl1_reached() { if [ -f "$CLEAR_CALLS" ]; then grep -c '^feat/rl1$' "$CLEAR_CALLS" || true; else echo 0; fi; }
rl1_amends_for() { { printf '%s\n' "$rl1_ledger" | grep '"kind":"amend"' | grep -c "\"finding_id\":\"$1\"" || true; } | tr -d ' '; }
rl1_deferred_rows() { printf '%s\n' "$rl1_ledger" | grep '"verdict":"deferred"' || true; }
rl1_assert_settled_defer() {
    assert_eq "$rl1_rc" 0 "$1 exits 0 ($rl1_out)"
    rl1_def="$(rl1_deferred_rows)"
    assert_eq "$(printf '%s\n' "$rl1_def" | grep -c '"verdict":"deferred"' || true)" 2 "$1 writes exactly two deferred amends"
    assert_has "$rl1_def" '"finding_id":"critic-1"' "$1 defers critic-1"
    assert_has "$rl1_def" '"finding_id":"critic-2"' "$1 defers critic-2"
    assert_has "$rl1_def" '"fu_class":"polish"' "$1 records the polish class"
    assert_has "$rl1_def" 'Polish finding noted in the PR body: no ticket filed' "$1 records the noted reason"
    assert_lacks "$rl1_def" 'critic-6' "$1 writes no deferred row for the fixed Important"
    assert_lacks "$rl1_def" 'critic-7' "$1 writes no deferred row for the fixed Critical"
    assert_eq "$(rl1_reached)" "$((rl1_reached_before + 1))" "$1 reaches the marker stub once"
}
rl1_reached_before="$(rl1_reached)"
rl1_run feat/rl1 3 "$rl1_sug$rl1_fixed_imp"
rl1_assert_settled_defer "9892 R1 a fixed Important plus declined Suggestions at round 3"
assert_eq "$(rl1_amends_for critic-6)" 1 "9892 R1 the only amend for critic-6 is the seeded fixed"

rl1_reached_before="$(rl1_reached)"
rl1_run feat/rl1 1 "$rl1_sug$rl1_fixed_crit"
rl1_assert_settled_defer "9892 R2 a fixed Critical plus declined Suggestions at round 1"
assert_eq "$(rl1_amends_for critic-7)" 1 "9892 R2 the only amend for critic-7 is the seeded fixed"

rl1_reached_before="$(rl1_reached)"
rl1_run feat/rl1 3 "$rl1_fixed_imp"
assert_eq "$rl1_rc" 0 "9892 R4 a fixed Important alone exits 0 ($rl1_out)"
assert_eq "$(printf '%s\n' "$rl1_ledger" | grep -c '"kind":"amend"' || true)" 1 "9892 R4 a fixed Important alone writes no amend beyond the seeded one"
assert_eq "$(rl1_marker)" kept "9892 R4 a fixed Important alone keeps the marker"
assert_eq "$(rl1_reached)" "$rl1_reached_before" "9892 R4 a fixed Important alone calls no marker"

rl1_run feat/rl1 3 "$rl1_sug$(rl1_v_imp)"
assert_eq "$rl1_rc" 4 "9892 C1 a full-round Important with no verdict still blocks defer ($rl1_out)"
assert_has "$rl1_out" 'remain blocking at round 3: critic-6' "9892 C1 names the blocking Important"
assert_lacks "$rl1_ledger" '"verdict":"deferred"' "9892 C1 writes no deferred row"
assert_eq "$(rl1_marker)" kept "9892 C1 keeps the marker"
for rl1_v in agreed conflict unaddressed deferred; do
    rl1_run feat/rl1 3 "$rl1_sug$(rl1_v_imp "$rl1_v")"
    assert_eq "$rl1_rc" 4 "9892 C2 a full-round Important with verdict $rl1_v still blocks defer ($rl1_out)"
    assert_has "$rl1_out" 'remain blocking at round 3: critic-6' "9892 C2 verdict $rl1_v names the blocking Important"
    assert_lacks "$(rl1_deferred_rows)" '"finding_id":"critic-1"' "9892 C2 verdict $rl1_v defers no Suggestion"
    assert_eq "$(rl1_marker)" kept "9892 C2 verdict $rl1_v keeps the marker"
done

i9_note_reason='Polish finding noted in the PR body: no ticket filed (decisions 746, 762).'
i9_pr='GH_PR_JSON=[{"title":"fix: [HIMMEL-123] x"}]'
i9_f() { printf '{"kind":"finding","branch":"@BR@","head":"@HEAD@","finding_id":"%s","severity":"%s","class":"reader-allowlist","file":"docs/guide/x.md","line":1,"text":"- [%s]: a 9511 finding [docs/guide/x.md:1]"%s}\n' "$1" "$2" "$1" "${3:+,$3}"; }
i9_a() { printf '{"kind":"amend","branch":"@BR@","target_head":"@HEAD@","finding_id":"%s","artifact":"diff","perspective":"off","set":{%s}}\n' "$1" "$2"; }
i9_calls() { { grep -c "^\[\"$1\"" "$2" || true; } | tr -d ' '; }
i9_amends() { { printf '%s\n' "$1" | grep -c '"kind":"amend"' || true; } | tr -d ' '; }
i9_run() { : > "$rl1_log"; rm -f "$rl1_log.comment"; rl1_run "$@"; }
i9_delta() {
    printf '4\n' > "$recovery_git/cr-review-rounds/recovery.round"
    printf '%s %s fix\n' "$recovery_head" "$recovery_head" > "$recovery_git/cr-review-rounds/recovery.delta"
    printf '%s' "$1" | sed "s#@HEAD@#$recovery_head#g; s#@BR@#recovery#g" > "$recovery_git/cr-critic-scores.jsonl"
    printf 'pending\n' > "$recovery_git/cr-pending/recovery"
    : > "$recovery_log"
    shift
    i9_rc=0
    i9_out="$(cd "$recovery_repo" && env JIRA_PROJECT_KEY=HIMMEL GH_PR_TITLE='fix: [HIMMEL-123] x' RECOVERY_JIRA_LOG="$recovery_log" \
        bash "$fx/scripts/cr/review-round.sh" defer --branch recovery --head "$recovery_head" "$@" 2>&1 </dev/null)" || i9_rc=$?
    i9_ledger="$(cat "$recovery_git/cr-critic-scores.jsonl")"
}

rl1_flags=()
i9_gh_log="$tmp/9511-gh.log"
: > "$i9_gh_log"
i9_run feat/rl1 1 "$(i9_f critic-1 sug)"$'\n' JIRA_PROJECT_KEY=HIMMEL "$i9_pr" GH_CALL_LOG="$i9_gh_log"
assert_eq "$rl1_rc" 0 "9511 I1 a noted polish row exits 0 ($rl1_out)"
assert_eq "$(i9_calls comment "$rl1_log")" 1 "9511 I1 a noted polish row has a polish-noted comment on the PR ticket"
assert_has "$(cat "$rl1_log")" '["comment","HIMMEL-123","--comment-file"' "9511 I1 the note goes on the PR title's ticket"
assert_has "$(cat "$rl1_log.comment" 2>/dev/null)" "polish-noted: feat/rl1 $rl1_head" "9511 I1 the note's line 1 names the branch and head"
assert_has "$(cat "$rl1_log.comment" 2>/dev/null)" '- critic-1 docs/guide/x.md:1 [sug, class default]: - [critic-1]: a 9511 finding' "9511 I1 the note names critic-1"
assert_has "$(cat "$i9_gh_log")" 'read pr list --head feat/rl1 --state open --json title -q .[].title' "9511 I1 the note's PR lookup rides the read token"
assert_has "$rl1_ledger" "$i9_note_reason" "9511 I1 the row is still noted in the ledger"

printf 'JIRA_PROJECT_KEY=HIMMEL\n' > "$rl1_repo/.env"
i9_run feat/rl1 1 "$(i9_f critic-1 sug)"$'\n' "$i9_pr"
rm -f "$rl1_repo/.env"
assert_eq "$rl1_rc" 0 "9511 I1 the key only in .env exits 0 ($rl1_out)"
assert_has "$(cat "$rl1_log")" '["comment","HIMMEL-123","--comment-file"' "9511 I1 the key only in .env still posts the note"

rl1_flags=(--fu-override decision-762)
i9_run feat/rl1 2 "$(i9_f critic-8 imp)"$'\n'"$(i9_a critic-8 '"pre_existing":true')"$'\n'"$(i9_a critic-8 '"fu_class":"hardening","fu_why":"no-check"')"$'\n'"$(i9_f critic-1 sug)"$'\n' \
    JIRA_PROJECT_KEY=HIMMEL "$i9_pr" RECOVERY_JIRA_COMMENT_FAIL=1
assert_eq "$rl1_rc" 6 "9511 I1 a failed note in a mixed hardening and polish run exits 6 ($rl1_out)"
assert_eq "$(i9_calls create "$rl1_log")" 0 "9511 I1 a failed note in a mixed hardening and polish run files nothing"
assert_eq "$(i9_amends "$rl1_ledger")" 2 "9511 I1 a failed note in a mixed hardening and polish run amends nothing"
assert_eq "$(rl1_marker)" kept "9511 I1 a failed note keeps the marker"

rl1_flags=()
i9_run feat/rl1 1 "$(i9_f critic-6 imp)"$'\n'"$(i9_a critic-6 '"severity":"sug"')"$'\n' JIRA_PROJECT_KEY=HIMMEL "$i9_pr"
assert_eq "$rl1_rc" 4 "9511 I2 an Important amended to sug is not noted as polish ($rl1_out)"
assert_has "$rl1_out" 'remain blocking at round 1: critic-6' "9511 I2 the downgraded Important is listed blocking"
assert_eq "$(i9_amends "$rl1_ledger")" 1 "9511 I2 the downgraded Important gets no note amend"
assert_eq "$(i9_calls comment "$rl1_log")" 0 "9511 I2 the downgraded Important gets no comment"

rl1_flags=(--fu-override decision-762)
i9_run feat/rl1 1 "$(i9_f critic-6 imp)"$'\n'"$(i9_a critic-6 '"fu_class":"hardening","fu_why":"no-check"')"$'\n' JIRA_PROJECT_KEY=HIMMEL "$i9_pr"
assert_eq "$rl1_rc" 4 "9511 I2 an un-downgraded Important with --fu-override still blocks at round 1 ($rl1_out)"
assert_has "$rl1_out" 'remain blocking at round 1: critic-6' "9511 I2 the un-downgraded Important is listed blocking"

i9_delta "$(i9_f critic-1 imp '"fu_class":"polish"')"$'\n'
assert_eq "$i9_rc" 4 "9511 I2 an un-downgraded delta Important classed polish is refused as at base ($i9_out)"
assert_has "$i9_out" 'Important finding(s) in the delta round need an explicit fu_class amend' "9511 I2 the un-downgraded delta Important is unclassified"

i9_delta "$(i9_f critic-1 imp '"fu_class":"polish"')"$'\n'"$(i9_a critic-1 '"severity":"sug"')"$'\n'
assert_eq "$i9_rc" 4 "9511 I2 a delta Important amended to sug is routed as an Important ($i9_out)"
assert_has "$i9_out" 'Important finding(s) in the delta round need an explicit fu_class amend before they can be deferred: critic-1' "9511 I2 the downgraded delta Important is unclassified"
assert_lacks "$i9_ledger" "$i9_note_reason" "9511 I2 the downgraded delta Important is not noted"

i9_run feat/rl1 1 "$(i9_f critic-7 crit)"$'\n'"$(i9_a critic-7 '"severity":"sug","fu_class":"hardening","fu_why":"no-check"')"$'\n' JIRA_PROJECT_KEY=HIMMEL "$i9_pr"
assert_eq "$rl1_rc" 4 "9511 I2 a Critical amended to sug blocks ($rl1_out)"
assert_has "$rl1_out" 'remain blocking at round 1: critic-7' "9511 I2 the downgraded Critical is listed blocking"
assert_eq "$(i9_calls create "$rl1_log")" 0 "9511 I2 the downgraded Critical files nothing"

i9_run feat/rl1 1 "$(i9_f critic-7 crit)"$'\n'"$(i9_a critic-7 '"verdict":"deferred","deferred_to":"ABC-456","reason":"tracked by hand"')"$'\n' JIRA_PROJECT_KEY=HIMMEL "$i9_pr"
assert_eq "$rl1_rc" 0 "9511 I2 a hand-made tracked deferral of a Critical settles as at base ($rl1_out)"

i9_run feat/rl1 1 "$(i9_f critic-6 imp)"$'\n'"$(i9_a critic-6 "\"severity\":\"sug\",\"verdict\":\"deferred\",\"fu_class\":\"polish\",\"reason\":\"$i9_note_reason\"")"$'\n' JIRA_PROJECT_KEY=HIMMEL "$i9_pr"
assert_eq "$rl1_rc" 4 "9511 I2 a hand-written note on a downgraded Important is not settled by defer ($rl1_out)"
assert_has "$rl1_out" 'remain blocking at round 1: critic-6' "9511 I2 the hand-noted downgraded Important is listed blocking"

rl1_flags=()
i9_run feat/rl1 1 "$(i9_f critic-1 sug '"fu_class":"escape"')"$'\n' JIRA_PROJECT_KEY=HIMMEL "$i9_pr"
assert_eq "$rl1_rc" 4 "9511 I3 a non-delta escape Suggestion blocks ($rl1_out)"
assert_has "$rl1_out" 'critic-1' "9511 I3 the escape Suggestion is named"
assert_lacks "$rl1_ledger" "$i9_note_reason" "9511 I3 the escape Suggestion is not noted"

i9_run feat/rl1 1 "$(i9_f critic-1 sug '"fu_class":"escape"')"$'\n'"$(i9_a critic-1 '"verdict":"agreed"')"$'\n' JIRA_PROJECT_KEY=HIMMEL "$i9_pr"
assert_eq "$rl1_rc" 4 "9511 I3 an agreed escape Suggestion blocks ($rl1_out)"

git -C "$rl1_repo" checkout -q feat/rl1
i9_tip="$(git -C "$rl1_repo" rev-parse HEAD)"
i9_base="$(git -C "$rl1_repo" rev-parse HEAD~1)"
printf '1\n' > "$rl1_git/cr-review-rounds/feat/rl1.round"
printf '%s\n%s\n' "$(i9_f critic-1 sug '"fingerprint":"fp-9511"')" "$(i9_a critic-1 '"verdict":"agreed"')" \
    | sed "s#@HEAD@#$i9_base#g; s#@BR@#feat/rl1#g" > "$rl1_git/cr-critic-scores.jsonl"
printf 'pending\n' > "$rl1_git/cr-pending/feat/rl1"
: > "$rl1_log"
i9_rc=0
i9_out="$(cd "$rl1_repo" && env RECOVERY_JIRA_LOG="$rl1_log" JIRA_PROJECT_KEY=HIMMEL "$i9_pr" \
    bash "$fx/scripts/cr/review-round.sh" defer --branch feat/rl1 --head "$i9_base" 2>&1 </dev/null)" || i9_rc=$?
assert_eq "$i9_rc" 0 "9511 I3 an agreed polish Suggestion's defer exits as at base ($i9_out)"
assert_eq "$(i9_amends "$(cat "$rl1_git/cr-critic-scores.jsonl")")" 1 "9511 I3 an agreed polish Suggestion stays unamended by defer"
assert_eq "$(wc -c < "$rl1_log" | tr -d ' ')" 0 "9511 I3 an agreed polish Suggestion posts no note"
i9_promote="$(cd "$rl1_repo" && bash "$fx/scripts/cr/review-round.sh" promote --check --branch feat/rl1 --head "$i9_tip" 2>&1 </dev/null)" || true
assert_has "$i9_promote" "would-promote critic-1@" "9511 I3 an agreed polish Suggestion stays as at base for promote"

i9_run feat/rl1 2 "$(i9_f critic-8 imp)"$'\n'"$(i9_a critic-8 '"pre_existing":true')"$'\n'"$(i9_a critic-8 '"fu_class":"polish"')"$'\n'"$(i9_a critic-8 '"severity":"sug"')"$'\n' JIRA_PROJECT_KEY=HIMMEL "$i9_pr"
assert_eq "$rl1_rc" 6 "9511 I2 a downgraded pre-existing polish Important is refused at round 2 ($rl1_out)"
assert_has "$rl1_out" 'classed polish cannot be noted without a ticket: critic-8' "9511 I2 the refusal is the polish_unnotable message"
assert_eq "$(i9_calls comment "$rl1_log")" 0 "9511 I2 the refused pre-existing Important gets no note"
assert_eq "$(i9_amends "$rl1_ledger")" 3 "9511 I2 the refused pre-existing Important gets no amend"

i9_delta "$(i9_f critic-1 sug '"fu_class":"hardening","fu_why":"no-check"')"$'\n'
assert_eq "$i9_rc" 6 "9511 I3 a delta-round hardening Suggestion without --fu-override exits 6 ($i9_out)"
assert_has "$i9_out" '--fu-override <' "9511 I3 a delta-round hardening Suggestion names the override"
i9_delta "$(i9_f critic-1 sug '"fu_class":"hardening","fu_why":"no-check"')"$'\n' --fu-override decision-762
assert_has "$(cat "$recovery_log")" '"--fu-class","hardening"' "9511 I3 a delta-round hardening Suggestion takes the override road"
rm -f "$recovery_git/cr-review-rounds/recovery.delta"

i9_run feat/rl1 1 "$(i9_f critic-1 sug)"$'\n' TRACKER=local
assert_eq "$rl1_rc" 0 "9511 I7 a local-tracker repo notes as at base ($rl1_out)"
assert_eq "$(wc -c < "$rl1_log" | tr -d ' ')" 0 "9511 I7 a local-tracker repo makes no Jira call"
assert_has "$rl1_ledger" "$i9_note_reason" "9511 I7 a local-tracker repo writes the note row"

i9_run feat/rl1 1 "$(i9_f critic-1 sug '"fu_class":"hardening","fu_why":"no-check"')"$'\n' TRACKER=local
assert_eq "$rl1_rc" 0 "9511 I7 a local-tracker hardening Suggestion is noted as at base ($rl1_out)"
assert_has "$rl1_ledger" "$i9_note_reason" "9511 I7 a local-tracker hardening Suggestion writes the note row"
assert_eq "$(wc -c < "$rl1_log" | tr -d ' ')" 0 "9511 I7 a local-tracker hardening Suggestion makes no Jira call"

i9_run feat/rl1 1 "$(i9_f critic-1 sug)"$'\n' TRACKER=bogus
assert_eq "$rl1_rc" 6 "9511 D4 a tracker resolver error exits 6 ($rl1_out)"
assert_eq "$(i9_amends "$rl1_ledger")" 0 "9511 D4 a tracker resolver error amends nothing"

rl1_flags=(--defer-to HIMMEL-456)
i9_run feat/rl1 1 "$(i9_f critic-1 sug)"$'\n' JIRA_PROJECT_KEY=HIMMEL "$i9_pr"
assert_eq "$rl1_rc" 0 "9511 D4 a --defer-to run exits 0 ($rl1_out)"
assert_has "$rl1_ledger" '"deferred_to":"HIMMEL-456"' "9511 D4 a --defer-to run attaches the row to HIMMEL-456"
assert_eq "$(i9_calls comment "$rl1_log")" 0 "9511 D4 a --defer-to run posts no polish note"

rl1_flags=()
i9_run feat/rl1 1 "$(i9_f critic-1 sug '"fu_class":"hardening","fu_why":"no-check"')"$'\n' JIRA_PROJECT_KEY=HIMMEL "$i9_pr"
assert_eq "$rl1_rc" 6 "9511 I3 a non-delta hardening Suggestion without --fu-override exits 6 ($rl1_out)"
assert_has "$rl1_out" '--fu-override <' "9511 I3 a non-delta hardening Suggestion names the override"
rl1_flags=(--fu-override decision-762)
i9_run feat/rl1 1 "$(i9_f critic-1 sug '"fu_class":"hardening","fu_why":"no-check"')"$'\n' JIRA_PROJECT_KEY=HIMMEL "$i9_pr"
assert_has "$(cat "$rl1_log")" '"--fu-class","hardening"' "9511 I3 a non-delta hardening Suggestion takes the override road"

rl1_flags=()
i9_run feat/rl1 1 "$(i9_f critic-1 sug '"fu_class":"hardening","fu_why":"no-check"')"$'\n'"$(i9_a critic-1 '"verdict":"agreed"')"$'\n' JIRA_PROJECT_KEY=HIMMEL "$i9_pr"
assert_eq "$rl1_rc" 6 "9511 I3 an agreed hardening Suggestion takes the override road ($rl1_out)"

i9_run feat/rl1 1 "$(i9_f critic-1 sug)"$'\n'"$(i9_a critic-1 "\"verdict\":\"deferred\",\"fu_class\":\"polish\",\"reason\":\"$i9_note_reason\"")"$'\n' JIRA_PROJECT_KEY=HIMMEL "$i9_pr"
assert_eq "$rl1_rc" 0 "9511 legacy noted row stays settled ($rl1_out)"
assert_eq "$(wc -c < "$rl1_log" | tr -d ' ')" 0 "9511 legacy noted row posts nothing"
rl1_flags=(--fu-override decision-762)
rm -f "$rl1_git/cr-review-rounds/feat/rl1.deferred-to"
: > "$rl1_log"

# I1 and I4: only the structured pre_existing field (an amend row
# the tagger writes) lets defer defer an Important, at rounds 2 and 3, to the
# branch's batch residual. A Critical never is, and an Important whose text
# merely says [pre-existing] still blocks.
rl1_pre_reason='Important finding deferred: the cited code is older than this PR (tagged pre-existing).'
rl1_pre_imp='{"kind":"finding","branch":"@BR@","head":"@HEAD@","finding_id":"critic-8","severity":"imp","class":"reader-allowlist","text":"- [critic-8]: old helper ignores errors [docs/guide/x.md:1]"}
'
rl1_pre_amend() { printf '{"kind":"amend","branch":"@BR@","target_head":"@HEAD@","finding_id":"%s","artifact":"diff","perspective":"off","set":{"pre_existing":true}}\n' "$1"; }
rl1_reached_before="$(rl1_reached)"
rl1_run feat/rl1 3 "$rl1_sug$rl1_fixed_imp"$'\n'"$(rl1_pre_amend critic-6)"$'\n'
rl1_assert_settled_defer "9892 R1p a fixed pre-existing-tagged Important plus declined Suggestions at round 3"
assert_eq "$(rl1_amends_for critic-6)" 2 "9892 R1p critic-6 keeps only its seeded fixed and pre_existing amends"
# The adjudicator's own class for the finding (and, for hardening, its fu_why).
# The leading newline keeps it a row of its own after a $(...) that lost its last one.
rl1_class_amend() { printf '\n{"kind":"amend","branch":"@BR@","target_head":"@HEAD@","finding_id":"%s","artifact":"diff","perspective":"off","set":{"fu_class":"%s"%s}}\n' "$1" "$2" "${3:+,\"fu_why\":\"$3\"}"; }
rl1_text_imp='{"kind":"finding","branch":"@BR@","head":"@HEAD@","finding_id":"critic-9","severity":"imp","class":"reader-allowlist","text":"- [critic-9]: [pre-existing] old helper ignores errors [pre-existing] [docs/guide/x.md:1]"}
'
# an Important classed polish cannot be noted without a ticket (the marker gate wants one
# for every Critical/Important deferral) and polish is never filed, so defer refuses and names both roads.
rl1_creates_before="$(rl1_creates)"
rl1_run feat/rl1 2 "$rl1_pre_imp$(rl1_pre_amend critic-8)$(rl1_class_amend critic-8 polish)"
assert_eq "$rl1_rc" 6 "9498 a pre-existing Important classed polish is refused, not filed ($rl1_out)"
assert_has "$rl1_out" 'cannot be noted without a ticket' "9498 the polish-Important refusal says why"
assert_has "$rl1_out" '--defer-to <plain ticket>' "9498 the polish-Important refusal names the plain-ticket road"
assert_has "$rl1_out" 'jira link <PR ticket> <plain ticket>' "9498 the polish-Important refusal names the jira link step"
assert_has "$rl1_out" 'critic-8' "9498 the polish-Important refusal names the finding"
assert_eq "$(rl1_creates)" "$rl1_creates_before" "9498 the polish-Important refusal files nothing"
assert_lacks "$rl1_ledger" '"verdict":"deferred"' "9498 the polish-Important refusal writes no deferral"
assert_eq "$(rl1_marker)" kept "9498 the polish-Important refusal keeps the marker"
rl1_flags=(--defer-to HIMMEL-9500)
rl1_run feat/rl1 2 "$rl1_pre_imp$(rl1_pre_amend critic-8)$(rl1_class_amend critic-8 polish)"
rl1_flags=(--fu-override decision-762)
assert_eq "$rl1_rc" 0 "8429 a pre-existing Important at round 2 is deferred to a ticket the worker named ($rl1_out)"
assert_has "$rl1_ledger" '"verdict":"deferred"' "8429 the pre-existing Important gets a deferred amend row"
assert_has "$rl1_ledger" '"deferred_to":"HIMMEL-9500"' "8429 it is deferred to the named ticket"
rl1_deferral="$(printf '%s\n' "$rl1_ledger" | grep '"verdict":"deferred"')"
assert_has "$rl1_deferral" '"fu_class":"polish"' "8429 it keeps the polish class its adjudicator gave it"
assert_has "$rl1_ledger" "\"reason\":\"$rl1_pre_reason\"" "8429 the deferral says why: the code predates the PR"
assert_has "$rl1_ledger" '"severity":"imp"' "8429 the finding keeps severity imp (I4)"
assert_lacks "$rl1_ledger" '"severity":"sug"' "8429 nothing lowers the finding to a Suggestion (I4)"
assert_eq "$(rl1_marker)" cleared "8429 the pre-existing deferral clears the marker"
assert_eq "$(rl1_creates)" "$rl1_creates_before" "9498 a named --defer-to files nothing"
rl1_flags=(--defer-to HIMMEL-9500)
rl1_run feat/rl1 3 "$rl1_pre_imp$(rl1_pre_amend critic-8)$(rl1_class_amend critic-8 polish)"
rl1_flags=(--fu-override decision-762)
assert_eq "$rl1_rc" 0 "8429 a pre-existing Important at round 3 is deferred ($rl1_out)"
# The finding's own class decides; none is forced. Hardening is kept, escape-class
# is fixed in the PR (it blocks), and no class at all cannot be told from escape.
rl1_run feat/rl1 2 "$rl1_pre_imp$(rl1_pre_amend critic-8)$(rl1_class_amend critic-8 hardening no-check)"
assert_eq "$rl1_rc" 0 "8429 a pre-existing hardening Important is deferred ($rl1_out)"
rl1_deferral="$(printf '%s\n' "$rl1_ledger" | grep '"verdict":"deferred"')"
assert_has "$rl1_deferral" '"fu_class":"hardening"' "8429 the deferral keeps the hardening class, it is not forced to polish"
assert_lacks "$rl1_deferral" '"fu_class":"polish"' "8429 the deferral of a hardening Important is not polish"
assert_eq "$(rl1_creates)" "$((rl1_creates_before + 1))" "8425 one batch residual is filed for the hardening Important"
rl1_args="$(tail -n 1 "$rl1_log")"
assert_has "$rl1_args" '"--residual-of","HIMMEL-700"' "8425 with no PR and two keys the parent is the first commit's key"
assert_has "$rl1_args" '"--fu-override","decision-762"' "9498 the batch residual carries the named override"
assert_has "$(cat "$rl1_log.body")" '1. critic-8 (class: reader-allowlist)' "8425 the batch body lists the finding with its class"
assert_has "$(cat "$rl1_log.body")" '   - [critic-8]: old helper ignores errors [docs/guide/x.md:1]' "8425 the batch body carries each finding's text and location on one line"
assert_eq "$(rl1_key)" HIMMEL-9500 "8425 the batch key is remembered in .deferred-to"
# A later close on the branch reuses the remembered ticket and comments on it.
rl1_pre_imp11="$(printf '%s' "$rl1_pre_imp" | sed 's/critic-8/critic-11/g')"$'\n'
rl1_hard11="$rl1_pre_imp11$(rl1_pre_amend critic-11)$(rl1_class_amend critic-11 hardening no-check)"
rl1_run feat/rl1 3 "$rl1_hard11"
assert_eq "$rl1_rc" 0 "8425 a second close on the branch succeeds ($rl1_out)"
assert_eq "$(rl1_creates)" "$((rl1_creates_before + 1))" "8425 two closes on one branch file one ticket"
assert_has "$rl1_ledger" '"deferred_to":"HIMMEL-9500"' "8425 the second close reuses the remembered key"
assert_has "$(tail -n 1 "$rl1_log")" '["comment","HIMMEL-9500","--comment-file",' "8425 the second close comments on the remembered ticket"
assert_has "$(cat "$rl1_log.comment")" '1. critic-11 (class: reader-allowlist)' "8425 the reuse comment lists the second close's findings"
rl1_pre_imp12="$(printf '%s' "$rl1_pre_imp" | sed 's/critic-8/critic-12/g')"$'\n'
rl1_run feat/rl1 3 "$rl1_pre_imp12$(rl1_pre_amend critic-12)$(rl1_class_amend critic-12 hardening no-check)" RECOVERY_JIRA_COMMENT_FAIL=1
assert_eq "$rl1_rc" 6 "8425 a failed reuse comment fails closed ($rl1_out)"
assert_has "$rl1_out" 'rerun the same command to retry the comment' "8425 a failed reuse comment names the rerun recovery"
assert_lacks "$rl1_ledger" '"verdict":"deferred"' "8425 a failed reuse comment writes no deferred row"
assert_eq "$(rl1_marker)" kept "8425 a failed reuse comment keeps the marker"
assert_eq "$(rl1_creates)" "$((rl1_creates_before + 1))" "8425 a failed reuse comment files no ticket"
rm -f "$rl1_git/cr-review-rounds/feat/rl1.deferred-to"
rl1_run feat/rl1 2 "$rl1_pre_imp$(rl1_pre_amend critic-8)$(rl1_class_amend critic-8 hardening no-check)" RECOVERY_JIRA_SIBLING=1
assert_eq "$rl1_rc" 0 "11016 batch sibling files past an open sibling ($rl1_out)"
assert_eq "$(rl1_marker)" cleared "11016 batch sibling clears the marker"
assert_eq "$(rl1_key)" HIMMEL-9500 "11016 batch sibling remembers the filed key"
assert_has "$(tail -n 1 "$rl1_log")" "\"--new-reason\",\"review-round: early-close batch residual for feat/rl1 at $rl1_head; no batch key was remembered for this branch\"" "11016 batch sibling create carries the new-reason"
rm -f "$rl1_git/cr-review-rounds/feat/rl1.deferred-to"
rl1_run feat/rl1 2 "$rl1_pre_imp$(rl1_pre_amend critic-8)$(rl1_class_amend critic-8 hardening no-check)" RECOVERY_JIRA_FAIL=1
assert_eq "$rl1_rc" 6 "11016 batch create-failed fails closed ($rl1_out)"
assert_eq "$(rl1_marker)" kept "11016 batch create-failed keeps the marker"
assert_lacks "$rl1_ledger" '"verdict":"deferred"' "11016 batch create-failed writes no deferred row"
assert_eq "$(rl1_key)" "" "11016 batch create-failed remembers no key"
printf 'HIMMEL-9500\n' > "$rl1_git/cr-review-rounds/feat/rl1.deferred-to" || fail "11016 the key restore could not write the remembered key"
# A polish Suggestion beside a hardening Important is noted; only the Important reaches the batch.
rl1_sug13='{"kind":"finding","branch":"@BR@","head":"@HEAD@","finding_id":"critic-13","severity":"sug","class":"reader-allowlist","text":"- [critic-13]: wording"}
'
rl1_run feat/rl1 3 "$rl1_sug13$rl1_pre_imp12$(rl1_pre_amend critic-12)$(rl1_class_amend critic-12 hardening no-check)"
assert_eq "$rl1_rc" 0 "9498 a polish Suggestion beside a hardening Important finishes ($rl1_out)"
assert_lacks "$(cat "$rl1_log.comment")" 'critic-13' "9498 the polish Suggestion is not listed on the batch ticket"
assert_has "$(printf '%s\n' "$rl1_ledger" | grep 'critic-13' | grep '"verdict":"deferred"')" 'Polish finding noted in the PR body' "9498 the polish Suggestion is noted, not filed"
assert_lacks "$(printf '%s\n' "$rl1_ledger" | grep 'critic-13' | grep '"verdict":"deferred"')" 'deferred_to' "9498 the noted Suggestion names no ticket"
assert_has "$(printf '%s\n' "$rl1_ledger" | grep 'critic-12' | grep '"verdict":"deferred"')" '"deferred_to":"HIMMEL-9500"' "9498 the hardening Important still goes to the batch ticket"
rl1_run feat/rl1 2 "$rl1_pre_imp$(rl1_pre_amend critic-8)$(rl1_class_amend critic-8 escape)"
assert_eq "$rl1_rc" 4 "8429 a pre-existing escape-class Important still blocks ($rl1_out)"
assert_has "$rl1_out" 'critic-8' "8429 the blocking escape-class Important is named"
assert_lacks "$rl1_ledger" '"verdict":"deferred"' "8429 an escape-class Important is never deferred by the pre_existing field"
assert_eq "$(rl1_marker)" kept "8429 an escape-class pre-existing Important keeps the marker"
rl1_run feat/rl1 2 "$rl1_pre_imp$(rl1_pre_amend critic-8)"
assert_eq "$rl1_rc" 4 "8429 a pre-existing Important with no class of its own is not deferred ($rl1_out)"
assert_has "$rl1_out" 'fu_class' "8429 the refusal asks for a fu_class amend"
assert_has "$rl1_out" 'critic-8' "8429 the unclassified Important is named"
assert_lacks "$rl1_ledger" '"verdict":"deferred"' "8429 an unclassified pre-existing Important defers nothing"
rl1_run feat/rl1 2 "$rl1_crit$(rl1_pre_amend critic-3)"
assert_eq "$rl1_rc" 4 "8429 a Critical carrying the pre_existing field still blocks (I1) ($rl1_out)"
assert_has "$rl1_out" 'critic-3' "8429 the blocking Critical is named"
assert_lacks "$rl1_ledger" '"verdict":"deferred"' "8429 a Critical is never deferred by the pre_existing field (I1)"
assert_eq "$(rl1_marker)" kept "8429 an open Critical keeps the marker"
rl1_run feat/rl1 2 "$rl1_text_imp"
assert_eq "$rl1_rc" 4 "8429 an Important whose text merely says [pre-existing] still blocks ($rl1_out)"
assert_has "$rl1_out" 'critic-9' "8429 the text-only Important is named as blocking"
assert_lacks "$rl1_ledger" '"verdict":"deferred"' "8429 a [pre-existing] in the text defers nothing"
rl1_run feat/rl1 2 "$rl1_pre_imp$rl1_text_imp$(rl1_pre_amend critic-8)$(rl1_class_amend critic-8 polish)"
assert_eq "$rl1_rc" 4 "8429 a text-only Important beside a pre-existing one still blocks ($rl1_out)"
assert_lacks "$rl1_out" 'critic-8' "8429 only the untagged Important blocks"
assert_lacks "$rl1_ledger" '"verdict":"deferred"' "8429 nothing is deferred while an untagged Important is open"
rl1_run feat/rl1 1 "$rl1_pre_imp$(rl1_pre_amend critic-8)"
assert_eq "$rl1_rc" 4 "8429 the field defers nothing at round 1 (the tagger runs at rounds 2 and 3 only) ($rl1_out)"
rl1_run feat/rl1 4 "$rl1_pre_imp$(rl1_pre_amend critic-8)"
assert_eq "$rl1_rc" 4 "8429 the field defers nothing at round 4 ($rl1_out)"
assert_lacks "$rl1_ledger" '"verdict":"deferred"' "8429 rounds 1 and 4 write no deferral for a pre_existing Important"
rm -f "$rl1_git/cr-review-rounds/feat/rl1.deferred-to"
git -C "$rl1_repo" checkout -q feat/rl1
printf '%s tests 0\n' "$(git -C "$rl1_repo" rev-parse HEAD)" > "$rl1_git/cr-review-rounds/feat/rl1.scope"
rl1_run feat/rl1 1 "$rl1_pre_imp$(rl1_pre_amend critic-8)$(rl1_class_amend critic-8 hardening no-check)"
assert_eq "$rl1_rc" 0 "10578 defer-pre-ok-scope: a free increment round at .round 1 defers a pre-existing Important ($rl1_out)"
assert_has "$rl1_ledger" 'the cited code is older than this PR (tagged pre-existing)' "10578 defer-pre-ok-scope: the deferral is the pre-existing one"
rm -f "$rl1_git/cr-review-rounds/feat/rl1.deferred-to"
printf '%s work 1\n' "$(git -C "$rl1_repo" rev-parse HEAD)" > "$rl1_git/cr-review-rounds/feat/rl1.scope"
rl1_flags=(--fu-override decision-762 --defer-to "${_TK}9000")
rl1_run feat/rl1 3 "$rl1_pre_imp$(rl1_pre_amend critic-8)$(rl1_class_amend critic-8 hardening no-check)"
rl1_flags=(--fu-override decision-762)
assert_eq "$rl1_rc" 0 "10578 defer-pre-ok-scope: a round past the cap at .round 3 defers through the delta path ($rl1_out)"
assert_has "$rl1_ledger" 'Finding deferred in the one delta round' "10578 defer-pre-ok-scope: the deferral carries the delta-round reason"
assert_lacks "$rl1_ledger" 'the cited code is older than this PR (tagged pre-existing)' "10578 defer-pre-ok-scope: a round past the cap at .round 3 never takes the pre-existing path ($rl1_out)"
rm -f "$rl1_git/cr-review-rounds/feat/rl1.scope" "$rl1_git/cr-review-rounds/feat/rl1.deferred-to"

# A batch that holds a hardening finding is filed with that class and its reason,
# not as polish. One with no valid reason files nothing and keeps the marker.
rm -f "$rl1_git/cr-review-rounds/feat/rl1.deferred-to"
rl1_run feat/rl1 2 "$rl1_pre_imp$(rl1_pre_amend critic-8)$(rl1_class_amend critic-8 hardening no-check)"
assert_eq "$rl1_rc" 0 "8429 a new batch holding a hardening Important is filed ($rl1_out)"
rl1_args="$(tail -n 1 "$rl1_log")"
assert_has "$rl1_args" '"--title","Review follow-ups for feat/rl1"' "8429 the batch with a hardening Important is the branch's batch residual"
assert_has "$rl1_args" '"--fu-class","hardening"' "8429 a batch holding a hardening Important is filed as hardening, not polish"
assert_has "$rl1_args" '"--fu-why","no-check"' "8429 the hardening batch carries the finding's fu_why"
rm -f "$rl1_git/cr-review-rounds/feat/rl1.deferred-to"
rl1_creates_before="$(rl1_creates)"
rl1_run feat/rl1 2 "$rl1_pre_imp$(rl1_pre_amend critic-8)$(rl1_class_amend critic-8 hardening)"
assert_eq "$rl1_rc" 6 "8429 a hardening Important with no fu_why fails closed ($rl1_out)"
assert_has "$rl1_out" '--fu-why <' "8429 the refusal names the --fu-why recovery"
assert_eq "$(rl1_creates)" "$rl1_creates_before" "8429 a hardening batch with no fu_why files no ticket"
assert_eq "$(rl1_marker)" kept "8429 a hardening batch with no fu_why keeps the marker"
# One hardening finding with a valid reason beside one with none: nothing is
# filed or commented before the second is refused, so a retry repeats nothing.
rl1_pre_imp10="$(printf '%s' "$rl1_pre_imp" | sed 's/critic-8/critic-10/g')"$'\n'
rl1_mixed="$rl1_pre_imp$rl1_pre_imp10$(rl1_pre_amend critic-8)$(rl1_class_amend critic-8 hardening no-check)"$'\n'"$(rl1_pre_amend critic-10)$(rl1_class_amend critic-10 hardening)"
rm -f "$rl1_git/cr-review-rounds/feat/rl1.deferred-to"
rl1_creates_before="$(rl1_creates)"
rl1_run feat/rl1 2 "$rl1_mixed"
assert_eq "$rl1_rc" 6 "8429 a mixed hardening batch with one finding lacking a fu_why fails closed ($rl1_out)"
assert_has "$rl1_out" 'critic-10' "8429 the hardening finding with no fu_why is named"
assert_eq "$(rl1_creates)" "$rl1_creates_before" "8429 a mixed hardening batch files no ticket before it is refused"
assert_lacks "$rl1_ledger" '"verdict":"deferred"' "8429 a mixed hardening batch defers none of its findings"
assert_eq "$(rl1_marker)" kept "8429 a mixed hardening batch keeps the marker"
printf 'HIMMEL-9500\n' > "$rl1_git/cr-review-rounds/feat/rl1.deferred-to" || fail "8429 the reused-ticket setup could not write the remembered key"
assert_eq "$(rl1_key)" HIMMEL-9500 "8429 the reuse rows start from a remembered batch ticket"
rl1_comments_before="$(grep -c '"comment"' "$rl1_log" | tr -d ' ')"
rl1_run feat/rl1 2 "$rl1_mixed"
assert_eq "$rl1_rc" 6 "8429 a mixed hardening batch on a reused ticket fails closed ($rl1_out)"
assert_eq "$(grep -c '"comment"' "$rl1_log" | tr -d ' ')" "$rl1_comments_before" "8429 a mixed hardening batch adds no comment to the reused ticket before it is refused"
assert_lacks "$rl1_ledger" '"verdict":"deferred"' "8429 a mixed hardening batch on a reused ticket defers none of its findings"
printf 'HIMMEL-9500\n' > "$rl1_git/cr-review-rounds/feat/rl1.deferred-to"

# S5: a reset moves the key aside, so the next early close files a new batch.
cat > "$tmp/bin/rl1-reset-gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' '{"headRefName":"feat/rl1","isCrossRepository":false,"state":"OPEN"}'
STUB
chmod +x "$tmp/bin/rl1-reset-gh"
rl1_reset_out="$(env -u CLAUDECODE CR_RESET_PRIMARY="$rl1_repo" CR_RESET_GH="$tmp/bin/rl1-reset-gh" \
    CR_RESET_LOCK_LIB="$HERE/../lib/shared-branch-lock.sh" bash "$HERE/cr-reset.sh" 7 2>&1)" || fail "8425 cr-reset runs ($rl1_reset_out)"
assert_has "$rl1_reset_out" '.deferred-to' "8425 cr-reset moves .deferred-to aside"
assert_eq "$(rl1_key)" "" "8425 after cr-reset the branch has no remembered key"
rl1_hard8="$rl1_pre_imp$(rl1_pre_amend critic-8)$(rl1_class_amend critic-8 hardening no-check)"
rl1_creates_before="$(rl1_creates)"
rl1_run feat/rl1 2 "$rl1_hard8"
assert_eq "$rl1_rc" 0 "8425 the first close after a reset succeeds ($rl1_out)"
assert_eq "$(rl1_creates)" "$((rl1_creates_before + 1))" "8425 after a reset the next close files a new batch residual"

# S5: a round-1 start removes the key.
assert_eq "$(rl1_key)" HIMMEL-9500 "8425 the post-reset close remembers its new key"
rm -f "$rl1_git/cr-review-rounds/feat/rl1.round"
(cd "$rl1_repo" && bash "$fx/scripts/cr/review-round.sh" start --branch feat/rl1 --head "$rl1_head" >/dev/null 2>&1) \
    || fail "8425 a round-1 start runs"
assert_eq "$(rl1_key)" "" "8425 a round-1 start removes .deferred-to"

rl1_run feat/rl1-onekey 2 "$rl1_hard8"
assert_eq "$rl1_rc" 0 "8425 a one-key branch closes ($rl1_out)"
assert_has "$(tail -n 1 "$rl1_log")" '"--residual-of","HIMMEL-900"' "8425 one key in the commit subjects gives that parent"
: > "$rl1_log"
rl1_run feat/rl1-nokey 1 "$rl1_sug"
assert_eq "$rl1_rc" 0 "9498 a polish-only round needs no parent ticket: nothing is filed ($rl1_out)"
assert_eq "$(rl1_creates)" 0 "9498 the no-key polish-only branch files nothing"
assert_eq "$(rl1_marker)" cleared "9498 the no-key polish-only branch finishes"
rl1_run feat/rl1-nokey 2 "$rl1_hard8"
assert_eq "$rl1_rc" 6 "8425 no key in the PR title or the commit subjects falls back to the per-finding refusal ($rl1_out)"
assert_has "$rl1_out" 'no parent ticket' "8425 the no-key refusal says it found no parent ticket"
assert_eq "$(rl1_creates)" 0 "8425 the no-key branch files nothing"
assert_eq "$(rl1_marker)" kept "8425 the no-key branch keeps the marker"

# I5: a trust-path branch never closes early, even when it drops its own
# patterns from its copy of the list, and whatever gh says about its PRs. The
# fixture anchor is at its origin's HEAD so the check reaches the hit.
git -C "$fx" -c init.defaultBranch=main init -q
git -C "$fx" -c user.email=t@t.test -c user.name=tester -c commit.gpgsign=false commit -q --allow-empty -m anchor
git -c init.defaultBranch=main init -q --bare "$tmp/fx-origin.git"
git -C "$fx" remote add origin "$tmp/fx-origin.git"
git -C "$fx" push -q origin main
: > "$rl1_log"
while read -r rl1_b rl1_r rl1_env; do
    rl1_run "$rl1_b" "$rl1_r" "$rl1_sug" "$rl1_env"
    rl1_spec="$rl1_b round $rl1_r $rl1_env"
    assert_eq "$rl1_rc" 2 "8425 trust branch $rl1_spec does not close early ($rl1_out)"
    assert_has "$rl1_out" 'touches trust path scripts/' "8425 trust branch $rl1_spec is refused on a trust-path hit"
    assert_lacks "$rl1_ledger" '"verdict":"deferred"' "8425 trust branch $rl1_spec writes no deferral"
    assert_eq "$(rl1_marker)" kept "8425 trust branch $rl1_spec keeps the marker"
done <<'ROWS'
feat/rl1-trust 1 GH_X=1
feat/rl1-trust 2 GH_X=1
feat/rl1-trust 3 GH_X=1
feat/rl1-exempt 1 GH_X=1
feat/rl1-exempt 2 GH_X=1
feat/rl1-exempt 3 GH_X=1
feat/rl1-trust 1 GH_PR_JSON=[{"number":1},{"number":2}]
feat/rl1-trust 1 GH_PR_RC=1
ROWS
assert_eq "$(rl1_creates)" 0 "8425 a trust branch files no residual"
rm -rf "$fx/.git" "$tmp/fx-origin.git"
if [ "${1:-}" = --residual-recovery-only ]; then
    printf 'residual recovery: %s failure(s)\n' "$fails"
    [ "$fails" -eq 0 ]
    exit $?
fi
fi
cp "$HERE/clear-review-marker.sh" "$fx/scripts/cr/clear-review-marker.sh"
chmod +x "$fx/scripts/cr/clear-review-marker.sh"

repo="$tmp/repo"
mkdir -p "$repo"
(
    fixture_enter_git_init_dir "$repo" || exit 1
    git -c init.defaultBranch=main init -q
    git config user.email t@t.test
    git config user.name tester
    git config commit.gpgsign false
    printf 'base\n' > f.txt
    git add f.txt
    git commit -q -m base
    git init -q --bare "$tmp/origin.git"
    git remote add origin "$tmp/origin.git"
    git push -q -u origin main
    git checkout -q -b feature
    printf 'feature-1\n' >> f.txt
    git commit -q -am feature-1
    git push -q -u origin feature
) || { printf 'FAIL - fixture setup\n' >&2; exit 1; }
if _rounds_part a; then

head1="$(git -C "$repo" rev-parse feature)"
out1="$(cd "$repo" && bash "$SCRIPT" --head "$head1" --branch feature 2>"$tmp/err1")"; rc1=$?
assert_eq "$rc1" "0" "round 1 run succeeds"
assert_has "$out1" "pr-check: round 1 of 3 on feature" "first run prints round 1"

printf 'feature-2\n' >> "$repo/f.txt"
git -C "$repo" commit -q -am feature-2
head2="$(git -C "$repo" rev-parse feature)"
out2="$(cd "$repo" && bash "$SCRIPT" --head "$head2" --branch feature 2>"$tmp/err2")"; rc2=$?
assert_eq "$rc2" "0" "changed-head run succeeds"
assert_has "$out2" "pr-check: round 2 of 3 on feature" "head change retains the branch counter"

git -C "$repo" checkout -q main
printf 'main-forward\n' > "$repo/main.txt"
git -C "$repo" add main.txt
git -C "$repo" commit -q -m main-forward
git -C "$repo" checkout -q feature
git -C "$repo" merge -q --no-edit main
head3="$(git -C "$repo" rev-parse feature)"
git -C "$repo" push -q origin feature
out3="$(cd "$repo" && bash "$SCRIPT" --head "$head3" --branch feature 2>"$tmp/err3")"; rc3=$?
assert_eq "$rc3" "0" "merge-forward run succeeds"
assert_has "$out3" "pr-check: round 3 of 3 on feature" "merge-forward retains the branch counter"
assert_eq "$(cat "$PANEL_ROUNDS")" "$(printf '1\n2\n3')" "panel receives each persisted branch review round"

git -C "$repo" checkout -q -b other main
printf 'other\n' > "$repo/other.txt"
git -C "$repo" add other.txt
git -C "$repo" commit -q -m other
other_head="$(git -C "$repo" rev-parse other)"
out4="$(cd "$repo" && bash "$SCRIPT" --head "$other_head" --branch other 2>"$tmp/err4")"; rc4=$?
assert_eq "$rc4" "0" "new-branch run succeeds"
assert_has "$out4" "pr-check: round 1 of 3 on other" "different branch starts at round 1"

fi
git -C "$repo" checkout -q feature
git_dir="$(cd "$repo" && cd "$(git rev-parse --git-common-dir)" && pwd)"
if _rounds_part a; then

# Concurrent starts on one branch must serialize the read/increment/write. The
# cat shim snapshots the old value before waiting, so an unlocked implementation
# deterministically makes both workers increment the same 0. A branch-scoped
# lock lets only the first worker reach that snapshot until the release opens.
real_cat="$(command -v cat)"
mkdir -p "$git_dir/cr-review-rounds" "$tmp/counter-arrivals"
printf '0\n' > "$git_dir/cr-review-rounds/contended.round"
rm -f "$tmp/counter-release"
export CR_COUNTER_REAL_CAT="$real_cat"
export CR_COUNTER_ARRIVALS="$tmp/counter-arrivals"
export CR_COUNTER_RELEASE="$tmp/counter-release"
cat > "$tmp/bin/cat" <<'STUB'
#!/usr/bin/env bash
case "${1:-}" in
    */cr-review-rounds/contended.round)
        value="$("$CR_COUNTER_REAL_CAT" "$1")" || exit $?
        : > "$CR_COUNTER_ARRIVALS/$$"
        while [ ! -e "$CR_COUNTER_RELEASE" ]; do sleep 0.1; done
        printf '%s\n' "$value"
        ;;
    *) exec "$CR_COUNTER_REAL_CAT" "$@" ;;
esac
STUB
chmod +x "$tmp/bin/cat"
# review-round only writes the branch checked out in cwd, so each
# branch runs from its own linked worktree; the state dir is the shared one.
git -C "$repo" worktree add -q -b contended "$tmp/wt-contended" main
git -C "$repo" worktree add -q -b independent "$tmp/wt-independent" main
(cd "$tmp/wt-contended" && bash "$fx/scripts/cr/review-round.sh" start --branch contended >"$tmp/contended-1.out" 2>"$tmp/contended-1.err") &
contended_pid1=$!
arrival_wait=0
while [ "$(find "$tmp/counter-arrivals" -type f | wc -l | tr -d ' ')" -lt 1 ] && [ "$arrival_wait" -lt 50 ]; do
    sleep 0.1
    arrival_wait=$((arrival_wait + 1))
done
(cd "$tmp/wt-contended" && bash "$fx/scripts/cr/review-round.sh" start --branch contended >"$tmp/contended-2.out" 2>"$tmp/contended-2.err") &
contended_pid2=$!
sleep 1
independent_out="$(cd "$tmp/wt-independent" && bash "$fx/scripts/cr/review-round.sh" start --branch independent)"; independent_rc=$?
printf 'release\n' > "$tmp/counter-release"
wait "$contended_pid1"; contended_rc1=$?
wait "$contended_pid2"; contended_rc2=$?
assert_eq "$contended_rc1" "0" "first contended counter start succeeds"
assert_eq "$contended_rc2" "0" "second contended counter start succeeds"
assert_eq "$(cat "$git_dir/cr-review-rounds/contended.round")" "2" "contended starts do not lose an increment"
assert_eq "$independent_rc" "0" "different branch starts while contended branch is locked"
assert_eq "$independent_out" "1" "different branch keeps an independent counter"

# review-round writes shared per-branch state, so every verb
# refuses a --branch other than the one checked out in cwd, and a detached
# HEAD. Run from the feature checkout against the `other` branch's state.
other_round_before="$(cat "$git_dir/cr-review-rounds/other.round")"
for verb_args in "start" "defer --head $other_head --defer-to HIMMEL-9000" "promote --head $other_head"; do
    # shellcheck disable=SC2086 # verb_args splits into the verb and its flags on purpose
    foreign_out="$(cd "$repo" && bash "$fx/scripts/cr/review-round.sh" $verb_args --branch other 2>&1)"; foreign_rc=$?
    assert_eq "$foreign_rc" "2" "review-round ${verb_args%% *} refuses a branch not checked out in cwd"
    assert_has "$foreign_out" "not the branch checked out" "review-round ${verb_args%% *} foreign-branch refusal names the reason"
done
assert_eq "$(cat "$git_dir/cr-review-rounds/other.round")" "$other_round_before" "a refused foreign start leaves the other branch's round untouched"
git -C "$repo" worktree add -q --detach "$tmp/wt-detached" feature
detached_out="$(cd "$tmp/wt-detached" && bash "$fx/scripts/cr/review-round.sh" start --branch feature 2>&1)"; detached_rc=$?
assert_eq "$detached_rc" "2" "review-round refuses a detached HEAD"
assert_has "$detached_out" "not the branch checked out" "detached-HEAD refusal names the reason"
panel_foreign_out="$(cd "$repo" && bash "$SCRIPT" --head "$other_head" --branch other 2>&1)"; panel_foreign_rc=$?
assert_eq "$panel_foreign_rc" "2" "panel-first-pass refuses a --branch not checked out in cwd"
assert_has "$panel_foreign_out" "not the branch checked out" "panel-first-pass foreign-branch refusal names the reason"
assert_eq "$(cat "$git_dir/cr-review-rounds/other.round")" "$other_round_before" "a refused panel run leaves the other branch's round untouched"

# A 4th FULL round is refused. Re-reviewing the round-3 head is
# a full round of code three rounds already saw, so it never runs the panel.
before_full4_calls="$(wc -l < "$PANEL_CALLS" | tr -d ' ')"
full4_out="$(cd "$repo" && bash "$SCRIPT" --head "$head3" --branch feature 2>&1)"; full4_rc=$?
assert_eq "$full4_rc" "8" "a 4th full round at the round-3 head is refused"
assert_has "$full4_out" "4th full round is refused" "4th-full-round refusal names the reason"
assert_eq "$(cat "$git_dir/cr-review-rounds/feature.round")" "3" "a refused 4th full round leaves the counter at 3"
assert_eq "$(wc -l < "$PANEL_CALLS" | tr -d ' ')" "$before_full4_calls" "a refused 4th full round never runs the panel"

git -C "$repo" checkout -q main
printf 'main-forward-2\n' > "$repo/main2.txt"
printf 'top\nbase\n' > "$repo/f.txt"
git -C "$repo" add main2.txt f.txt
git -C "$repo" commit -q -m main-forward-2
git -C "$repo" push -q origin main
git -C "$repo" checkout -q feature
git -C "$repo" merge -q --no-edit main
head4="$(git -C "$repo" rev-parse feature)"
git -C "$repo" push -q origin feature
before_carried_calls="$(wc -l < "$PANEL_CALLS" | tr -d ' ')"
out5="$(cd "$repo" && PANEL_DIFF_LAST="$tmp/carried-diff" bash "$SCRIPT" --head "$head4" --branch feature 2>"$tmp/err5")"; rc5=$?
assert_eq "$rc5" "0" "merge-forward head runs"
assert_has "$out5" "pr-check: round 3 carried on feature" "a clean merge-forward after the cap is carried"
assert_eq "$(wc -l < "$PANEL_CALLS" | tr -d ' ')" "$before_carried_calls" "a carried head runs no panel"
if [ -e "$tmp/carried-diff" ]; then fail "a carried head hands the panel no diff"; else pass "a carried head hands the panel no diff"; fi
if [ -e "$git_dir/cr-review-rounds/feature.delta" ]; then fail "a carried head leaves the delta round unspent"; else pass "a carried head leaves the delta round unspent"; fi
assert_eq "$(cat "$git_dir/cr-review-rounds/feature.round")" "3" "a carried head leaves the counter at 3"
printf 'feature-5\n' >> "$repo/f.txt"
git -C "$repo" commit -q -am feature-5
head5="$(git -C "$repo" rev-parse feature)"
git -C "$repo" push -q origin feature
CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" finding \
    --branch feature --head "$head3" --model stub --id stub-r3 --severity sug --file r3-only.txt --line 1 \
    --verdict "" >/dev/null 2>"$tmp/feature-r3-finding.err" || fail "feature round-3 finding setup"
write_real_marker feature "$head5"
out5="$(cd "$repo" && PANEL_MODE=suggestion-on PANEL_DIFF_LAST="$tmp/delta-diff" bash "$SCRIPT" --head "$head5" --branch feature 2>"$tmp/err5")"; rc5=$?
assert_eq "$rc5" "0" "the fix after a carried head runs the delta round"
assert_has "$out5" "pr-check: delta round 4 on feature (from " "the fix after a carried head gets the one delta round"
assert_has "$(cat "$tmp/delta-diff")" "+feature-5" "delta round reviews the increment"
assert_lacks "$(cat "$tmp/delta-diff")" "main-forward-2" "delta round never reviews main's merged lines"
assert_lacks "$(cat "$tmp/delta-diff")" "+feature-1" "delta round does not re-review the already-reviewed branch diff"
assert_lacks "$(cat "$CLEAR_CALLS" 2>/dev/null)" "feature" "first pass never clears before later reviewers finish"
CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" amend \
    --branch feature --head "$head3" --id stub-r3 --set verdict=disproved \
    --reason "the fixture's round-3 finding, adjudicated" >/dev/null 2>"$tmp/feature-r3-amend.err" || fail "feature round-3 finding amend"
printf '%s\n' 'VERDICT [kept-1] = disproved' | (cd "$repo" && bash "$fx/scripts/cr/write-verdicts.sh" prior-blocking --branch feature)
printf '%s\n' 'VERDICT [kept-1] = disproved' | (cd "$repo" && bash "$fx/scripts/cr/write-verdicts.sh" aggregate --branch feature)
cp "$fx/scripts/cr/write-verdicts.sh" "$tmp/write-verdicts.real"
cat > "$fx/scripts/cr/write-verdicts.sh" <<'STUB'
#!/usr/bin/env bash
cat >/dev/null
printf 'injected verdict scratch failure\n' >&2
exit 9
STUB
chmod +x "$fx/scripts/cr/write-verdicts.sh"
(cd "$repo" && bash "$fx/scripts/cr/review-round.sh" defer --head "$head5" --branch feature --defer-to HIMMEL-9000 >"$tmp/defer5-first.out" 2>"$tmp/defer5-first.err"); defer5_first_rc=$?
if [ "$defer5_first_rc" -ne 0 ]; then pass "post-amendment scratch failure leaves disposition incomplete"; else fail "post-amendment scratch failure leaves disposition incomplete"; fi
assert_has "$(cat "$git_dir/cr-critic-scores.jsonl" 2>/dev/null)" '"verdict":"deferred"' "failed disposition already persisted the deferred amendment"
if [ -e "$git_dir/cr-pending/feature" ]; then pass "failed disposition leaves the marker pending"; else fail "failed disposition leaves the marker pending"; fi
cp "$tmp/write-verdicts.real" "$fx/scripts/cr/write-verdicts.sh"
chmod +x "$fx/scripts/cr/write-verdicts.sh"
defer5="$(cd "$repo" && bash "$fx/scripts/cr/review-round.sh" defer --head "$head5" --branch feature --defer-to "${_TK}9000" 2>"$tmp/defer5.err")"; defer5_rc=$?
assert_eq "$defer5_rc" "0" "retry repairs a post-amendment disposition failure"
assert_has "$defer5" "clear-cr-marker CLEARED branch=feature sha=$head5" "delta-round disposition retry passes the real marker gates"
assert_has "$defer5" "clear-cr-marker: CR clean" "delta-round disposition retry uses sanctioned marker clearance"
if [ -e "$git_dir/cr-pending/feature" ]; then
    fail "delta-round disposition retry clears the marker"
else
    pass "delta-round disposition retry clears the marker"
fi
ledger="$(cat "$git_dir/cr-critic-scores.jsonl" 2>/dev/null)"
assert_has "$ledger" '"verdict":"deferred"' "delta-round suggestions record a deferred verdict"
assert_has "$ledger" '"deferred_to":"HIMMEL-9000"' "delta-round suggestions record the shared defer ticket"
assert_has "$ledger" '"reason":"Finding deferred in the one delta round after the three-round /pr-check cap."' "delta-round suggestions record a finding reason"
identity_amends="$(LEDGER="$git_dir/cr-critic-scores.jsonl" node -e 'const fs=require("fs"),e=process.env;let n=0;for(const l of fs.readFileSync(e.LEDGER,"utf8").trim().split("\n")){const o=JSON.parse(l);if(o.kind==="amend"&&o.finding_id==="stub-1"&&o.artifact==="spec"&&o.perspective==="on")n++}process.stdout.write(String(n))')"
assert_eq "$identity_amends" "1" "delta-round recovery preserves non-default artifact and perspective identity"
assert_has "$(cat "$git_dir/cr-prior-blocking/feature" 2>/dev/null)" "VERDICT [kept-1] = disproved" "delta-round recovery preserves prior-blocking verdicts"
assert_has "$(cat "$git_dir/cr-aggregate-verdicts/feature" 2>/dev/null)" "VERDICT [kept-1] = disproved" "delta-round recovery preserves aggregate verdicts"
assert_has "$(cat "$git_dir/cr-prior-blocking/feature" 2>/dev/null)" "VERDICT [stub-1] = deferred -> HIMMEL-9000" "delta-round recovery repairs prior-blocking verdict scratch"
assert_has "$(cat "$git_dir/cr-aggregate-verdicts/feature" 2>/dev/null)" "VERDICT [stub-1] = deferred -> HIMMEL-9000" "delta-round recovery repairs aggregate verdict scratch"

# A second delta round after the delta round is refused.
printf 'feature-6\n' >> "$repo/f.txt"
git -C "$repo" commit -q -am feature-6
head6="$(git -C "$repo" rev-parse feature)"
before_delta2_calls="$(wc -l < "$PANEL_CALLS" | tr -d ' ')"
delta2_out="$(cd "$repo" && bash "$SCRIPT" --head "$head6" --branch feature 2>&1)"; delta2_rc=$?
assert_eq "$delta2_rc" "8" "a second delta round is refused"
assert_has "$delta2_out" "delta round was already used" "second-delta refusal names the reason"
assert_eq "$(wc -l < "$PANEL_CALLS" | tr -d ' ')" "$before_delta2_calls" "a refused second delta round never runs the panel"
assert_eq "$(cat "$git_dir/cr-review-rounds/feature.round")" "4" "a refused second delta round leaves the counter at 4"

fi
# three_rounds <branch> <round-3 panel mode>: a fresh branch off main with
# three full rounds at one head (cap_r3_head); fix_commit adds the commit
# that answers a round-3 finding (cap_fix_head).
three_rounds() {
    git -C "$repo" checkout -q -b "$1" main
    printf '%s\n' "$1" > "$repo/$1.txt"
    git -C "$repo" add "$1.txt"
    # An optional third argument bumps the branch's plugin.json.
    [ -z "${3:-}" ] || write_plugin "$1" "$3"
    git -C "$repo" commit -q -m "$1"
    # An empty commit per round: a start at an already-counted head reuses its
    # round, so each of the three rounds needs its own head.
    for n in 1 2; do
        cap_r3_head="$(git -C "$repo" rev-parse "$1")"
        (cd "$repo" && PANEL_MODE=clean bash "$SCRIPT" --head "$cap_r3_head" --branch "$1" >/dev/null 2>"$tmp/$1-$n.err") || fail "$1 fixture setup round $n"
        git -C "$repo" commit -q --allow-empty -m "$1 round $n"
    done
    cap_r3_head="$(git -C "$repo" rev-parse "$1")"
    (cd "$repo" && PANEL_MODE="$2" bash "$SCRIPT" --head "$cap_r3_head" --branch "$1" >/dev/null 2>"$tmp/$1-3.err") || fail "$1 fixture setup round 3"
}
fix_commit() {
    printf 'fix\n' >> "$repo/$1.txt"
    git -C "$repo" commit -q -am "fix $1"
    cap_fix_head="$(git -C "$repo" rev-parse "$1")"
}

# Start is idempotent per head: a second start at the head the counted round
# ran on reuses that round and spends nothing; a new head counts as before.
RR="$fx/scripts/cr/review-round.sh"
reaped_pid() { sh -c 'exit 0' & sn_reaped=$!; wait "$sn_reaped"; }
snap_f() { printf '%s\n' "$git_dir/cr-review-rounds/$1.start.bak"; }
snap_has() { if [ -f "$(snap_f "$1")" ]; then printf present; else printf absent; fi; }
snap_field() { sed -n "s/^$2 //p" "$(snap_f "$1")" 2>/dev/null; }
snap_set() {
    { sed "s/^$2 .*/$2 $3/" "$(snap_f "$1")" > "$tmp/snap.tmp" 2>/dev/null && mv "$tmp/snap.tmp" "$(snap_f "$1")"; } || fail "snap_set $1 $2"
}
snap_dead() { reaped_pid; snap_set "$1" pid "$sn_reaped"; }
snap_age() { snap_set "$1" time "$(( $(date +%s) - $2 ))"; }
rr_settle() { (cd "$repo" && bash "$RR" settle --branch "$1" --head "$2" >/dev/null 2>&1) || fail "settle $1 at $2"; }
if _rounds_part a; then
git -C "$repo" checkout -q -b idem main
printf 'idem\n' > "$repo/idem.txt"
git -C "$repo" add idem.txt
git -C "$repo" commit -q -m idem
idem_head="$(git -C "$repo" rev-parse idem)"
idem_out1="$(cd "$repo" && bash "$RR" start --branch idem --head "$idem_head" 2>&1)"
idem_out2="$(cd "$repo" && bash "$RR" start --branch idem --head "$idem_head" 2>&1)"; idem_rc2=$?
assert_eq "$idem_out1" "1" "5233 first start at a head counts round 1"
assert_eq "$idem_rc2" "0" "5233 a repeat start at the same head succeeds"
assert_eq "$idem_out2" "1" "5233 a repeat start at the same head reuses round 1"
assert_eq "$(cat "$git_dir/cr-review-rounds/idem.round")" "1" "5233 a repeat start spends no round"
git -C "$repo" commit -q --allow-empty -m "idem 2"
CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" avail \
    --branch idem --head "$idem_head" --model stub --status ok >/dev/null || fail "idem avail row"
idem_out3="$(cd "$repo" && bash "$RR" start --branch idem --head "$(git -C "$repo" rev-parse idem)" 2>&1)"
assert_eq "$idem_out3" "2" "5233 a new head still counts the next round"

# The evidence verb records an ok ledger row for a head that only adds tests
# to a critic-reviewed head, spends no round, and refuses anything else.
three_rounds evid clean
evid_ledger="$git_dir/cr-critic-scores.jsonl"
printf 'echo t\n' > "$repo/test-evid.sh"
git -C "$repo" add test-evid.sh
git -C "$repo" commit -q -m "evid test-only"
evid_head="$(git -C "$repo" rev-parse evid)"
evid_out="$(cd "$repo" && bash "$RR" evidence --branch evid --head "$evid_head" 2>&1)"; evid_rc=$?
assert_eq "$evid_rc" "0" "5233 evidence records a test-only descendant of a reviewed head ($evid_out)"
assert_has "$(cat "$evid_ledger")" "\"kind\":\"evidence\",\"ts\":\"" "5233 evidence appends an evidence row"
assert_has "$(grep '"kind":"evidence"' "$evid_ledger")" "\"head\":\"$evid_head\",\"status\":\"ok\"" "5233 the evidence row is ok at the head"
assert_has "$(grep '"kind":"evidence"' "$evid_ledger")" "\"branch\":\"evid\",\"head\":\"$evid_head\"" "5233 the evidence row names its branch"
(cd "$repo" && bash "$RR" evidence --branch evid --head "$evid_head" >/dev/null 2>&1)
assert_eq "$(grep -c "\"head\":\"$evid_head\",\"status\":\"ok\",\"source\":\"evidence" "$evid_ledger")" "1" "5233 a repeated evidence call adds no second row"
assert_eq "$(cat "$git_dir/cr-review-rounds/evid.round")" "3" "5233 evidence spends no round"
printf 'code\n' >> "$repo/evid.txt"
git -C "$repo" commit -q -am "evid code"
evid_code_head="$(git -C "$repo" rev-parse evid)"
(cd "$repo" && bash "$RR" evidence --branch evid --head "$evid_code_head" >/dev/null 2>&1); evid_rc2=$?
assert_eq "$evid_rc2" "8" "5233 evidence refuses a head that changes code"
assert_lacks "$(cat "$evid_ledger")" "$evid_code_head\",\"status\":\"ok\",\"source\":\"evidence" "5233 a refused evidence head gets no row"

# Evidence clears with no critic review of the delta, so a comment-prefixed
# line in a non-test file (it can sit inside a heredoc) is refused, and so is a
# .head that is not a full hex sha.
three_rounds evidc clean
printf '# looks like a comment\n' >> "$repo/evidc.txt"
git -C "$repo" commit -q -am "evidc comment line"
evidc_head="$(git -C "$repo" rev-parse evidc)"
(cd "$repo" && bash "$RR" evidence --branch evidc --head "$evidc_head" >/dev/null 2>&1); evidc_rc=$?
assert_eq "$evidc_rc" "8" "5233 evidence refuses a comment-prefixed line in a non-test file"
assert_lacks "$(cat "$evid_ledger")" "$evidc_head\",\"status\":\"ok\",\"source\":\"evidence" "5233 a comment-line head gets no evidence row"
three_rounds evidh clean
printf 'echo t\n' > "$repo/test-evidh.sh"
git -C "$repo" add test-evidh.sh
git -C "$repo" commit -q -m "evidh test-only"
evidh_head="$(git -C "$repo" rev-parse evidh)"
printf 'not-a-sha\n' > "$git_dir/cr-review-rounds/evidh.head"
(cd "$repo" && bash "$RR" evidence --branch evidh --head "$evidh_head" >/dev/null 2>&1); evidh_rc=$?
assert_eq "$evidh_rc" "8" "5233 evidence refuses a .head that is not a full hex sha"

# Resolvable refs and abbreviations are still mutable sidecars, not full SHAs.
git -C "$repo" update-ref refs/heads/reviewed-evidh "$cap_r3_head"
for sidecar in reviewed-evidh "${cap_r3_head:0:12}"; do
    printf '%s\n' "$sidecar" > "$git_dir/cr-review-rounds/evidh.head"
    evidh_rc=0
    (cd "$repo" && bash "$RR" evidence --branch evidh --head "$evidh_head" >/dev/null 2>&1) || evidh_rc=$?
    assert_eq "$evidh_rc" 8 "evidence refuses resolvable sidecar $sidecar"
done
printf '%s\n' "$cap_r3_head" > "$tmp/evidh-reviewed-head"
rm -f "$git_dir/cr-review-rounds/evidh.head"
ln -s "$tmp/evidh-reviewed-head" "$git_dir/cr-review-rounds/evidh.head"
evidh_rc=0
(cd "$repo" && bash "$RR" evidence --branch evidh --head "$evidh_head" >/dev/null 2>&1) || evidh_rc=$?
assert_eq "$evidh_rc" 8 "evidence refuses a symlinked full-SHA sidecar"
rm -f "$git_dir/cr-review-rounds/evidh.head"
printf '%s\n' "$cap_r3_head" > "$git_dir/cr-review-rounds/evidh.head"

# An evidence-only tip still needs the marker gate to fall back to its critic.
three_rounds evidfallback clean
printf 'echo t\n' > "$repo/test-evidfallback.sh"
git -C "$repo" add test-evidfallback.sh
git -C "$repo" commit -q -m "evidence fallback test-only"
evidfallback_head="$(git -C "$repo" rev-parse HEAD)"
(cd "$repo" && bash "$RR" evidence --branch evidfallback --head "$evidfallback_head" >/dev/null 2>&1) || fail "evidence fallback fixture records evidence"
git -C "$repo" push -q -u origin evidfallback
write_real_marker evidfallback "$evidfallback_head"
evidfallback_rc=0
evidfallback_out="$(cd "$repo" && bash "$fx/scripts/cr/clear-review-marker.sh" evidfallback 2>&1)" || evidfallback_rc=$?
assert_eq "$evidfallback_rc" 0 "an evidence-only tip clears through the reviewed-head fallback ($evidfallback_out)"
assert_has "$evidfallback_out" "gating on the reviewed head" "an evidence-only tip uses its critic-reviewed ancestor"
if [ -e "$git_dir/cr-pending/evidfallback" ]; then fail "evidence-only fallback removes the marker"; else pass "evidence-only fallback removes the marker"; fi

# Replacement objects must not turn a code delta into tests-only evidence.
three_rounds evidreplace clean
replace_from="$cap_r3_head"
printf 'echo t\n' > "$repo/test-evidreplace.sh"
git -C "$repo" add test-evidreplace.sh
git -C "$repo" commit -q -m "replacement test-only decoy"
replace_decoy="$(git -C "$repo" rev-parse HEAD)"
printf 'code\n' >> "$repo/evidreplace.txt"
git -C "$repo" commit -q -am "real code delta"
replace_tip="$(git -C "$repo" rev-parse HEAD)"
git -C "$repo" replace "$replace_tip" "$replace_decoy"
assert_eq "$?" 0 "replacement fixture installs successfully"
assert_eq "$(git -C "$repo" cat-file commit "$replace_tip")" "$(git -C "$repo" cat-file commit "$replace_decoy")" "replacement fixture makes Git read the decoy commit"
replace_rc=0
(cd "$repo" && bash "$RR" evidence --branch evidreplace --head "$replace_tip" >/dev/null 2>&1) || replace_rc=$?
assert_eq "$replace_rc" 8 "replacement objects cannot disguise a code delta as evidence"
replace_rc=0
(cd "$repo" && bash "$RR" trivial-descendant --tests-only "$replace_from" "$replace_tip" >/dev/null 2>&1) || replace_rc=$?
assert_eq "$replace_rc" 1 "trivial-descendant ignores replacement objects"
git -C "$repo" replace -d "$replace_tip" >/dev/null

fi
# 7266: a hook-forced plugin version bump beside test files keeps a delta
# tests-only; any other plugin.json change, a non-test file, or a bump alone
# does not.
write_plugin() {
    mkdir -p "$repo/marketplace/plugins/$1/.claude-plugin"
    # plugin_nested=1 nests the only version key under "meta".
    if [ -n "${plugin_nested:-}" ]; then
        printf '{\n  "name": "%s",\n  "meta": {\n    "version": "%s"\n  },\n  "description": "%s"\n}\n' \
            "$1" "$2" "${3:-fixture}" > "$repo/marketplace/plugins/$1/.claude-plugin/plugin.json"
    else
        printf '{\n  "name": "%s",\n  "version": "%s",\n  "description": "%s"\n}\n' \
            "$1" "$2" "${3:-fixture}" > "$repo/marketplace/plugins/$1/.claude-plugin/plugin.json"
    fi
    git -C "$repo" add "marketplace/plugins/$1/.claude-plugin/plugin.json"
}
if _rounds_part a; then
three_rounds tvb clean 0.1.0
tvb_from="$cap_r3_head"
tvb_commit() { # tvb_commit <branch> <plugin version> <description> [file...]
    tvb_branch="$1"
    git -C "$repo" checkout -q -b "$tvb_branch" "$tvb_from"
    write_plugin tvb "$2" "$3"
    shift 3
    for f in "$@"; do printf '%s\n' "$f" > "$repo/$f"; git -C "$repo" add "$f"; done
    git -C "$repo" commit -q -m "$tvb_branch delta"
    tvb_to="$(git -C "$repo" rev-parse HEAD)"
}
tvb_rc() { # tvb_rc <expected rc> <label>
    tvb_got=0
    (cd "$repo" && bash "$RR" trivial-descendant --tests-only "$tvb_from" "$tvb_to" >/dev/null 2>&1) || tvb_got=$?
    assert_eq "$tvb_got" "$1" "$2"
}
tvb_commit tvb-ok 0.1.1 fixture test-tvb.sh
tvb_rc 0 "7266 a test file plus a version-only plugin.json bump is tests-only"
git -C "$repo" checkout -q tvb
git -C "$repo" merge -q --ff-only tvb-ok
tvb_ev_rc=0
(cd "$repo" && bash "$RR" evidence --branch tvb --head "$tvb_to" >/dev/null 2>&1) || tvb_ev_rc=$?
assert_eq "$tvb_ev_rc" 0 "7266 evidence accepts a test file plus a version-only bump"
assert_has "$(cat "$git_dir/cr-critic-scores.jsonl")" "\"branch\":\"tvb\",\"head\":\"$tvb_to\",\"status\":\"ok\",\"source\":\"evidence\"" "7266 evidence records its ledger row"
tvb_commit tvb-field 0.1.1 other test-tvb.sh
tvb_rc 1 "7266 a plugin.json change beyond the version stays refused"
tvb_commit tvb-code 0.1.1 fixture test-tvb.sh tvb-code.txt
tvb_rc 1 "7266 a version bump beside a non-test file stays refused"
tvb_commit tvb-alone 0.1.1 fixture
tvb_rc 1 "7266 a version bump alone stays refused"
tvb_commit tvb-down 0.0.9 fixture test-tvb.sh
tvb_rc 1 "7266 a version downgrade stays refused"
# A plugin named "tests" puts its manifest under a tests/ path segment: it must
# still be judged as a manifest, never counted as the test path.
git -C "$repo" checkout -q -b tvb-t0 "$tvb_from"
write_plugin tests 0.1.0 fixture
git -C "$repo" commit -q -m "tvb-t0 plugin named tests"
tvb_from="$(git -C "$repo" rev-parse HEAD)"
git -C "$repo" checkout -q -b tvb-t1 "$tvb_from"
write_plugin tests 0.1.1 fixture
git -C "$repo" commit -q -m "tvb-t1 delta"
tvb_to="$(git -C "$repo" rev-parse HEAD)"
tvb_rc 1 "7266 a version bump alone under a plugin named tests is no test path"
git -C "$repo" checkout -q -b tvb-t2 "$tvb_from"
write_plugin tests 0.1.0 other
git -C "$repo" commit -q -m "tvb-t2 delta"
tvb_to="$(git -C "$repo" rev-parse HEAD)"
tvb_rc 1 "7266 a description change under a plugin named tests is no test path"
if [ "${1:-}" = --ledger-hardening-only ]; then
    printf 'ledger hardening: %s failure(s)\n' "$fails"
    [ "$fails" -eq 0 ]
    exit $?
fi

# A reviewed head whose critic finding is still open passes nothing on: its
# test-only descendant gets no evidence row.
three_rounds evidf suggestion
printf 'echo t\n' > "$repo/test-evidf.sh"
git -C "$repo" add test-evidf.sh
git -C "$repo" commit -q -m "evidf test-only"
evidf_head="$(git -C "$repo" rev-parse evidf)"
(cd "$repo" && bash "$RR" evidence --branch evidf --head "$evidf_head" >/dev/null 2>&1); evidf_rc=$?
assert_eq "$evidf_rc" "8" "5233 evidence refused while the reviewed head has an open finding"

# The RED: three rounds, the third raised a finding, the worker fixed
# it at a new head. clear-cr-marker refuses that head (no critic reviewed it)
# until the one delta round runs; then it clears through the real gate.
three_rounds fixpath suggestion
CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" amend \
    --branch fixpath --head "$cap_r3_head" --id stub-1 --set verdict=fixed \
    --reason 'round-3 finding answered by the fix commit' >/dev/null 2>"$tmp/fixpath-amend.err" \
    || fail "fixpath round-3 finding disposition"
printf '%s\n' "SWEEP [stub-1@$cap_r3_head] class=stub :: single-site search=git grep -n stub" \
    | (cd "$repo" && bash "$fx/scripts/cr/write-verdicts.sh" sweep --branch fixpath) >/dev/null 2>"$tmp/fixpath-sweep.err" \
    || fail "fixpath round-3 sweep record"
fix_commit fixpath
git -C "$repo" push -q -u origin fixpath
write_real_marker fixpath "$cap_fix_head"
(cd "$repo" && bash "$fx/scripts/cr/clear-review-marker.sh" fixpath >"$tmp/fixpath-clear1.out" 2>&1); fixpath_clear1_rc=$?
if [ "$fixpath_clear1_rc" -ne 0 ]; then pass "a fix after round 3 cannot clear before the delta round"; else fail "a fix after round 3 cannot clear before the delta round"; fi
if [ -e "$git_dir/cr-pending/fixpath" ]; then pass "the unreviewed fix head keeps its marker"; else fail "the unreviewed fix head keeps its marker"; fi
fixpath_out="$(cd "$repo" && PANEL_MODE=clean bash "$SCRIPT" --head "$cap_fix_head" --branch fixpath 2>"$tmp/fixpath-delta.err")"; fixpath_rc=$?
assert_eq "$fixpath_rc" "0" "a fix to a round-3 finding gets the one delta round"
assert_has "$fixpath_out" "pr-check: delta round 4 on fixpath (from $cap_r3_head)" "fix delta round names its scope"
(cd "$repo" && bash "$fx/scripts/cr/clear-review-marker.sh" fixpath >"$tmp/fixpath-clear2.out" 2>&1); fixpath_clear2_rc=$?
assert_eq "$fixpath_clear2_rc" "0" "the fix head clears after the one delta round"
if [ -e "$git_dir/cr-pending/fixpath" ]; then fail "the delta round's rows clear the marker"; else pass "the delta round's rows clear the marker"; fi
assert_has "$(cat "$git_dir/cr-review-rounds/fixpath.delta")" " fix" "the fix trigger still records fix"

fi
# The delta round itself raised findings and the worker fixed them.
# postcap_setup <branch> <delta panel mode>: the third round raised a finding that was
# fixed at the fix commit, the one delta round ran there in <mode> (stub-1, plus
# a second critic finding stub-2), and every row sits at the delta head
# (postcap_d_head). postcap_fix <branch> adds the commit that answers them.
postcap_amend() {
    CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" amend \
        --branch "$1" --head "$2" --id "$3" --set verdict="$4" \
        --reason "postcap fixture $4" >/dev/null 2>"$tmp/$1-amend-$3.err" || fail "$1 amend $3 $4"
}
postcap_setup() {
    three_rounds "$1" suggestion
    postcap_amend "$1" "$cap_r3_head" stub-1 fixed
    fix_commit "$1"
    git -C "$repo" push -q -u origin "$1"
    (cd "$repo" && PANEL_MODE="$2" bash "$SCRIPT" --head "$cap_fix_head" --branch "$1" >/dev/null 2>"$tmp/$1-delta.err") \
        || fail "$1 delta round setup exited non-zero"
    postcap_d_head="$cap_fix_head"
    CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" finding \
        --branch "$1" --head "$postcap_d_head" --model stub --id stub-2 --severity sug --file f.txt --line 3 \
        --verdict "" >/dev/null 2>"$tmp/$1-stub2.err" || fail "$1 stub-2 finding"
}
postcap_fix() {
    printf 'fix-again\n' >> "$repo/$1.txt"
    git -C "$repo" commit -q -am "fix again $1"
    postcap_f_head="$(git -C "$repo" rev-parse "$1")"
}
postcap_start() {
    (cd "$repo" && PANEL_MODE="${PC_MODE:-clean}" bash "$SCRIPT" --head "$postcap_f_head" --branch "$1" 2>&1)
}
if _rounds_part a; then

# a review round whose only leftover is a polish Suggestion finishes through the REAL marker
# gates with no ticket: nothing is filed, so nothing can be refused and nothing loops.
three_rounds notereal suggestion
postcap_amend notereal "$cap_r3_head" stub-1 fixed
printf '%s\n' "SWEEP [stub-1@$cap_r3_head] class=stub :: single-site search=git grep -n stub" \
    | (cd "$repo" && bash "$fx/scripts/cr/write-verdicts.sh" sweep --branch notereal) >/dev/null 2>"$tmp/notereal-sweep.err" \
    || fail "notereal round-3 sweep record"
fix_commit notereal
notereal_head="$cap_fix_head"
git -C "$repo" push -q -u origin notereal
write_real_marker notereal "$notereal_head"
(cd "$repo" && PANEL_MODE=suggestion bash "$SCRIPT" --head "$notereal_head" --branch notereal >/dev/null 2>"$tmp/notereal-delta.err") \
    || fail "notereal delta round runs"
notereal_log="$tmp/notereal-jira.log"
notereal_rc=0
notereal_out="$(cd "$repo" && RECOVERY_JIRA_LOG="$notereal_log" bash "$fx/scripts/cr/review-round.sh" defer --head "$notereal_head" --branch notereal 2>"$tmp/notereal.err")" || notereal_rc=$?
assert_eq "$notereal_rc" 0 "9498 a round whose only leftover is polish finishes through the real marker gates ($notereal_out $(cat "$tmp/notereal.err"))"
assert_has "$notereal_out" "clear-cr-marker CLEARED branch=notereal sha=$notereal_head" "9498 the real marker gates clear the polish-only head"
if [ -e "$git_dir/cr-pending/notereal" ]; then fail "9498 the polish-only round clears the real marker"; else pass "9498 the polish-only round clears the real marker"; fi
if [ -e "$notereal_log" ]; then fail "9498 the polish-only round never reaches Jira"; else pass "9498 the polish-only round never reaches Jira"; fi
notereal_amends="$(grep '"kind":"amend"' "$git_dir/cr-critic-scores.jsonl" | grep '"branch":"notereal"' | grep '"verdict":"deferred"')"
assert_has "$notereal_amends" '"fu_class":"polish"' "9498 the polish-only round records the polish class"
assert_has "$notereal_amends" 'Polish finding noted in the PR body: no ticket filed' "9498 the polish-only round records the noted reason"
assert_lacks "$notereal_amends" 'deferred_to' "9498 the polish-only round records no ticket, so the coverage lint finds no deferral key to match"

three_rounds r3fix important
CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" finding \
    --branch r3fix --head "$cap_r3_head" --model stub --id stub-9 --severity sug --file f.txt --line 4 \
    --verdict "" >/dev/null 2>"$tmp/r3fix-stub9.err" || fail "r3fix stub-9 finding"
postcap_amend r3fix "$cap_r3_head" stub-1 fixed
printf '%s\n' "SWEEP [stub-1@$cap_r3_head] class=stub :: single-site search=git grep -n stub" \
    | (cd "$repo" && bash "$fx/scripts/cr/write-verdicts.sh" sweep --branch r3fix) >/dev/null 2>"$tmp/r3fix-sweep.err" \
    || fail "r3fix sweep record"
fix_commit r3fix
git -C "$repo" push -q -u origin r3fix
write_real_marker r3fix "$cap_fix_head"
(cd "$repo" && PANEL_MODE=clean bash "$SCRIPT" --head "$cap_fix_head" --branch r3fix >/dev/null 2>"$tmp/r3fix-delta.err") \
    || fail "r3fix delta round runs"
r3fix_log="$tmp/r3fix-jira.log"
r3fix_rc=0
r3fix_out="$(cd "$repo" && RECOVERY_JIRA_LOG="$r3fix_log" bash "$fx/scripts/cr/review-round.sh" defer --head "$cap_r3_head" --branch r3fix 2>"$tmp/r3fix.err")" || r3fix_rc=$?
assert_eq "$r3fix_rc" 0 "9892 R3 a fixed round-3 Important plus a Suggestion clears through the real marker ($r3fix_out $(cat "$tmp/r3fix.err"))"
assert_has "$r3fix_out" "clear-cr-marker CLEARED branch=r3fix sha=$cap_fix_head" "9892 R3 the real marker gates clear the fix head"
if [ -e "$git_dir/cr-pending/r3fix" ]; then fail "9892 R3 the marker is gone"; else pass "9892 R3 the marker is gone"; fi
if [ -e "$r3fix_log" ]; then fail "9892 R3 never reaches Jira"; else pass "9892 R3 never reaches Jira"; fi
r3fix_amends="$(grep '"kind":"amend"' "$git_dir/cr-critic-scores.jsonl" | grep '"branch":"r3fix"' | grep '"verdict":"deferred"' || true)"
assert_has "$r3fix_amends" '"finding_id":"stub-9"' "9892 R3 the Suggestion is deferred"
assert_has "$r3fix_amends" '"fu_class":"polish"' "9892 R3 the deferral records the polish class"
assert_has "$r3fix_amends" 'Polish finding noted in the PR body: no ticket filed' "9892 R3 the deferral records the noted reason"
assert_lacks "$r3fix_amends" 'deferred_to' "9892 R3 the deferral names no ticket"

three_rounds c5fix important
CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" finding \
    --branch c5fix --head "$cap_r3_head" --model stub --id stub-9 --severity sug --file f.txt --line 4 \
    --verdict "" >/dev/null 2>"$tmp/c5fix-stub9.err" || fail "c5fix stub-9 finding"
postcap_amend c5fix "$cap_r3_head" stub-1 fixed
printf '%s\n' "SWEEP [stub-1@$cap_r3_head] class=stub :: single-site search=git grep -n stub" \
    | (cd "$repo" && bash "$fx/scripts/cr/write-verdicts.sh" sweep --branch c5fix) >/dev/null 2>"$tmp/c5fix-sweep.err" \
    || fail "c5fix sweep record"
git -C "$repo" push -q -u origin c5fix
write_real_marker c5fix "$cap_r3_head"
c5fix_amends() { grep '"kind":"amend"' "$git_dir/cr-critic-scores.jsonl" | grep -c '"branch":"c5fix"' || true; }
c5fix_before="$(c5fix_amends)"
c5fix_rc=0
c5fix_out="$(cd "$repo" && GH_TRUST_LIST="$HERE/../ci/ci-trust-paths.txt" GH_PR_HEAD="$cap_r3_head" GH_PR_FILES=c5fix.txt \
    RECOVERY_JIRA_LOG="$tmp/c5fix-jira.log" bash "$fx/scripts/cr/review-round.sh" defer --head "$cap_r3_head" --branch c5fix 2>&1)" || c5fix_rc=$?
assert_eq "$c5fix_rc" 15 "9892 C5 a fixed Important at the reviewed tip with no judge GO exits 15 ($c5fix_out)"
assert_has "$c5fix_out" 'REFUSED reason=blocking-findings' "9892 C5 the marker gate refuses on blocking findings"
if [ -e "$git_dir/cr-pending/c5fix" ]; then pass "9892 C5 the marker is kept"; else fail "9892 C5 the marker is kept"; fi
assert_eq "$(c5fix_amends)" "$((c5fix_before + 1))" "9892 C5 adds exactly one amend, the Suggestion's noted row"
c5fix_rc2=0
(cd "$repo" && GH_TRUST_LIST="$HERE/../ci/ci-trust-paths.txt" GH_PR_HEAD="$cap_r3_head" GH_PR_FILES=c5fix.txt \
    RECOVERY_JIRA_LOG="$tmp/c5fix-jira.log" bash "$fx/scripts/cr/review-round.sh" defer --head "$cap_r3_head" --branch c5fix >/dev/null 2>&1) || c5fix_rc2=$?
assert_eq "$c5fix_rc2" 15 "9892 C5 a second identical run exits 15"
assert_eq "$(c5fix_amends)" "$((c5fix_before + 1))" "9892 C5 a second identical run adds no amend"

postcap_setup postcap suggestion
assert_eq "$(cat "$git_dir/cr-review-rounds/postcap.round")" "4" "postcap fixture: the delta round ran as round 4"
postcap_amend postcap "$postcap_d_head" stub-1 fixed
postcap_amend postcap "$postcap_d_head" stub-2 fixed
postcap_fix postcap
PC_MODE=suggestion
postcap_out="$(postcap_start postcap)"; postcap_rc=$?
PC_MODE=clean
assert_eq "$postcap_rc" "0" "every delta-round finding fixed buys one post-cap delta round"
assert_has "$postcap_out" "pr-check: delta round 5 on postcap (from $postcap_d_head)" "the post-cap round names its scope"
assert_has "$(cat "$git_dir/cr-review-rounds/postcap.delta" 2>/dev/null)" "$postcap_d_head $postcap_f_head postcap-fixed" "the post-cap round is recorded in .delta"
# Consumed once: the findings that round raised, fixed too, buy nothing more.
postcap_amend postcap "$postcap_f_head" stub-1 fixed
printf 'fix-third\n' >> "$repo/postcap.txt"
git -C "$repo" commit -q -am "fix third postcap"
postcap_f_head="$(git -C "$repo" rev-parse postcap)"
postcap_out="$(postcap_start postcap)"; postcap_rc=$?
assert_eq "$postcap_rc" "8" "a second post-cap round is refused"
assert_eq "$(cat "$git_dir/cr-review-rounds/postcap.round")" "5" "a refused second post-cap round leaves the counter at 5"

# One delta finding deferred, one fixed: nothing.
postcap_setup postcapdef suggestion
postcap_amend postcapdef "$postcap_d_head" stub-1 fixed
CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" amend \
    --branch postcapdef --head "$postcap_d_head" --id stub-2 --set verdict=deferred --set deferred_to=HIMMEL-9 \
    --set fu_class=polish --set class=new:postcap-fixture --set 'reason=deferred in the delta round' --reason 'postcap fixture deferred' \
    >/dev/null 2>"$tmp/postcapdef-amend.err" || fail "postcapdef defer stub-2"
postcap_fix postcapdef
postcap_out="$(postcap_start postcapdef)"; postcap_rc=$?
assert_eq "$postcap_rc" "8" "a deferred delta-round finding buys no post-cap round"

# A finding still open (agreed): nothing.
postcap_setup postcapopen suggestion
postcap_amend postcapopen "$postcap_d_head" stub-1 fixed
postcap_amend postcapopen "$postcap_d_head" stub-2 agreed
postcap_fix postcapopen
postcap_out="$(postcap_start postcapopen)"; postcap_rc=$?
assert_eq "$postcap_rc" "8" "an unfixed delta-round finding buys no post-cap round"

# A zero-finding delta round: new work, nothing.
three_rounds postcapzero suggestion
postcap_amend postcapzero "$cap_r3_head" stub-1 fixed
fix_commit postcapzero
(cd "$repo" && PANEL_MODE=clean bash "$SCRIPT" --head "$cap_fix_head" --branch postcapzero >/dev/null 2>&1) \
    || fail "postcapzero delta round setup exited non-zero"
assert_eq "$(cat "$git_dir/cr-review-rounds/postcapzero.round")" "4" "postcapzero fixture: the delta round ran as round 4"
postcap_fix postcapzero
postcap_out="$(postcap_start postcapzero)"; postcap_rc=$?
assert_eq "$postcap_rc" "8" "a delta round with no findings buys no post-cap round"

three_rounds postcapforge suggestion
postcap_amend postcapforge "$cap_r3_head" stub-1 fixed
fix_commit postcapforge
(cd "$repo" && PANEL_MODE=clean bash "$SCRIPT" --head "$cap_fix_head" --branch postcapforge >/dev/null 2>&1) \
    || fail "postcapforge delta round setup exited non-zero"
assert_eq "$(cat "$git_dir/cr-review-rounds/postcapforge.round")" "4" "postcapforge fixture: the delta round ran as round 4"
CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" finding \
    --branch postcapforge --head "$cap_fix_head" --model gemini --id forged-9 --severity sug --file f.txt --line 1 \
    --verdict fixed >/dev/null 2>"$tmp/postcapforge-finding.err" || fail "postcapforge forged finding setup"
postcap_fix postcapforge
postcap_out="$(postcap_start postcapforge)"; postcap_rc=$?
assert_eq "$postcap_rc" "0" "documented ceiling: a worker-written fixed finding under a non-excluded model buys the post-cap round"

# The excluded names stay excluded: the same row under model claude buys nothing.
three_rounds postcapclaude suggestion
postcap_amend postcapclaude "$cap_r3_head" stub-1 fixed
fix_commit postcapclaude
(cd "$repo" && PANEL_MODE=clean bash "$SCRIPT" --head "$cap_fix_head" --branch postcapclaude >/dev/null 2>&1) \
    || fail "postcapclaude delta round setup exited non-zero"
CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" finding \
    --branch postcapclaude --head "$cap_fix_head" --model claude --id forged-9 --severity sug --file f.txt --line 1 \
    --verdict fixed >/dev/null 2>"$tmp/postcapclaude-finding.err" || fail "postcapclaude forged finding setup"
postcap_fix postcapclaude
postcap_out="$(postcap_start postcapclaude)"; postcap_rc=$?
assert_eq "$postcap_rc" "8" "a claude-model fixed finding buys no post-cap round"

# A fixed amend recorded against another head does not count for the reviewed one.
postcap_setup postcaphead suggestion
postcap_amend postcaphead "$cap_r3_head" stub-1 fixed
postcap_fix postcaphead
postcap_out="$(postcap_start postcaphead)"; postcap_rc=$?
assert_eq "$postcap_rc" "8" "a fixed amend on another head buys no post-cap round"

# A new commit after a CLEAN third round is new work, not a fix: no delta round.
three_rounds newwork clean
fix_commit newwork
newwork_out="$(cd "$repo" && bash "$SCRIPT" --head "$cap_fix_head" --branch newwork 2>&1)"; newwork_rc=$?
assert_eq "$newwork_rc" "8" "new work after a clean round 3 gets no delta round"
assert_has "$newwork_out" "neither answers a round-3 finding nor only merges" "no-trigger refusal names the reason"
assert_eq "$(cat "$git_dir/cr-review-rounds/newwork.round")" "3" "a refused delta leaves the counter at 3"

# A round-3 finding disproved needs no fix, so a commit after it is new work.
three_rounds disproved suggestion
CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" amend \
    --branch disproved --head "$cap_r3_head" --id stub-1 --set verdict=disproved \
    --reason 'round-3 finding disproved' >/dev/null 2>"$tmp/disproved-amend.err" \
    || fail "disproved round-3 finding disposition"
fix_commit disproved
disproved_out="$(cd "$repo" && bash "$SCRIPT" --head "$cap_fix_head" --branch disproved 2>&1)"; disproved_rc=$?
assert_eq "$disproved_rc" "8" "a disproved round-3 finding authorizes no delta round"
assert_has "$disproved_out" "neither answers a round-3 finding nor only merges" "disproved refusal names the reason"

# J1943 P1: a round-3 finding already deferred needs no fix either.
three_rounds deferredr3 suggestion
CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" amend \
    --branch deferredr3 --head "$cap_r3_head" --id stub-1 --set verdict=deferred --set deferred_to=HIMMEL-9 \
    --set fu_class=polish --set class=new:round3-fixture --set 'reason=deferred at round 3' --reason 'deferred by /pr-check step 4.5' >/dev/null 2>"$tmp/deferredr3-amend.err" \
    || fail "deferred round-3 finding disposition"
fix_commit deferredr3
(cd "$repo" && bash "$SCRIPT" --head "$cap_fix_head" --branch deferredr3 >/dev/null 2>&1); deferredr3_rc=$?
assert_eq "$deferredr3_rc" "8" "a deferred round-3 finding authorizes no delta round"

# J1943 P2: a finding the worker itself wrote (model claude) is not a critic finding.
three_rounds forgedr3 clean
CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" finding \
    --branch forgedr3 --head "$cap_r3_head" --model claude --id forged-1 --severity sug --file f.txt --line 1 \
    --verdict agreed >/dev/null 2>"$tmp/forgedr3-finding.err" || fail "forged round-3 finding setup"
fix_commit forgedr3
(cd "$repo" && bash "$SCRIPT" --head "$cap_fix_head" --branch forgedr3 >/dev/null 2>&1); forgedr3_rc=$?
assert_eq "$forgedr3_rc" "8" "a claude-model round-3 finding authorizes no delta round"

# J1943 P3: a finding once disproved stays disproved for the trigger.
three_rounds flipr3 suggestion
for v in disproved agreed; do
    CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" amend \
        --branch flipr3 --head "$cap_r3_head" --id stub-1 --set verdict="$v" \
        --reason "flip to $v" >/dev/null 2>"$tmp/flipr3-amend.err" || fail "flipr3 amend $v"
done
fix_commit flipr3
(cd "$repo" && bash "$SCRIPT" --head "$cap_fix_head" --branch flipr3 >/dev/null 2>&1); flipr3_rc=$?
assert_eq "$flipr3_rc" "8" "a disproved-then-agreed round-3 finding authorizes no delta round"

# J1943 P4: an unreviewed commit plus a worker-written avail row cannot move the
# delta scope past itself; a merge-forward on top is still refused.
three_rounds evilavail clean
printf 'EVIL\n' >> "$repo/evilavail.txt"
git -C "$repo" commit -q -am EVIL
evil_sha="$(git -C "$repo" rev-parse evilavail)"
CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" avail \
    --branch evilavail --head "$evil_sha" --model claude --status ok >/dev/null 2>"$tmp/evilavail.err" || fail "evilavail avail setup"
git -C "$repo" checkout -q main
printf 'main-p4\n' > "$repo/main-p4.txt"
git -C "$repo" add main-p4.txt
git -C "$repo" commit -q -m main-p4
git -C "$repo" push -q origin main
git -C "$repo" checkout -q evilavail
git -C "$repo" merge -q --no-edit main
(cd "$repo" && bash "$SCRIPT" --head "$(git -C "$repo" rev-parse evilavail)" --branch evilavail >/dev/null 2>&1); evilavail_rc=$?
assert_eq "$evilavail_rc" "8" "a worker-written avail row at an unreviewed commit cannot scope a merge-forward delta"

# J1943 P4b: the same with a worker-written claude finding at the unreviewed commit.
three_rounds evilfind clean
printf 'EVIL\n' >> "$repo/evilfind.txt"
git -C "$repo" commit -q -am EVIL
evil_sha="$(git -C "$repo" rev-parse evilfind)"
CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" avail \
    --branch evilfind --head "$evil_sha" --model claude --status ok >/dev/null 2>"$tmp/evilfind.err" || fail "evilfind avail setup"
CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" finding \
    --branch evilfind --head "$evil_sha" --model claude --id forged-2 --severity sug --file f.txt --line 1 \
    --verdict agreed >/dev/null 2>"$tmp/evilfind-finding.err" || fail "evilfind finding setup"
fix_commit evilfind
(cd "$repo" && bash "$SCRIPT" --head "$cap_fix_head" --branch evilfind >/dev/null 2>&1); evilfind_rc=$?
assert_eq "$evilfind_rc" "8" "a worker-written avail and finding at an unreviewed commit authorize no delta round"

# A merge of main that also carries its own edit is new work, not a merge-forward.
three_rounds evilmerge clean
git -C "$repo" checkout -q main
printf 'main-forward-evil\n' > "$repo/main-evil.txt"
git -C "$repo" add main-evil.txt
git -C "$repo" commit -q -m main-forward-evil
git -C "$repo" push -q origin main
git -C "$repo" checkout -q evilmerge
git -C "$repo" merge -q --no-commit main
printf 'smuggled\n' >> "$repo/evilmerge.txt"
git -C "$repo" add evilmerge.txt
git -C "$repo" commit -q --no-edit
evil_head="$(git -C "$repo" rev-parse evilmerge)"
evil_out="$(cd "$repo" && bash "$SCRIPT" --head "$evil_head" --branch evilmerge 2>&1)"; evil_rc=$?
assert_eq "$evil_rc" "8" "a merge that adds its own edit gets no merge-forward delta round"
assert_has "$evil_out" "neither answers a round-3 finding nor only merges" "evil-merge refusal names the reason"
assert_eq "$(cat "$git_dir/cr-review-rounds/evilmerge.round")" "3" "a refused evil merge leaves the counter at 3"

# plugin-version-bump-required makes a plugin PR bump its
# plugin.json version inside the merge of main, so that merge never equals a
# clean merge tree. Only a version-only resolution above both parents passes.
# plugin_case <branch> <main version> <branch version> [main-bumps [file [spent]]]:
# plugin.json at 0.1.0 on main, three rounds on a branch at <branch version>,
# optionally spending the delta round on a fix before main moves (a plugin
# file, the version when main-bumps is set, and its own copy of <file> when
# given) and the branch merges it with --no-commit, leaving the resolution to
# the caller.
plugin_case() {
    git -C "$repo" checkout -q main
    write_plugin "$1" 0.1.0
    git -C "$repo" commit -q -m "$1 plugin base"
    git -C "$repo" push -q origin main
    three_rounds "$1" clean "$3"
    if [ -n "${6:-}" ]; then
        CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" finding \
            --branch "$1" --head "$cap_r3_head" --model stub --id plugin-fix --severity sug --file f.txt --line 1 \
            --verdict agreed >/dev/null 2>"$tmp/$1-finding.err" || fail "$1 finding setup"
        fix_commit "$1"
        (cd "$repo" && PANEL_MODE=clean bash "$SCRIPT" --head "$cap_fix_head" --branch "$1" >/dev/null 2>"$tmp/$1-delta.err") \
            || fail "$1 spent delta setup"
    fi
    git -C "$repo" checkout -q main
    printf 'skill\n' > "$repo/marketplace/plugins/$1/SKILL.md"
    git -C "$repo" add "marketplace/plugins/$1/SKILL.md"
    [ -z "${4:-}" ] || write_plugin "$1" "$2"
    if [ -n "${5:-}" ]; then
        printf 'main copy\n' > "$repo/$5"
        git -C "$repo" add "$5"
    fi
    git -C "$repo" commit -q -m "$1 main moves"
    git -C "$repo" push -q origin main
    git -C "$repo" checkout -q "$1"
    git -C "$repo" merge -q --no-commit main >/dev/null 2>&1 || true
}
plugin_merge_commit() {
    git -C "$repo" commit -q --no-edit
    plugin_head="$(git -C "$repo" rev-parse HEAD)"
}

# (1a) Both sides bumped (a conflict), resolved to a version above both: accepted.
plugin_case pvconflict 0.1.1 0.1.2 main-bumps
write_plugin pvconflict 0.1.3
plugin_merge_commit
pv1_out="$(cd "$repo" && PANEL_MODE=clean bash "$SCRIPT" --head "$plugin_head" --branch pvconflict 2>&1)"; pv1_rc=$?
assert_eq "$pv1_rc" "0" "a version-only conflict resolution above both parents gets the merge-forward delta round"
assert_has "$pv1_out" "pr-check: delta round 3 on pvconflict (from " "version-only conflict resolution is a free round past the cap"
assert_eq "$(cat "$git_dir/cr-review-rounds/pvconflict.free")" "$cap_r3_head $plugin_head merge-resolution" "version-only conflict resolution is recorded as a free merge-resolution round"
if [ -e "$git_dir/cr-review-rounds/pvconflict.delta" ]; then fail "a version-only conflict resolution leaves the delta round unspent"; else pass "a version-only conflict resolution leaves the delta round unspent"; fi

# (1b) A clean merge whose merge commit bumps the version above both: accepted.
plugin_case pvclean 0.1.0 0.1.2
write_plugin pvclean 0.1.10
plugin_merge_commit
pv2_out="$(cd "$repo" && PANEL_MODE=clean bash "$SCRIPT" --head "$plugin_head" --branch pvclean 2>&1)"; pv2_rc=$?
assert_eq "$pv2_rc" "0" "a clean merge plus a version-only bump gets the merge-forward delta round"
assert_has "$pv2_out" "pr-check: delta round 3 on pvclean (from " "clean merge plus bump is a free round past the cap"
if [ -e "$git_dir/cr-review-rounds/pvclean.delta" ]; then fail "a clean merge plus a version-only bump leaves the delta round unspent"; else pass "a clean merge plus a version-only bump leaves the delta round unspent"; fi

# A version-only resolution is free even after a real fix spent the delta.
plugin_case pvused 0.1.1 0.1.2 main-bumps "" spent
pvused_from="$cap_fix_head"
pvused_delta="$(cat "$git_dir/cr-review-rounds/pvused.delta")"
write_plugin pvused 0.1.3
plugin_merge_commit
pvused_out="$(cd "$repo" && PANEL_MODE=clean bash "$SCRIPT" --head "$plugin_head" --branch pvused 2>&1)"; pvused_rc=$?
assert_eq "$pvused_rc" "0" "a version-only conflict resolution is admitted after the delta round was spent ($pvused_out)"
assert_has "$pvused_out" "pr-check: delta round 4 on pvused (from " "the version-only round runs past the cap"
assert_has "$(cat "$git_dir/cr-review-rounds/pvused.free")" "$pvused_from $plugin_head merge-resolution" "the version-only round starts from the last reviewed fix"
assert_eq "$(cat "$git_dir/cr-review-rounds/pvused.delta")" "$pvused_delta" "a version-only resolution preserves the spent delta pair"
assert_eq "$(cat "$git_dir/cr-review-rounds/pvused.round")" "4" "a version-only resolution is free: the counter stays"

# (2) The version bump plus one other byte in plugin.json: refused.
plugin_case pvextra 0.1.1 0.1.2 main-bumps
write_plugin pvextra 0.1.3 fixturE
plugin_merge_commit
pv3_out="$(cd "$repo" && bash "$SCRIPT" --head "$plugin_head" --branch pvextra 2>&1)"; pv3_rc=$?
assert_eq "$pv3_rc" "8" "a version bump plus another plugin.json byte gets no merge-forward delta round"
assert_has "$pv3_out" "neither answers a round-3 finding nor only merges" "version-plus-byte refusal keeps today's message"

# (2b) The version bump plus a byte in another file: refused.
plugin_case pvother 0.1.1 0.1.2 main-bumps
write_plugin pvother 0.1.3
printf 'smuggled\n' >> "$repo/pvother.txt"
git -C "$repo" add pvother.txt
plugin_merge_commit
(cd "$repo" && bash "$SCRIPT" --head "$plugin_head" --branch pvother >/dev/null 2>&1); pv4_rc=$?
assert_eq "$pv4_rc" "8" "a version bump plus an edit to another file gets no merge-forward delta round"

# (3) A resolved version equal to, or below, either parent: refused.
plugin_case pvequal 0.1.1 0.1.2 main-bumps
write_plugin pvequal 0.1.2
plugin_merge_commit
(cd "$repo" && bash "$SCRIPT" --head "$plugin_head" --branch pvequal >/dev/null 2>&1); pv5_rc=$?
assert_eq "$pv5_rc" "8" "a resolved version equal to a parent's gets no merge-forward delta round"
plugin_case pvlower 0.1.5 0.1.2 main-bumps
write_plugin pvlower 0.1.4
plugin_merge_commit
(cd "$repo" && bash "$SCRIPT" --head "$plugin_head" --branch pvlower >/dev/null 2>&1); pv6_rc=$?
assert_eq "$pv6_rc" "8" "a resolved version below main's gets no merge-forward delta round"
assert_eq "$(cat "$git_dir/cr-review-rounds/pvlower.round")" "3" "a refused version resolution leaves the counter at 3"

# (4) A conflict outside plugin.json, even with a valid version bump: refused.
# main also adds the branch's own pvoutside.txt, so the merge conflicts there.
plugin_case pvoutside 0.1.1 0.1.2 main-bumps pvoutside.txt
printf 'pvoutside\n' > "$repo/pvoutside.txt"
git -C "$repo" add pvoutside.txt
write_plugin pvoutside 0.1.3
plugin_merge_commit
pv7_out="$(cd "$repo" && bash "$SCRIPT" --head "$plugin_head" --branch pvoutside 2>&1)"; pv7_rc=$?
assert_eq "$pv7_rc" "8" "a conflict outside plugin.json gets no merge-forward delta round"
assert_has "$pv7_out" "neither answers a round-3 finding nor only merges" "outside-conflict refusal keeps today's message"

# The refusals the merge judge read in the code.
# (5) A prerelease or v-prefixed resolved version: refused.
for pv in pvrc:0.1.3-rc1 pvvprefix:v0.1.3; do
    plugin_case "${pv%%:*}" 0.1.1 0.1.2 main-bumps
    write_plugin "${pv%%:*}" "${pv#*:}"
    plugin_merge_commit
    (cd "$repo" && bash "$SCRIPT" --head "$plugin_head" --branch "${pv%%:*}" >/dev/null 2>&1); pv_rc=$?
    assert_eq "$pv_rc" "8" "a resolved version of ${pv#*:} gets no merge-forward delta round"
done

# (6) A symlink, or a mode change, on plugin.json: refused.
plugin_case pvlink 0.1.1 0.1.2 main-bumps
rm -f "$repo/marketplace/plugins/pvlink/.claude-plugin/plugin.json"
ln -s ../SKILL.md "$repo/marketplace/plugins/pvlink/.claude-plugin/plugin.json"
git -C "$repo" add marketplace/plugins/pvlink/.claude-plugin/plugin.json
plugin_merge_commit
(cd "$repo" && bash "$SCRIPT" --head "$plugin_head" --branch pvlink >/dev/null 2>&1); pv_rc=$?
assert_eq "$pv_rc" "8" "a plugin.json turned into a symlink gets no merge-forward delta round"
plugin_case pvmode 0.1.1 0.1.2 main-bumps
write_plugin pvmode 0.1.3
chmod +x "$repo/marketplace/plugins/pvmode/.claude-plugin/plugin.json"
git -C "$repo" add marketplace/plugins/pvmode/.claude-plugin/plugin.json
plugin_merge_commit
(cd "$repo" && bash "$SCRIPT" --head "$plugin_head" --branch pvmode >/dev/null 2>&1); pv_rc=$?
assert_eq "$pv_rc" "8" "a valid version bump plus a mode change on plugin.json gets no merge-forward delta round"

# (7) Two plugin.json files, one valid and one with an invalid version: the
# merge is refused as a whole.
git -C "$repo" checkout -q main
write_plugin pvtwo-b 0.1.0
git -C "$repo" commit -q -m "pvtwo-b plugin base"
git -C "$repo" push -q origin main
plugin_case pvtwo 0.1.1 0.1.2 main-bumps
write_plugin pvtwo 0.1.3
write_plugin pvtwo-b 0.1.1-rc1
plugin_merge_commit
(cd "$repo" && bash "$SCRIPT" --head "$plugin_head" --branch pvtwo >/dev/null 2>&1); pv_rc=$?
assert_eq "$pv_rc" "8" "a valid bump beside a second plugin.json with an invalid version gets no merge-forward delta round"

# (8) A criss-cross merge (two merge bases): refused. The reviewed head X
# merges main's Q into the branch's P, main then merges P back (Y), and the
# branch merges Y with a version-only bump that would otherwise pass.
git -C "$repo" checkout -q main
write_plugin pvcross 0.1.0
git -C "$repo" commit -q -m "pvcross plugin base"
git -C "$repo" push -q origin main
git -C "$repo" checkout -q -b pvcross main
printf 'pvcross\n' > "$repo/pvcross.txt"
git -C "$repo" add pvcross.txt
git -C "$repo" commit -q -m pvcross
cross_p="$(git -C "$repo" rev-parse pvcross)"
git -C "$repo" checkout -q main
printf 'skill\n' > "$repo/marketplace/plugins/pvcross/SKILL.md"
git -C "$repo" add marketplace/plugins/pvcross/SKILL.md
git -C "$repo" commit -q -m "pvcross main moves"
git -C "$repo" push -q origin main
git -C "$repo" checkout -q pvcross
git -C "$repo" merge -q --no-edit main >/dev/null 2>&1 || fail "pvcross fixture merge X"
cap_r3_head="$(git -C "$repo" rev-parse pvcross)"
(cd "$repo" && PANEL_MODE=clean bash "$SCRIPT" --head "$cap_r3_head" --branch pvcross >/dev/null 2>"$tmp/pvcross-1.err") || fail "pvcross fixture setup round 1"
# A repeat start at one head reuses its round, so seed the other two.
printf '3\n' > "$git_dir/cr-review-rounds/pvcross.round"
git -C "$repo" checkout -q main
git -C "$repo" merge -q --no-ff --no-edit "$cross_p" >/dev/null 2>&1 || fail "pvcross fixture merge Y"
git -C "$repo" push -q origin main
git -C "$repo" checkout -q pvcross
git -C "$repo" merge -q --no-commit main >/dev/null 2>&1 || true
write_plugin pvcross 0.1.1
plugin_merge_commit
assert_eq "$(git -C "$repo" merge-base --all "$cap_r3_head" main | wc -l | tr -d ' ')" "2" "the pvcross fixture is a criss-cross"
(cd "$repo" && bash "$SCRIPT" --head "$plugin_head" --branch pvcross >/dev/null 2>&1); pv_rc=$?
assert_eq "$pv_rc" "8" "a criss-cross merge with a version-only bump gets no merge-forward delta round"

# (9) A plugin.json whose only "version" key is nested: refused.
plugin_nested=1
plugin_case pvnested 0.1.1 0.1.2 main-bumps
write_plugin pvnested 0.1.3
plugin_merge_commit
plugin_nested=
(cd "$repo" && bash "$SCRIPT" --head "$plugin_head" --branch pvnested >/dev/null 2>&1); pv_rc=$?
assert_eq "$pv_rc" "8" "a plugin.json with only a nested version key gets no merge-forward delta round"

# A delta round whose panel produced no rows is still pending, so
# the SAME <from> <to> pair may start again without a second counter bump; once
# a critic reviewed the head, or for any other pair, the one delta round is used.
three_rounds pendingdelta suggestion
fix_commit pendingdelta
pd_r3="$cap_r3_head"
pd_head="$cap_fix_head"
pd1_out="$(cd "$repo" && PANEL_MODE=fail bash "$SCRIPT" --head "$pd_head" --branch pendingdelta 2>"$tmp/pd1.err")"; pd1_rc=$?
assert_eq "$pd1_rc" "0" "a failed delta-round panel run fails open"
assert_has "$pd1_out" "pr-check: delta round 4 on pendingdelta (from $pd_r3)" "the failed run was the delta round"
pd2_out="$(cd "$repo" && PANEL_MODE=clean bash "$SCRIPT" --head "$pd_head" --branch pendingdelta 2>"$tmp/pd2.err")"; pd2_rc=$?
assert_eq "$pd2_rc" "0" "a failed delta-round panel run does not consume the delta round"
assert_has "$pd2_out" "pr-check: delta round 4 on pendingdelta (from $pd_r3)" "the same pair reruns as the delta round"
assert_eq "$(cat "$git_dir/cr-review-rounds/pendingdelta.round")" "4" "a reused delta round leaves the counter at 4"
pd3_out="$(cd "$repo" && PANEL_MODE=clean bash "$SCRIPT" --head "$pd_head" --branch pendingdelta 2>&1)"; pd3_rc=$?
assert_eq "$pd3_rc" "8" "a delta round the panel reviewed is used up"
assert_has "$pd3_out" "delta round was already used" "used-up delta refusal names the reason"
three_rounds pendingother suggestion
fix_commit pendingother
(cd "$repo" && PANEL_MODE=fail bash "$SCRIPT" --head "$cap_fix_head" --branch pendingother >/dev/null 2>&1) || fail "pendingother failed delta setup"
printf 'more\n' >> "$repo/pendingother.txt"
git -C "$repo" commit -q -am "more pendingother"
pdo_out="$(cd "$repo" && PANEL_MODE=clean bash "$SCRIPT" --head "$(git -C "$repo" rev-parse pendingother)" --branch pendingother 2>&1)"; pdo_rc=$?
assert_eq "$pdo_rc" "8" "a pending delta round is never reused for a different head"
assert_lacks "$pdo_out" "younger than two hours" "10578 the fallback settled the round: a different head does not wait"
assert_has "$pdo_out" "delta round was already used" "different-pair refusal names the reason"

# Round-3 findings are keyed by id + artifact + perspective, so
# settling one finding does not hide another that shares its id.
three_rounds keyedr3 clean
for ap in "diff off" "spec on"; do
    # shellcheck disable=SC2086 # ap splits into the artifact and the perspective on purpose
    set -- $ap
    CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" finding \
        --branch keyedr3 --head "$cap_r3_head" --model stub --id stub-1 --severity sug --file f.txt --line 1 \
        --verdict "" --artifact "$1" --perspective "$2" >/dev/null 2>"$tmp/keyedr3-finding.err" || fail "keyedr3 finding $ap"
done
CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" amend \
    --branch keyedr3 --head "$cap_r3_head" --id stub-1 --artifact spec --perspective on --set verdict=disproved \
    --reason 'settle only the spec finding' >/dev/null 2>"$tmp/keyedr3-amend.err" || fail "keyedr3 amend"
fix_commit keyedr3
(cd "$repo" && bash "$SCRIPT" --head "$cap_fix_head" --branch keyedr3 >/dev/null 2>&1); keyedr3_rc=$?
assert_eq "$keyedr3_rc" "0" "settling one finding does not hide another with the same id"

# In the delta round an Important counts as classified only when
# fu_class is exactly hardening.
three_rounds polishimp suggestion
fix_commit polishimp
polishimp_head="$cap_fix_head"
printf 'pending\n' > "$git_dir/cr-pending/polishimp"
(cd "$repo" && PANEL_MODE=important bash "$SCRIPT" --head "$polishimp_head" --branch polishimp >/dev/null 2>"$tmp/err-polish") || fail "polish delta producer run"
CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" amend \
    --branch polishimp --head "$polishimp_head" --id stub-1 --set fu_class=polish \
    --reason 'adjudicated polish' >/dev/null 2>"$tmp/polish-amend.err" || fail "polish amend"
(cd "$repo" && bash "$fx/scripts/cr/review-round.sh" defer --head "$polishimp_head" --branch polishimp --defer-to HIMMEL-9005 >"$tmp/defer-polish.out" 2>"$tmp/defer-polish.err"); defer_polish_rc=$?
assert_eq "$defer_polish_rc" "4" "a delta-round Important classed polish is refused"
assert_has "$(cat "$tmp/defer-polish.err")" "explicit fu_class amend" "polish Important refusal names the remedy"
if [ -e "$git_dir/cr-pending/polishimp" ]; then pass "polish Important leaves the marker pending"; else fail "polish Important leaves the marker pending"; fi

# The delta Important deferral clears the new head through the
# REAL clear-review-marker.sh, not the stub installed below.
three_rounds important suggestion
CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" amend \
    --branch important --head "$cap_r3_head" --id stub-1 --set verdict=fixed \
    --reason 'round-3 finding answered by the fix commit' >/dev/null 2>"$tmp/important-r3.err" || fail "important round-3 disposition"
printf '%s\n' "SWEEP [stub-1@$cap_r3_head] class=stub :: single-site search=git grep -n stub" \
    | (cd "$repo" && bash "$fx/scripts/cr/write-verdicts.sh" sweep --branch important) >/dev/null 2>"$tmp/important-sweep.err" \
    || fail "important round-3 sweep record"
fix_commit important
important_head="$cap_fix_head"
git -C "$repo" push -q -u origin important
write_real_marker important "$important_head"
out6="$(cd "$repo" && PANEL_MODE=important bash "$SCRIPT" --head "$important_head" --branch important 2>"$tmp/err6")"; rc6=$?
assert_eq "$rc6" "0" "delta-round Important producer run completes for adjudication"
assert_has "$out6" "pr-check: delta round 4 on important" "Important run is the delta round"
(cd "$repo" && bash "$fx/scripts/cr/review-round.sh" defer --head "$important_head" --branch important --defer-to HIMMEL-9001 >/dev/null 2>"$tmp/defer6u.err"); defer6u_rc=$?
assert_eq "$defer6u_rc" "4" "a delta-round Important without an fu_class amend is refused"
assert_has "$(cat "$tmp/defer6u.err")" "explicit fu_class amend" "unclassified Important refusal names the remedy"
if [ -e "$git_dir/cr-pending/important" ]; then pass "an unclassified Important leaves the marker pending"; else fail "an unclassified Important leaves the marker pending"; fi
CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" amend \
    --branch important --head "$important_head" --id stub-1 --set fu_class=hardening --set fu_why=no-check \
    --reason 'classified hardening by the adjudicator' >/dev/null 2>"$tmp/important-class.err" || fail "important fu_class amend"
defer6="$(cd "$repo" && bash "$fx/scripts/cr/review-round.sh" defer --head "$important_head" --branch important --defer-to "${_TK}9001" 2>"$tmp/defer6.err")"; defer6_rc=$?
assert_eq "$defer6_rc" "0" "delta-round Important finding is deferred"
assert_has "$defer6" "clear-cr-marker CLEARED branch=important sha=$important_head" "deferred delta-round Important finding clears the new head through the real gate"
if [ -e "$git_dir/cr-pending/important" ]; then fail "the real gate clears the delta-round Important marker"; else pass "the real gate clears the delta-round Important marker"; fi
assert_has "$(cat "$git_dir/cr-critic-scores.jsonl")" '"fu_class":"hardening"' "delta-deferred Important findings are classed hardening"

# Later controls only need to observe whether clearance was attempted; the
# successful paths above deliberately used the real gate.
install_clear_stub

# A Critical finding still blocks the delta round.
three_rounds critical suggestion
fix_commit critical
critical_head="$cap_fix_head"
printf 'pending\n' > "$git_dir/cr-pending/critical"
(cd "$repo" && PANEL_MODE=critical bash "$SCRIPT" --head "$critical_head" --branch critical >/dev/null 2>"$tmp/err-crit") || fail "critical delta producer run"
(cd "$repo" && bash "$fx/scripts/cr/review-round.sh" defer --head "$critical_head" --branch critical --defer-to HIMMEL-9003 >"$tmp/defer-crit.out" 2>"$tmp/defer-crit.err"); defer_crit_rc=$?
assert_eq "$defer_crit_rc" "4" "delta-round Critical finding blocks disposition"
assert_has "$(cat "$tmp/defer-crit.err")" "remain blocking in the delta round" "Critical disposition explains the block"
assert_lacks "$(cat "$CLEAR_CALLS" 2>/dev/null)" "critical" "Critical finding never invokes marker clearance"
if [ -e "$git_dir/cr-pending/critical" ]; then pass "Critical finding leaves the marker pending"; else fail "Critical finding leaves the marker pending"; fi

# An Important finding the adjudicator classes escape still blocks it.
three_rounds escape suggestion
fix_commit escape
escape_head="$cap_fix_head"
printf 'pending\n' > "$git_dir/cr-pending/escape"
(cd "$repo" && PANEL_MODE=important bash "$SCRIPT" --head "$escape_head" --branch escape >/dev/null 2>"$tmp/err-esc") || fail "escape delta producer run"
CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" amend \
    --branch escape --head "$escape_head" --id stub-1 --set fu_class=escape \
    --reason 'adjudicated escape-class' >/dev/null 2>"$tmp/escape-amend.err" || fail "escape amend"
(cd "$repo" && bash "$fx/scripts/cr/review-round.sh" defer --head "$escape_head" --branch escape --defer-to HIMMEL-9004 >"$tmp/defer-esc.out" 2>"$tmp/defer-esc.err"); defer_esc_rc=$?
assert_eq "$defer_esc_rc" "4" "delta-round escape-class finding blocks disposition"
assert_lacks "$(cat "$CLEAR_CALLS" 2>/dev/null)" "escape" "escape-class finding never invokes marker clearance"

# A missing parent ticket stops after the producer writes findings and can be
# resumed against those rows with an explicit ticket, without another panel call.
three_rounds capped suggestion
fix_commit capped
capped_head="$cap_fix_head"
printf 'pending\n' > "$git_dir/cr-pending/capped"
before_missing_calls="$(wc -l < "$PANEL_CALLS" | tr -d ' ')"
out7="$(cd "$repo" && PANEL_MODE=suggestion bash "$SCRIPT" --head "$capped_head" --branch capped 2>"$tmp/err7")"; rc7=$?
assert_eq "$rc7" "0" "delta-round missing-ticket producer run completes"
assert_has "$out7" "pr-check: delta round 4 on capped" "missing-ticket run still reports its round"
(cd "$repo" && bash "$fx/scripts/cr/review-round.sh" defer --head "$capped_head" --branch capped >"$tmp/defer7.out" 2>"$tmp/defer7.err"); defer7_rc=$?
assert_eq "$defer7_rc" 0 "9498 delta-round polish Suggestions need no defer ticket: the round finishes"
assert_lacks "$(cat "$tmp/defer7.err")" "no parent ticket" "9498 a polish-only round asks for no parent ticket"
assert_has "$(cat "$tmp/defer7.out")" "clear-cr-marker: CR clean" "9498 the polish-only round clears through the sanctioned script"
after_missing_calls="$(wc -l < "$PANEL_CALLS" | tr -d ' ')"
assert_eq "$after_missing_calls" "$((before_missing_calls + 1))" "polish-only flow invokes the panel exactly once"
if [ -e "$git_dir/cr-pending/capped" ]; then fail "9498 the polish-only round clears the marker"; else pass "9498 the polish-only round clears the marker"; fi
ledger="$(grep '"kind":"amend"' "$git_dir/cr-critic-scores.jsonl" 2>/dev/null | grep '"branch":"capped"' | grep '"verdict":"deferred"')"
assert_has "$ledger" 'Polish finding noted in the PR body: no ticket filed' "9498 the polish-only round records the noted reason"
assert_lacks "$ledger" 'deferred_to' "9498 the polish-only round records no ticket"

# An explicit ticket still takes every pending finding, as before (recovery without rerunning the panel).
three_rounds capped2 suggestion
fix_commit capped2
capped2_head="$cap_fix_head"
printf 'pending\n' > "$git_dir/cr-pending/capped2"
(cd "$repo" && PANEL_MODE=suggestion bash "$SCRIPT" --head "$capped2_head" --branch capped2 >/dev/null 2>"$tmp/err7b") || fail "capped2 delta producer run"
after_missing_calls="$(wc -l < "$PANEL_CALLS" | tr -d ' ')"
cap_ticket_n=9002
recover_out="$(cd "$repo" && CR_DEFER_TO="HIMMEL-$cap_ticket_n" bash "$fx/scripts/cr/review-round.sh" defer --head "$capped2_head" --branch capped2 2>"$tmp/recover.err")"; recover_rc=$?
assert_eq "$recover_rc" "0" "environment ticket resumes deferred disposition"
assert_has "$recover_out" "clear-cr-marker: CR clean" "recovery clears through the sanctioned script"
recover_calls="$(wc -l < "$PANEL_CALLS" | tr -d ' ')"
assert_eq "$recover_calls" "$after_missing_calls" "recovery dispositions recorded results without rerunning the panel"
ledger="$(grep '"branch":"capped2"' "$git_dir/cr-critic-scores.jsonl" 2>/dev/null)"
assert_has "$ledger" '"deferred_to":"HIMMEL-9002"' "recovery records the environment-supplied ticket"
assert_has "$ledger" '"fu_class":"polish"' "cap-deferred Suggestions are classed polish"
if [ -e "$git_dir/cr-pending/capped2" ]; then fail "recovery clears the marker"; else pass "recovery clears the marker"; fi

calls="$(cat "$PANEL_CALLS" 2>/dev/null)"
expected_prefix="$(printf '%s\n%s\n%s\n%s' "$head1" "$head2" "$head3" "$other_head")"
assert_has "$calls" "$expected_prefix" "early rounds run the actual captured heads"

# review-round.sh promote: agreed findings absent at a clean
# round head become terminal `fixed` amends, idempotently.
promote_ledger="$git_dir/cr-critic-scores.jsonl"
git -C "$repo" checkout -q -b promote main
printf 'promote-a\n' > "$repo/promote.txt"
git -C "$repo" add promote.txt
git -C "$repo" commit -q -m promote-a
promote_head_a="$(git -C "$repo" rev-parse promote)"
printf 'promote-b\n' >> "$repo/promote.txt"
git -C "$repo" commit -q -am promote-b
promote_head_b="$(git -C "$repo" rev-parse promote)"

# (a) agreed, not re-raised at the clean head -> promoted to fixed.
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" finding \
    --branch promote --head "$promote_head_a" --model stub --id find-a \
    --severity sug --file promote.txt --line 1 --verdict "" \
    --text "tidy up the promote fixture alpha"
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" amend \
    --branch promote --head "$promote_head_a" --id find-a \
    --set verdict=agreed --reason "worker agrees with alpha"

# (b) agreed, re-raised (same fingerprint reappears) at the clean head -> still-open.
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" finding \
    --branch promote --head "$promote_head_a" --model stub --id find-b \
    --severity sug --file promote.txt --line 2 --verdict "" \
    --text "tidy up the promote fixture beta"
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" amend \
    --branch promote --head "$promote_head_a" --id find-b \
    --set verdict=agreed --reason "worker agrees with beta"
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" finding \
    --branch promote --head "$promote_head_b" --model stub --id find-b2 \
    --severity sug --file promote.txt --line 2 --verdict "" \
    --text "tidy up the promote fixture beta"

# (c) already terminal (fixed) -> untouched.
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" finding \
    --branch promote --head "$promote_head_a" --model stub --id find-c \
    --severity sug --file promote.txt --line 3 --verdict "" \
    --text "tidy up the promote fixture gamma"
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" amend \
    --branch promote --head "$promote_head_a" --id find-c \
    --set verdict=fixed --reason "already fixed by hand"

# (d) deferred -> untouched, deferred_to intact.
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" finding \
    --branch promote --head "$promote_head_a" --model stub --id find-d \
    --severity sug --file promote.txt --line 4 --verdict "" \
    --text "tidy up the promote fixture delta"
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" amend \
    --branch promote --head "$promote_head_a" --id find-d \
    --set verdict=deferred --set deferred_to=HIMMEL-9010 --set fu_class=hardening --set fu_why=no-check --set class=new:promote-fixture --reason "deferred by hand"

# (h) agreed at an earlier head, its fingerprint reappears at the clean head
# but that reappearance is deferred, not resolved
# -> still-open: deferred means the issue is still real.
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" finding \
    --branch promote --head "$promote_head_a" --model stub --id find-h \
    --severity sug --file promote.txt --line 7 --verdict "" \
    --text "tidy up the promote fixture theta"
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" amend \
    --branch promote --head "$promote_head_a" --id find-h \
    --set verdict=agreed --reason "worker agrees with theta"
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" finding \
    --branch promote --head "$promote_head_b" --model stub --id find-h2 \
    --severity sug --file promote.txt --line 7 --verdict "" \
    --text "tidy up the promote fixture theta"
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" amend \
    --branch promote --head "$promote_head_b" --id find-h2 \
    --set verdict=deferred --set deferred_to=HIMMEL-9011 --reason "tracked, out of scope"

# (i) agreed on a DIVERGENT commit that is not an ancestor of the clean head
# -> still-open even with no fingerprint
# match: --head never reviewed past that commit, so its absence proves nothing.
git -C "$repo" checkout -q -b promote-divergent main
printf 'divergent\n' > "$repo/divergent.txt"
git -C "$repo" add divergent.txt
git -C "$repo" commit -q -m divergent
promote_head_divergent="$(git -C "$repo" rev-parse promote-divergent)"
git -C "$repo" checkout -q promote
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" finding \
    --branch promote --head "$promote_head_divergent" --model stub --id find-i \
    --severity sug --file divergent.txt --line 1 --verdict "" \
    --text "tidy up the promote fixture iota"
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" amend \
    --branch promote --head "$promote_head_divergent" --id find-i \
    --set verdict=agreed --reason "worker agrees with iota"

# (f) agreed AT the clean head itself ->
# still-open: no later commit could have fixed a finding raised THIS round.
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" finding \
    --branch promote --head "$promote_head_b" --model stub --id find-f \
    --severity sug --file promote.txt --line 5 --verdict "" \
    --text "tidy up the promote fixture zeta"
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" amend \
    --branch promote --head "$promote_head_b" --id find-f \
    --set verdict=agreed --reason "worker agrees with zeta"

# (g) agreed at an earlier head, its fingerprint reappears at the clean head
# but that reappearance is already disproved
# -> promoted: a DISPOSITIONED occurrence is not a live re-raise.
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" finding \
    --branch promote --head "$promote_head_a" --model stub --id find-g \
    --severity sug --file promote.txt --line 6 --verdict "" \
    --text "tidy up the promote fixture eta"
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" amend \
    --branch promote --head "$promote_head_a" --id find-g \
    --set verdict=agreed --reason "worker agrees with eta"
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" finding \
    --branch promote --head "$promote_head_b" --model stub --id find-g2 \
    --severity sug --file promote.txt --line 6 --verdict "" \
    --text "tidy up the promote fixture eta"
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" amend \
    --branch promote --head "$promote_head_b" --id find-g2 \
    --set verdict=disproved --reason "not reproducible at this head"

# (m) no amend at all, no verdict on the finding row (the exact #617 shape)
# -> still-open, tagged unadjudicated: nobody dispositioned it,
# so the round is not certified clean over it either.
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" finding \
    --branch promote --head "$promote_head_a" --model stub --id find-m \
    --severity sug --file promote.txt --line 9 --verdict "" \
    --text "tidy up the promote fixture mu"

promote_out1="$(cd "$repo" && bash "$fx/scripts/cr/review-round.sh" promote --branch promote --head "$promote_head_b")"; promote_rc1=$?
assert_eq "$promote_rc1" "3" "promote exits 3 while a re-raised finding is still open"
assert_has "$promote_out1" "promoted find-a@" "promote (a) not-re-raised agreed finding is promoted"
assert_has "$promote_out1" "still-open find-b@" "promote (b) re-raised agreed finding stays open"
assert_has "$promote_out1" "skip-terminal find-c@" "promote (c) already-fixed row is skipped"
assert_has "$promote_out1" "skip-terminal find-d@" "promote (d) deferred row is skipped"
assert_has "$promote_out1" "still-open find-f@" "promote (f) same-head agreed finding is never auto-fixed"
assert_has "$promote_out1" "promoted find-g@" "promote (g) an earlier agreed finding promotes when its head-H reappearance is already disproved"
assert_has "$promote_out1" "still-open find-h@" "promote (h) a deferred head-H reappearance keeps the earlier agreed finding still-open"
assert_has "$promote_out1" "still-open find-i@" "promote (i) a finding on a non-ancestor commit is never promoted"
assert_has "$promote_out1" "$(printf 'still-open find-m@%s (unadjudicated)' "$(printf '%s' "$promote_head_a" | cut -c1-8)")" "promote (m) an unadjudicated finding (no verdict, no amend) is still-open, tagged (unadjudicated), not silently skipped"
promote_ledger_content="$(cat "$promote_ledger" 2>/dev/null)"
assert_has "$promote_ledger_content" '"finding_id":"find-a"' "promoted amend targets find-a"
assert_has "$promote_ledger_content" '"verdict":"fixed"' "promote writes a fixed verdict"
assert_has "$promote_ledger_content" 'Promoted from agreed: no re-raise at clean round head' "promote amend carries the promotion reason"
assert_has "$promote_ledger_content" '"deferred_to":"HIMMEL-9010"' "promote (d) leaves deferred_to intact"
find_a_amends="$(LEDGER="$promote_ledger" node -e 'const fs=require("fs"),e=process.env;let n=0;for(const l of fs.readFileSync(e.LEDGER,"utf8").trim().split("\n")){const o=JSON.parse(l);if(o.kind==="amend"&&o.finding_id==="find-a"&&o.set&&o.set.verdict==="fixed")n++}process.stdout.write(String(n))')"
assert_eq "$find_a_amends" "1" "promote (a) writes exactly one fixed amend"

# (e) second run is idempotent: no new amend, same decisions.
promote_out2="$(cd "$repo" && bash "$fx/scripts/cr/review-round.sh" promote --branch promote --head "$promote_head_b")"; promote_rc2=$?
assert_eq "$promote_rc2" "3" "second promote run still reports the unresolved re-raise"
assert_lacks "$promote_out2" "promoted find-a@" "second promote run does not re-promote find-a"
assert_has "$promote_out2" "skip-terminal find-a@" "second promote run reports find-a as already terminal"
find_a_amends_2="$(LEDGER="$promote_ledger" node -e 'const fs=require("fs"),e=process.env;let n=0;for(const l of fs.readFileSync(e.LEDGER,"utf8").trim().split("\n")){const o=JSON.parse(l);if(o.kind==="amend"&&o.finding_id==="find-a"&&o.set&&o.set.verdict==="fixed")n++}process.stdout.write(String(n))')"
assert_eq "$find_a_amends_2" "1" "second promote run writes zero new amends for find-a"
assert_has "$promote_out2" "still-open find-m@" "second promote run still reports find-m as unadjudicated"
find_m_amends="$(LEDGER="$promote_ledger" node -e 'const fs=require("fs"),e=process.env;let n=0;for(const l of fs.readFileSync(e.LEDGER,"utf8").trim().split("\n")){const o=JSON.parse(l);if(o.kind==="amend"&&o.finding_id==="find-m")n++}process.stdout.write(String(n))')"
assert_eq "$find_m_amends" "0" "an unadjudicated (empty-verdict) row is never written to"

# CR_LEDGER pin: an ambient CR_LEDGER in the
# caller's environment must not redirect the amend write to a different file
# than the one promote just read and evaluated.
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" finding \
    --branch promote --head "$promote_head_a" --model stub --id find-j \
    --severity sug --file promote.txt --line 8 --verdict "" \
    --text "tidy up the promote fixture kappa"
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" amend \
    --branch promote --head "$promote_head_a" --id find-j \
    --set verdict=agreed --reason "worker agrees with kappa"
bogus_ledger="$tmp/bogus-ledger-shouldnt-be-used.jsonl"
promote_out_env="$(cd "$repo" && CR_LEDGER="$bogus_ledger" bash "$fx/scripts/cr/review-round.sh" promote --branch promote --head "$promote_head_b")"
assert_has "$promote_out_env" "promoted find-j@" "an ambient CR_LEDGER does not stop promote reading the real ledger"
if [ -e "$bogus_ledger" ]; then fail "ambient CR_LEDGER redirected the amend write"; else pass "ambient CR_LEDGER never gets a write"; fi
assert_has "$(cat "$promote_ledger" 2>/dev/null)" '"finding_id":"find-j"' "find-j's fixed amend lands in the real ledger promote evaluated"

# review-round.sh's own amendsByKey gains the branch dimension,
# mirroring ledger-append.sh / clear-review-marker.sh / handover-bridge.sh.
# Two branches can legitimately share a head, so
# an amend recorded while judging one branch must never leak into another
# branch's promote decision.
git -C "$repo" branch branchkey-b "$promote_head_a"

# (n) cross-branch: an amend recorded for branch "promote" at promote_head_a
# must NOT apply to a same-id finding on branch "branchkey-b" at the same
# head, even though the two branches share both the head and the finding id.
# ledger-append.sh itself now refuses to WRITE a mismatched --branch amend,
# so this exercises review-round.sh's READ side directly by
# injecting the raw ledger row an older writer (or a foreign branch's
# own legitimate amend that later collided) could have produced.
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" finding \
    --branch branchkey-b --head "$promote_head_a" --model stub --id find-n \
    --severity sug --file promote.txt --line 10 --verdict "" \
    --text "tidy up the promote fixture nu"
printf '{"kind":"amend","ts":"2020-01-01T00:00:00Z","branch":"promote","target_head":"%s","finding_id":"find-n","artifact":"diff","perspective":"off","set":{"verdict":"agreed"},"reason":"worker agrees with nu on the OTHER branch"}\n' "$promote_head_a" >> "$promote_ledger"

# (o) same-branch positive control: an amend recorded for branch
# "branchkey-b" at promote_head_a DOES apply while judging branchkey-b.
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" finding \
    --branch branchkey-b --head "$promote_head_a" --model stub --id find-o \
    --severity sug --file promote.txt --line 11 --verdict "" \
    --text "tidy up the promote fixture xi"
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" amend \
    --branch branchkey-b --head "$promote_head_a" --id find-o \
    --set verdict=agreed --reason "worker agrees with xi on its own branch"

# (p) legacy back-compat: an amend row with NO branch field at all (written
# before branches were stamped) still applies to ANY branch.
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" finding \
    --branch branchkey-b --head "$promote_head_a" --model stub --id find-p \
    --severity sug --file promote.txt --line 12 --verdict "" \
    --text "tidy up the promote fixture pi"
printf '{"kind":"amend","ts":"2020-01-01T00:00:00Z","target_head":"%s","finding_id":"find-p","artifact":"diff","perspective":"off","set":{"verdict":"agreed"},"reason":"legacy branchless amend"}\n' "$promote_head_a" >> "$promote_ledger"

git -C "$repo" checkout -q branchkey-b
branchkey_out="$(cd "$repo" && bash "$fx/scripts/cr/review-round.sh" promote --branch branchkey-b --head "$promote_head_b")"
git -C "$repo" checkout -q promote
assert_has "$branchkey_out" "$(printf 'still-open find-n@%s (unadjudicated)' "$(printf '%s' "$promote_head_a" | cut -c1-8)")" "HIMMEL-3461 (n) a different branch's amend does not merge into this branch's finding"
assert_has "$branchkey_out" "promoted find-o@" "HIMMEL-3461 (o) a same-branch amend still merges (positive control)"
assert_has "$branchkey_out" "promoted find-p@" "HIMMEL-3461 (p) a legacy branchless amend still applies (back-compat)"

# (q) past the ledger's first signed amend, a hand-written amend that disproves
# a re-raised finding is dropped (still-open); the same verdict written through
# ledger-append.sh, which signs it, is honoured (skip-terminal).
_rr_home="$HOME"
export HOME="$tmp/qhome"
mkdir -p "$HOME/.config/himmel"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$HOME/.config/himmel/go-hmac.key"
git -C "$repo" branch authq "$promote_head_b"
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" finding \
    --branch authq --head "$promote_head_a" --model stub --id find-q \
    --severity imp --file promote.txt --line 13 --verdict "" \
    --text "tidy up the promote fixture rho"
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" amend \
    --branch authq --head "$promote_head_a" --id find-q \
    --set verdict=agreed --reason "worker agrees with rho"
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" finding \
    --branch authq --head "$promote_head_b" --model stub --id find-q2 \
    --severity imp --file promote.txt --line 13 --verdict "" \
    --text "tidy up the promote fixture rho"
printf '{"kind":"amend","ts":"2020-01-01T00:00:00Z","branch":"authq","target_head":"%s","finding_id":"find-q","artifact":"diff","perspective":"off","set":{"verdict":"disproved"},"reason":"hand-written"}\n' "$promote_head_a" >> "$promote_ledger"
git -C "$repo" checkout -q authq
authq_out="$(cd "$repo" && bash "$fx/scripts/cr/review-round.sh" promote --branch authq --head "$promote_head_b")"
assert_has "$authq_out" "still-open find-q@" "HIMMEL-6511 (q) an unsigned disproved amend after the cutover does not settle the re-raised finding"
CR_LEDGER="$promote_ledger" bash "$fx/scripts/cr/ledger-append.sh" amend \
    --branch authq --head "$promote_head_a" --id find-q \
    --set verdict=disproved --reason "rho is unreachable from the fixture"
authq_out="$(cd "$repo" && bash "$fx/scripts/cr/review-round.sh" promote --branch authq --head "$promote_head_b")"
assert_has "$authq_out" "skip-terminal find-q@" "HIMMEL-6511 (q) a signed disproved amend still settles the finding"
git -C "$repo" checkout -q promote
export HOME="$_rr_home"

# Negative control: a malformed ledger row refuses automatic promotion and writes nothing.
promote_lines_before="$(wc -l < "$promote_ledger" | tr -d ' ')"
printf 'not-json-at-all\n' >> "$promote_ledger"
(cd "$repo" && bash "$fx/scripts/cr/review-round.sh" promote --branch promote --head "$promote_head_b" >/dev/null 2>"$tmp/promote3.err"); promote_rc3=$?
promote_lines_after="$(wc -l < "$promote_ledger" | tr -d ' ')"
assert_eq "$promote_rc3" "1" "a malformed ledger row makes promote exit 1"
assert_has "$(cat "$tmp/promote3.err")" "malformed CR ledger row" "malformed-ledger refusal names the reason"
assert_eq "$promote_lines_after" "$((promote_lines_before + 1))" "malformed-ledger run appends nothing beyond the injected garbage line"

fi
# A judge NO-GO on the last reviewed head, as the chief-kit
# verdict writer records it, buys exactly one delta round. The records are
# written by the real writer from the fixture anchor, so the scope the writer
# and review-round.sh resolve must agree.
mkdir -p "$fx/scripts/handover/chief-kit"
cp "$HERE/../handover/chief-kit/write-verdict.sh" "$fx/scripts/handover/chief-kit/write-verdict.sh"
cp "$HERE/../handover/chief-kit/delta-class.sh" "$fx/scripts/handover/chief-kit/delta-class.sh"
for lib in go-gate.sh handover-path.sh user-slug.sh forge.sh forge-github.sh forge-bitbucket.sh git-clean.sh gate-repo-resolver.sh; do
    cp "$HERE/../lib/$lib" "$fx/scripts/lib/$lib"
done
git -C "$fx" -c init.defaultBranch=main init -q
vroot="$tmp/hroot"
mkdir -p "$vroot"
HANDOVER_DIR="$vroot" USER_SLUG=tuser
export HANDOVER_DIR USER_SLUG
# Records carry a mac under the GO key; the fixture gets its own.
mkdir -p "$tmp/jhome/.config/himmel"
printf '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef\n' > "$tmp/jhome/.config/himmel/go-hmac.key"
chmod 600 "$tmp/jhome/.config/himmel/go-hmac.key"
HOME="$tmp/jhome"
export HOME
vscope="$vroot/tuser/fx/verdicts"
# resign <qid> <file>: re-mac a record the test edited to model an older shape.
resign() {
    local rs_body rs_mac
    rs_body="$(sed '/^mac: /d' "$2"; printf x)"; rs_body="${rs_body%x}"
    rs_mac="$(printf '%s' "$rs_body" | bash -c '. "$1"; go_verdict_mac "$2" "$3" "$4"' _ "$fx/scripts/lib/go-gate.sh" tuser/fx "$1" "$(basename "$2" .md)")" || fail "resign $1"
    { printf '%s' "$rs_body"; printf 'mac: %s\n' "$rs_mac"; } > "$2"
}
# The writer takes evidence only from /tmp/claude-<uid>/.
jscratch="/tmp/claude-$(id -u)"
[ -d "$jscratch" ] || mkdir -m 700 "$jscratch" || fail "cannot create $jscratch"
jev="$(mktemp -d "$jscratch/pr-check-rounds.XXXXXX")" || { fail "mktemp -d in $jscratch"; exit 1; }
trap 'rm -rf "$tmp" "$jev"' EXIT
printf 'class: option-parsing\n\nthe fix does not hold\n' > "$jev/judge-evidence.md"
judge() {
    env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_RELAY CLAUDE_CODE_SESSION_ID=judge-sess-4700 \
        bash "$fx/scripts/handover/chief-kit/write-verdict.sh" "$1" "$2" "$3" \
        --pr 1 --evidence-file "$jev/judge-evidence.md" >/dev/null 2>"$tmp/judge-$1.err" || fail "judge writes $1 $2"
}
start_round() {
    (cd "$repo" && PANEL_MODE="${2:-clean}" bash "$SCRIPT" --head "$1" --branch "$3" 2>&1)
}
judge_go() {
    env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_RELAY CLAUDE_CODE_SESSION_ID=judge-sess-4700 \
        bash "$fx/scripts/handover/chief-kit/write-verdict.sh" "$1" GO "$2" \
        --pr "$3" --evidence-file "$jev/judge-evidence.md" >/dev/null 2>"$tmp/judge-go-$1.err" || fail "judge writes GO $1 at $2"
}
if _rounds_part a; then

# RED: a judge NO-GO on the round-3 head enables the delta round for its fix.
three_rounds judgenogo clean
jn_r3="$cap_r3_head"
fix_commit judgenogo
jn_fix="$cap_fix_head"
jn_out="$(start_round "$jn_fix" clean judgenogo)"; jn_rc=$?
assert_eq "$jn_rc" "8" "without a judge record, a fix after a clean round 3 gets no delta round"
judge jn-1 NO-GO "$jn_r3"
jn_out="$(start_round "$jn_fix" clean judgenogo)"; jn_rc=$?
assert_eq "$jn_rc" "0" "a judge NO-GO on the last reviewed head enables the delta round"
assert_has "$jn_out" "pr-check: delta round 4 on judgenogo (from $jn_r3)" "the judge-triggered round is a delta from the last reviewed head"
assert_has "$(cat "$git_dir/cr-review-rounds/judgenogo.delta")" "verdict:jn-1" "the delta state names the judge record"
# Each record buys one round: the reviewed delta head needs its own NO-GO.
printf 'second fix\n' >> "$repo/judgenogo.txt"
git -C "$repo" commit -q -am "judgenogo second fix"
jn_fix2="$(git -C "$repo" rev-parse judgenogo)"
jn2_out="$(start_round "$jn_fix2" clean judgenogo)"; jn2_rc=$?
assert_eq "$jn2_rc" "8" "a judge record for an earlier head buys no second delta round"
assert_has "$jn2_out" "delta round was already used" "second-delta refusal still names the used delta"
printf 'class: cwd-indirection\n\na different finding\n' > "$jev/judge-evidence.md"
judge jn-2 NO-GO "$jn_fix"
jn3_out="$(start_round "$jn_fix2" clean judgenogo)"; jn3_rc=$?
assert_eq "$jn3_rc" "0" "a fresh judge NO-GO on the reviewed delta head buys one more delta round"
assert_has "$jn3_out" "pr-check: delta round 5 on judgenogo (from $jn_fix)" "the next judge round is scoped from the delta head"

# Guards of the post-cap round, each shown RED by deleting it.
# (a) A head a judge record already bought a round from is not eligible: the
# .verdicts history carries a record keyed on the reviewed head.
postcap_setup pcjudged suggestion
postcap_amend pcjudged "$postcap_d_head" stub-1 fixed
postcap_amend pcjudged "$postcap_d_head" stub-2 fixed
printf '%s %s %s\n' "$postcap_d_head" "$postcap_d_head" "pcj-0/judge-test" >> "$git_dir/cr-review-rounds/pcjudged.verdicts"
postcap_fix pcjudged
postcap_out="$(postcap_start pcjudged)"; postcap_rc=$?
assert_eq "$postcap_rc" "8" "a head a judge record already bought a round from gets no post-cap round"

# (b) The post-cap round never consumes a judge record: with a NO-GO on the
# reviewed head AND every finding fixed, the round runs and the record stays.
postcap_setup pcjkeep suggestion
postcap_amend pcjkeep "$postcap_d_head" stub-1 fixed
postcap_amend pcjkeep "$postcap_d_head" stub-2 fixed
printf 'class: shell-parsing\n\nthe fix does not hold\n' > "$jev/judge-evidence.md"
judge pcjkeep-1 NO-GO "$postcap_d_head"
postcap_fix pcjkeep
postcap_out="$(postcap_start pcjkeep)"; postcap_rc=$?
assert_eq "$postcap_rc" "0" "a judge record beside all-fixed findings still runs the post-cap round"
assert_has "$(cat "$git_dir/cr-review-rounds/pcjkeep.delta" 2>/dev/null)" "$postcap_d_head $postcap_f_head postcap-fixed" "the round is the post-cap one, not the judge's"
if grep -q "^$postcap_d_head " "$git_dir/cr-review-rounds/pcjkeep.verdicts" 2>/dev/null; then
    fail "the post-cap round never consumes the judge record"
else
    pass "the post-cap round never consumes the judge record"
fi

# (c) The post-cap round needs the used delta pair to END on the reviewed head.
# A delta round whose panel left no critic rows leaves the pair ending on an
# unreviewed head; the scope falls back to the round-3 head, whose findings are
# all fixed, yet no round ran there: nothing.
three_rounds pcunrev suggestion
postcap_amend pcunrev "$cap_r3_head" stub-1 fixed
fix_commit pcunrev
(cd "$repo" && PANEL_MODE=fail bash "$SCRIPT" --head "$cap_fix_head" --branch pcunrev >/dev/null 2>&1) \
    || fail "pcunrev panel-less delta round setup exited non-zero"
assert_has "$(cat "$git_dir/cr-review-rounds/pcunrev.delta" 2>/dev/null)" "$cap_r3_head $cap_fix_head fix" "pcunrev fixture: the pair ends on the unreviewed fix head"
rr_settle pcunrev "$cap_fix_head"
postcap_fix pcunrev
postcap_out="$(postcap_start pcunrev)"; postcap_rc=$?
assert_eq "$postcap_rc" "8" "a used pair ending on another head buys no post-cap round"

# The record binds to this branch's PR (its pr: line, and its
# branch: line when present); a GO, another head, another PR, a record with no
# pr: line, or an unresolvable PR buys no delta round.
printf 'class: tool-defaults\n\nthe fix does not hold\n' > "$jev/judge-evidence.md"
for pb_case in pb-accept pb-branch-ok pb-go pb-other-head pb-other-pr pb-no-pr-line pb-gh-fails pb-other-branch pb-unsigned pb-edited; do
    three_rounds "$pb_case" clean
    pb_r3="$cap_r3_head"
    fix_commit "$pb_case"
    pb_word=NO-GO pb_head="$pb_r3" pb_pr=1 pb_branch="" pb_gh=0 pb_want=8
    case "$pb_case" in
        pb-accept) pb_want=0 ;;
        pb-branch-ok) pb_branch="$pb_case"; pb_want=0 ;;
        pb-go) pb_word=GO ;;
        pb-other-head) pb_head="$cap_fix_head" ;;
        pb-other-pr) pb_pr=2 ;;
        pb-gh-fails) pb_gh=1 ;;
        pb-other-branch) pb_branch=some-other-branch ;;
    esac
    env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_RELAY CLAUDE_CODE_SESSION_ID=judge-sess-4632 \
        bash "$fx/scripts/handover/chief-kit/write-verdict.sh" "$pb_case" "$pb_word" "$pb_head" \
        --pr "$pb_pr" ${pb_branch:+--branch "$pb_branch"} --evidence-file "$jev/judge-evidence.md" \
        >/dev/null 2>"$tmp/judge-$pb_case.err" || fail "judge writes $pb_case"
    # A hand-copied exact-format record (no mac) or an edited one.
    [ "$pb_case" != pb-unsigned ] || sed -i.bak '/^mac: /d' "$vscope/$pb_case/judge.md"
    [ "$pb_case" != pb-edited ] || sed -i.bak 's/does not hold/holds/' "$vscope/$pb_case/judge.md"
    rm -f "$vscope/$pb_case/judge.md.bak"
    if [ "$pb_case" = pb-no-pr-line ]; then
        # Model a record written before the pr: line existed.
        sed -i.bak '/^pr: /d' "$vscope/$pb_case/judge.md"
        rm -f "$vscope/$pb_case/judge.md.bak"
        resign "$pb_case" "$vscope/$pb_case/judge.md"
    fi
    pb_rc=0
    pb_out="$(GH_PR_RC="$pb_gh" start_round "$cap_fix_head" clean "$pb_case")" || pb_rc=$?
    assert_eq "$pb_rc" "$pb_want" "$pb_case"
    [ "$pb_case" != pb-gh-fails ] || assert_has "$pb_out" "cannot resolve the one open PR for $pb_case" "pb-gh-fails names the unresolved PR"
    if [ "$pb_want" = 8 ]; then
        assert_eq "$(cat "$git_dir/cr-review-rounds/$pb_case.round")" "3" "$pb_case leaves counter unchanged"
        [ -e "$git_dir/cr-review-rounds/$pb_case.verdicts" ] && fail "$pb_case consumed a record it refused"
    else
        assert_has "$(cat "$git_dir/cr-review-rounds/$pb_case.delta")" "verdict:$pb_case" "$pb_case delta names the record"
    fi
done
# The binding only chooses which record BUYS the round: an unbound NO-GO at
# the last head still feeds the class veto, so a repeated class
# refuses even when an unsettled round-3 finding would admit the fix trigger.
pb_anc="$(git -C "$repo" rev-parse main)"
for pb_case in pv-bound pv-gh-fails pv-no-pr-line pv-other-pr pv-other-branch; do
    three_rounds "$pb_case" suggestion
    pb_r3="$cap_r3_head"
    fix_commit "$pb_case"
    pb_pr=1 pb_branch="" pb_gh=0
    case "$pb_case" in
        pv-gh-fails) pb_gh=1 ;;
        pv-other-pr) pb_pr=2 ;;
        pv-other-branch) pb_branch=some-other-branch ;;
    esac
    for pb_head in "$pb_anc" "$pb_r3"; do
        env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_RELAY CLAUDE_CODE_SESSION_ID=judge-sess-4632 \
            bash "$fx/scripts/handover/chief-kit/write-verdict.sh" "$pb_case" NO-GO "$pb_head" \
            --pr "$pb_pr" ${pb_branch:+--branch "$pb_branch"} --evidence-file "$jev/judge-evidence.md" \
            >/dev/null 2>"$tmp/judge-$pb_case.err" || fail "judge writes $pb_case"
    done
    if [ "$pb_case" = pv-no-pr-line ]; then
        sed -i.bak '/^pr: /d' "$vscope/$pb_case/judge.md" "$vscope/$pb_case/judge-$pb_r3.md"
        rm -f "$vscope/$pb_case/"*.bak
        resign "$pb_case" "$vscope/$pb_case/judge.md"
        resign "$pb_case" "$vscope/$pb_case/judge-$pb_r3.md"
    fi
    pb_rc=0
    pb_out="$(GH_PR_RC="$pb_gh" start_round "$cap_fix_head" clean "$pb_case")" || pb_rc=$?
    assert_eq "$pb_rc" "8" "$pb_case repeated class refuses the delta round"
    assert_has "$pb_out" "repeated NO-GO class tool-defaults" "$pb_case names the repeated class"
    assert_eq "$(cat "$git_dir/cr-review-rounds/$pb_case.round")" "3" "$pb_case leaves counter unchanged"
done

fi
if _rounds_part b; then
# Real writer records on two reviewed heads must not buy
# repeated rounds for the same class. Without the class stop this reaches 5.
three_rounds classrepeat clean
cr_first="$cap_r3_head"
fix_commit classrepeat
cr_second="$cap_fix_head"
printf 'class: option-parsing\n\nfirst option-parsing finding\n' > "$jev/judge-evidence.md"
judge class-repeat NO-GO "$cr_first"
cr_out="$(start_round "$cr_second" clean classrepeat)"; cr_rc=$?
assert_eq "$cr_rc" "0" "first class delta is allowed"
printf 'another fix\n' >> "$repo/classrepeat.txt"
git -C "$repo" commit -q -am "classrepeat another fix"
cr_third="$(git -C "$repo" rev-parse classrepeat)"
printf 'class: option-parsing\n\nsecond option-parsing finding\n' > "$jev/judge-evidence.md"
judge class-repeat-next NO-GO "$cr_second"
cr_out="$(start_round "$cr_third" clean classrepeat)"; cr_rc=$?
assert_eq "$cr_rc" "8" "class-repeat-across-heads-refused"
assert_has "$cr_out" "option-parsing" "class repeat refusal names the class"
assert_has "$cr_out" "layer-decision:" "class repeat refusal names the way out"
# Keep the first head's history on this branch, but use a different class
# for other positive controls so unrelated fixture qids cannot stop them.
for class_case in different-class-allowed layer-decision-unlocks other-repeat-refused class-set-overlap-refused legacy-classless-nogo-never-matches finding-trigger-history-retained second-candidate-repeat-refused candidate-class-history-retained unsigned-nogo-still-vetoes forged-layer-decision-refused foreign-pr-layer-decision-refused unreadable-sibling-fails-closed go-layer-round-head-unlocks go-layer-edited-refused go-layer-unsigned-refused go-layer-other-head-refused go-layer-foreign-pr-refused go-layer-unbound-nogo-buys-nothing go-layer-malformed-hint go-layer-scope-go-refused go-layer-delta-from-go-refused go-layer-noop-go-refused go-layer-nogo-at-round-head-refused go-layer-unsigned-nogo-at-round-head-refused go-layer-unreadable-at-round-head-refused go-layer-veto-keeps-stdout-clean; do
    cc_L='layer-decision: os same-uid file access belongs at the OS layer'
    cc_panel=clean
    [ "$class_case" != finding-trigger-history-retained ] || cc_panel=suggestion
    three_rounds "$class_case" "$cc_panel"
    cc_first="$cap_r3_head"
    fix_commit "$class_case"
    cc_second="$cap_fix_head"
    cc_first_class=option-parsing
    cc_next_class=option-parsing
    cc_want=8
    cc_layer=""
    case "$class_case" in
        different-class-allowed) cc_next_class=cwd-indirection; cc_want=0 ;;
        layer-decision-unlocks) cc_layer='layer-decision: os same-uid file access belongs at the OS layer'; cc_want=0 ;;
        other-repeat-refused) cc_first_class=other; cc_next_class=other ;;
        class-set-overlap-refused) cc_first_class='shell-parsing, option-parsing'; cc_next_class='reader-allowlist, shell-parsing' ;;
        legacy-classless-nogo-never-matches) cc_want=0 ;;
        unreadable-sibling-fails-closed) cc_next_class=cwd-indirection ;;
        go-layer-round-head-unlocks) cc_want=0 ;;
        go-layer-veto-keeps-stdout-clean) cc_layer="$cc_L"; cc_want=0 ;;
    esac
    printf 'class: %s\nclass-reason: fixture\n\nfirst finding\n' "$cc_first_class" > "$jev/judge-evidence.md"
    judge "$class_case-first" NO-GO "$cc_first"
    if [ "$class_case" = candidate-class-history-retained ]; then
        printf 'class: cwd-indirection\n\nfirst candidate\n' > "$jev/judge-evidence.md"
        judge "a-$class_case-first" NO-GO "$cc_first"
    fi
    if [ "$class_case" = legacy-classless-nogo-never-matches ]; then
        # Model a record written before class: existed, retaining its stamp.
        sed -i.bak '/^class:/d' "$vscope/$class_case-first/judge.md"
        rm -f "$vscope/$class_case-first/judge.md.bak"
        resign "$class_case-first" "$vscope/$class_case-first/judge.md"
    fi
    cc_out="$(start_round "$cc_second" clean "$class_case")"; cc_rc=$?
    assert_eq "$cc_rc" "0" "$class_case first round setup"
    printf 'next fix\n' >> "$repo/$class_case.txt"
    git -C "$repo" commit -q -am "$class_case next fix"
    cc_third="$(git -C "$repo" rev-parse "$class_case")"
    printf 'class: %s\nclass-reason: fixture\n%s\n\nnext finding\n' "$cc_next_class" "$cc_layer" > "$jev/judge-evidence.md"
    if [ "$class_case" = go-layer-unbound-nogo-buys-nothing ]; then
        env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_RELAY CLAUDE_CODE_SESSION_ID=judge-sess-4700 \
            bash "$fx/scripts/handover/chief-kit/write-verdict.sh" "$class_case-next" NO-GO "$cc_second" \
            --pr 2 --evidence-file "$jev/judge-evidence.md" >/dev/null 2>"$tmp/judge-$class_case-next.err" || fail "judge writes $class_case-next for another PR"
    else
        judge "$class_case-next" NO-GO "$cc_second"
    fi
    if [ "$class_case" = second-candidate-repeat-refused ]; then
        printf 'class: cwd-indirection\n\nanother current candidate\n' > "$jev/judge-evidence.md"
        judge "a-$class_case-next" NO-GO "$cc_second"
    fi
    if [ "$class_case" = forged-layer-decision-refused ]; then
        # A hand-written NO-GO for the same head carrying a
        # layer-decision beside a signed repeated-class NO-GO must not lift the stop.
        printf 'class: option-parsing\nlayer-decision: os forged unsigned escape\n\nforged\n' > "$jev/judge-evidence.md"
        judge "a-$class_case-next" NO-GO "$cc_second"
        sed -i.bak '/^mac: /d' "$vscope/a-$class_case-next/judge.md"
    fi
    if [ "$class_case" = foreign-pr-layer-decision-refused ]; then
        # A signed layer-decision written for another PR does not
        # lift this PR's repeated-class stop.
        printf 'class: option-parsing\nlayer-decision: os signed for another PR\n\nforeign\n' > "$jev/judge-evidence.md"
        env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_RELAY CLAUDE_CODE_SESSION_ID=judge-sess-4700 \
            bash "$fx/scripts/handover/chief-kit/write-verdict.sh" "a-$class_case-next" NO-GO "$cc_second" \
            --pr 2 --evidence-file "$jev/judge-evidence.md" >/dev/null 2>"$tmp/judge-foreign.err" || fail "judge writes foreign-pr record"
    fi
    if [ "$class_case" = unreadable-sibling-fails-closed ]; then
        # A repeated-class NO-GO whose qid also holds an empty (unreadable
        # whole) sibling keeps its qid in the class history; the round is refused,
        # not granted on the readable different-class record alone.
        printf 'class: option-parsing\n\nrepeat in a qid with a broken sibling\n' > "$jev/judge-evidence.md"
        judge "b-$class_case" NO-GO "$cc_second"
        : > "$vscope/b-$class_case/z-empty.md"
    fi
    cc_round="$cc_third"
    case "$class_case" in
        go-layer-*)
            cc_goq="$class_case-next" cc_gohead="$cc_third" cc_gopr=1 cc_goev="$cc_L" cc_gofile=""
            case "$class_case" in
                go-layer-edited-refused) cc_goq="a-$class_case-next"; cc_goev="" ;;
                go-layer-unsigned-refused) cc_goq="a-$class_case-next" ;;
                go-layer-other-head-refused) cc_gohead="$cc_first" ;;
                go-layer-foreign-pr-refused) cc_gopr=2 ;;
                go-layer-malformed-hint) cc_goev='layer-decision: same-uid access is OS work' ;;
                go-layer-scope-go-refused) cc_goev="$cc_L"$'\n'"delta-scope: test-only"$'\n'"delta-from: $cc_second" ;;
                go-layer-delta-from-go-refused) cc_goev="$cc_L"$'\n'"delta-from: $cc_second" ;;
                go-layer-noop-go-refused) cc_goev="" ;;
            esac
            case "$class_case" in
                go-layer-edited-refused|go-layer-unsigned-refused)
                    printf 'class: option-parsing\n\nanother current candidate\n' > "$jev/judge-evidence.md"
                    judge "$cc_goq" NO-GO "$cc_second" ;;
            esac
            printf '%s\n\nthe next fix holds\n' "$cc_goev" > "$jev/judge-evidence.md"
            judge_go "$cc_goq" "$cc_gohead" "$cc_gopr"
            cc_gofile="$vscope/$cc_goq/judge-$cc_gohead.md"
            [ -f "$cc_gofile" ] || fail "$class_case: the writer left no GO at $cc_gofile"
            case "$class_case" in
                go-layer-edited-refused)
                    awk -v l="$cc_L" '/^mac: / { print l } { print }' "$cc_gofile" > "$tmp/go-edited.md" && mv "$tmp/go-edited.md" "$cc_gofile" ;;
                go-layer-unsigned-refused)
                    sed -i.bak '/^mac: /d' "$cc_gofile"; rm -f "$cc_gofile.bak" ;;
                go-layer-nogo-at-round-head-refused|go-layer-unsigned-nogo-at-round-head-refused|go-layer-veto-keeps-stdout-clean)
                    printf 'class: option-parsing\n\na NO-GO for the round head\n' > "$jev/judge-evidence.md"
                    judge "b-$class_case" NO-GO "$cc_third"
                    [ "$class_case" != go-layer-unsigned-nogo-at-round-head-refused ] || sed -i.bak '/^mac: /d' "$vscope/b-$class_case/judge.md"
                    rm -f "$vscope/b-$class_case/judge.md.bak" ;;
                go-layer-unreadable-at-round-head-refused)
                    mkdir -p "$vscope/_x"; : > "$vscope/_x/judge.md" ;;
                go-layer-noop-go-refused)
                    printf 'next fix again\n' >> "$repo/$class_case.txt"
                    git -C "$repo" commit -q -am "$class_case no-op head"
                    cc_fourth="$(git -C "$repo" rev-parse "$class_case")"
                    printf '%s\n\nnothing new to judge\n' "$cc_L" > "$jev/judge-evidence.md"
                    cc_om="$(git -C "$repo" rev-parse refs/remotes/origin/main)"
                    cc_blob="$(printf '%s\n' '^scripts/ci/ci-trust-paths\.txt$' | git -C "$repo" hash-object -w --stdin)"
                    GIT_INDEX_FILE="$tmp/noop-index" git -C "$repo" read-tree "$cc_om"
                    GIT_INDEX_FILE="$tmp/noop-index" git -C "$repo" update-index --add --cacheinfo "100644,$cc_blob,scripts/ci/ci-trust-paths.txt"
                    cc_tree="$(GIT_INDEX_FILE="$tmp/noop-index" git -C "$repo" write-tree)"
                    cc_tc="$(git -C "$repo" commit-tree "$cc_tree" -p "$cc_om" -m "trust list")"
                    git -C "$repo" update-ref refs/remotes/origin/main "$cc_tc"
                    rm -f "$tmp/noop-index"
                    (cd "$repo" && env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_RELAY HIMMEL_REPO="$repo" CLAUDE_CODE_SESSION_ID=judge-sess-4700 \
                        bash "$fx/scripts/handover/chief-kit/write-verdict.sh" "$class_case-next" GO "$cc_fourth" \
                        --pr 1 --evidence-file "$jev/judge-evidence.md" --delta-noop "$cc_third") \
                        >/dev/null 2>"$tmp/judge-$class_case-noop.err" || fail "judge writes the $class_case no-op GO: $(cat "$tmp/judge-$class_case-noop.err")"
                    git -C "$repo" update-ref refs/remotes/origin/main "$cc_om"
                    [ -f "$vscope/$class_case-next/delta-noop-$cc_fourth.md" ] || fail "$class_case: the writer left no no-op GO"
                    cc_round="$cc_fourth" ;;
            esac ;;
    esac
    # An unsigned NO-GO buys no round but still feeds the class veto.
    [ "$class_case" != unsigned-nogo-still-vetoes ] || sed -i.bak '/^mac: /d' "$vscope/$class_case-next/judge.md"
    cc_out="$(start_round "$cc_round" clean "$class_case")"; cc_rc=$?
    assert_eq "$cc_rc" "$cc_want" "$class_case"
    rm -f "$vscope/b-$class_case/z-empty.md"
    rm -rf "$vscope/_x"
    if [ "$cc_want" = 8 ]; then
        assert_eq "$(cat "$git_dir/cr-review-rounds/$class_case.round")" "4" "$class_case leaves counter unchanged"
        case "$class_case" in
            unreadable-sibling-fails-closed|go-layer-unbound-nogo-buys-nothing) ;;
            *) assert_has "$cc_out" "layer-decision:" "$class_case names decision remedy" ;;
        esac
    fi
    case "$class_case" in
        go-layer-unbound-nogo-buys-nothing)
            assert_has "$cc_out" "no judge NO-GO for" "$class_case: the lift happened, only the buying failed" ;;
        go-layer-malformed-hint)
            assert_has "$cc_out" "lacks a layer keyword" "$class_case names the missing keyword" ;;
        go-layer-nogo-at-round-head-refused|go-layer-unsigned-nogo-at-round-head-refused)
            assert_has "$cc_out" "b-$class_case/judge.md rules NO-GO for $cc_third - a GO layer-decision there is not honoured" "$class_case names the round-head NO-GO" ;;
        go-layer-unreadable-at-round-head-refused)
            assert_has "$cc_out" "_x/judge.md cannot be read whole - a GO layer-decision at $cc_third is not honoured" "$class_case names the unreadable record" ;;
        go-layer-veto-keeps-stdout-clean)
            assert_has "$cc_out" "b-$class_case/judge.md rules NO-GO for $cc_third - a GO layer-decision there is not honoured" "$class_case names the round-head NO-GO"
            assert_eq "$(awk '{ print $3 }' "$git_dir/cr-review-rounds/$class_case.delta")" "verdict:$class_case-next" "$class_case keeps the delta trigger clean" ;;
    esac
done
# A consumed qid cannot buy another round, but later NO-GOs in that
# same-PR qid must still veto a fresh, different-class judge trigger.
for consumed_case in consumed-qid-repeat-refused consumed-qid-layer-unlocks; do
    three_rounds "$consumed_case" clean
    cq_first="$cap_r3_head"
    fix_commit "$consumed_case"
    cq_second="$cap_fix_head"
    printf 'class: option-parsing\n\nfirst finding\n' > "$jev/judge-evidence.md"
    judge "$consumed_case" NO-GO "$cq_first"
    cq_out="$(start_round "$cq_second" clean "$consumed_case")"; cq_rc=$?
    assert_eq "$cq_rc" "0" "$consumed_case first round setup"
    printf 'next fix\n' >> "$repo/$consumed_case.txt"
    git -C "$repo" commit -q -am "$consumed_case next fix"
    cq_third="$(git -C "$repo" rev-parse "$consumed_case")"
    cq_layer=""
    cq_want=8
    if [ "$consumed_case" = consumed-qid-layer-unlocks ]; then
        cq_layer='layer-decision: os same-uid access belongs at the OS layer'
        cq_want=0
    fi
    printf 'class: option-parsing\n%s\n\nrepeated finding\n' "$cq_layer" > "$jev/judge-evidence.md"
    judge "$consumed_case" NO-GO "$cq_second"
    if [ "$cq_want" = 8 ]; then
        cq_out="$(start_round "$cq_third" clean "$consumed_case")"; cq_rc=$?
        assert_eq "$cq_rc" "8" "consumed-only qid cannot spend again"
        assert_has "$cq_out" "layer-decision:" "consumed-only repeat still names class remedy"
    fi
    printf 'class: cwd-indirection\n\nfresh different-class trigger\n' > "$jev/judge-evidence.md"
    judge "$consumed_case-next" NO-GO "$cq_second"
    cq_out="$(start_round "$cq_third" clean "$consumed_case")"; cq_rc=$?
    assert_eq "$cq_rc" "$cq_want" "$consumed_case"
    if [ "$cq_want" = 8 ]; then
        assert_eq "$(cat "$git_dir/cr-review-rounds/$consumed_case.round")" "4" "$consumed_case leaves counter unchanged"
        assert_has "$cq_out" "layer-decision:" "$consumed_case names class remedy"
    fi
done
# A git error (exit 128: the earlier head is missing from this
# clone) is not proof the earlier NO-GO is off this PR. The record must keep
# its class veto; only a clean exit 1 drops it.
three_rounds ancestry-error-keeps-record clean
ae_first="$cap_r3_head"
fix_commit ancestry-error-keeps-record
ae_second="$cap_fix_head"
printf 'class: cwd-indirection\n\nfirst finding\n' > "$jev/judge-evidence.md"
judge ancestry-error-first NO-GO "$ae_first"
ae_out="$(start_round "$ae_second" clean ancestry-error-keeps-record)"; ae_rc=$?
assert_eq "$ae_rc" "0" "ancestry-error first round setup"
printf 'next fix\n' >> "$repo/ancestry-error-keeps-record.txt"
git -C "$repo" commit -q -am "ancestry-error next fix"
ae_third="$(git -C "$repo" rev-parse ancestry-error-keeps-record)"
ae_missing="$(printf 'b%.0s' $(seq 1 40))"
printf 'class: option-parsing\n\nearlier head absent from this clone\n' > "$jev/judge-evidence.md"
judge ancestry-error-candidate NO-GO "$ae_missing"
printf 'class: option-parsing\n\ncurrent repeat\n' > "$jev/judge-evidence.md"
judge ancestry-error-candidate NO-GO "$ae_second"
ae_out="$(start_round "$ae_third" clean ancestry-error-keeps-record)"; ae_rc=$?
assert_eq "$ae_rc" "8" "a git error on the ancestry check keeps the earlier NO-GO"
assert_has "$ae_out" "ancestry check could not run" "git-error line is stable and names the check"
assert_has "$ae_out" "option-parsing" "git-error refusal names the retained class"

three_rounds same-head-not-a-repeat clean
sh_first="$cap_r3_head"
fix_commit same-head-not-a-repeat
printf 'class: option-parsing\n\nsame head findings\n' > "$jev/judge-evidence.md"
judge same-head-one NO-GO "$sh_first"
judge same-head-two NO-GO "$sh_first"
sh_out="$(start_round "$cap_fix_head" clean same-head-not-a-repeat)"; sh_rc=$?
assert_eq "$sh_rc" "0" "same-head-not-a-repeat"
assert_has "$sh_out" "delta round 4" "same-head NO-GOs buy the first delta only"
printf 'class: option-parsing\n\nthe fix does not hold\n' > "$jev/judge-evidence.md"

# The same record never buys a second round, even while its round is pending.
three_rounds judgeonce clean
jo_r3="$cap_r3_head"
fix_commit judgeonce
judge jo-1 NO-GO "$jo_r3"
(start_round "$cap_fix_head" fail judgeonce >/dev/null) || fail "judgeonce pending delta setup"
rr_settle judgeonce "$cap_fix_head"
printf 'another\n' >> "$repo/judgeonce.txt"
git -C "$repo" commit -q -am "judgeonce another"
jo_out="$(start_round "$(git -C "$repo" rev-parse judgeonce)" clean judgeonce)"; jo_rc=$?
assert_eq "$jo_rc" "8" "a second delta round on the same judge record is refused"
assert_has "$jo_out" "delta round was already used" "same-record refusal names the used delta"
assert_eq "$(cat "$git_dir/cr-review-rounds/judgeonce.round")" "4" "the refused second delta leaves the counter at 4"

# A delta round that fails to record does not spend the judge record.
three_rounds judgekeep clean
jk_r3="$cap_r3_head"
fix_commit judgekeep
judge jk-1 NO-GO "$jk_r3"
# A read-only directory at the .delta path fails only the delta write.
mkdir "$git_dir/cr-review-rounds/judgekeep.delta"
chmod a-w "$git_dir/cr-review-rounds/judgekeep.delta"
jk_out="$(start_round "$cap_fix_head" clean judgekeep)"; jk_rc=$?
chmod u+w "$git_dir/cr-review-rounds/judgekeep.delta"
rm -rf "$git_dir/cr-review-rounds/judgekeep.delta"
assert_eq "$jk_rc" "5" "an unwritable delta state fails the judge-triggered round"
jk_out="$(start_round "$cap_fix_head" clean judgekeep)"; jk_rc=$?
assert_eq "$jk_rc" "0" "the judge record survives a failed delta write and buys the round on retry"
assert_has "$jk_out" "pr-check: delta round 4 on judgekeep (from $jk_r3)" "the retried judge round is the delta round"

# Forged, unsigned or malformed records are refused.
judge_refused() {  # <branch> <label>: the fix head after a clean round 3 stays refused
    _jr_out="$(start_round "$cap_fix_head" clean "$1")"; _jr_rc=$?
    assert_eq "$_jr_rc" "8" "$2"
    assert_eq "$(cat "$git_dir/cr-review-rounds/$1.round")" "3" "$2 (counter stays at 3)"
}
three_rounds jhand clean
fix_commit jhand
mkdir -p "$vscope/jhand-1"
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
printf '# VERDICT jhand-1 - judge\n\n## Verdict\n\n**NO-GO** for head `%s`.\n' "$cap_r3_head" > "$vscope/jhand-1/judge.md"
judge_refused jhand "a hand-written record without the writer's stamp is refused"
three_rounds jbadline clean
fix_commit jbadline
judge jbad-1 NO-GO "$cap_r3_head"
sed -i.bak 's/^\*\*NO-GO\*\* for head/**NO-GO** at head/' "$vscope/jbad-1/judge.md"
rm -f "$vscope/jbad-1/judge.md.bak"
judge_refused jbadline "a record whose verdict line does not parse is refused"
three_rounds jqid clean
fix_commit jqid
judge jqid-1 NO-GO "$cap_r3_head"
mkdir -p "$vscope/jqid-2"
mv "$vscope/jqid-1/judge.md" "$vscope/jqid-2/judge.md"
judge_refused jqid "a record moved under another qid is refused"
three_rounds jgo clean
fix_commit jgo
judge jgo-1 GO "$cap_r3_head"
judge_refused jgo "a judge GO is no delta trigger"
three_rounds jother clean
fix_commit jother
judge jother-1 NO-GO "$cap_fix_head"
judge_refused jother "a NO-GO for another head is no delta trigger"
three_rounds jscope clean
fix_commit jscope
judge jscope-1 NO-GO "$cap_r3_head"
mkdir -p "$vroot/tuser/elsewhere/verdicts"
mv "$vscope/jscope-1" "$vroot/tuser/elsewhere/verdicts/jscope-1"
judge_refused jscope "a record in another repo's verdict scope is refused"
three_rounds jlink clean
fix_commit jlink
judge jlink-1 NO-GO "$cap_r3_head"
mv "$vscope/jlink-1" "$tmp/jlink-real"
ln -s "$tmp/jlink-real" "$vscope/jlink-1"
judge_refused jlink "a symlinked verdict directory is refused"
# A record with the writer's layout but a bad stamp is refused.
three_rounds jstamp clean
fix_commit jstamp
judge jstamp-1 NO-GO "$cap_r3_head"
sed -i.bak 's/^writer-session: .*/writer-session: forged session!/' "$vscope/jstamp-1/judge.md"
rm -f "$vscope/jstamp-1/judge.md.bak"
judge_refused jstamp "a laid-out record with a malformed writer-session stamp is refused"
three_rounds jwhen clean
fix_commit jwhen
judge jwhen-1 NO-GO "$cap_r3_head"
sed -i.bak 's/^written-at: .*/written-at: yesterday/' "$vscope/jwhen-1/judge.md"
rm -f "$vscope/jwhen-1/judge.md.bak"
judge_refused jwhen "a laid-out record with a malformed written-at stamp is refused"

# One record buys one round even when .head never moved. The
# counter write fails after the delta and verdict writes landed, so the
# .verdicts line is the only thing refusing a second round from that head,
# even when a fresh, unconsumed record exists for it.
real_mv="$(command -v mv)"
mkdir -p "$tmp/mvshim"
cat > "$tmp/mvshim/mv" <<SHIM
#!/usr/bin/env bash
for a in "\$@"; do case "\$a" in */jonly.round) exit 1 ;; esac; done
exec "$real_mv" "\$@"
SHIM
chmod +x "$tmp/mvshim/mv"
three_rounds jonly clean
jy_r3="$cap_r3_head"
fix_commit jonly
judge jy-1 NO-GO "$jy_r3"
jy_rc=0; PATH="$tmp/mvshim:$PATH" start_round "$cap_fix_head" clean jonly >/dev/null || jy_rc=$?
assert_eq "$jy_rc" "5" "a failed counter write fails the judge-triggered round"
assert_has "$(cat "$git_dir/cr-review-rounds/jonly.verdicts" 2>/dev/null)" " jy-1/" "the judge record was consumed before the counter write"
assert_eq "$(cat "$git_dir/cr-review-rounds/jonly.head" 2>/dev/null)" "$jy_r3" "the failed round leaves the last reviewed head in place"
# A fresh record for the same head: only the per-head .verdicts line refuses it.
judge jy-2 NO-GO "$jy_r3"
printf 'another\n' >> "$repo/jonly.txt"
git -C "$repo" commit -q -am "jonly another"
jy_rc=0; start_round "$(git -C "$repo" rev-parse jonly)" clean jonly >/dev/null || jy_rc=$?
assert_eq "$jy_rc" "8" "the consumed record alone refuses a second round from the same head"
assert_eq "$(cat "$git_dir/cr-review-rounds/jonly.round")" "3" "the refused round leaves the counter at 3"

# A record is consumed by qid across branches, so two branches
# with the same last reviewed head cannot each spend the same NO-GO.
three_rounds jbr1 clean
jbr_r3="$cap_r3_head"
git -C "$repo" checkout -q -b jbr2 "$jbr_r3"
(start_round "$jbr_r3" clean jbr2 >/dev/null) || fail "jbr2 fixture setup round 1"
# A repeat start at one head reuses its round, so seed the other two.
printf '3\n' > "$git_dir/cr-review-rounds/jbr2.round"
# The ledger dedups avail on (head,model), so the stub's jbr1 row hides jbr2's:
# give jbr2 its own critic row at the shared head.
CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" avail \
    --branch jbr2 --head "$jbr_r3" --model stub-jbr2 --status ok >/dev/null 2>"$tmp/jbr2-avail.err" || fail "jbr2 avail setup"
judge jbr-1 NO-GO "$jbr_r3"
git -C "$repo" checkout -q jbr1
fix_commit jbr1
jbr_rc=0; start_round "$cap_fix_head" clean jbr1 >/dev/null || jbr_rc=$?
assert_eq "$jbr_rc" "0" "the judge NO-GO buys the delta round on the first branch"
git -C "$repo" checkout -q jbr2
printf 'fix2\n' >> "$repo/jbr1.txt"
git -C "$repo" commit -q -am "fix jbr2"
cap_fix_head="$(git -C "$repo" rev-parse jbr2)"
jbr_rc=0; start_round "$cap_fix_head" clean jbr2 >/dev/null || jbr_rc=$?
assert_eq "$jbr_rc" "8" "the same judge record buys no round on a second branch with the same reviewed head"
assert_eq "$(cat "$git_dir/cr-review-rounds/jbr2.round")" "3" "the refused second-branch round leaves its counter at 3"

# A consumed-qid scan that fails refuses the record rather than
# reading as "not consumed". chmod is ignored by root, so a grep shim fails
# the cross-branch scan and a directory stands in for the per-head file.
real_grep="$(command -v grep)"
mkdir -p "$tmp/grepshim"
cat > "$tmp/grepshim/grep" <<SHIM
#!/usr/bin/env bash
for a in "\$@"; do [ "\$a" = "--include=*.verdicts" ] && exit 2; done
exec "$real_grep" "\$@"
SHIM
chmod +x "$tmp/grepshim/grep"
three_rounds jscan clean
fix_commit jscan
judge jscan-1 NO-GO "$cap_r3_head"
js_rc=0; js_out="$(PATH="$tmp/grepshim:$PATH" start_round "$cap_fix_head" clean jscan)" || js_rc=$?
assert_eq "$js_rc" "8" "a failed cross-branch consumed-qid scan refuses the judge record"
assert_has "$js_out" "cannot scan" "the failed cross-branch scan is named"
assert_eq "$(cat "$git_dir/cr-review-rounds/jscan.round")" "3" "the refused scan-failure round leaves the counter at 3"
three_rounds jhscan clean
fix_commit jhscan
judge jhscan-1 NO-GO "$cap_r3_head"
mkdir "$git_dir/cr-review-rounds/jhscan.verdicts"
jh_rc=0; jh_out="$(start_round "$cap_fix_head" clean jhscan)" || jh_rc=$?
rm -rf "$git_dir/cr-review-rounds/jhscan.verdicts"
assert_eq "$jh_rc" "8" "an unreadable per-head .verdicts refuses the judge record"
assert_has "$jh_out" "cannot read" "the unreadable per-head .verdicts is named"
assert_eq "$(cat "$git_dir/cr-review-rounds/jhscan.round")" "3" "the refused per-head scan-failure round leaves the counter at 3"

fi
# A judge-signed record admits ONE post-cap delta round for a
# test- or lint-only delta. The record is a GO written by the real writer for
# the delta's NEW head, carrying `delta-scope:` and `delta-from:` evidence lines.
scope_commit() {
    printf '%s %s tests\n' "$cap_r3_head" "$cap_r3_head" "$cap_r3_head" "$cap_r3_head" "$cap_r3_head" "$cap_r3_head" \
        "$cap_r3_head" "$cap_r3_head" "$cap_r3_head" "$cap_r3_head" > "$git_dir/cr-review-rounds/$1.free"
    mkdir -p "$(dirname "$repo/$2")"
    printf '%s\n' "$2" >> "$repo/$2"
    git -C "$repo" add "$2"
    git -C "$repo" commit -q -m "scope change $2"
    scope_head="$(git -C "$repo" rev-parse "$1")"
}
scope_judge() {
    # scope_judge <qid> <head> <scope> <from>
    printf 'delta-scope: %s\ndelta-from: %s\n\nthe delta changes no production path\n' "$3" "$4" > "$jev/judge-evidence.md"
    judge "$1" GO "$2"
}
if _rounds_part b; then
cp "$jev/judge-evidence.md" "$tmp/js-evidence.bak"
fill_record() {
    mkdir -p "$vscope/$1"
    printf '# VERDICT %s - r\n\nwriter-session: fill\nwritten-at: 2026-01-01T00:00:00Z\n\n## Verdict\n\n%s\n\npr: 1\nmac: %064d\n' \
        "$1" "$2" 0 > "$vscope/$1/r.md"
}
fill_bucket() {
    local n=1
    while [ "$n" -le 200 ]; do
        fill_record "fill-$n" "**GO** for head \`$(printf 'f%039d' "$n")\`."
        n=$((n + 1))
    done
    printf 'evidence\n' > "$vscope/VE-x-evidence.md"
    ln -s missing "$vscope/fill-dangling"
    mkdir -p "$vscope/fill-1/sub"
    printf 'out\n' > "$vscope/fill-1/a-out"
}
count_shim() {
    local d="$1" t real
    shift
    mkdir -p "$d"
    for t in "$@"; do
        real="$(command -v "$t")" || { fail "count_shim: no $t"; return 1; }
        cat > "$d/$t" <<SHIM
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$d/$t.count"
exec "$real" "\$@"
SHIM
        chmod +x "$d/$t"
    done
}
count_of() {
    case "$1" in "$tmp"/*) ;; *) fail "count_of: $1 is outside the fixture"; return 1 ;; esac
    if [ -f "$1" ]; then wc -l < "$1" | tr -d ' '; else printf 0; fi
}
snap_count() {
    case "$1" in "$tmp"/*) ;; *) fail "snap_count: $1 is outside the fixture"; return 1 ;; esac
    if [ -f "$1" ]; then grep -c go-verdict-snap "$1"; else printf 0; fi
}
phase_shim() {
    local d="$1" t="$2" ph="$3" rc="$4" real p pats=""
    shift 4
    real="$(command -v "$t")" || { fail "phase_shim: no $t"; return 1; }
    for p in "$@"; do pats="$pats $(printf '%q' "$p")"; done
    mkdir -p "$d"
    cat > "$d/$t" <<SHIM
#!/usr/bin/env bash
cur=""
for pf in "\${TMPDIR:-}"/review-round-start.*/phase; do
    { IFS= read -r cur < "\$pf"; } 2>/dev/null || cur=""
done
if [ "\$cur" = "$ph" ]; then
    all=1
    for p in$pats; do
        m=0
        for a in "\$@"; do
            case "\$a" in \$p) m=1; break ;; esac
        done
        [ "\$m" -eq 1 ] || { all=0; break; }
    done
    [ "\$all" -eq 0 ] || exit $rc
fi
exec "$real" "\$@"
SHIM
    chmod +x "$d/$t"
}
select_shim() {
    local real
    real="$(command -v node)" || { fail "select_shim: no node"; return 1; }
    mkdir -p "$1"
    cat > "$1/node" <<SHIM
#!/usr/bin/env bash
[ "\${VS_MODE:-}" != "$2" ] || exit 3
exec "$real" "\$@"
SHIM
    chmod +x "$1/node"
}
jflow() {
    three_rounds "$1" clean
    fix_commit "$1"
    printf 'class: option-parsing\n\nthe fix does not hold\n' > "$jev/judge-evidence.md"
    judge "$1-1" NO-GO "$cap_r3_head"
}
sflow() {
    three_rounds "$1" clean
    fix_commit "$1"
}
js_rc_is() { if [ "$1" = "$2" ]; then pass "$3"; else fail "$3 (got rc $1, want $2; output: $4)"; fi; }
js_under() { if [ "$1" -lt "$2" ]; then pass "$3"; else fail "$3 (got $1, want under $2)"; fi; }
fill_bucket
js_fills=0
for js_f in "$vscope"/fill-*/r.md; do [ ! -f "$js_f" ] || js_fills=$((js_fills + 1)); done
assert_eq "$js_fills" "200" "postcap-judge-scan: the filler bucket holds 200 records"

row=postcap-judge-scan-nogo-count
jflow jsn
count_shim "$tmp/jsn-shim" openssl
js_out=""; js_rc=0; js_out="$(PATH="$tmp/jsn-shim:$PATH" start_round "$cap_fix_head" clean jsn)" || js_rc=$?
js_n="$(count_of "$tmp/jsn-shim/openssl.count")"
rm -rf "$tmp/jsn-shim"
js_rc_is "$js_rc" 0 "$row: the judge NO-GO still buys the round" "$js_out"
js_under "$js_n" 20 "$row: unrelated records cost no mac check"

row=postcap-judge-scan-scope-count
sflow jss
count_shim "$tmp/jss-shim" mktemp openssl
js_out=""; js_rc=0; js_out="$(PATH="$tmp/jss-shim:$PATH" start_round "$cap_fix_head" clean jss)" || js_rc=$?
js_n="$(count_of "$tmp/jss-shim/openssl.count")"
js_s="$(snap_count "$tmp/jss-shim/mktemp.count")"
rm -rf "$tmp/jss-shim"
js_rc_is "$js_rc" 8 "$row: new work with no record is refused" "$js_out"
assert_has "$js_out" "new product work after three rounds" "$row: the refusal is the new-work line"
js_under "$js_n" 20 "$row: unrelated records cost no mac check"
js_under "$js_s" 21 "$row: unrelated records are not snapshotted"

row=postcap-judge-scan-empty-record-still-refuses
jflow jse
mkdir -p "$vscope/fill-empty"
: > "$vscope/fill-empty/x.md"
js_out=""; js_rc=0; js_out="$(start_round "$cap_fix_head" clean jse)" || js_rc=$?
rm -rf "$vscope/fill-empty"
js_rc_is "$js_rc" 8 "$row: an empty record anywhere still refuses" "$js_out"
assert_has "$js_out" "cannot read class history" "$row: the refusal is the class check's"

row=postcap-judge-scan-crcr-nogo-still-vetoes
three_rounds jsc clean
fix_commit jsc
scope_judge jsc-1 "$cap_fix_head" lint-only "$cap_r3_head"
fill_record fill-crcr "**NO-GO** for head \`$cap_fix_head\`.$(printf '\r\r')"
js_out=""; js_rc=0; js_out="$(start_round "$cap_fix_head" clean jsc)" || js_rc=$?
rm -rf "$vscope/fill-crcr"
js_rc_is "$js_rc" 8 "$row: a NO-GO line ended by two CRs still vetoes the scope round" "$js_out"
assert_has "$js_out" "rules NO-GO for" "$row: the refusal is the veto"

row=postcap-judge-scan-dangling-verdicts-refuses
if grep -rqsF --include='*.verdicts' -e ' jy-1/' -e ' jbr-1/' "$git_dir/cr-review-rounds"; then
    pass "$row: a qid of the bucket is consumed"
else
    fail "$row: a qid of the bucket is consumed"
fi
jflow jsd
ln -s missing "$git_dir/cr-review-rounds/jsd.verdicts"
js_out=""; js_rc=0; js_out="$(start_round "$cap_fix_head" clean jsd)" || js_rc=$?
rm -f "$git_dir/cr-review-rounds/jsd.verdicts"
js_rc_is "$js_rc" 8 "$row: a dangling .verdicts refuses the judge record" "$js_out"
assert_has "$js_out" "for class history - delta round refused" "$row: the refusal names the class history"
assert_lacks "$js_out" "no judge NO-GO is honoured" "$row: the start does not fall through to the head scan"

row=postcap-judge-scan-select-fails-refuses-nogo
jflow jsfn
select_shim "$tmp/jsfn-shim" nogo
js_out=""; js_rc=0; js_out="$(PATH="$tmp/jsfn-shim:$PATH" start_round "$cap_fix_head" clean jsfn)" || js_rc=$?
rm -rf "$tmp/jsfn-shim"
js_rc_is "$js_rc" 8 "$row: a failed selection refuses" "$js_out"
assert_has "$js_out" "verdict selection failed (rc 3) - the judge record is refused" "$row: the refusal names the selection"

row=postcap-judge-scan-select-fails-refuses-scope
sflow jsfs
select_shim "$tmp/jsfs-shim" scope
js_out=""; js_rc=0; js_out="$(PATH="$tmp/jsfs-shim:$PATH" start_round "$cap_fix_head" clean jsfs)" || js_rc=$?
rm -rf "$tmp/jsfs-shim"
js_rc_is "$js_rc" 8 "$row: a failed selection refuses" "$js_out"
assert_has "$js_out" "verdict selection failed (rc 3) - the scope round is refused" "$row: the refusal names the selection"

row=postcap-judge-scan-scope-tree-probe
sflow jstp
phase_shim "$tmp/jstp-shim" grep judge-scope 2 '--include=*.verdicts'
mkdir -p "$tmp/jstp-tmp"
js_out=""; js_rc=0; js_out="$(TMPDIR="$tmp/jstp-tmp" PATH="$tmp/jstp-shim:$PATH" start_round "$cap_fix_head" clean jstp)" || js_rc=$?
rm -rf "$tmp/jstp-shim" "$tmp/jstp-tmp"
js_rc_is "$js_rc" 8 "$row: a failed consumed-tree scan refuses" "$js_out"
assert_has "$js_out" "- the scope record is refused" "$row: the scope reader names the refusal"
assert_lacks "$js_out" "- the judge record is refused" "$row: the NO-GO reader did not refuse"

row=postcap-judge-scan-names-step
jflow jsns-twin
js_t0="$(date +%s)"
start_round "$cap_fix_head" clean jsns-twin >/dev/null || fail "$row: the timing start failed"
js_t=$(( $(date +%s) - js_t0 + 1 ))
js_b=$(( 2 * js_t + 3 ))
[ "$js_b" -le 100 ] || js_b=100
jflow jsns
mkdir -p "$tmp/jsns-shim"
cat > "$tmp/jsns-shim/openssl" <<'SHIM'
#!/usr/bin/env bash
sleep 300
SHIM
chmod +x "$tmp/jsns-shim/openssl"
js_out=""; js_rc=0; js_out="$(CR_REVIEW_START_TIMEOUT_SECS="$js_b" PATH="$tmp/jsns-shim:$PATH" start_round "$cap_fix_head" clean jsns)" || js_rc=$?
n=0; while pgrep -f "$tmp/jsns-shim" >/dev/null 2>&1 && [ "$n" -lt 250 ]; do n=$((n + 1)); sleep 0.1; done
rm -rf "$tmp/jsns-shim"
js_rc_is "$js_rc" 5 "$row: a hung mac check ends at the bound" "$js_out"
assert_has "$js_out" "last step: judge-nogo" "$row: the refusal names the reader"

row=postcap-judge-scan-catfile-fails-refuses
js_l8=""
for js_f in "$vscope"/jy-1/*.md; do js_l8="$(sed -n 8p "$js_f")"; done
case "$js_l8" in
    "**NO-GO** for head"*) pass "$row: the bucket holds a NO-GO on another head" ;;
    *) fail "$row: the bucket holds a NO-GO on another head (line 8: $js_l8)" ;;
esac
jflow jscf
phase_shim "$tmp/jscf-shim" git judge-nogo 3 cat-file --batch-check
mkdir -p "$tmp/jscf-tmp"
js_out=""; js_rc=0; js_out="$(TMPDIR="$tmp/jscf-tmp" PATH="$tmp/jscf-shim:$PATH" start_round "$cap_fix_head" clean jscf)" || js_rc=$?
rm -rf "$tmp/jscf-shim" "$tmp/jscf-tmp"
js_rc_is "$js_rc" 8 "$row: a failed cat-file refuses" "$js_out"
assert_has "$js_out" "(cat-file rc 3) - the judge record is refused" "$row: the refusal names the cat-file"

row=postcap-judge-scan-nogo-snapshot-probe
jflow jsnp
phase_shim "$tmp/jsnp-shim" mktemp judge-nogo 1 '*go-verdict-snap*'
mkdir -p "$tmp/jsnp-tmp"
js_out=""; js_rc=0; js_out="$(TMPDIR="$tmp/jsnp-tmp" PATH="$tmp/jsnp-shim:$PATH" start_round "$cap_fix_head" clean jsnp)" || js_rc=$?
rm -rf "$tmp/jsnp-shim" "$tmp/jsnp-tmp"
js_rc_is "$js_rc" 8 "$row: a failed snapshot refuses" "$js_out"
assert_has "$js_out" "cannot snapshot a verdict record" "$row: the refusal names the snapshot"
assert_has "$js_out" "- the judge record is refused" "$row: the NO-GO reader refuses"

row=postcap-judge-scan-scope-snapshot-probe
sflow jssp
phase_shim "$tmp/jssp-shim" mktemp judge-scope 1 '*go-verdict-snap*'
mkdir -p "$tmp/jssp-tmp"
js_out=""; js_rc=0; js_out="$(TMPDIR="$tmp/jssp-tmp" PATH="$tmp/jssp-shim:$PATH" start_round "$cap_fix_head" clean jssp)" || js_rc=$?
rm -rf "$tmp/jssp-shim" "$tmp/jssp-tmp"
js_rc_is "$js_rc" 8 "$row: a failed snapshot refuses" "$js_out"
assert_has "$js_out" "cannot be read whole" "$row: the refusal names the snapshot"
assert_has "$js_out" "- the scope round is refused" "$row: the scope reader refuses"

row=postcap-judge-scan-nogo-tree-probe
jflow jsnt
phase_shim "$tmp/jsnt-shim" grep judge-nogo 2 '--include=*.verdicts'
mkdir -p "$tmp/jsnt-tmp"
js_out=""; js_rc=0; js_out="$(TMPDIR="$tmp/jsnt-tmp" PATH="$tmp/jsnt-shim:$PATH" start_round "$cap_fix_head" clean jsnt)" || js_rc=$?
rm -rf "$tmp/jsnt-shim" "$tmp/jsnt-tmp"
js_rc_is "$js_rc" 8 "$row: a failed consumed-tree scan refuses" "$js_out"
assert_has "$js_out" "cr-review-rounds (grep rc 2) - the judge record is refused" "$row: the refusal names the tree"
assert_lacks "$js_out" "for a consumed" "$row: the refusal is the probe, not a per-qid scan"
assert_lacks "$js_out" "- the scope record is refused" "$row: the scope reader is not reached"

cp "$tmp/js-evidence.bak" "$jev/judge-evidence.md"
rm -rf "$vscope"/fill-* "$vscope"/VE-x-evidence.md
fi
if _rounds_part b; then

# RED: without a record a clean test-only commit after the cap gets no round.
three_rounds scopeok clean
sc_r3="$cap_r3_head"
scope_commit scopeok tests/test-scope.sh
sc_head="$scope_head"
sc_out="$(start_round "$sc_head" clean scopeok)"; sc_rc=$?
assert_eq "$sc_rc" "8" "a test-only delta with no judge record gets no round after the cap"
scope_judge sc-1 "$sc_head" test-only "$sc_r3"
sc_out="$(start_round "$sc_head" clean scopeok)"; sc_rc=$?
assert_eq "$sc_rc" "0" "a judge-signed test-only delta is admitted after the cap"
assert_has "$sc_out" "pr-check: delta round 4 on scopeok (from $sc_r3)" "the scope round is a delta from the last reviewed head"
assert_has "$(cat "$git_dir/cr-review-rounds/scopeok.delta")" "scope:sc-1" "the delta state names the scope record"
# Second use: the record is spent, and a further test-only commit needs its own.
scope_commit scopeok tests/test-scope-two.sh
sc_head2="$scope_head"
sc_out="$(start_round "$sc_head2" clean scopeok)"; sc_rc=$?
assert_eq "$sc_rc" "8" "a spent scope record buys no second round"
assert_has "$sc_out" "delta round was already used" "the second-use refusal names the used delta"

# A delta that touches production code is refused even with a test-only record.
three_rounds scopeprod clean
sp_r3="$cap_r3_head"
scope_commit scopeprod scopeprod.txt
sp_head="$scope_head"
scope_judge sp-1 "$sp_head" test-only "$sp_r3"
sp_out="$(start_round "$sp_head" clean scopeprod)"; sp_rc=$?
assert_eq "$sp_rc" "8" "a test-only record cannot admit a delta that changes a non-test path"
assert_has "$sp_out" "non-test" "the refusal names the non-test path"

# A record for another head is refused.
three_rounds scopehead clean
sh_r3="$cap_r3_head"
scope_commit scopehead tests/test-scope-a.sh
sh_a="$scope_head"
scope_commit scopehead tests/test-scope-b.sh
sh_b="$scope_head"
scope_judge sh-1 "$sh_a" test-only "$sh_r3"
sh_out="$(start_round "$sh_b" clean scopehead)"; sh_rc=$?
assert_eq "$sh_rc" "8" "a scope record for another head is refused"

# A record whose delta-from is not the last reviewed head is refused.
three_rounds scopefrom clean
scope_commit scopefrom tests/test-scope-f.sh
sf_head="$scope_head"
scope_judge sf-1 "$sf_head" test-only "$sf_head"
sf_rc=0; start_round "$sf_head" clean scopefrom >/dev/null || sf_rc=$?
assert_eq "$sf_rc" "8" "a scope record naming another delta-from is refused"

# A hand-written file (not the writer's format) is refused.
three_rounds scopeforge clean
sg_r3="$cap_r3_head"
scope_commit scopeforge tests/test-scope-g.sh
sg_head="$scope_head"
mkdir -p "$vscope/sg-1"
# shellcheck disable=SC2016  # the backticks are the verdict line's literal text
printf '# VERDICT sg-1 - judge\n\n**GO** for head `%s`.\n\ndelta-scope: test-only\ndelta-from: %s\n' "$sg_head" "$sg_r3" > "$vscope/sg-1/judge.md"
sg_rc=0; start_round "$sg_head" clean scopeforge >/dev/null || sg_rc=$?
assert_eq "$sg_rc" "8" "a hand-written scope record is refused"
rm -rf "$vscope/sg-1"

# A record admits a scope round only when it carries a valid mac
# and binds to this branch and PR; any NO-GO for the new head blocks it.
for sx_case in sx-ok sx-unsigned sx-edited sx-other-pr sx-other-branch sx-nogo-beside sx-bound-nogo-beside sx-unreadable-sibling; do
    three_rounds "$sx_case" clean
    sx_r3="$cap_r3_head"
    scope_commit "$sx_case" "tests/test-$sx_case.sh"
    sx_head="$scope_head"
    sx_want=8
    printf 'delta-scope: test-only\ndelta-from: %s\n\nthe delta changes no production path\n' "$sx_r3" > "$jev/judge-evidence.md"
    sx_pr=1 sx_branch=""
    case "$sx_case" in
        sx-ok) sx_want=0 ;;
        sx-other-pr) sx_pr=2 ;;
        sx-other-branch) sx_branch=some-other-branch ;;
    esac
    env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_RELAY CLAUDE_CODE_SESSION_ID=judge-sess-4984 \
        bash "$fx/scripts/handover/chief-kit/write-verdict.sh" "$sx_case" GO "$sx_head" \
        --pr "$sx_pr" ${sx_branch:+--branch "$sx_branch"} --evidence-file "$jev/judge-evidence.md" \
        >/dev/null 2>"$tmp/judge-$sx_case.err" || fail "judge writes $sx_case"
    case "$sx_case" in
        sx-unsigned) sed -i.bak '/^mac: /d' "$vscope/$sx_case/judge.md"; rm -f "$vscope/$sx_case/judge.md.bak" ;;
        sx-edited) sed -i.bak 's/no production path/no prod/' "$vscope/$sx_case/judge.md"; rm -f "$vscope/$sx_case/judge.md.bak" ;;
        sx-unreadable-sibling)
            # a record that cannot be read whole may be a NO-GO: it vetoes, never skips
            mkdir -p "$vscope/$sx_case-other"; : > "$vscope/$sx_case-other/judge.md" ;;
        sx-nogo-beside)
            printf 'class: tool-defaults\n\na NO-GO for the same head\n' > "$jev/judge-evidence.md"
            judge "$sx_case-nogo" NO-GO "$sx_head" ;;
        sx-bound-nogo-beside)
            # A NO-GO written with --bind-reviewed still vetoes its judged head
            printf 'class: tool-defaults\n\na bound NO-GO for the same head\n' > "$jev/judge-evidence.md"
            (cd "$repo" && env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_RELAY HIMMEL_REPO="$repo" CLAUDE_CODE_SESSION_ID=judge-sess-5109 \
                bash "$fx/scripts/handover/chief-kit/write-verdict.sh" "$sx_case-nogo" NO-GO "$sx_head" \
                --pr 1 --evidence-file "$jev/judge-evidence.md" --bind-reviewed "$sx_r3") \
                >/dev/null 2>"$tmp/judge-$sx_case-nogo.err" || fail "judge writes $sx_case-nogo bound" ;;
    esac
    sx_rc=0; sx_out="$(start_round "$sx_head" clean "$sx_case")" || sx_rc=$?
    assert_eq "$sx_rc" "$sx_want" "$sx_case"
    rm -rf "$vscope/$sx_case-other"
    [ "$sx_want" = 0 ] || assert_eq "$(cat "$git_dir/cr-review-rounds/$sx_case.round")" "3" "$sx_case leaves counter unchanged"
    case "$sx_case" in
        sx-nogo-beside|sx-bound-nogo-beside)
            assert_has "$sx_out" "$sx_case-nogo/judge.md rules NO-GO for $sx_head - the scope round is refused" "$sx_case names the NO-GO that blocks the scope round" ;;
    esac
done
three_rounds sx-unreadable-scan-text clean
scope_commit sx-unreadable-scan-text tests/test-sx-unreadable-scan-text.sh
su2_head="$scope_head"
mkdir -p "$vscope/_x"; : > "$vscope/_x/judge.md"
su2_rc=0; su2_out="$(start_round "$su2_head" clean sx-unreadable-scan-text)" || su2_rc=$?
rm -rf "$vscope/_x"
assert_eq "$su2_rc" "8" "sx-unreadable-scan-text"
assert_has "$su2_out" "_x/judge.md cannot be read whole" "sx-unreadable-scan-text names the unreadable record"
assert_has "$su2_out" "the scope round is refused" "sx-unreadable-scan-text refuses the scope round"

# An unknown scope word is refused.
three_rounds scopeword clean
sw_r3="$cap_r3_head"
scope_commit scopeword tests/test-scope-w.sh
sw_head="$scope_head"
scope_judge sw-1 "$sw_head" anything "$sw_r3"
sw_rc=0; start_round "$sw_head" clean scopeword >/dev/null || sw_rc=$?
assert_eq "$sw_rc" "8" "a scope record with an unknown delta-scope is refused"

# Moving a production file into tests/ is a rename git reports as its
# destination only; the scope check must still see the production path leave.
three_rounds scoperen clean
sn_r3="$cap_r3_head"
mkdir -p "$repo/tests"
git -C "$repo" mv scoperen.txt tests/test-scoperen.sh
git -C "$repo" commit -q -m "move scoperen into tests"
sn_head="$(git -C "$repo" rev-parse scoperen)"
scope_judge sn-1 "$sn_head" test-only "$sn_r3"
sn_out="$(start_round "$sn_head" clean scoperen)"; sn_rc=$?
assert_eq "$sn_rc" "8" "a rename of a production file into tests/ is not a test-only delta"
assert_has "$sn_out" "non-test" "the rename refusal names the removed production path"

# A second, conflicting delta-from line in the evidence is refused.
three_rounds scopedup clean
sd_r3="$cap_r3_head"
scope_commit scopedup tests/test-scope-d.sh
sd_head="$scope_head"
printf 'delta-scope: test-only\ndelta-from: %s\ndelta-from: %s\n\nno production path\n' "$sd_r3" "$sd_head" > "$jev/judge-evidence.md"
judge sd-1 GO "$sd_head"
start_round "$sd_head" clean scopedup >/dev/null; sd_rc=$?
assert_eq "$sd_rc" "8" "a scope record with two delta-from lines is refused"

# A test path with a non-ASCII name is still a test path (git would quote it).
three_rounds scopeuni clean
su_r3="$cap_r3_head"
scope_commit scopeuni "tests/test-caf$(printf '\303\251').sh"
su_head="$scope_head"
scope_judge su-1 "$su_head" test-only "$su_r3"
start_round "$su_head" clean scopeuni >/dev/null; su_rc=$?
assert_eq "$su_rc" "0" "a test-only delta with a non-ASCII test path is admitted"

# A filename pattern must not match across a directory: a production file under
# a test-named directory is not a test file.
three_rounds scopedir clean
sdr_r3="$cap_r3_head"
scope_commit scopedir src/module.test.js/production.js
sdr_head="$scope_head"
scope_judge sdr-1 "$sdr_head" test-only "$sdr_r3"
sdr_out="$(start_round "$sdr_head" clean scopedir)"; sdr_rc=$?
assert_eq "$sdr_rc" "8" "a production file under a .test.js directory is not a test-only delta"
assert_has "$sdr_out" "non-test" "the directory-pattern refusal names the non-test path"

# lint-only: the judge's record alone admits it (no path rule can tell lint
# from behaviour).
three_rounds scopelint clean
sl_r3="$cap_r3_head"
scope_commit scopelint scopelint.txt
sl_head="$scope_head"
scope_judge sl-1 "$sl_head" lint-only "$sl_r3"
sl_rc=0; start_round "$sl_head" clean scopelint >/dev/null || sl_rc=$?
assert_eq "$sl_rc" "0" "a judge-signed lint-only delta is admitted after the cap"
assert_has "$(cat "$git_dir/cr-review-rounds/scopelint.delta")" "scope:sl-1" "the lint-only delta state names the scope record"


fi
# A CLEAN merge of main past the cap is admitted without spending
# the one delta round; a merge that changes the PR's own diff or resolves a
# conflict is not, unless a judge-signed merge-resolution record binds it.
main_commit() {
    # main_commit <file> <content>: commit <file> on main, push, return to the branch
    mm_back="$(git -C "$repo" branch --show-current)"
    git -C "$repo" checkout -q main
    printf '%s\n' "$2" > "$repo/$1"
    git -C "$repo" add "$1"
    git -C "$repo" commit -q -m "main $1"
    git -C "$repo" push -q origin main
    git -C "$repo" checkout -q "$mm_back"
}
if _rounds_part b; then

three_rounds cmok clean
cm_r3="$cap_r3_head"
main_commit cm-main-1.txt one
git -C "$repo" merge -q --no-edit main
cm_head="$(git -C "$repo" rev-parse cmok)"
cm_out="$(start_round "$cm_head" clean cmok)"; cm_rc=$?
assert_eq "$cm_rc" "0" "a clean merge of main after the cap is admitted"
assert_has "$cm_out" "pr-check: round 3 carried on cmok" "the clean merge is carried"
if [ -e "$git_dir/cr-review-rounds/cmok.delta" ]; then fail "a clean merge leaves the delta round unspent"; else pass "a clean merge leaves the delta round unspent"; fi
main_commit cm-main-2.txt two
git -C "$repo" merge -q --no-edit main
cm_head2="$(git -C "$repo" rev-parse cmok)"
cm_out="$(start_round "$cm_head2" clean cmok)"; cm_rc=$?
assert_eq "$cm_rc" "0" "a second clean merge is admitted too"

# The one delta round is still there for a real fix after the clean merges.
printf 'fix\n' >> "$repo/cmok.txt"
git -C "$repo" commit -q -am "fix cmok"
cm_fix="$(git -C "$repo" rev-parse cmok)"
CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" finding \
    --branch cmok --head "$cm_r3" --model stub --id stub-cm --severity sug --file f.txt --line 1 \
    --verdict agreed >/dev/null 2>"$tmp/cmok-finding.err" || fail "cmok finding setup"
cm_out="$(start_round "$cm_fix" clean cmok)"; cm_rc=$?
assert_eq "$cm_rc" "0" "the unspent delta round still buys a fix after clean merges"
assert_has "$(cat "$git_dir/cr-review-rounds/cmok.delta" 2>/dev/null)" " fix" "that fix records the fix trigger"

# A clean merge over a head with an unresolved finding carries no fix, so it
# must not spend the delta round on the fix trigger.
three_rounds cmfind suggestion
main_commit cm-find-1.txt one
git -C "$repo" merge -q --no-edit main
cf_head="$(git -C "$repo" rev-parse cmfind)"
cf_rc=0; start_round "$cf_head" clean cmfind >/dev/null || cf_rc=$?
assert_eq "$cf_rc" "0" "a clean merge over an unresolved finding is admitted"
if [ -e "$git_dir/cr-review-rounds/cmfind.delta" ]; then fail "a clean merge over an unresolved finding leaves the delta round unspent"; else pass "a clean merge over an unresolved finding leaves the delta round unspent"; fi

three_rounds cmused suggestion
printf 'fix\n' >> "$repo/cmused.txt"
printf 'extra\n' >> "$repo/f.txt"
git -C "$repo" commit -q -am "fix cmused"
cap_fix_head="$(git -C "$repo" rev-parse cmused)"
start_round "$cap_fix_head" clean cmused >/dev/null || fail "cmused delta setup"
main_commit cm-used-1.txt one
git -C "$repo" merge -q --no-edit main
cu_head="$(git -C "$repo" rev-parse cmused)"
cu_rc=0; start_round "$cu_head" clean cmused >/dev/null || cu_rc=$?
assert_eq "$cu_rc" "0" "a clean merge is admitted after the delta round was spent"
main_commit f.txt "$(git -C "$repo" show main:f.txt; echo extra)"
git -C "$repo" merge -q --no-edit main
cu_head2="$(git -C "$repo" rev-parse cmused)"
cu_rc=0; start_round "$cu_head2" clean cmused >/dev/null || cu_rc=$?
assert_eq "$cu_rc" "0" "a merge in which main makes the PR's own change is carried after the delta was spent"

three_rounds cmconf clean
cc_r3="$cap_r3_head"
printf '%s %s tests\n' "$cc_r3" "$cc_r3" "$cc_r3" "$cc_r3" "$cc_r3" "$cc_r3" "$cc_r3" "$cc_r3" "$cc_r3" "$cc_r3" > "$git_dir/cr-review-rounds/cmconf.free"
main_commit cmconf.txt "from main"
git -C "$repo" merge -q --no-commit main >/dev/null 2>&1 || true
printf 'resolved\n' > "$repo/cmconf.txt"
git -C "$repo" add cmconf.txt
git -C "$repo" commit -q --no-edit
cc_head="$(git -C "$repo" rev-parse cmconf)"
cc_out="$(start_round "$cc_head" clean cmconf)"; cc_rc=$?
assert_eq "$cc_rc" "8" "a conflict-resolving merge gets no round without a record"
scope_judge cc-1 "$cc_head" merge-resolution "$cc_r3"
cc_out="$(start_round "$cc_head" clean cmconf)"; cc_rc=$?
assert_eq "$cc_rc" "0" "a judge-signed merge-resolution record admits the conflict merge"
assert_has "$(cat "$git_dir/cr-review-rounds/cmconf.delta")" "scope:cc-1" "the delta state names the merge-resolution record"

# A merge-resolution record for another head, or another delta-from, is refused.
three_rounds cmhead clean
ch_r3="$cap_r3_head"
printf '%s %s tests\n' "$ch_r3" "$ch_r3" "$ch_r3" "$ch_r3" "$ch_r3" "$ch_r3" "$ch_r3" "$ch_r3" "$ch_r3" "$ch_r3" > "$git_dir/cr-review-rounds/cmhead.free"
main_commit cmhead.txt "from main"
git -C "$repo" merge -q --no-commit main >/dev/null 2>&1 || true
printf 'resolved\n' > "$repo/cmhead.txt"
git -C "$repo" add cmhead.txt
git -C "$repo" commit -q --no-edit
ch_head="$(git -C "$repo" rev-parse cmhead)"
scope_judge ch-1 "$ch_r3" merge-resolution "$ch_r3"
ch_rc=0; start_round "$ch_head" clean cmhead >/dev/null || ch_rc=$?
assert_eq "$ch_rc" "8" "a merge-resolution record for another head is refused"
scope_judge ch-2 "$ch_head" merge-resolution "$ch_head"
ch_rc=0; start_round "$ch_head" clean cmhead >/dev/null || ch_rc=$?
assert_eq "$ch_rc" "8" "a merge-resolution record naming another delta-from is refused"

# A merge-resolution record cannot admit a delta that is not a merge of main.
three_rounds cmplain clean
cp_r3="$cap_r3_head"
scope_commit cmplain cmplain-extra.txt
cp_head="$scope_head"
scope_judge cp-1 "$cp_head" merge-resolution "$cp_r3"
cp_rc=0; start_round "$cp_head" clean cmplain >/dev/null || cp_rc=$?
assert_eq "$cp_rc" "8" "a merge-resolution record cannot admit a delta that is not a merge of main"

# A merge whose parents are both the PR's own commits (no parent on main) is not
# a merge of main, so a merge-resolution record cannot admit it either.
git -C "$repo" checkout -q -b cmoff main
printf 'a\n' > "$repo/cmoff.txt"
git -C "$repo" add cmoff.txt
git -C "$repo" commit -q -m "cmoff a"
co_a="$(git -C "$repo" rev-parse cmoff)"
printf 'b\n' >> "$repo/cmoff.txt"
git -C "$repo" commit -q -am "cmoff b"
co_b="$(git -C "$repo" rev-parse cmoff)"
(cd "$repo" && PANEL_MODE=clean bash "$SCRIPT" --head "$co_b" --branch cmoff >/dev/null 2>"$tmp/cmoff-1.err") || fail "cmoff fixture setup round 1"
# A repeat start at one head reuses its round, so seed the other two.
printf '3\n' > "$git_dir/cr-review-rounds/cmoff.round"
printf 'edited\n' >> "$repo/cmoff.txt"
git -C "$repo" add cmoff.txt
co_tree="$(git -C "$repo" write-tree)"
co_m="$(git -C "$repo" commit-tree "$co_tree" -p "$co_b" -p "$co_a" -m "cmoff internal merge")"
git -C "$repo" reset -q --hard "$co_m"
scope_judge co-1 "$co_m" merge-resolution "$co_b"
co_rc=0; start_round "$co_m" clean cmoff >/dev/null || co_rc=$?
assert_eq "$co_rc" "8" "a merge-resolution record cannot admit a merge with no parent on main"

# The merge shape is the reviewed head first and a NEWER point on main second:
# swapped parents, a second parent older than the merged base point, or a
# second parent that forks main instead of being on it are not a merge-forward.
# mfs_build <branch> <spent|fresh> <swap|stale|fork|ok> <clean|resolved>
# commits the merge on <branch>; mfs_from is the reviewed head, mfs_head the merge.
mfs_build() {
    mfs_b="$1"
    if [ "$2" = spent ]; then
        three_rounds "$mfs_b" suggestion
        fix_commit "$mfs_b"
        start_round "$cap_fix_head" clean "$mfs_b" >/dev/null || fail "$mfs_b delta setup"
    else
        three_rounds "$mfs_b" clean
    fi
    mfs_from="$(git -C "$repo" rev-parse "$mfs_b")"
    mfs_old="$(git -C "$repo" merge-base "$mfs_from" main)"
    main_commit "$mfs_b-main.txt" one
    mfs_main="$(git -C "$repo" rev-parse main)"
    mfs_other="$mfs_main"
    case "$3" in
        swap) mfs_p1="$mfs_main"; mfs_p2="$mfs_from" ;;
        stale) mfs_p1="$mfs_from"; mfs_p2="$(git -C "$repo" rev-parse "$mfs_old~1")"; mfs_other="$mfs_p2" ;;
        fork)
            git -C "$repo" checkout -q -b "$mfs_b-fork" main
            printf 'fork\n' > "$repo/$mfs_b-fork.txt"
            git -C "$repo" add "$mfs_b-fork.txt"
            git -C "$repo" commit -q -m "$mfs_b fork"
            mfs_p2="$(git -C "$repo" rev-parse HEAD)"
            git -C "$repo" checkout -q "$mfs_b"
            mfs_p1="$mfs_from"; mfs_other="$mfs_p2" ;;
        *) mfs_p1="$mfs_from"; mfs_p2="$mfs_main" ;;
    esac
    mfs_tree="$(git -C "$repo" merge-tree --write-tree "$mfs_from" "$mfs_other")" || fail "$mfs_b merge tree"
    if [ "$4" = resolved ]; then
        mfs_blob="$(printf 'resolved\n' | git -C "$repo" hash-object -w --stdin)"
        mfs_tree="$(GIT_INDEX_FILE="$tmp/$mfs_b.idx" git -C "$repo" read-tree "$mfs_tree" \
            && GIT_INDEX_FILE="$tmp/$mfs_b.idx" git -C "$repo" update-index --add --cacheinfo "100644,$mfs_blob,$mfs_b-edit.txt" \
            && GIT_INDEX_FILE="$tmp/$mfs_b.idx" git -C "$repo" write-tree)" || fail "$mfs_b resolved tree"
    fi
    mfs_head="$(git -C "$repo" commit-tree "$mfs_tree" -p "$mfs_p1" -p "$mfs_p2" -m "$mfs_b merge")" \
        || { fail "$mfs_b merge commit"; return 1; }
    git -C "$repo" reset -q --hard "$mfs_head" \
        || { fail "$mfs_b reset to merge"; return 1; }
}
for mfs_case in swap stale fork; do
    for mfs_delta in spent fresh; do
        if [ "$mfs_case" != swap ] && [ "$mfs_delta" = fresh ]; then continue; fi
        # a stale second parent adds nothing, so only a resolution can carry it
        if [ "$mfs_case" = stale ]; then mfs_content=resolved; else mfs_content=clean; fi
        mfs_build "mfs-$mfs_case-$mfs_delta" "$mfs_delta" "$mfs_case" "$mfs_content"
        mfs_calls="$(wc -l < "$PANEL_CALLS" | tr -d ' ')"
        mfs_round0="$(cat "$git_dir/cr-review-rounds/mfs-$mfs_case-$mfs_delta.round")"
        mfs_out="$(start_round "$mfs_head" clean "mfs-$mfs_case-$mfs_delta")"; mfs_rc=$?
        if [ "$mfs_case" = stale ]; then
            # a clean merge cannot be stale; a resolution without a record is refused as before
            assert_eq "$mfs_rc" "8" "$mfs_case/$mfs_delta: a resolving merge without a record gets no round"
        elif [ "$mfs_case" = swap ]; then
            assert_eq "$mfs_rc" "0" "$mfs_case/$mfs_delta: a merge with a swapped second parent whose tree is the clean merge is carried"
            assert_has "$mfs_out" "carried on mfs-$mfs_case-$mfs_delta" "$mfs_case/$mfs_delta: the swapped merge is classed carried"
            assert_eq "$(wc -l < "$PANEL_CALLS" | tr -d ' ')" "$mfs_calls" "$mfs_case/$mfs_delta: the swapped merge runs no panel"
            assert_eq "$(cat "$git_dir/cr-review-rounds/mfs-$mfs_case-$mfs_delta.round")" "$mfs_round0" "$mfs_case/$mfs_delta: .round is unchanged"
        else
            assert_eq "$mfs_rc" "8" "$mfs_case/$mfs_delta: a merge with a $mfs_case second parent gets no round"
        fi
    done
    # the merge-resolution record cannot admit the same shape either
    mfs_build "mfs-$mfs_case-rec" spent "$mfs_case" resolved
    scope_judge "mfs-$mfs_case" "$mfs_head" merge-resolution "$mfs_from"
    mfs_rc=0; start_round "$mfs_head" clean "mfs-$mfs_case-rec" >/dev/null || mfs_rc=$?
    assert_eq "$mfs_rc" "8" "$mfs_case: a merge-resolution record cannot admit that merge shape"
done
# control: the proper shape, first parent the reviewed head and second a newer
# point on main, is still admitted free and still admitted by a record.
mfs_build mfs-ok-clean spent ok clean
mfs_rc=0; start_round "$mfs_head" clean mfs-ok-clean >/dev/null || mfs_rc=$?
assert_eq "$mfs_rc" "0" "control: a first-parent reviewed head plus newer main second parent is admitted"
mfs_build mfs-ok-rec spent ok resolved
scope_judge mfs-ok "$mfs_head" merge-resolution "$mfs_from"
mfs_rc=0; start_round "$mfs_head" clean mfs-ok-rec >/dev/null || mfs_rc=$?
assert_eq "$mfs_rc" "0" "control: a merge-resolution record admits the proper merge shape"

# control: two merges of main in one delta (each first parent is the previous
# merge, each second parent a newer point on main) are one merge-forward.
three_rounds mfchain clean
main_commit mfchain-1.txt one
git -C "$repo" merge -q --no-edit main
main_commit mfchain-2.txt two
git -C "$repo" merge -q --no-edit main
mfc_rc=0; start_round "$(git -C "$repo" rev-parse mfchain)" clean mfchain >/dev/null || mfc_rc=$?
assert_eq "$mfc_rc" "0" "control: a chain of two merges of main is admitted free"
if [ -e "$git_dir/cr-review-rounds/mfchain.delta" ]; then fail "control: a chain of clean merges leaves the delta round unspent"; else pass "control: a chain of clean merges leaves the delta round unspent"; fi

# control: a merge commit that main itself gained (a side branch merged with
# --no-ff) comes in with the merge-forward; it is on main, not part of the shape.
three_rounds mfbasemerge clean
git -C "$repo" checkout -q -b mfbasemerge-side main
printf 'side\n' > "$repo/mfbasemerge-side.txt"
git -C "$repo" add mfbasemerge-side.txt
git -C "$repo" commit -q -m "mfbasemerge side"
git -C "$repo" checkout -q main
git -C "$repo" merge -q --no-ff -m "main merges the side branch" mfbasemerge-side
git -C "$repo" push -q origin main
git -C "$repo" checkout -q mfbasemerge
git -C "$repo" merge -q --no-edit main
mfb_rc=0; start_round "$(git -C "$repo" rev-parse mfbasemerge)" clean mfbasemerge >/dev/null || mfb_rc=$?
assert_eq "$mfb_rc" "0" "a merge-forward that imports a merge commit main gained is admitted free"

# An inherited delta_reuse never skips the counter bump on a
# round before the cap (delta_reuse was only initialised inside delta_check).
git -C "$repo" checkout -q -b t1init main
(cd "$repo" && delta_reuse=1 bash "$fx/scripts/cr/review-round.sh" start --branch t1init >/dev/null 2>&1); t1_rc=$?
assert_eq "$t1_rc" "0" "an exported delta_reuse does not break a round-1 start"
assert_eq "$(cat "$git_dir/cr-review-rounds/t1init.round")" "1" "an exported delta_reuse does not skip the round-1 counter bump"

# A pending delta pair is reusable only while no critic finding
# row exists at its head, even if the avail row never landed.
three_rounds t2row suggestion
fix_commit t2row
(start_round "$cap_fix_head" fail t2row >/dev/null) || fail "t2row pending delta setup"
CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" finding \
    --branch t2row --head "$cap_fix_head" --model stub --id stub-t2 \
    --severity sug --file f.txt --line 2 --verdict "" >/dev/null 2>"$tmp/t2row-finding.err" || fail "t2row finding row setup"
t2_out="$(start_round "$cap_fix_head" clean t2row)"; t2_rc=$?
assert_eq "$t2_rc" "8" "a critic finding row at the pending head makes the delta round used"
assert_has "$t2_out" "delta round was already used" "finding-row refusal names the used delta"

# A second start on a pending pair whose first start's caller
# is still alive is refused; once that caller is gone the pair restarts.
three_rounds t3conc suggestion
fix_commit t3conc
(start_round "$cap_fix_head" fail t3conc >/dev/null) || fail "t3conc pending delta setup"
rr_settle t3conc "$cap_fix_head"
t3_claim="$(grep -Ec '^[0-9]+$' "$git_dir/cr-review-rounds/t3conc.delta.run" 2>/dev/null)"
assert_eq "$t3_claim" "1" "a real delta start records its caller pid"
sleep 60 &
t3_pid=$!
printf '%s\n' "$t3_pid" > "$git_dir/cr-review-rounds/t3conc.delta.run"
t3_out="$(start_round "$cap_fix_head" clean t3conc)"; t3_rc=$?
assert_eq "$t3_rc" "8" "a concurrent start on a pending delta round is refused"
assert_has "$t3_out" "already running" "concurrent-start refusal names the running round"
kill "$t3_pid" 2>/dev/null; wait "$t3_pid" 2>/dev/null
t3b_out="$(start_round "$cap_fix_head" clean t3conc)"; t3b_rc=$?
assert_eq "$t3b_rc" "0" "a pending delta round restarts once the earlier start's caller is gone"
assert_has "$t3b_out" "delta round 4 on t3conc" "the restarted pair is still the delta round"

fi
if _rounds_part c; then
# A judge NO-GO on a test- or comment-only descendant of the last
# reviewed head is bound to that head and buys the one round; a descendant
# that changes code does not. A layer-decision without its keyword is named.
for td_case in td-testpath td-comment td-code td-mode td-coding td-define td-gobuild td-rustattr td-psreq td-cssid; do
    three_rounds "$td_case" clean
    td_r3="$cap_r3_head"
    case "$td_case" in
        td-testpath) mkdir -p "$repo/tests"; printf 'case\n' > "$repo/tests/$td_case.txt"; git -C "$repo" add "tests/$td_case.txt" ;;
        td-comment) printf '# a clarifying comment\n' >> "$repo/$td_case.txt" ;;
        td-code) printf 'echo changed\n' >> "$repo/$td_case.txt" ;;
        td-mode) printf '# a clarifying comment\n' >> "$repo/$td_case.txt"; chmod +x "$repo/$td_case.txt" ;;
        td-coding) printf '# coding: latin-1\n' >> "$repo/$td_case.txt" ;;
        td-define) printf '#define LIMIT 1\n' >> "$repo/$td_case.txt" ;;
        td-gobuild) printf '//go:build linux\n' >> "$repo/$td_case.txt" ;;
        td-rustattr) printf '#[cfg(test)]\n' >> "$repo/$td_case.txt" ;;
        td-psreq) printf '#Requires -Version 7\n' >> "$repo/$td_case.txt" ;;
        td-cssid) printf '#main { color: red }\n' >> "$repo/$td_case.txt" ;;
    esac
    git -C "$repo" commit -q -am "$td_case judged head"
    td_judged="$(git -C "$repo" rev-parse "$td_case")"
    fix_commit "$td_case"
    td_fix="$cap_fix_head"
    printf 'class: option-parsing\n\nthe fix does not hold\n' > "$jev/judge-evidence.md"
    judge "$td_case-1" NO-GO "$td_judged"
    td_out="$(start_round "$td_fix" clean "$td_case")"; td_rc=$?
    if [ "$td_case" = td-code ] || [ "$td_case" = td-mode ] || [ "$td_case" = td-coding ] || [ "$td_case" = td-define ] || [ "$td_case" = td-gobuild ] || [ "$td_case" = td-rustattr ] || [ "$td_case" = td-psreq ] || [ "$td_case" = td-cssid ]; then
        assert_eq "$td_rc" "8" "$td_case: a NO-GO on a descendant that changes behaviour buys no round"
    else
        assert_eq "$td_rc" "0" "$td_case: a NO-GO on a trivial descendant is bound to the reviewed head"
        assert_has "$td_out" "pr-check: delta round 4 on $td_case (from $td_r3)" "$td_case: the round is scoped from the reviewed head"
        assert_has "$(cat "$git_dir/cr-review-rounds/$td_case.delta")" "verdict:$td_case-1" "$td_case: the delta state names the judge record"
    fi
done
three_rounds td-malformed clean
tm_r3="$cap_r3_head"
fix_commit td-malformed
tm_fix="$cap_fix_head"
printf 'class: option-parsing\n\nfirst\n' > "$jev/judge-evidence.md"
judge tm-1 NO-GO "$tm_r3"
(start_round "$tm_fix" clean td-malformed >/dev/null) || fail "td-malformed first round setup"
printf 'more\n' >> "$repo/td-malformed.txt"
git -C "$repo" commit -q -am "td-malformed more"
tm_next="$(git -C "$repo" rev-parse td-malformed)"
printf 'class: option-parsing\nlayer-decision: same-uid access belongs at the OS layer\n\nsecond\n' > "$jev/judge-evidence.md"
judge tm-2 NO-GO "$tm_fix"
tm_out="$(start_round "$tm_next" clean td-malformed)"; tm_rc=$?
assert_eq "$tm_rc" "8" "a layer-decision without its keyword does not lift the class stop"
assert_has "$tm_out" "lacks a layer keyword" "the refusal names the malformed layer-decision"

# Class veto: a repeated NO-GO class on a comment-only descendant
# is still vetoed (the alt binding reaches judge_class_check).
printf 'class: option-parsing\n\nfirst\n' > "$jev/judge-evidence.md"
three_rounds jcl clean
jcl_r3="$cap_r3_head"
fix_commit jcl
jcl_f1="$cap_fix_head"
judge jcl-1 NO-GO "$jcl_r3"
(start_round "$jcl_f1" clean jcl >/dev/null) || fail "JCL setup"
printf '# a note\n' >> "$repo/jcl.txt"; git -C "$repo" commit -q -am "jcl comment"
jcl_j="$(git -C "$repo" rev-parse jcl)"
printf 'fix two\n' >> "$repo/jcl.txt"; git -C "$repo" commit -q -am "jcl fix2"
jcl_f2="$(git -C "$repo" rev-parse jcl)"
judge jcl-2 NO-GO "$jcl_j"
jo="$(start_round "$jcl_f2" clean jcl)"; jrc=$?
assert_eq "$jrc" "8" "JCL repeated class on a comment-only descendant NO-GO is vetoed"
assert_has "$jo" "repeated NO-GO class option-parsing" "JCL names the class"

# A delta round whose panel left no critic rows still advanced
# .head to the unreviewed pair head, so a later judge NO-GO for the last
# critic-reviewed head was never consulted. The scope base falls back to the
# pending pair's <from> when .head has no critic avail row.
printf 'class: shell-parsing\n\nthe fix does not hold\n' > "$jev/judge-evidence.md"
three_rounds stranded suggestion
sd_r3="$cap_r3_head"
fix_commit stranded
sd_fix1="$cap_fix_head"
(start_round "$sd_fix1" fail stranded >/dev/null) || fail "stranded delta setup"
rr_settle stranded "$sd_fix1"
printf 'fix again\n' >> "$repo/stranded.txt"
git -C "$repo" commit -q -am "stranded second fix"
sd_fix2="$(git -C "$repo" rev-parse stranded)"
sd0_out="$(start_round "$sd_fix2" clean stranded)"; sd0_rc=$?
assert_eq "$sd0_rc" "8" "a claude-only delta round followed by a new commit gets no round without a judge record"
assert_has "$sd0_out" "no judge NO-GO for $sd_r3 is recorded" "the refusal names the check that fired (no judge record for the last critic-reviewed head)"
assert_has "$sd0_out" "delta round was already used" "the refusal still reports the used delta"
judge sd-1 NO-GO "$sd_r3"
sd1_out="$(start_round "$sd_fix2" clean stranded)"; sd1_rc=$?
assert_eq "$sd1_rc" "0" "a judge NO-GO on the last critic-reviewed head buys the round after a claude-only delta"
assert_has "$sd1_out" "pr-check: delta round 5 on stranded (from $sd_r3)" "the fallback scopes the delta from the last critic-reviewed head"
assert_has "$(cat "$git_dir/cr-review-rounds/stranded.delta")" "verdict:sd-1" "the delta state names the judge record"
printf 'third fix\n' >> "$repo/stranded.txt"
git -C "$repo" commit -q -am "stranded third fix"
sd_fix3="$(git -C "$repo" rev-parse stranded)"
sd2_out="$(start_round "$sd_fix3" clean stranded)"; sd2_rc=$?
assert_eq "$sd2_rc" "8" "the fallback buys no second round on the consumed record"
assert_has "$sd2_out" "no judge NO-GO for $sd_fix2 is recorded" "the refusal names the check against the reviewed delta head"

fi
# A CI-red last reviewed head buys one bounded post-cap round.
# cired_case <branch> <rows>: the delta round ran and left a finding open (so
# the post-cap-fixed trigger stays closed), the head it reviewed is
# postcap_d_head, and gh api reports <rows> for it; a small commit follows.
cired_rows() {
    printf '%b' "$1" > "$tmp/checkruns.tsv"
    GH_CHECKRUNS_FILE="$tmp/checkruns.tsv"
    export GH_CHECKRUNS_FILE
}
cired_case() {
    postcap_setup "$1" suggestion
    cired_rows "$2"
    postcap_fix "$1"
}
RED='completed\tsuccess\tlint\ncompleted\tfailure\tshell-unit (2)\n'
if _rounds_part c; then
cired_case cired "$RED"
cired_out="$(postcap_start cired)"; cired_rc=$?
assert_eq "$cired_rc" "0" "a failed check-run at the reviewed head buys one post-cap round"
assert_has "$cired_out" "pr-check: delta round 5 on cired (from $postcap_d_head)" "the CI-red round names its scope"
assert_has "$(cat "$git_dir/cr-review-rounds/cired.delta" 2>/dev/null)" "$postcap_d_head $postcap_f_head postcap-ci-red" "the CI-red round is recorded in .delta"
assert_has "$(cat "$git_dir/cr-critic-scores.jsonl")" '"kind":"ci-red-unlock","ts"' "the unlock is a ledger row"
assert_has "$(grep '"ci-red-unlock"' "$git_dir/cr-critic-scores.jsonl")" '"reason":"shell-unit (2)"' "the ledger row names the failing check"
# At most one per PR: a further commit on a still-red head gets nothing.
cired_rows "$RED"
printf 'again\n' >> "$repo/cired.txt"
git -C "$repo" commit -q -am "cired again"
postcap_f_head="$(git -C "$repo" rev-parse cired)"
cired_out="$(postcap_start cired)"; cired_rc=$?
assert_eq "$cired_rc" "8" "a second CI-red unlock on the same PR is refused"
assert_eq "$(cat "$git_dir/cr-review-rounds/cired.round")" "5" "a refused second CI-red unlock leaves the counter at 5"

cired_case ciredgreen 'completed\tsuccess\tlint\ncompleted\tsuccess\tshell-unit (2)\n'
cired_out="$(postcap_start ciredgreen)"; cired_rc=$?
assert_eq "$cired_rc" "8" "a green reviewed head buys no CI-red round"
assert_eq "$(ls "$git_dir/cr-review-rounds/ciredgreen.cired" 2>/dev/null)" "" "a refused unlock leaves no marker"

cired_case ciredrun 'in_progress\t\tlint\ncompleted\tfailure\tshell-unit (2)\n'
cired_out="$(postcap_start ciredrun)"; cired_rc=$?
assert_eq "$cired_rc" "8" "a check-run still in progress refuses the CI-red round"

# With no delta state and no finding at the reviewed head, no fix or
# merge-forward trigger fits: the CI-red unlock alone admits the one bounded round.
three_rounds cirednd clean
git -C "$repo" push -q -u origin cirednd
cired_rows "$RED"
fix_commit cirednd
postcap_f_head="$cap_fix_head"
cired_out="$(postcap_start cirednd)"; cired_rc=$?
assert_eq "$cired_rc" "0" "a CI-red reviewed head buys the round even when no delta round was spent ($cired_out)"
assert_has "$cired_out" "pr-check: delta round 4 on cirednd (from $cap_r3_head)" "the unspent CI-red round names its scope"
assert_has "$(cat "$git_dir/cr-review-rounds/cirednd.delta" 2>/dev/null)" "$cap_r3_head $cap_fix_head postcap-ci-red" "the unspent CI-red round is recorded in .delta"
assert_has "$(ls "$git_dir/cr-review-rounds/" 2>/dev/null)" "cirednd.cired" "the unspent CI-red round writes the once-per-PR marker"
printf 'again\n' >> "$repo/cirednd.txt"
git -C "$repo" commit -q -am "cirednd again"
postcap_f_head="$(git -C "$repo" rev-parse cirednd)"
cired_out="$(postcap_start cirednd)"; cired_rc=$?
assert_eq "$cired_rc" "8" "a second CI-red unlock after an unspent-delta one is refused"

three_rounds ciredndgreen clean
git -C "$repo" push -q -u origin ciredndgreen
cired_rows 'completed\tsuccess\tlint\ncompleted\tsuccess\tshell-unit (2)\n'
fix_commit ciredndgreen
postcap_f_head="$cap_fix_head"
cired_out="$(postcap_start ciredndgreen)"; cired_rc=$?
assert_eq "$cired_rc" "8" "a green reviewed head with no delta spent buys no CI-red round"
assert_eq "$(ls "$git_dir/cr-review-rounds/ciredndgreen.delta" 2>/dev/null)" "" "a refused unspent CI-red unlock leaves no .delta"

postcap_setup ciredbig suggestion
cired_rows "$RED"
n=0
while [ "$n" -lt 45 ]; do printf 'line %s\n' "$n" >> "$repo/ciredbig.txt"; n=$((n + 1)); done
git -C "$repo" commit -q -am "cired big"
postcap_f_head="$(git -C "$repo" rev-parse ciredbig)"
cired_out="$(postcap_start ciredbig)"; cired_rc=$?
assert_eq "$cired_rc" "8" "an over-cap delta refuses the CI-red round"
assert_has "$cired_out" "CI-red cap" "the refusal names the cap"

cired_case ciredapi "$RED"
GH_CHECKRUNS_RC=1
export GH_CHECKRUNS_RC
cired_out="$(postcap_start ciredapi)"; cired_rc=$?
unset GH_CHECKRUNS_RC
assert_eq "$cired_rc" "8" "an unreadable check-run list refuses the CI-red round"

fi
if _rounds_part c; then
# The base side of a merge-forward is not the PR's own change: a 60-line file
# that main added does not count against the cap (panel-first-pass hands
# review-round the captured base).
postcap_setup ciredmf suggestion
cired_rows "$RED"
git -C "$repo" checkout -q main
n=0
while [ "$n" -lt 60 ]; do printf 'main %s\n' "$n" >> "$repo/ciredmf-main.txt"; n=$((n + 1)); done
git -C "$repo" add ciredmf-main.txt
git -C "$repo" commit -q -m "main moves for ciredmf"
git -C "$repo" push -q origin main
git -C "$repo" checkout -q ciredmf
printf 'own\n' >> "$repo/ciredmf.txt"
git -C "$repo" commit -q -am "ciredmf own edit"
git -C "$repo" merge -q --no-edit main
postcap_f_head="$(git -C "$repo" rev-parse ciredmf)"
cired_out="$(postcap_start ciredmf)"; cired_rc=$?
assert_eq "$cired_rc" "0" "the base side of a merge-forward does not count against the CI-red cap ($cired_out)"
assert_has "$(cat "$git_dir/cr-review-rounds/ciredmf.delta" 2>/dev/null)" "postcap-ci-red" "the merge-forward round is the CI-red one"

# A binary change is one "Binary files differ" line however big it
# is, so the captured-base measure cannot bound it and refuses.
postcap_setup ciredbin suggestion
cired_rows "$RED"
head -c 4096 /dev/zero > "$repo/ciredbin.dat"
git -C "$repo" add ciredbin.dat
git -C "$repo" commit -q -m "ciredbin adds a binary"
postcap_f_head="$(git -C "$repo" rev-parse ciredbin)"
cired_out="$(postcap_start ciredbin)"; cired_rc=$?
assert_eq "$cired_rc" "8" "a binary change refuses the CI-red round on the captured-base path ($cired_out)"
assert_eq "$(ls "$git_dir/cr-review-rounds/ciredbin.cired" 2>/dev/null)" "" "a binary-refused unlock leaves no marker"

# A caller-supplied --base-sha is checked against the base this
# repository resolves; the reviewed head as its own base measures 0 lines.
# Control first: the real base, a 5-line delta, is granted by a direct call.
postcap_setup ciredforgeok suggestion
cired_rows "$RED"
postcap_fix ciredforgeok
real_base="$(git -C "$repo" rev-parse refs/remotes/origin/main)"
cired_out="$(cd "$repo" && bash "$fx/scripts/cr/review-round.sh" start --branch ciredforgeok --head "$postcap_f_head" --base-sha "$real_base" 2>&1)"; cired_rc=$?
assert_eq "$cired_rc" "0" "control: the resolved base grants the small CI-red round by a direct call ($cired_out)"

postcap_setup ciredforge suggestion
cired_rows "$RED"
n=0
while [ "$n" -lt 45 ]; do printf 'line %s\n' "$n" >> "$repo/ciredforge.txt"; n=$((n + 1)); done
git -C "$repo" commit -q -am "ciredforge big"
postcap_f_head="$(git -C "$repo" rev-parse ciredforge)"
# the reviewed head is not on the remote default branch, so the remote refuses it
cired_out="$(cd "$repo" && GH_COMPARE_STATUS=diverged bash "$fx/scripts/cr/review-round.sh" start --branch ciredforge --head "$postcap_f_head" --base-sha "$postcap_f_head" 2>&1)"; cired_rc=$?
assert_eq "$cired_rc" "8" "a --base-sha that is the reviewed head cannot shrink the delta to 0 ($cired_out)"
assert_eq "$(ls "$git_dir/cr-review-rounds/ciredforge.cired" 2>/dev/null)" "" "a forged-base refusal leaves no marker"

# The base is verified once at argument intake, so
# every consumer (merge-forward shape, clean-merge, the CI-red measure) gets a
# verified base. A merge-forward head given as its own base is refused up front.
postcap_setup ciredintake suggestion
cired_rows "$RED"
postcap_fix ciredintake
git -C "$repo" merge -q --no-edit main
postcap_f_head="$(git -C "$repo" rev-parse ciredintake)"
cired_out="$(cd "$repo" && GH_COMPARE_STATUS=diverged bash "$fx/scripts/cr/review-round.sh" start --branch ciredintake --head "$postcap_f_head" --base-sha "$postcap_f_head" 2>&1)"; cired_rc=$?
assert_eq "$cired_rc" "8" "a merge head given as its own --base-sha is refused at intake ($cired_out)"
assert_has "$cired_out" "not on the remote main history" "the intake refusal names the remote base check"
assert_eq "$(cat "$git_dir/cr-review-rounds/ciredintake.round")" "4" "an intake refusal does not advance the round counter"

# No local ref names or vouches for the base: the remote default branch
# is read through gh and the remote compare is the only authority. A rewritten
# refs/remotes/origin/main is simply not consulted.
postcap_setup ciredref suggestion
cired_rows "$RED"
postcap_fix ciredref
real_ref="$(git -C "$repo" rev-parse refs/remotes/origin/main)"
git -C "$repo" update-ref refs/remotes/origin/main "$postcap_f_head"
GH_COMPARE_STATUS=diverged
export GH_COMPARE_STATUS
cired_out="$(cd "$repo" && bash "$fx/scripts/cr/review-round.sh" start --branch ciredref --head "$postcap_f_head" --base-sha "$postcap_f_head" 2>&1)"; cired_rc=$?
unset GH_COMPARE_STATUS
git -C "$repo" update-ref refs/remotes/origin/main "$real_ref"
assert_eq "$cired_rc" "8" "a rewritten origin/main cannot vouch for a forged --base-sha ($cired_out)"
assert_has "$cired_out" "not on the remote" "the refusal names the remote history check"

postcap_setup ciredgh suggestion
cired_rows "$RED"
postcap_fix ciredgh
real_base="$(git -C "$repo" rev-parse refs/remotes/origin/main)"
GH_COMPARE_RC=1
export GH_COMPARE_RC
cired_out="$(cd "$repo" && bash "$fx/scripts/cr/review-round.sh" start --branch ciredgh --head "$postcap_f_head" --base-sha "$real_base" 2>&1)"; cired_rc=$?
unset GH_COMPARE_RC
assert_eq "$cired_rc" "8" "a gh that cannot answer fails the base check closed ($cired_out)"

# Offline / no usable gh: the remote default branch cannot be read, so every
# --base-sha round refuses (exit 8), even for a base the fixture would vouch for.
postcap_setup ciredoff suggestion
cired_rows "$RED"
postcap_fix ciredoff
real_base="$(git -C "$repo" rev-parse refs/remotes/origin/main)"
cired_out="$(cd "$repo" && GH_DEFAULT_RC=1 bash "$fx/scripts/cr/review-round.sh" start --branch ciredoff --head "$postcap_f_head" --base-sha "$real_base" 2>&1)"; cired_rc=$?
assert_eq "$cired_rc" "8" "an unreadable remote default branch refuses the base round ($cired_out)"
assert_has "$cired_out" "cannot be verified" "the offline refusal says the base cannot be verified"

# the main token is spent (every call on it is HTTP 403). The default
# branch read, the remote compare and the check-runs read of the CI-red unlock
# ride the read token, so the same round the control above grants still grants.
postcap_setup ciredspent suggestion
cired_rows "$RED"
postcap_fix ciredspent
real_base="$(git -C "$repo" rev-parse refs/remotes/origin/main)"
spent_log="$tmp/spent-calls.log"
: > "$spent_log"
cired_out="$(cd "$repo" && GH_MAIN_SPENT=1 GH_CALL_LOG="$spent_log" bash "$fx/scripts/cr/review-round.sh" start --branch ciredspent --head "$postcap_f_head" --base-sha "$real_base" 2>&1)"; cired_rc=$?
assert_eq "$cired_rc" "0" "8644 a spent main token: the base check and the CI-red unlock still grant ($cired_out)"
assert_has "$(cat "$spent_log")" 'read api repos/{owner}/{repo} --jq .default_branch' "8644 the default-branch read rides the read token"
assert_has "$(cat "$spent_log")" '/check-runs' "8644 the check-runs read happened"
assert_eq "$(grep -c '^main ' "$spent_log")" "0" "8644 no review-round read ran on the main token"

# RED: a worker retargets refs/remotes/origin/HEAD at its own pushed PR
# branch. The old code read the default branch name from that local ref, so the
# local equality passed and `compare H...<pr-branch>` came back identical. The
# stub honours its branch argument (the remote default stays main and does not
# contain H), so only a check that reads the default from the remote refuses.
postcap_setup ciredhead suggestion
cired_rows "$RED"
postcap_fix ciredhead
git -C "$repo" update-ref refs/remotes/origin/ciredhead "$postcap_f_head"
git -C "$repo" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/ciredhead
cired_out="$(cd "$repo" && GH_COMPARE_STATUS=diverged bash "$fx/scripts/cr/review-round.sh" start --branch ciredhead --head "$postcap_f_head" --base-sha "$postcap_f_head" 2>&1)"; cired_rc=$?
git -C "$repo" symbolic-ref --delete refs/remotes/origin/HEAD
git -C "$repo" update-ref -d refs/remotes/origin/ciredhead
assert_eq "$cired_rc" "8" "a retargeted origin/HEAD cannot name the base ($cired_out)"
assert_has "$cired_out" "not on the remote main history" "the remote default (main), not the local ref, is compared"

# RED: --base-sha must be exactly 40 lowercase hex. A ref name or short
# sha passes the commit check on a good commit and every later consumer would
# re-resolve the raw string, so a racing update-ref could retarget them.
postcap_setup ciredname suggestion
cired_rows "$RED"
postcap_fix ciredname
real_base="$(git -C "$repo" rev-parse refs/remotes/origin/main)"
git -C "$repo" update-ref refs/heads/ciredbasename "$real_base"
cired_out="$(cd "$repo" && bash "$fx/scripts/cr/review-round.sh" start --branch ciredname --head "$postcap_f_head" --base-sha refs/heads/ciredbasename 2>&1)"; cired_rc=$?
assert_eq "$cired_rc" "8" "a ref-name --base-sha is refused even when it resolves to the real base ($cired_out)"
assert_has "$cired_out" "40 lowercase hex" "the refusal names the 40-hex requirement"
cired_out="$(cd "$repo" && bash "$fx/scripts/cr/review-round.sh" start --branch ciredname --head "$postcap_f_head" --base-sha "$(printf '%s' "$real_base" | cut -c1-12)" 2>&1)"; cired_rc=$?
assert_eq "$cired_rc" "8" "a short-sha --base-sha is refused ($cired_out)"
cired_out="$(cd "$repo" && bash "$fx/scripts/cr/review-round.sh" start --branch ciredname --head "$postcap_f_head" --base-sha "$(printf '%s' "$real_base" | tr a-f A-F)" 2>&1)"; cired_rc=$?
assert_eq "$cired_rc" "8" "an uppercase-hex --base-sha is refused ($cired_out)"
# control: the same base spelled as its full lowercase sha is granted, and the
# consumers measure from that verified value (a 5-line delta, under the cap)
cired_out="$(cd "$repo" && bash "$fx/scripts/cr/review-round.sh" start --branch ciredname --head "$postcap_f_head" --base-sha "$real_base" 2>&1)"; cired_rc=$?
assert_eq "$cired_rc" "0" "control: the full lowercase sha of the real base is granted ($cired_out)"

# own_diff must not run a textconv driver: one that prints nothing would
# otherwise measure a 45-line change as 0 lines.
postcap_setup ciredtc suggestion
cired_rows "$RED"
printf '*.tc diff=fake\n' > "$repo/.gitattributes"
git -C "$repo" add .gitattributes
git -C "$repo" commit -q -m "ciredtc attributes"
git -C "$repo" config diff.fake.textconv true
n=0
while [ "$n" -lt 45 ]; do printf 'line %s\n' "$n" >> "$repo/ciredtc.tc"; n=$((n + 1)); done
git -C "$repo" add ciredtc.tc
git -C "$repo" commit -q -m "ciredtc big"
postcap_f_head="$(git -C "$repo" rev-parse ciredtc)"
real_base="$(git -C "$repo" rev-parse refs/remotes/origin/main)"
cired_out="$(cd "$repo" && bash "$fx/scripts/cr/review-round.sh" start --branch ciredtc --head "$postcap_f_head" --base-sha "$real_base" 2>&1)"; cired_rc=$?
git -C "$repo" config --unset diff.fake.textconv
assert_eq "$cired_rc" "8" "a textconv driver cannot hide a 45-line change from the CI-red cap ($cired_out)"
assert_has "$cired_out" "CI-red cap" "the textconv-hidden delta is measured and refused by the cap"

# A signed judge GO at the exact head stands in for the review of a
# post-cap delta. RED on main: the verb does not exist, so every clear is refused.
printf 'class: other\nclass-reason: judge-go fixture\n\nreviewed the delta\n' > "$jev/judge-evidence.md"
cp "$HERE/clear-review-marker.sh" "$fx/scripts/cr/clear-review-marker.sh"
# The promote negative control above left an unparseable row in the shared ledger.
grep -v '^not-json-at-all$' "$git_dir/cr-critic-scores.jsonl" > "$tmp/jgo-ledger.jsonl"
cp "$tmp/jgo-ledger.jsonl" "$git_dir/cr-critic-scores.jsonl"
jgo_setup() {
    three_rounds "$1" clean
    printf 'x\n' >> "$repo/$1.txt"
    printf 'echo t\n' > "$repo/$1-test.sh"
    git -C "$repo" add "$1-test.sh"
    git -C "$repo" commit -q -am "$1 delta"
    jgo_head="$(git -C "$repo" rev-parse "$1")"
    git -C "$repo" push -q -u origin "$1"
    write_real_marker "$1" "$jgo_head"
}
jgo_clear() { (cd "$repo" && bash "$fx/scripts/cr/clear-review-marker.sh" "$1" >"$tmp/$1-clear.out" 2>&1); }
jgo_verb() { (cd "$repo" && bash "$fx/scripts/cr/review-round.sh" judge-go --branch "$1" --head "$2" 2>&1); }

jgo_setup jg63a
jgo_clear jg63a; jgo_rc=$?
if [ "$jgo_rc" -ne 0 ]; then pass "6303 (a) a post-cap delta with no judge GO is still refused"; else fail "6303 (a) a post-cap delta with no judge GO is still refused ($(cat "$tmp/jg63a-clear.out"); ledger tail: $(tail -n 3 "$git_dir/cr-critic-scores.jsonl"); audit: $(tail -n 4 "$git_dir/clear-cr-marker.log" 2>&1); head=$jgo_head)"; fi
jgo_out="$(jgo_verb jg63a "$jgo_head")"; jgo_vrc=$?
assert_eq "$jgo_vrc" "1" "6303 (b) judge-go with no record exits 1"
judge jgo-1 GO "$cap_r3_head"
jgo_out="$(jgo_verb jg63a "$jgo_head")"; jgo_vrc=$?
assert_eq "$jgo_vrc" "1" "6303 (c) a judge GO at a different head is refused"
judge jgo-2 GO "$jgo_head"
jgo_out="$(jgo_verb jg63a "$jgo_head")"; jgo_vrc=$?
assert_eq "$jgo_vrc" "0" "6303 (d) a signed judge GO at the exact head is accepted ($jgo_out)"
assert_has "$jgo_out" "jgo-2/judge" "6303 (d) the verb names the record"
assert_has "$(cat "$git_dir/cr-critic-scores.jsonl")" "judge:jgo-2/judge" "6303 (d) the ledger row records source=judge:<qid>"
jgo_clear jg63a; jgo_rc=$?
assert_eq "$jgo_rc" "0" "6303 (e) the judge GO clears the post-cap delta ($(cat "$tmp/jg63a-clear.out"))"
if [ -e "$git_dir/cr-pending/jg63a" ]; then fail "6303 (e) the marker is cleared"; else pass "6303 (e) the marker is cleared"; fi
# A NO-GO at the same head vetoes the GO.
jgo_setup jg63b
judge jg63b-1 GO "$jgo_head"
judge jg63b-2 NO-GO "$jgo_head"
jgo_out="$(jgo_verb jg63b "$jgo_head")"; jgo_vrc=$?
if [ "$jgo_vrc" -ne 0 ]; then pass "6303 (f) a NO-GO at the head vetoes the judge GO"; else fail "6303 (f) a NO-GO at the head vetoes the judge GO"; fi
# Before the cap a round is still available: no judge shortcut.
git -C "$repo" checkout -q -b jg63c main
printf 'e\n' > "$repo/jg63c.txt"; git -C "$repo" add jg63c.txt; git -C "$repo" commit -q -m jg63c
jge_head="$(git -C "$repo" rev-parse jg63c)"
(cd "$repo" && PANEL_MODE=clean bash "$SCRIPT" --head "$jge_head" --branch jg63c >/dev/null 2>"$tmp/jg63c-1.err") || fail "jg63c fixture setup round 1"
# A repeat start at one head reuses its round, so seed the second.
printf '2\n' > "$git_dir/cr-review-rounds/jg63c.round"
assert_eq "$(cat "$git_dir/cr-review-rounds/jg63c.round")" "2" "6303 (g) fixture: two full rounds, one below the cap"
printf 'f\n' >> "$repo/jg63c.txt"; git -C "$repo" commit -q -am "jg63c delta"
jge_head="$(git -C "$repo" rev-parse jg63c)"
judge jg63c-1 GO "$jge_head"
jgo_out="$(jgo_verb jg63c "$jge_head")"; jgo_vrc=$?
assert_eq "$jgo_vrc" "1" "6303 (g) no judge shortcut while a full round is still available ($jgo_out)"
# A GO written with --repo for an adopter repo lives in that repo's bucket, so
# judge-go finds it for a PR whose origin remote names that repo; a PR on the
# harness's own repo still reads the harness bucket.
jga_origin="$(git -C "$repo" remote get-url origin)"
jga_fx_origin="$(git -C "$fx" remote get-url origin 2>/dev/null)" || jga_fx_origin=""
jga_rec() {  # <qid> <head> [--repo <owner/name>]
    env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_RELAY CLAUDE_CODE_SESSION_ID=judge-sess-7828 \
        bash "$fx/scripts/handover/chief-kit/write-verdict.sh" "$1" GO "$2" \
        --pr 1 ${3:+"$3" "$4"} --evidence-file "$jev/judge-evidence.md" \
        >/dev/null 2>"$tmp/judge-$1.err" || fail "judge writes $1"
}
jgo_setup jg7828a
jga_ha="$jgo_head"
jga_rec jga-1 "$jga_ha" --repo yotamleo-org/himmel-voice
jgo_setup jg7828b
jga_hb="$jgo_head"
jga_rec jga-2 "$jga_hb"
jgo_setup jg7828c
jga_hc="$jgo_head"
jga_rec jga-3 "$jga_hc" --repo yotamleo-org/himmel-voice
git -C "$repo" remote set-url origin https://github.com/yotamleo-org/himmel-voice.git
git -C "$repo" checkout -q jg7828a
jgo_out="$(jgo_verb jg7828a "$jga_ha")"; jgo_vrc=$?
assert_eq "$jgo_vrc" "0" "7828 (a) a GO written with --repo is found for a PR on that adopter repo ($jgo_out)"
assert_has "$jgo_out" "jga-1/judge" "7828 (a) the verb names the adopter record"
git -C "$repo" checkout -q jg7828b
jgo_out="$(jgo_verb jg7828b "$jga_hb")"; jgo_vrc=$?
assert_eq "$jgo_vrc" "1" "7828 (b) an adopter PR does not take a GO from the harness bucket ($jgo_out)"
git -C "$repo" checkout -q jg7828c
jgo_out="$(jgo_verb jg7828c "$jga_hc")"; jgo_vrc=$?
assert_eq "$jgo_vrc" "0" "7828 (d) control: the adopter GO of a harness PR is found under its own adopter origin ($jgo_out)"
git -C "$repo" remote set-url origin https://github.com/yotamleo-org/Himmel.git
if [ -n "$jga_fx_origin" ]; then git -C "$fx" remote set-url origin git@github.com:yotamleo-org/himmel.git; else git -C "$fx" remote add origin git@github.com:yotamleo-org/himmel.git; fi
git -C "$repo" checkout -q jg7828b
jgo_out="$(jgo_verb jg7828b "$jga_hb")"; jgo_vrc=$?
assert_eq "$jgo_vrc" "0" "7828 (c) a PR on the harness's own repo still reads the harness bucket ($jgo_out)"
git -C "$repo" checkout -q jg7828c
jgo_out="$(jgo_verb jg7828c "$jga_hc")"; jgo_vrc=$?
assert_eq "$jgo_vrc" "1" "7828 (d) a harness PR does not take a GO from an adopter bucket ($jgo_out)"
git -C "$repo" remote set-url origin "$jga_origin"
git -C "$repo" checkout -q jg63c
if [ -n "$jga_fx_origin" ]; then git -C "$fx" remote set-url origin "$jga_fx_origin"; else git -C "$fx" remote remove origin; fi
# The delta-round NO-GO record and the scope-round record read the same bucket:
# an adopter PR takes its round from a record written with --repo, and does not
# take one from the harness bucket.
jga_url=https://github.com/yotamleo-org/himmel-voice.git
# An earlier row left a failing check-run exported, which would buy a CI-red
# round by itself; these rows must be bought by the record alone.
cired_rows 'completed\tsuccess\tlint\n'
jna_rec() {  # <qid> <word> <head> [--repo <owner/name>]
    env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_RELAY CLAUDE_CODE_SESSION_ID=judge-sess-7828 \
        bash "$fx/scripts/handover/chief-kit/write-verdict.sh" "$1" "$2" "$3" \
        --pr 1 ${4:+"$4" "$5"} --evidence-file "$jev/judge-evidence.md" \
        >/dev/null 2>"$tmp/judge-$1.err" || fail "judge writes $1"
}
three_rounds jn7828a clean
jna_ra="$cap_r3_head"
fix_commit jn7828a
jna_fa="$cap_fix_head"
jna_rec jna-1 NO-GO "$jna_ra" --repo yotamleo-org/himmel-voice
three_rounds jn7828b clean
jna_rb="$cap_r3_head"
fix_commit jn7828b
jna_fb="$cap_fix_head"
jna_rec jna-2 NO-GO "$jna_rb"
git -C "$repo" remote set-url origin "$jga_url"
git -C "$repo" checkout -q jn7828a
jna_out="$(cd "$repo" && bash "$RR" start --branch jn7828a --head "$jna_fa" 2>&1)"; jna_rc=$?
assert_eq "$jna_rc" "0" "7828 (e) a NO-GO written with --repo enables the delta round of a PR on that adopter repo ($jna_out)"
assert_has "$jna_out" "4 delta $jna_ra" "7828 (e) the delta round is granted from the adopter record"
git -C "$repo" checkout -q jn7828b
jna_out="$(cd "$repo" && bash "$RR" start --branch jn7828b --head "$jna_fb" 2>&1)"; jna_rc=$?
assert_eq "$jna_rc" "8" "7828 (f) an adopter PR gets no delta round from a harness-bucket NO-GO ($jna_out)"
git -C "$repo" remote set-url origin "$jga_origin"
three_rounds sc7828a clean
jna_sra="$cap_r3_head"
scope_commit sc7828a tests/test-sc7828a.sh
jna_sa="$scope_head"
three_rounds sc7828b clean
jna_srb="$cap_r3_head"
scope_commit sc7828b tests/test-sc7828b.sh
jna_sb="$scope_head"
printf 'delta-scope: test-only\ndelta-from: %s\n\nthe delta changes no production path\n' "$jna_sra" > "$jev/judge-evidence.md"
jna_rec jna-3 GO "$jna_sa" --repo yotamleo-org/himmel-voice
printf 'delta-scope: test-only\ndelta-from: %s\n\nthe delta changes no production path\n' "$jna_srb" > "$jev/judge-evidence.md"
jna_rec jna-4 GO "$jna_sb"
printf 'class: other\nclass-reason: judge-go fixture\n\nreviewed the delta\n' > "$jev/judge-evidence.md"
git -C "$repo" remote set-url origin "$jga_url"
git -C "$repo" checkout -q sc7828a
jna_out="$(cd "$repo" && bash "$RR" start --branch sc7828a --head "$jna_sa" 2>&1)"; jna_rc=$?
assert_eq "$jna_rc" "0" "7828 (g) a scope record written with --repo admits the scope round of a PR on that adopter repo ($jna_out)"
assert_has "$jna_out" "4 delta $jna_sra" "7828 (g) the scope round is granted from the adopter record"
git -C "$repo" checkout -q sc7828b
jna_out="$(cd "$repo" && bash "$RR" start --branch sc7828b --head "$jna_sb" 2>&1)"; jna_rc=$?
assert_eq "$jna_rc" "8" "7828 (h) an adopter PR gets no scope round from a harness-bucket record ($jna_out)"
git -C "$repo" remote set-url origin "$jga_origin"
git -C "$repo" checkout -q jg63c
# A GO that only the record checks can refuse: each case has a reviewed head
# below the delta and a GO at the delta, so a deleted check accepts it.
jgo_rec() {
    env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_RELAY CLAUDE_CODE_SESSION_ID=judge-sess-6303 \
        bash "$fx/scripts/handover/chief-kit/write-verdict.sh" "$1" "$2" "$3" \
        --pr "$4" ${5:+--branch "$5"} --evidence-file "$jev/judge-evidence.md" \
        >/dev/null 2>"$tmp/judge-$1.err" || fail "judge writes $1"
}
jgo_setup jg63x
for jgx_case in unsigned forgedmac otherpr otherbranch symlinkrec symlinkqid; do
    jgx_q="jgx-$jgx_case"
    jgx_pr=1 jgx_br=""
    case "$jgx_case" in
        otherpr) jgx_pr=2 ;;
        otherbranch) jgx_br=some-other-branch ;;
    esac
    jgo_rec "$jgx_q" GO "$jgo_head" "$jgx_pr" "$jgx_br"
    case "$jgx_case" in
        unsigned) sed -i.bak '/^mac: /d' "$vscope/$jgx_q/judge.md"; rm -f "$vscope/$jgx_q/judge.md.bak" ;;
        forgedmac) sed -i.bak 's/^mac: ./mac: x/' "$vscope/$jgx_q/judge.md"; rm -f "$vscope/$jgx_q/judge.md.bak" ;;
        symlinkrec) mv "$vscope/$jgx_q/judge.md" "$tmp/$jgx_q.md"; ln -s "$tmp/$jgx_q.md" "$vscope/$jgx_q/judge.md" ;;
        symlinkqid) mv "$vscope/$jgx_q" "$tmp/$jgx_q"; ln -s "$tmp/$jgx_q" "$vscope/$jgx_q" ;;
    esac
    jgo_out="$(jgo_verb jg63x "$jgo_head")"; jgo_vrc=$?
    assert_eq "$jgo_vrc" "1" "6303 (h) a judge GO that is $jgx_case buys nothing ($jgo_out)"
    rm -rf "${vscope:?}/$jgx_q"
done
jgo_rec jgx-ok GO "$jgo_head" 1 ""
jgo_out="$(jgo_verb jg63x "$jgo_head")"; jgo_vrc=$?
assert_eq "$jgo_vrc" "0" "6303 (h) control: the same GO written properly is accepted ($jgo_out)"
# A NO-GO in a symlinked qid dir still vetoes the GO beside it: it only narrows.
jgo_rec jgx-nogo NO-GO "$jgo_head" 1 ""
mv "$vscope/jgx-nogo" "$tmp/jgx-nogo"; ln -s "$tmp/jgx-nogo" "$vscope/jgx-nogo"
jgo_out="$(jgo_verb jg63x "$jgo_head")"; jgo_vrc=$?
assert_eq "$jgo_vrc" "8" "6303 (j) a NO-GO in a symlinked qid dir still vetoes ($jgo_out)"
rm -rf "${vscope:?}/jgx-nogo" "${vscope:?}/jgx-ok"
# A branch name holding a double quote would break the JSON row: refused before any state is read.
git -C "$repo" checkout -q -b 'jg"q' "$jgo_head"
jgo_out="$(jgo_verb 'jg"q' "$jgo_head")"; jgo_vrc=$?
git -C "$repo" checkout -q jg63x
assert_eq "$jgo_vrc" "2" "6303 (i) a branch name that breaks the JSON row is refused ($jgo_out)"
assert_has "$jgo_out" "cannot be written into a ledger row" "6303 (i) the refusal names the ledger row"
# A branch capped before its PR exists. A GO bound to the branch
# (branch: line, no pr: line) clears that exact head; nothing else does.
jgo_recb() {
    env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_RELAY CLAUDE_CODE_SESSION_ID=judge-sess-6427 \
        bash "$fx/scripts/handover/chief-kit/write-verdict.sh" "$1" GO "$2" \
        --branch "$3" --evidence-file "$jev/judge-evidence.md" \
        >/dev/null 2>"$tmp/judge-$1.err" || fail "judge writes $1 (branch-bound)"
}
jgo_setup jg64p
jg64_cap="$cap_r3_head"
export GH_PR_NONE=1
jgo_out="$(jgo_verb jg64p "$jgo_head")"; jgo_vrc=$?
assert_eq "$jgo_vrc" "1" "6427 (a) no record exits 1"
assert_has "$jgo_out" "no signed judge GO" "6427 (a) the refusal says why instead of staying silent"
jgo_recb jg64-other "$jgo_head" some-other-branch
jgo_out="$(jgo_verb jg64p "$jgo_head")"; jgo_vrc=$?
assert_eq "$jgo_vrc" "1" "6427 (b) a branch-bound GO for another branch buys nothing ($jgo_out)"
jgo_recb jg64-stale "$jg64_cap" jg64p
jgo_out="$(jgo_verb jg64p "$jgo_head")"; jgo_vrc=$?
assert_eq "$jgo_vrc" "1" "6427 (c) a branch-bound GO at a stale head buys nothing ($jgo_out)"
jgo_rec jg64-aprbound GO "$jgo_head" 1 jg64p
jgo_out="$(jgo_verb jg64p "$jgo_head")"; jgo_vrc=$?
assert_eq "$jgo_vrc" "1" "6427 (d) a PR-bound GO with no open PR buys nothing ($jgo_out)"
jgo_recb jg64-ok "$jgo_head" jg64p
jgo_out="$(jgo_verb jg64p "$jgo_head")"; jgo_vrc=$?
assert_eq "$jgo_vrc" "0" "6427 (d) a PR-bound GO read first does not shadow the branch-bound GO ($jgo_out)"
rm -rf "${vscope:?}/jg64-aprbound"
jgo_out="$(jgo_verb jg64p "$jgo_head")"; jgo_vrc=$?
assert_eq "$jgo_vrc" "0" "6427 (e) a branch-bound GO at the exact head is accepted with no PR ($jgo_out)"
assert_has "$jgo_out" "jg64-ok/judge" "6427 (e) the verb names the record"
if [ -e "$git_dir/cr-pending/jg64p" ]; then pass "6427 (f) the marker is pending before the clear"; else fail "6427 (f) the marker is pending before the clear"; fi
jgo_clear jg64p; jgo_rc=$?
assert_eq "$jgo_rc" "0" "6427 (f) the branch-bound GO clears the marker ($(cat "$tmp/jg64p-clear.out"))"
if [ -e "$git_dir/cr-pending/jg64p" ]; then fail "6427 (f) the marker file is removed"; else pass "6427 (f) the marker file is removed"; fi
export GH_PR_RC=1
jgo_out="$(jgo_verb jg64p "$jgo_head")"; jgo_vrc=$?
unset GH_PR_RC
assert_eq "$jgo_vrc" "8" "6427 (g) an unreadable PR lookup refuses the branch-bound GO ($jgo_out)"
unset GH_PR_NONE
jgo_out="$(jgo_verb jg64p "$jgo_head")"; jgo_vrc=$?
assert_eq "$jgo_vrc" "1" "6427 (h) once a PR exists a branch-only record no longer binds ($jgo_out)"
rm -rf "${vscope:?}/jg64-other" "${vscope:?}/jg64-stale" "${vscope:?}/jg64-ok"
# A post-cap delta that only adds a test file, with a judge GO at its head.
three_rounds jg62 clean
printf 'echo t\n' > "$repo/jg62-test.sh"
git -C "$repo" add jg62-test.sh
git -C "$repo" commit -q -m "jg62 test-only delta"
jgo_head="$(git -C "$repo" rev-parse jg62)"
git -C "$repo" push -q -u origin jg62
write_real_marker jg62 "$jgo_head"
judge jg62-1 GO "$jgo_head"
jgo_clear jg62; jgo_rc=$?
assert_eq "$jgo_rc" "0" "6262 a post-cap test-only delta clears on a judge GO at its head ($(cat "$tmp/jg62-clear.out"))"

# A round whose panel aborts after start (exit 7) reviewed nothing, so it
# spends nothing: .head goes back to the last critic-reviewed head and the full
# round is uncounted.
git -C "$repo" checkout -q -b ab77 main
printf 'ab77\n' > "$repo/ab77.txt"; git -C "$repo" add ab77.txt; git -C "$repo" commit -q -m ab77
ab_w="$(git -C "$repo" rev-parse ab77)"
(cd "$repo" && PANEL_MODE=clean bash "$SCRIPT" --head "$ab_w" --branch ab77 >/dev/null 2>"$tmp/ab77-1.err") || fail "ab77 fixture round 1"
printf 'more\n' >> "$repo/ab77.txt"; git -C "$repo" commit -q -am "ab77 next"
ab_x="$(git -C "$repo" rev-parse ab77)"
ab_out="$(start_round "$ab_x" pin-abort ab77)"; ab_rc=$?
assert_eq "$ab_rc" "7" "7753 (a) a pin mismatch after start still aborts at exit 7"
assert_eq "$(cat "$git_dir/cr-review-rounds/ab77.head")" "$ab_w" "7753 (a) an aborted round leaves .head at the last critic-reviewed head ($ab_out)"
assert_eq "$(cat "$git_dir/cr-review-rounds/ab77.round")" "1" "7753 (a) an aborted full round is not counted"
ab_out="$(start_round "$ab_x" clean ab77)"; ab_rc=$?
assert_eq "$ab_rc" "0" "7753 (a) the re-run at the aborted head runs ($ab_out)"
assert_has "$ab_out" "round 2 of 3" "7753 (a) the re-run takes the round the abort gave back"
assert_eq "$(cat "$git_dir/cr-review-rounds/ab77.head")" "$ab_x" "7753 (a) the reviewed re-run records its head"
# abort gives back only a round that reviewed nothing, and only the one on .head.
ab_out="$(cd "$repo" && bash "$RR" abort --branch ab77 --head "$ab_x" 2>&1)"; ab_rc=$?
assert_eq "$ab_rc" "8" "7753 (c) abort refuses a round a critic reviewed ($ab_out)"
assert_eq "$(cat "$git_dir/cr-review-rounds/ab77.round")" "2" "7753 (c) a refused abort keeps the count"
ab_out="$(cd "$repo" && bash "$RR" abort --branch ab77 --head "$ab_w" 2>&1)"; ab_rc=$?
assert_eq "$ab_rc" "1" "7753 (c) abort at a head that is not .head gives nothing back ($ab_out)"
# abort never gives back a round whose start caller is still running, nor one
# with no caller on record.
printf 'more\n' >> "$repo/ab77.txt"; git -C "$repo" commit -q -am "ab77 live"
ab_y="$(git -C "$repo" rev-parse ab77)"
(cd "$repo" && bash "$RR" start --branch ab77 --head "$ab_y" >/dev/null 2>&1) || fail "ab77 fixture start at the live head"
sleep 60 &
ab_live=$!
snap_set ab77 pid "$ab_live"
ab_out="$(cd "$repo" && bash "$RR" abort --branch ab77 --head "$ab_y" 2>&1)"; ab_rc=$?
kill "$ab_live" 2>/dev/null; wait "$ab_live" 2>/dev/null
assert_eq "$ab_rc" "8" "7753 (f) abort refuses while the round's start caller is running ($ab_out)"
assert_eq "$(cat "$git_dir/cr-review-rounds/ab77.round")" "3" "7753 (f) a refused abort keeps the running round's count"
assert_eq "$(cat "$git_dir/cr-review-rounds/ab77.head")" "$ab_y" "7753 (f) a refused abort leaves .head on the running round"
for ab_run in missing '' x12; do
    if [ "$ab_run" = missing ]; then
        { sed '/^pid /d' "$(snap_f ab77)" > "$tmp/snap.tmp" && mv "$tmp/snap.tmp" "$(snap_f ab77)"; } || fail "7753 (g) fixture drops the snapshot pid"
    else
        printf 'pid 0\n' >> "$(snap_f ab77)"
        snap_set ab77 pid "$ab_run"
    fi
    ab_out="$(cd "$repo" && bash "$RR" abort --branch ab77 --head "$ab_y" 2>&1)"; ab_rc=$?
    assert_eq "$ab_rc" "8" "7753 (g) abort refuses with no start caller on record (delta.run ${ab_run:-empty}: $ab_out)"
    assert_eq "$(cat "$git_dir/cr-review-rounds/ab77.round")" "3" "7753 (g) the unrecorded round keeps its count (delta.run ${ab_run:-empty})"
done
# Any panel row at the head means the round reviewed something, whichever model
# wrote it and whatever its status.
for ab_row in unavailable claude; do
    git -C "$repo" checkout -q -b "ab77$ab_row" main
    printf '%s\n' "$ab_row" > "$repo/ab77$ab_row.txt"; git -C "$repo" add "ab77$ab_row.txt"; git -C "$repo" commit -q -m "ab77$ab_row"
    ab_h="$(git -C "$repo" rev-parse "ab77$ab_row")"
    (cd "$repo" && bash "$RR" start --branch "ab77$ab_row" --head "$ab_h" >/dev/null 2>&1) || fail "ab77$ab_row fixture start"
    if [ "$ab_row" = unavailable ]; then
        printf '{"kind":"avail","branch":"%s","head":"%s","model":"codex","status":"unavailable","reason":"timeout"}\n' "ab77$ab_row" "$ab_h" >> "$git_dir/cr-critic-scores.jsonl"
    else
        printf '{"kind":"avail","branch":"%s","head":"%s","model":"claude","status":"ok"}\n' "ab77$ab_row" "$ab_h" >> "$git_dir/cr-critic-scores.jsonl"
    fi
    ab_out="$(cd "$repo" && bash "$RR" abort --branch "ab77$ab_row" --head "$ab_h" 2>&1)"; ab_rc=$?
    assert_eq "$ab_rc" "8" "7753 (h) abort refuses a head with only a $ab_row row ($ab_out)"
    assert_eq "$(cat "$git_dir/cr-review-rounds/ab77$ab_row.round")" "1" "7753 (h) the $ab_row-row round keeps its count"
done
# A ledger abort cannot read is not proof the round reviewed nothing.
git -C "$repo" checkout -q -b ab77node main
printf 'ab77node\n' > "$repo/ab77node.txt"; git -C "$repo" add ab77node.txt; git -C "$repo" commit -q -m ab77node
ab_h="$(git -C "$repo" rev-parse ab77node)"
(cd "$repo" && bash "$RR" start --branch ab77node --head "$ab_h" >/dev/null 2>&1) || fail "ab77node fixture start"
mkdir -p "$tmp/nonode"
printf '#!/bin/sh\nexit 3\n' > "$tmp/nonode/node"; chmod +x "$tmp/nonode/node"
ab_out="$(cd "$repo" && PATH="$tmp/nonode:$PATH" bash "$RR" abort --branch ab77node --head "$ab_h" 2>&1)"; ab_rc=$?
assert_eq "$ab_rc" "8" "7753 (i) abort refuses when the panel ledger cannot be read ($ab_out)"
assert_has "$ab_out" "cannot read the panel ledger" "7753 (i) the refusal is the ledger read, not another guard"
assert_eq "$(cat "$git_dir/cr-review-rounds/ab77node.round")" "1" "7753 (i) the unreadable-ledger round keeps its count"
# A ledger file node cannot open is not an empty ledger either.
if [ "$(id -u)" -eq 0 ]; then
    echo "SKIP 7753 (j) root reads a mode-000 ledger, so the row cannot fail it"
else
    chmod 000 "$git_dir/cr-critic-scores.jsonl" || fail "7753 (j) fixture chmod 000"
    ab_out="$(cd "$repo" && bash "$RR" abort --branch ab77node --head "$ab_h" 2>&1)"; ab_rc=$?
    chmod 644 "$git_dir/cr-critic-scores.jsonl" || fail "7753 (j) fixture chmod 644"
    assert_eq "$ab_rc" "8" "7753 (j) abort refuses when the panel ledger cannot be opened ($ab_out)"
    assert_has "$ab_out" "cannot read the panel ledger" "7753 (j) the refusal is the ledger read, not another guard"
    assert_eq "$(cat "$git_dir/cr-review-rounds/ab77node.round")" "1" "7753 (j) the unopenable-ledger round keeps its count"
fi

# PR 4004's state: the delta round's start ran but its panel never reviewed
# (an abort whose give-back did not run), so .head names an unreviewed head.
# judge-go scopes from the reviewed head the delta started from.
three_rounds jg77 suggestion
jg77_r3="$cap_r3_head"
postcap_amend jg77 "$jg77_r3" stub-1 fixed
printf '%s\n' "SWEEP [stub-1@$jg77_r3] class=stub :: single-site search=git grep -n stub" \
    | (cd "$repo" && bash "$fx/scripts/cr/write-verdicts.sh" sweep --branch jg77) >/dev/null 2>"$tmp/jg77-sweep.err" \
    || fail "jg77 fixture sweep ($(cat "$tmp/jg77-sweep.err"))"
fix_commit jg77
jg77_fix="$cap_fix_head"
git -C "$repo" push -q -u origin jg77
write_real_marker jg77 "$jg77_fix"
jg77_out="$(cd "$repo" && bash "$RR" start --branch jg77 --head "$jg77_fix" 2>&1)" || fail "jg77 fixture delta start ($jg77_out)"
assert_eq "$(cat "$git_dir/cr-review-rounds/jg77.head")" "$jg77_fix" "7753 (b) fixture: .head names the unreviewed delta head"
judge jg77-1 GO "$jg77_fix"
jgo_out="$(jgo_verb jg77 "$jg77_fix")"; jgo_vrc=$?
assert_eq "$jgo_vrc" "0" "7753 (b) judge-go accepts a signed GO after an aborted delta round ($jgo_out)"
# clear-review-marker gates on .head itself, so abort is the sanctioned repair.
snap_dead jg77
jg77_out="$(cd "$repo" && bash "$RR" abort --branch jg77 --head "$jg77_fix" 2>&1)"; jg77_rc=$?
assert_eq "$jg77_rc" "8" "10578 7753 (b) a by-hand abort of a young dead round is refused ($jg77_out)"
assert_has "$jg77_out" "younger than two hours" "10578 7753 (b) the refusal names the two-hour wait"
snap_age jg77 7300
jg77_out="$(cd "$repo" && bash "$RR" abort --branch jg77 --head "$jg77_fix" 2>&1)"; jg77_rc=$?
assert_eq "$jg77_rc" "0" "7753 (b) abort repairs a stranded .head by hand ($jg77_out)"
assert_eq "$(cat "$git_dir/cr-review-rounds/jg77.head")" "$jg77_r3" "7753 (b) .head is back on the reviewed round-3 head"
assert_eq "$(cat "$git_dir/cr-review-rounds/jg77.round")" "3" "10578 7753 (b) the restore gives the delta round's count back"
jgo_clear jg77; jgo_rc=$?
assert_eq "$jgo_rc" "0" "7753 (b) the judge GO then clears the marker ($(cat "$tmp/jg77-clear.out"))"

# Never weaker: with no critic-reviewed head in any start record the same
# state still refuses the GO.
git -C "$repo" checkout -q -b jg77n main
printf 'jg77n\n' > "$repo/jg77n.txt"; git -C "$repo" add jg77n.txt; git -C "$repo" commit -q -m jg77n
for n in 1 2 3; do
    (cd "$repo" && PANEL_MODE=fail bash "$SCRIPT" --head "$(git -C "$repo" rev-parse jg77n)" --branch jg77n >/dev/null 2>"$tmp/jg77n-$n.err") || fail "jg77n fixture round $n"
    rr_settle jg77n "$(git -C "$repo" rev-parse jg77n)"
    git -C "$repo" commit -q --allow-empty -m "jg77n round $n"
done
jg77n_head="$(git -C "$repo" rev-parse jg77n)"
judge jg77n-1 GO "$jg77n_head"
jgo_out="$(jgo_verb jg77n "$jg77n_head")"; jgo_vrc=$?
assert_eq "$jgo_vrc" "8" "7753 (d) with no critic-reviewed ancestor the GO is still refused ($jgo_out)"

# evidence falls back the same way: the second start ran at a tests-only head
# and aborted, and the first reviewed head still scopes it.
git -C "$repo" checkout -q -b ev77 main
printf 'ev77\n' > "$repo/ev77.txt"; git -C "$repo" add ev77.txt; git -C "$repo" commit -q -m ev77
(cd "$repo" && PANEL_MODE=clean bash "$SCRIPT" --head "$(git -C "$repo" rev-parse ev77)" --branch ev77 >/dev/null 2>"$tmp/ev77-1.err") || fail "ev77 fixture round 1"
printf 'echo t\n' > "$repo/test-ev77.sh"; git -C "$repo" add test-ev77.sh; git -C "$repo" commit -q -m "ev77 tests"
ev77_head="$(git -C "$repo" rev-parse ev77)"
(cd "$repo" && bash "$RR" start --branch ev77 --head "$ev77_head" >/dev/null 2>&1) || fail "ev77 fixture round 2 start"
ev77_out="$(cd "$repo" && bash "$RR" evidence --branch ev77 --head "$ev77_head" 2>&1)"; ev77_rc=$?
assert_eq "$ev77_rc" "0" "7753 (e) evidence scopes from the reviewed head after an aborted round ($ev77_out)"

fr_b=feat/fr84
fr_state="$git_dir/cr-review-rounds/$fr_b"
git -C "$repo" checkout -q -b "$fr_b" main
printf 'fr84\n' > "$repo/fr84.txt"; git -C "$repo" add fr84.txt; git -C "$repo" commit -q -m fr84
fr_h1="$(git -C "$repo" rev-parse "$fr_b")"
start_round "$fr_h1" clean "$fr_b" >/dev/null || fail "8428 fixture round 1"
printf 'h2\n' >> "$repo/fr84.txt"; git -C "$repo" commit -q -am "fr84 h2"
fr_h2="$(git -C "$repo" rev-parse "$fr_b")"
fr_out="$(start_round "$fr_h2" pin-abort "$fr_b")"; fr_rc=$?
assert_eq "$fr_rc" "7" "8428 a round-2 start that aborts exits 7"
assert_eq "$(cat "$fr_state.round")" "1" "8428 the aborted round 2 is given back ($fr_out)"
assert_eq "$(cat "$fr_state.scope")" "$fr_h1 full 0" "8428 the aborted round 2 gives .scope back"
start_round "$fr_h2" clean "$fr_b" >/dev/null || fail "8428 fixture round 2"
assert_eq "$(cat "$fr_state.scope")" "$fr_h2 work 0" "8428 a new round 2 writes .scope"
(cd "$repo" && bash "$RR" start --branch "$fr_b" --head "$fr_h2" >/dev/null 2>&1) || fail "8428 same-head start"
assert_eq "$(cat "$fr_state.round")" "2" "8428 a same-head reuse keeps round 2"
printf 'h3\n' >> "$repo/fr84.txt"; git -C "$repo" commit -q -am "fr84 h3"
fr_h3="$(git -C "$repo" rev-parse "$fr_b")"
fr_out="$(start_round "$fr_h3" pin-abort "$fr_b")"; fr_rc=$?
assert_eq "$fr_rc" "7" "8428 a round-3 start at H3 that aborts exits 7"
assert_eq "$(cat "$fr_state.round")" "2" "8428 the aborted round 3 is given back ($fr_out)"
assert_eq "$(cat "$fr_state.head")" "$fr_h2" "8428 the give-back restores .head to H2"
(cd "$repo" && bash "$RR" start --branch "$fr_b" --head "$fr_h2" >/dev/null 2>&1) || fail "8428 same-head re-entry at H2"
fr_out="$(start_round "$fr_h3" clean "$fr_b")" || fail "8428 fixture round 3"
assert_has "$fr_out" "pr-check: round 3 of 3 on $fr_b (increment from $fr_h2)" "8428 round 3 after the give-back reviews the increment from the restored H2"
printf '%s %s tests\n' "$fr_h2" "$fr_h3" > "$fr_state.free"
cat > "$tmp/bin/fr84-reset-gh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' '{"headRefName":"feat/fr84","isCrossRepository":false,"state":"OPEN"}'
STUB
chmod +x "$tmp/bin/fr84-reset-gh"
[ -e "$fr_state.start.bak" ] || printf 'start-snapshot 1\n' > "$fr_state.start.bak"
fr_reset_out="$(env -u CLAUDECODE CR_RESET_PRIMARY="$repo" CR_RESET_GH="$tmp/bin/fr84-reset-gh" \
    CR_RESET_LOCK_LIB="$HERE/../lib/shared-branch-lock.sh" bash "$HERE/cr-reset.sh" 8 2>&1)" || fail "8428 cr-reset runs ($fr_reset_out)"
assert_has "$fr_reset_out" '.start.bak' "10578 reset-moves-snapshot: cr-reset moves .start.bak aside"
assert_eq "$([ -e "$fr_state.start.bak" ] && echo present || echo absent)" "absent" "10578 reset-moves-snapshot: after cr-reset no snapshot is left"
assert_has "$fr_reset_out" '.free' "10578 reset-moves-snapshot: cr-reset moves .free aside"
assert_has "$fr_reset_out" '.scope' "10578 reset-moves-snapshot: cr-reset moves .scope aside"
assert_eq "$([ -e "$fr_state.free" ] && echo present || echo absent)" "absent" "10578 reset-moves-snapshot: after cr-reset no .free is left"
assert_eq "$([ -e "$fr_state.scope" ] && echo present || echo absent)" "absent" "10578 reset-moves-snapshot: after cr-reset no .scope is left"
start_round "$fr_h3" clean "$fr_b" >/dev/null || fail "8428 fixture round 1 after reset"
assert_eq "$(cat "$fr_state.round")" "1" "8428 the first start after a reset is round 1"

cired_rows 'completed\tsuccess\tlint\n'
rr_start() { (cd "$repo" && bash "$RR" start --branch "$1" --head "$2" 2>&1); }
rr_abort() { (cd "$repo" && bash "$RR" abort --branch "$1" --head "$2" 2>&1); }
rr_file() { if [ -e "$git_dir/cr-review-rounds/$1.$2" ]; then cat "$git_dir/cr-review-rounds/$1.$2"; else printf absent; fi; }
sn_branch() {
    git -C "$repo" checkout -q -b "$1" main
    printf '%s\n' "$1" > "$repo/$1.txt"; git -C "$repo" add "$1.txt"; git -C "$repo" commit -q -m "$1"
    sn_h1="$(git -C "$repo" rev-parse "$1")"
    start_round "$sn_h1" clean "$1" >/dev/null || fail "$1 fixture round 1"
    printf 'two\n' >> "$repo/$1.txt"; git -C "$repo" commit -q -am "$1 two"
    sn_h2="$(git -C "$repo" rev-parse "$1")"
}
sn_next() { printf 'next\n' >> "$repo/$1.txt"; git -C "$repo" commit -q -am "$1 next"; git -C "$repo" rev-parse "$1"; }

three_rounds snabc clean
git -C "$repo" push -q -u origin snabc
cired_rows "$RED"
fix_commit snabc
sn_y="$cap_fix_head"
sn_out="$(start_round "$sn_y" pin-abort snabc)"; sn_rc=$?
assert_eq "$sn_rc" "7" "10578 abort-delta-cired: the CI-red round's panel aborts at exit 7"
assert_has "$sn_out" "the aborted round was given back" "10578 abort-delta-cired: panel-first-pass gives the round back"
assert_eq "$(rr_file snabc round)" "3" "10578 abort-delta-cired: the aborted CI-red round is uncounted"
assert_eq "$(rr_file snabc cired)" "absent" "10578 abort-delta-cired: the CI-red unlock is given back"
assert_eq "$(rr_file snabc delta)" "absent" "10578 abort-delta-cired: .delta is as before the round"
assert_eq "$(snap_has snabc)" "absent" "10578 abort-delta-cired: the restore deletes the snapshot"
main_commit snabc-main.txt "newer main"
git -C "$repo" merge -q --no-edit main
sn_y2="$(git -C "$repo" rev-parse snabc)"
cired_rows "$RED"
sn_out="$(start_round "$sn_y2" clean snabc)"; sn_rc=$?
assert_eq "$sn_rc" "0" "10578 abort-then-merge: the merge of newer main after the aborted round is admitted ($sn_out)"
assert_has "$(rr_file snabc delta)" "$cap_r3_head $sn_y2 postcap-ci-red" "10578 abort-then-merge: it takes the CI-red unlock again"
cired_rows 'completed\tsuccess\tlint\n'

three_rounds snabv clean
fix_commit snabv
sn_r3="$cap_r3_head"
printf 'class: reader-allowlist\n\nthe fix does not hold\n' > "$jev/judge-evidence.md"
judge snabv-1 NO-GO "$sn_r3"
sn_out="$(start_round "$cap_fix_head" pin-abort snabv)"; sn_rc=$?
assert_eq "$sn_rc" "7" "10578 abort-delta-verdict: the judge-bought round's panel aborts at exit 7"
assert_eq "$(rr_file snabv verdicts)" "absent" "10578 abort-delta-verdict: .verdicts is byte-equal to before (absent)"
assert_eq "$(rr_file snabv round)" "3" "10578 abort-delta-verdict: the aborted round is uncounted"
sn_y2="$(sn_next snabv)"
sn_out="$(start_round "$sn_y2" clean snabv)"; sn_rc=$?
assert_eq "$sn_rc" "0" "10578 abort-delta-verdict: a start at a new head is admitted on the same record ($sn_out)"
assert_has "$(rr_file snabv delta)" "verdict:snabv-1" "10578 abort-delta-verdict: the record buys the round again"

three_rounds snabk suggestion
fix_commit snabk
rr_start snabk "$cap_fix_head" >/dev/null || fail "snabk fixture delta start"
printf '{"kind":"round-scope","branch":"snabk","head":"%s","scope":"delta"}\n' "$cap_fix_head" >> "$git_dir/cr-critic-scores.jsonl"
snap_dead snabk; snap_age snabk 7300
sn_out="$(rr_abort snabk "$cap_fix_head")"; sn_rc=$?
assert_eq "$sn_rc" "0" "10578 abort-bookkeeping-only: a head with only a round-scope row is given back ($sn_out)"
assert_eq "$(rr_file snabk round)" "3" "10578 abort-bookkeeping-only: the delta round's count is given back"
assert_eq "$(rr_file snabk delta)" "absent" "10578 abort-bookkeeping-only: .delta is restored"

sn_branch snarv
rr_start snarv "$sn_h2" >/dev/null || fail "snarv fixture start"
CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" avail --branch snarv --head "$sn_h2" --model stub --status ok >/dev/null || fail "snarv avail row"
sn_out="$(rr_abort snarv "$sn_h2")"; sn_rc=$?
assert_eq "$sn_rc" "8" "10578 abort-reviewed: abort refuses a reviewed round ($sn_out)"
assert_eq "$(rr_file snarv round)" "2" "10578 abort-reviewed: the count is unchanged"

sn_branch snheal
rr_start snheal "$sn_h2" >/dev/null || fail "snheal fixture start"
snap_dead snheal; snap_age snheal 7300
sn_h3="$(sn_next snheal)"
sn_out="$(rr_start snheal "$sn_h3")"; sn_rc=$?
assert_eq "$sn_out" "2 increment $sn_h1" "10578 start-heals-dead-round: the dead round 2 is given back, the new head is round 2"
assert_eq "$(snap_field snheal head)" "$sn_h3" "10578 start-heals-dead-round: the snapshot now names the new round's head"

sn_branch snyoung
rr_start snyoung "$sn_h2" >/dev/null || fail "snyoung fixture start"
snap_dead snyoung; snap_age snyoung 3600
sn_h3="$(sn_next snyoung)"
sn_out="$(rr_start snyoung "$sn_h3")"; sn_rc=$?
assert_eq "$sn_rc" "8" "10578 start-waits-young-dead-round: a start at another head is refused ($sn_out)"
assert_has "$sn_out" "a dead round at $sn_h2 is younger than two hours (60 min left)" "10578 start-waits-young-dead-round: the refusal names the time left"
assert_eq "$(rr_file snyoung round)" "2" "10578 start-waits-young-dead-round: nothing is restored or counted"

sn_branch sncont
rr_start sncont "$sn_h2" >/dev/null || fail "sncont fixture start"
[ "$(snap_has sncont)" = absent ] || snap_dead sncont
sn_out="$(rr_start sncont "$sn_h2")"; sn_rc=$?
assert_eq "$sn_out" "2 increment $sn_h1" "10578 restart-same-head-continues: the restart prints the same round"
assert_eq "$(rr_file sncont round)" "2" "10578 restart-same-head-continues: no new count"

sn_branch sncaw
rr_start sncaw "$sn_h2" >/dev/null || fail "sncaw fixture start"
snap_dead sncaw
sn_out="$(start_round "$sn_h2" pin-abort sncaw)"; sn_rc=$?
assert_eq "$sn_rc" "7" "10578 continued-abort-waits: the continued round's panel aborts at exit 7"
assert_has "$sn_out" "younger than two hours" "10578 continued-abort-waits: its give-back is refused with the time left"
assert_eq "$(rr_file sncaw round)" "2" "10578 continued-abort-waits: the continued round stays counted"
assert_eq "$(snap_field sncaw continued)" "1" "10578 continued-abort-waits: the snapshot is marked continued"
snap_age sncaw 7300
sn_out="$(rr_abort sncaw "$sn_h2")"; sn_rc=$?
assert_eq "$sn_rc" "0" "10578 continued-abort-waits: two hours after the original start the same abort restores ($sn_out)"
assert_eq "$(rr_file sncaw round)" "1" "10578 continued-abort-waits: the restore uncounts the round"

sn_branch snlive
rr_start snlive "$sn_h2" >/dev/null || fail "snlive fixture start"
sleep 60 &
sn_live=$!
snap_set snlive pid "$sn_live"
sn_out="$(rr_abort snlive "$sn_h2")"; sn_rc=$?
assert_eq "$sn_rc" "8" "10578 abort-live-starter: abort from another process refuses ($sn_out)"
assert_eq "$(snap_has snlive)" "present" "10578 abort-live-starter: the snapshot stays"
sn_out="$(rr_start snlive "$sn_h2")"; sn_rc=$?
assert_eq "$sn_rc" "8" "10578 start-live-starter: start refuses while the starter runs ($sn_out)"
assert_has "$sn_out" "already running (start by pid $sn_live)" "10578 start-live-starter: today's already-running message"
kill "$sn_live" 2>/dev/null; wait "$sn_live" 2>/dev/null
assert_eq "$(rr_file snlive round)" "2" "10578 live starter: the count is unchanged"

three_rounds snint suggestion
fix_commit snint
rr_start snint "$cap_fix_head" >/dev/null || fail "snint fixture delta start"
printf '3\n' > "$git_dir/cr-review-rounds/snint.round"
snap_dead snint; snap_age snint 7300
sn_out="$(rr_abort snint "$cap_fix_head")"; sn_rc=$?
assert_eq "$sn_rc" "0" "10578 restore-interrupted: the next abort finishes the restore ($sn_out)"
assert_eq "$(rr_file snint round)" "3" "10578 restore-interrupted: .round holds its before bytes"
assert_eq "$(rr_file snint delta)" "absent" "10578 restore-interrupted: .delta holds its before bytes"
assert_eq "$(rr_file snint head)" "$cap_r3_head" "10578 restore-interrupted: .head holds its before bytes"
assert_eq "$(snap_has snint)" "absent" "10578 restore-interrupted: the snapshot is deleted last"

sn_branch sndrop
rr_start sndrop "$sn_h2" >/dev/null || fail "sndrop fixture start"
CR_LEDGER="$git_dir/cr-critic-scores.jsonl" bash "$fx/scripts/cr/ledger-append.sh" avail --branch sndrop --head "$sn_h2" --model stub --status ok >/dev/null || fail "sndrop avail row"
snap_dead sndrop; snap_age sndrop 7300
sn_h3="$(sn_next sndrop)"
sn_out="$(rr_start sndrop "$sn_h3")"; sn_rc=$?
assert_eq "$sn_out" "3 increment $sn_h2" "10578 snapshot-dropped-after-row: the reviewed round stays counted"
assert_eq "$(snap_field sndrop head)" "$sn_h3" "10578 snapshot-dropped-after-row: the old snapshot is gone, the new round has its own"

sn_branch snsettle
rr_start snsettle "$sn_h2" >/dev/null || fail "snsettle fixture start"
sn_out="$(cd "$repo" && bash "$RR" settle --branch snsettle --head "$sn_h2" 2>&1)"; sn_rc=$?
assert_eq "$sn_rc" "0" "10578 settle: settle exits 0 ($sn_out)"
assert_eq "$(snap_has snsettle)" "absent" "10578 settle: the snapshot naming the head is deleted"
assert_eq "$(rr_file snsettle round)" "2" "10578 settle: the round stays counted"
sn_h3="$(sn_next snsettle)"
sn_out="$(rr_start snsettle "$sn_h3")"; sn_rc=$?
assert_eq "$sn_out" "3 increment $sn_h1" "10578 settle: a start at a new head is admitted at once"

if [ "$(id -u)" -eq 0 ]; then
    echo "SKIP 10578 failed-start-leaves-no-snapshot: root writes a mode-444 ledger"
else
    three_rounds snfail clean
    git -C "$repo" push -q -u origin snfail
    cired_rows "$RED"
    fix_commit snfail
    chmod 444 "$git_dir/cr-critic-scores.jsonl" || fail "snfail chmod 444"
    sn_out="$(rr_start snfail "$cap_fix_head")"; sn_rc=$?
    chmod 644 "$git_dir/cr-critic-scores.jsonl" || fail "snfail chmod 644"
    assert_eq "$sn_rc" "5" "10578 failed-start-leaves-no-snapshot: the start fails at the CI-red record ($sn_out)"
    assert_eq "$(snap_has snfail)" "absent" "10578 failed-start-leaves-no-snapshot: no snapshot is left"
    sn_y2="$(sn_next snfail)"
    sn_out="$(rr_start snfail "$sn_y2")"; sn_rc=$?
    assert_eq "$sn_rc" "0" "10578 failed-start-leaves-no-snapshot: a start at another head is not held ($sn_out)"
    cired_rows 'completed\tsuccess\tlint\n'
fi

inc_shared() {
    is_back="$(git -C "$repo" branch --show-current)"
    git -C "$repo" checkout -q main
    is_i=1; : > "$repo/$1"
    while [ "$is_i" -le "$2" ]; do printf 's%s\n' "$is_i" >> "$repo/$1"; is_i=$((is_i + 1)); done
    git -C "$repo" add "$1"; git -C "$repo" commit -q -m "main $1"; git -C "$repo" push -q origin main
    git -C "$repo" checkout -q "$is_back"
}
inc_three() {
    git -C "$repo" checkout -q -b "$1" main
    sed "${3:-s/^s2$/S2/}" "$repo/$2" > "$tmp/inc.tmp" && mv "$tmp/inc.tmp" "$repo/$2"
    printf '%s\n' "$1" > "$repo/$1.txt"
    git -C "$repo" add "$2" "$1.txt"; git -C "$repo" commit -q -m "$1"
    for is_n in 1 2; do
        cap_r3_head="$(git -C "$repo" rev-parse "$1")"
        start_round "$cap_r3_head" clean "$1" >/dev/null || fail "$1 fixture round $is_n"
        git -C "$repo" commit -q --allow-empty -m "$1 round $is_n"
    done
    cap_r3_head="$(git -C "$repo" rev-parse "$1")"
    start_round "$cap_r3_head" clean "$1" >/dev/null || fail "$1 fixture round 3"
    git -C "$repo" push -q -u origin "$1"
}
on_main() {
    om_back="$(git -C "$repo" branch --show-current)"
    git -C "$repo" checkout -q main
    "$@"
    git -C "$repo" commit -q -am "main: $*" || fail "on_main commit"
    git -C "$repo" push -q origin main
    git -C "$repo" checkout -q "$om_back"
}
sed_file() { sed "$2" "$repo/$1" > "$tmp/sed.tmp" && mv "$tmp/sed.tmp" "$repo/$1"; }
panel_calls() { wc -l < "$PANEL_CALLS" | tr -d ' '; }

sn_branch mcar
start_round "$sn_h2" clean mcar >/dev/null || fail "mcar round 2"
main_commit mcar-main.txt "newer main"
git -C "$repo" merge -q --no-edit main
mc_h="$(git -C "$repo" rev-parse mcar)"
mc_calls="$(panel_calls)"
mc_out="$(start_round "$mc_h" clean mcar)"; mc_rc=$?
assert_eq "$mc_rc" "0" "10578 merge-carried: a clean merge of main runs ($mc_out)"
assert_has "$mc_out" "pr-check: round 2 carried on mcar" "10578 merge-carried: the head is carried"
assert_eq "$(rr_file mcar round)" "2" "10578 merge-carried: .round is unchanged"
assert_eq "$(rr_file mcar free)" "absent" "10578 merge-carried: .free is unchanged"
assert_eq "$(panel_calls)" "$mc_calls" "10578 merge-carried: no panel runs"

for mcc in next own rename pick; do
    inc_shared "mcc-$mcc.txt" 10
    inc_three "mcc$mcc" "mcc-$mcc.txt"
    case "$mcc" in
        next) on_main sed_file "mcc-$mcc.txt" 's/^s4$/S4/' ;;
        own) on_main sed_file "mcc-$mcc.txt" 's/^s2$/S2/' ;;
        rename) on_main git -C "$repo" mv "mcc-$mcc.txt" "mcc-$mcc-renamed.txt" ;;
        pick)
            main_commit "mcc-pick-fix.txt" "a fix main lands"
            git -C "$repo" cherry-pick "$(git -C "$repo" rev-parse main)" >/dev/null 2>&1 || fail "mccpick cherry-pick" ;;
    esac
    git -C "$repo" merge -q --no-edit main || fail "mcc$mcc merge"
    mcc_calls="$(panel_calls)"
    mcc_out="$(start_round "$(git -C "$repo" rev-parse "mcc$mcc")" clean "mcc$mcc")"; mcc_rc=$?
    assert_eq "$mcc_rc" "0" "10578 merge-carried-cases ($mcc): admitted ($mcc_out)"
    assert_has "$mcc_out" "carried on mcc$mcc" "10578 merge-carried-cases ($mcc): carried"
    assert_eq "$(rr_file "mcc$mcc" delta)" "absent" "10578 merge-carried-cases ($mcc): the delta slot is not spent"
    assert_eq "$(rr_file "mcc$mcc" round)" "3" "10578 merge-carried-cases ($mcc): .round stays 3"
    assert_eq "$(panel_calls)" "$mcc_calls" "10578 merge-carried-cases ($mcc): no panel runs"
done

inc_shared mko.txt 10
inc_three mko mko.txt
on_main git -C "$repo" rm -q mko.txt
git -C "$repo" merge -q --no-edit main >/dev/null 2>&1
{ git -C "$repo" add mko.txt && git -C "$repo" commit -q --no-edit; } || fail "mko keep ours"
mko_out="$(start_round "$(git -C "$repo" rev-parse mko)" clean mko)"; mko_rc=$?
assert_eq "$mko_rc" "0" "10578 merge-carried-keep-ours: admitted ($mko_out)"
assert_has "$mko_out" "carried on mko" "10578 merge-carried-keep-ours: a modify/delete kept whole is carried"
assert_eq "$(rr_file mko delta)" "absent" "10578 merge-carried-keep-ours: the delta slot is not spent"

inc_shared kneg.txt 10
inc_three kneg kneg.txt
on_main sed_file kneg.txt 's/^s2$/M2/'
git -C "$repo" merge -q --no-edit main >/dev/null 2>&1
kn_t="$(git -C "$repo" -c merge.conflictStyle=merge merge-tree --write-tree --name-only --no-messages "$cap_r3_head" "$(git -C "$repo" rev-parse main)" | sed -n '1p')"
{ git -C "$repo" read-tree -u --reset "$kn_t" && git -C "$repo" commit -q --no-edit; } || fail "kneg commit T"
kn_out="$(start_round "$(git -C "$repo" rev-parse kneg)" clean kneg)"; kn_rc=$?
assert_eq "$kn_rc" "8" "10578 k1-negative: a head committing T with markers is refused past the cap ($kn_out)"
inc_shared knb.txt 10
git -C "$repo" checkout -q -b knb main
sed_file knb.txt 's/^s2$/S2/'; git -C "$repo" commit -q -am knb
knb_h1="$(git -C "$repo" rev-parse knb)"
start_round "$knb_h1" clean knb >/dev/null || fail "knb round 1"
on_main sed_file knb.txt 's/^s2$/M2/'
git -C "$repo" merge -q --no-edit main >/dev/null 2>&1
knb_t="$(git -C "$repo" -c merge.conflictStyle=merge merge-tree --write-tree --name-only --no-messages "$knb_h1" "$(git -C "$repo" rev-parse main)" | sed -n '1p')"
{ git -C "$repo" read-tree -u --reset "$knb_t" && git -C "$repo" commit -q --no-edit; } || fail "knb commit T"
knb_out="$(start_round "$(git -C "$repo" rev-parse knb)" clean knb)"
assert_has "$knb_out" "pr-check: round 2 of 3 on knb" "10578 k1-negative: below the cap it is a counted round 2"
assert_lacks "$knb_out" "increment from" "10578 k1-negative: below the cap it reviews the whole PR"

mr_setup() {
    inc_shared "$1.shared" 10
    inc_three "$1" "$1.shared"
    printf '%s %s fix\n' "$cap_r3_head" "$cap_r3_head" > "$git_dir/cr-review-rounds/$1.delta"
    on_main sed_file "$1.shared" 's/^s2$/M2/'
    git -C "$repo" merge -q --no-edit main >/dev/null 2>&1
    git -C "$repo" show "$cap_r3_head:$1.shared" | sed 's/^S2$/S2M2/' > "$repo/$1.shared"
    { git -C "$repo" add "$1.shared" && git -C "$repo" commit -q --no-edit; } || fail "$1 resolve"
    mr_h="$(git -C "$repo" rev-parse "$1")"
}
mr_setup mres
mr_out="$(start_round "$mr_h" clean mres)"; mr_rc=$?
assert_eq "$mr_rc" "0" "10578 merge-resolution-postcap: a resolved conflict past the cap is admitted ($mr_out)"
assert_has "$mr_out" "pr-check: delta round 3 on mres" "10578 merge-resolution-postcap: it runs as a round past the cap"
assert_eq "$(rr_file mres free)" "$cap_r3_head $mr_h merge-resolution" "10578 merge-resolution-postcap: one .free line names R, H and the class"
assert_eq "$(rr_file mres round)" "3" "10578 merge-resolution-postcap: .round stays 3"
assert_eq "$(rr_file mres scope)" "$mr_h merge-resolution 1" "10578 merge-resolution-postcap: .scope names the free round past the cap"

mr_setup mrout
sed_file mrout.shared 's/^s8$/X8/'; git -C "$repo" commit -q -am "mrout outside the span"
mro_out="$(start_round "$(git -C "$repo" rev-parse mrout)" clean mrout)"; mro_rc=$?
assert_eq "$mro_rc" "8" "10578 merge-resolution-outside-span: a line outside the spans is work, refused ($mro_out)"
assert_eq "$(rr_file mrout free)" "absent" "10578 merge-resolution-outside-span: no free round"

inc_shared mrown.shared 10
inc_three mrown mrown.shared
printf '%s %s fix\n' "$cap_r3_head" "$cap_r3_head" > "$git_dir/cr-review-rounds/mrown.delta"
sed_file mrown.shared 's/^S2$/S2b/'; git -C "$repo" commit -q -am "mrown own edit"
on_main sed_file mrown.shared 's/^s2$/M2/'
git -C "$repo" merge -q --no-edit main >/dev/null 2>&1
git -C "$repo" show "HEAD:mrown.shared" | sed 's/^S2b$/S2bM2/' > "$repo/mrown.shared"
{ git -C "$repo" add mrown.shared && git -C "$repo" commit -q --no-edit; } || fail "mrown resolve"
mrw_out="$(start_round "$(git -C "$repo" rev-parse mrown)" clean mrown)"; mrw_rc=$?
assert_eq "$mrw_rc" "8" "10578 merge-resolution-own-commit: an own commit in range makes it work, refused ($mrw_out)"

mr_setup mrceil
printf '%s %s tests\n' "$cap_r3_head" "$cap_r3_head" "$cap_r3_head" "$cap_r3_head" "$cap_r3_head" "$cap_r3_head" \
    "$cap_r3_head" "$cap_r3_head" "$cap_r3_head" "$cap_r3_head" > "$git_dir/cr-review-rounds/mrceil.free"
fc_out="$(start_round "$mr_h" clean mrceil)"; fc_rc=$?
assert_eq "$fc_rc" "8" "10578 free-ceiling: a sixth free increment is work, refused past the cap ($fc_out)"
assert_eq "$(wc -l < "$git_dir/cr-review-rounds/mrceil.free" | tr -d ' ')" "5" "10578 free-ceiling: .free keeps five lines"

mr_setup mrab
ab_scope_before="$(rr_file mrab scope)"
git -C "$repo" config merge.conflictStyle diff3
csp_out1="$(start_round "$mr_h" pin-abort mrab)"; csp_rc1=$?
git -C "$repo" config --unset merge.conflictStyle
csp_out2="$(start_round "$mr_h" pin-abort mrab)"; csp_rc2=$?
assert_eq "$csp_rc1" "7" "10578 abort-free-round: the free round's panel aborts at 7 ($csp_out1)"
assert_has "$csp_out1" "the aborted round was given back" "10578 abort-free-round: panel-first-pass gives the round back"
assert_eq "$(rr_file mrab free)" "absent" "10578 abort-free-round: .free returns to its before bytes"
assert_eq "$(rr_file mrab scope)" "$ab_scope_before" "10578 abort-free-round: .scope returns to its before bytes"
assert_eq "$csp_rc2" "7" "10578 conflict-style-pinned: the second run aborts at 7 too"
csp_l1="$(printf '%s\n' "$csp_out1" | sed -n 's/^pr-check: delta round [0-9]* on mrab (from \([0-9a-f]*\))$/\1/p')"
csp_l2="$(printf '%s\n' "$csp_out2" | sed -n 's/^pr-check: delta round [0-9]* on mrab (from \([0-9a-f]*\))$/\1/p')"
assert_eq "${csp_l1:-none}" "${csp_l2:-other}" "10578 conflict-style-pinned: diff3 in the repo gives the same L"

three_rounds mtt clean
git -C "$repo" push -q -u origin mtt
main_commit mtt-main.txt "mtt main"
git -C "$repo" merge -q --no-edit main
printf 'echo t\n' > "$repo/test-mtt.sh"; git -C "$repo" add test-mtt.sh; git -C "$repo" commit -q -m "mtt test"
mtt_h="$(git -C "$repo" rev-parse mtt)"
mtt_out="$(start_round "$mtt_h" clean mtt)"; mtt_rc=$?
assert_eq "$mtt_rc" "0" "10578 merge-then-tests: a tests-only increment after a merge is admitted ($mtt_out)"
assert_eq "$(rr_file mtt free)" "$cap_r3_head $mtt_h tests" "10578 merge-then-tests: it is a free tests round"
assert_eq "$(rr_file mtt delta)" "absent" "10578 merge-then-tests: the delta slot is not spent"

three_rounds fsb clean
fsb_i=0; : > "$repo/test-fsb.sh"; while [ "$fsb_i" -lt 90 ]; do echo "echo $fsb_i" >> "$repo/test-fsb.sh"; fsb_i=$((fsb_i + 1)); done
git -C "$repo" add test-fsb.sh; git -C "$repo" commit -q -m "fsb 90 lines"
fsb_out="$(start_round "$(git -C "$repo" rev-parse fsb)" clean fsb)"; fsb_rc=$?
assert_eq "$fsb_rc" "8" "10578 free-size-bound: a 90-line tests increment is work, refused ($fsb_out)"
three_rounds fsbb clean
mkdir -p "$repo/tests"; printf 'a\000b' > "$repo/tests/fsbb.bin"; git -C "$repo" add tests/fsbb.bin; git -C "$repo" commit -q -m "fsbb binary"
fsbb_out="$(start_round "$(git -C "$repo" rev-parse fsbb)" clean fsbb)"; fsbb_rc=$?
assert_eq "$fsbb_rc" "8" "10578 free-size-bound: a binary tests change is work, refused ($fsbb_out)"

three_rounds iem suggestion
git -C "$repo" push -q -u origin iem
main_commit iem-main.txt "main-only-line"
git -C "$repo" merge -q --no-edit main
fix_commit iem
iem_out="$(cd "$repo" && PANEL_DIFF_LAST="$tmp/iem-diff" bash "$SCRIPT" --head "$cap_fix_head" --branch iem 2>&1)"; iem_rc=$?
assert_eq "$iem_rc" "0" "10578 increment-excludes-main: the fix round runs ($iem_out)"
assert_has "$(cat "$tmp/iem-diff")" "+fix" "10578 increment-excludes-main: the panel sees the fix"
assert_lacks "$(cat "$tmp/iem-diff")" "main-only-line" "10578 increment-excludes-main: the panel sees no line only main changed"
assert_has "$(rr_file iem delta)" "$cap_r3_head $cap_fix_head fix" "10578 increment-excludes-main: .delta records R, never L"

sn_branch iam
main_commit iam-main.txt "iam main line"
git -C "$repo" merge -q --no-edit main
iam_h="$(git -C "$repo" rev-parse iam)"
iam_out="$(cd "$repo" && PANEL_DIFF_LAST="$tmp/iam-diff" bash "$SCRIPT" --head "$iam_h" --branch iam 2>&1)"
iam_l="$(printf '%s\n' "$iam_out" | sed -n 's/^pr-check: round 2 of 3 on iam (increment from \([0-9a-f]*\))$/\1/p')"
assert_eq "$([ -n "$iam_l" ] && [ "$iam_l" != "$sn_h1" ] && echo synthetic)" "synthetic" "10578 increment-after-merge-below-cap: round 2 prints an increment from a left side that wraps the merge ($iam_out)"
assert_eq "$(cat "$tmp/iam-diff")" "$(git -C "$repo" diff "${iam_l:-$sn_h1}" "$iam_h")" "10578 increment-after-merge-below-cap: the panel input is git diff L H"
assert_lacks "$(cat "$tmp/iam-diff")" "iam main line" "10578 increment-after-merge-below-cap: main's line is not reviewed"
assert_eq "$(rr_file iam scope)" "$iam_h work 0" "10578 increment-after-merge-below-cap: .scope names a work round below the cap"

inc_shared crd.shared 30
inc_three crd crd.shared 's/^s/S/'
cired_rows "$RED"
on_main sed_file crd.shared 's/^s/S/'
git -C "$repo" merge -q --no-edit main
printf 'fix\n' >> "$repo/crd.txt"; git -C "$repo" commit -q -am "crd fix"
crd_out="$(start_round "$(git -C "$repo" rev-parse crd)" clean crd)"; crd_rc=$?
assert_eq "$crd_rc" "0" "10578 ci-red-reads-descriptor: the CI-red unlock reads the increment's size ($crd_out)"
assert_has "$(rr_file crd delta)" "postcap-ci-red" "10578 ci-red-reads-descriptor: the round is the CI-red unlock"
cired_rows 'completed\tsuccess\tlint\n'

rr_full() { (cd "$repo" && bash "$RR" start --branch "$1" --head "$2" --base-sha "$(git -C "$repo" rev-parse origin/main)" --full 2>&1); }
sn_branch fnc
start_round "$sn_h2" clean fnc >/dev/null || fail "fnc round 2"
main_commit fnc-main.txt "fnc main"
git -C "$repo" merge -q --no-edit main
fnc_out="$(rr_full fnc "$(git -C "$repo" rev-parse fnc)")"
assert_eq "$fnc_out" "3" "10578 full-not-classified: --full after a clean merge is a counted full round"
assert_eq "$(rr_file fnc round)" "3" "10578 full-not-classified: --full adds one to .round"
sn_branch fnt
printf 'echo t\n' > "$repo/test-fnt.sh"; git -C "$repo" add test-fnt.sh; git -C "$repo" commit -q -m "fnt test"
fnt_out="$(rr_full fnt "$(git -C "$repo" rev-parse fnt)")"
assert_eq "$fnt_out" "2" "10578 full-not-classified: --full after a tests-only commit is a counted full round"
assert_eq "$(rr_file fnt scope)" "$(git -C "$repo" rev-parse fnt) full 0" "10578 full-not-classified: .scope names a full round"

sn_branch ecb
start_round "$sn_h2" clean ecb >/dev/null || fail "ecb round 2"
git -C "$repo" commit -q --allow-empty -m "ecb empty"
ecb_out="$(start_round "$(git -C "$repo" rev-parse ecb)" clean ecb)"
assert_has "$ecb_out" "pr-check: round 3 of 3 on ecb" "10578 empty-commit: below the cap an empty commit is a counted round"
assert_lacks "$ecb_out" "increment from" "10578 empty-commit: below the cap it reviews the whole PR"
three_rounds ecp clean
git -C "$repo" commit -q --allow-empty -m "ecp empty"
ecp_out="$(start_round "$(git -C "$repo" rev-parse ecp)" clean ecp)"; ecp_rc=$?
assert_eq "$ecp_rc" "8" "10578 empty-commit: past the cap an empty commit is refused"
assert_has "$ecp_out" "changes nothing" "10578 empty-commit: the refusal says it changes nothing"

three_rounds rni clean
git -C "$repo" reset -q --hard main
printf 'rebased\n' > "$repo/rni.txt"; git -C "$repo" add rni.txt; git -C "$repo" commit -q -m "rni rebased"
rni_out="$(start_round "$(git -C "$repo" rev-parse rni)" clean rni)"; rni_rc=$?
assert_eq "$rni_rc" "8" "10578 rebase-not-increment: a head not descending from R is refused past the cap"
assert_has "$rni_out" "does not descend" "10578 rebase-not-increment: the refusal names the descent"

three_rounds vbf clean
git -C "$repo" push -q -u origin vbf
vbf_first="$cap_r3_head"
fix_commit vbf
vbf_second="$cap_fix_head"
printf 'class: option-parsing\n\nfirst vbf finding\n' > "$jev/judge-evidence.md"
judge vbf-1 NO-GO "$vbf_first"
vbf_out="$(start_round "$vbf_second" clean vbf)"; vbf_rc=$?
assert_eq "$vbf_rc" "0" "10578 veto-blocks-free: the first judge-bought round runs ($vbf_out)"
printf 'class: option-parsing\n\nsecond vbf finding\n' > "$jev/judge-evidence.md"
judge vbf-2 NO-GO "$vbf_second"
printf 'echo t\n' > "$repo/test-vbf.sh"; git -C "$repo" add test-vbf.sh; git -C "$repo" commit -q -m "vbf test"
vbf_out="$(start_round "$(git -C "$repo" rev-parse vbf)" clean vbf)"; vbf_rc=$?
assert_eq "$vbf_rc" "8" "10578 veto-blocks-free: a free tests head under a repeated class is refused"
assert_has "$vbf_out" "repeated NO-GO class option-parsing" "10578 veto-blocks-free: the refusal names the repeated class"
assert_eq "$(rr_file vbf free)" "absent" "10578 veto-blocks-free: no free round is recorded"
git -C "$repo" reset -q --hard "$vbf_second"
main_commit vbf-main.txt "vbf main"
git -C "$repo" merge -q --no-edit main
vbf_out="$(start_round "$(git -C "$repo" rev-parse vbf)" clean vbf)"; vbf_rc=$?
assert_eq "$vbf_rc" "8" "10578 veto-blocks-free: a carried head under a repeated class is refused"
assert_has "$vbf_out" "repeated NO-GO class option-parsing" "10578 veto-blocks-free: the carried refusal names the repeated class"
printf 'class: option-parsing\n\nthe fix does not hold\n' > "$jev/judge-evidence.md"

three_rounds dpf clean
git -C "$repo" push -q -u origin dpf
printf 'echo t\n' > "$repo/test-dpf.sh"; git -C "$repo" add test-dpf.sh; git -C "$repo" commit -q -m "dpf test"
dpf_h="$(git -C "$repo" rev-parse dpf)"
start_round "$dpf_h" important dpf >/dev/null || fail "dpf free round"
assert_eq "$(rr_file dpf scope)" "$dpf_h tests 1" "10578 defer-postcap-free: .scope names a free round past the cap"
dpf_rc=0
dpf_out="$(cd "$repo" && bash "$RR" defer --branch dpf --head "$dpf_h" --defer-to "${_TK}9000" 2>&1)" || dpf_rc=$?
assert_eq "$dpf_rc" "4" "10578 defer-postcap-free: an unclassified Important asks for its class ($dpf_out)"
assert_has "$dpf_out" "in the delta round need an explicit fu_class amend" "10578 defer-postcap-free: the delta round's blocking set applies at .round 3"
assert_lacks "$dpf_out" "an early close needs" "10578 defer-postcap-free: no early-close trust check"

attr_conflict() { inc_shared "$1.shared" 10; inc_three "$1" "$1.shared"; on_main sed_file "$1.shared" 's/^s2$/M2/'; }
attr_merged() {
    am_before="$(git -C "$repo" rev-parse HEAD)"
    git -C "$repo" merge -q --no-edit main >/dev/null 2>&1 || fail "$1 merge failed"
    [ "$(git -C "$repo" rev-parse HEAD)" != "$am_before" ] || fail "$1 merge made no new head"
}
attr_conflict atb
printf '*.shared merge=binary\n' > "$repo/.gitattributes"
git -C "$repo" merge -q --no-edit main >/dev/null 2>&1
{ git -C "$repo" add atb.shared && git -C "$repo" commit -q --no-edit; } || fail "atb merge"
atb_calls="$(panel_calls)"
atb_out="$(start_round "$(git -C "$repo" rev-parse atb)" clean atb)"; atb_rc=$?
rm -f "$repo/.gitattributes"
assert_lacks "$atb_out" "carried on atb" "10578 attr-merge-binary: an untracked .gitattributes merge=binary never makes a conflicting merge carried ($atb_out)"
assert_eq "$atb_rc" "0" "10578 attr-merge-binary: the kept side is reviewed as a merge-resolution round"
assert_eq "$(( $(panel_calls) - atb_calls ))" "1" "10578 attr-merge-binary: the panel runs on it"
attr_conflict atu
mkdir -p "$git_dir/info"; printf '*.shared merge=union\n' > "$git_dir/info/attributes"
attr_merged atu
atu_out="$(start_round "$(git -C "$repo" rev-parse atu)" clean atu)"; atu_rc=$?
rm -f "$git_dir/info/attributes"
assert_lacks "$atu_out" "carried on atu" "10578 attr-info-union: info/attributes merge=union never makes a merge carried ($atu_out)"
assert_eq "$atu_rc" "8" "10578 attr-info-union: with info/attributes set no free merge class applies, so it is refused past the cap"
attr_conflict atm
printf '*.shared conflict-marker-size=9\n' > "$tmp/atm-attributes"; git -C "$repo" config core.attributesFile "$tmp/atm-attributes"
git -C "$repo" merge -q --no-edit main >/dev/null 2>&1
{ git -C "$repo" add atm.shared && git -C "$repo" commit -q --no-edit; } || fail "atm merge"
atm_calls="$(panel_calls)"
atm_out="$(start_round "$(git -C "$repo" rev-parse atm)" clean atm)"; atm_rc=$?
git -C "$repo" config --unset core.attributesFile
assert_lacks "$atm_out" "carried on atm" "10578 attr-marker-size: nine-character markers from core.attributesFile never make a merge carried ($atm_out)"
assert_eq "$atm_rc" "0" "10578 attr-marker-size: the committed markers are reviewed as a merge-resolution round"
assert_eq "$(( $(panel_calls) - atm_calls ))" "1" "10578 attr-marker-size: the panel runs on it"

attr_conflict atx
mkdir -p "$git_dir/info"; printf '*.shared merge=union\n' > "$git_dir/info/attributes"
attr_merged atx
printf 'echo t\n' > "$repo/test-atx.sh"; git -C "$repo" add test-atx.sh; git -C "$repo" commit -q -m "atx test"
atx_calls="$(panel_calls)"
atx_out="$(start_round "$(git -C "$repo" rev-parse atx)" clean atx)"; atx_rc=$?
rm -f "$git_dir/info/attributes"
assert_eq "$atx_rc" "8" "10578 attr-info-tests: a union-resolved merge plus a test edit is never a free tests round past the cap ($atx_out)"
assert_eq "$(rr_file atx free)" "absent" "10578 attr-info-tests: no free round is recorded"
assert_eq "$(panel_calls)" "$atx_calls" "10578 attr-info-tests: no panel runs on an increment base it cannot trust"

attr_conflict atd
git -C "$repo" config merge.default union
attr_merged atd
atd_calls="$(panel_calls)"
atd_out="$(start_round "$(git -C "$repo" rev-parse atd)" clean atd)"; atd_rc=$?
git -C "$repo" config --unset merge.default
assert_lacks "$atd_out" "carried on atd" "10578 attr-merge-default: merge.default=union never makes a conflicting merge carried ($atd_out)"
assert_eq "$atd_rc" "0" "10578 attr-merge-default: the union-resolved merge is reviewed as a merge-resolution round"
assert_eq "$(( $(panel_calls) - atd_calls ))" "1" "10578 attr-merge-default: the panel runs on it"

attr_conflict atr
git -C "$repo" config merge.default union
attr_merged atr
git -C "$repo" config --unset merge.default
git -C "$repo" config merge.text.driver 'git merge-file --union %A %O %B'
atr_calls="$(panel_calls)"
atr_out="$(start_round "$(git -C "$repo" rev-parse atr)" clean atr)"; atr_rc=$?
git -C "$repo" config --unset merge.text.driver
assert_lacks "$atr_out" "carried on atr" "10578 attr-merge-driver: a merge.text.driver that resolves every conflict never makes a merge carried ($atr_out)"
assert_eq "$atr_rc" "8" "10578 attr-merge-driver: with a merge driver configured no increment base exists, so it is refused past the cap"
assert_eq "$(panel_calls)" "$atr_calls" "10578 attr-merge-driver: no panel runs on an increment base it cannot trust"

attr_conflict atg
git -C "$repo" config merge.default union
attr_merged atg
git -C "$repo" config --unset merge.default
git -C "$repo" config merge.text.driver 'git merge-file --union %A %O %B'
atg_calls="$(panel_calls)"
atg_out="$(export GIT_CONFIG=/dev/null; start_round "$(git -C "$repo" rev-parse atg)" clean atg)"; atg_rc=$?
git -C "$repo" config --unset merge.text.driver
assert_lacks "$atg_out" "carried on atg" "10578 attr-git-config-env: GIT_CONFIG=/dev/null never hides a configured merge driver ($atg_out)"
assert_eq "$atg_rc" "8" "10578 attr-git-config-env: the driver is still seen, so it is refused past the cap"
assert_eq "$(panel_calls)" "$atg_calls" "10578 attr-git-config-env: no panel runs on an increment base it cannot trust"

sn_branch atw
start_round "$sn_h2" clean atw >/dev/null || fail "atw round 2"
main_commit atw-main.txt "newer main"
mkdir -p "$git_dir/info"; printf '*.shared merge=union\n' > "$git_dir/info/attributes"
attr_merged atw
printf 'echo t\n' > "$repo/test-atw.sh"; git -C "$repo" add test-atw.sh; git -C "$repo" commit -q -m "atw test"
atw_h="$(git -C "$repo" rev-parse atw)"
atw_calls="$(panel_calls)"
atw_out="$(start_round "$atw_h" clean atw)"; atw_rc=$?
atw_cmf=0; (cd "$repo" && bash "$RR" clean-merge-forward "$(git rev-parse main)" "$sn_h2" "$(git rev-parse HEAD~1)") >/dev/null 2>&1 || atw_cmf=$?
rm -f "$git_dir/info/attributes"
assert_eq "$atw_rc" "0" "10578 attr-info-below-cap: below the cap the round runs ($atw_out)"
assert_has "$atw_out" "pr-check: round 3 of 3 on atw" "10578 attr-info-below-cap: it is a counted full round"
assert_lacks "$atw_out" "increment from" "10578 attr-info-below-cap: it reviews the whole PR, with no increment base"
assert_eq "$(( $(panel_calls) - atw_calls ))" "1" "10578 attr-info-below-cap: the panel runs once"
assert_eq "$atw_cmf" "1" "10578 attr-info-carry: clean-merge-forward refuses a clean merge while info/attributes is set"
atw_cmf=0; (cd "$repo" && bash "$RR" clean-merge-forward "$(git rev-parse main)" "$sn_h2" "$(git rev-parse HEAD~1)") >/dev/null 2>&1 || atw_cmf=$?
assert_eq "$atw_cmf" "0" "10578 attr-info-carry: the same merge is carried once info/attributes is empty"

s3_seed() { printf '%s %s postcap-fixed\n' "$cap_r3_head" "$cap_r3_head" > "$git_dir/cr-review-rounds/$1.delta"; }
s3_f20() { for s3_i in $(seq 1 20); do printf 'fixline %s\n' "$s3_i"; done >> "$repo/f.txt"; git -C "$repo" commit -q -am "s3 fix f.txt $1"; git -C "$repo" rev-parse "$1"; }

three_rounds pcf suggestion
s3_seed pcf
s3_h="$(s3_f20 pcf)"
s3_out="$(start_round "$s3_h" clean pcf)"; s3_rc=$?
assert_eq "$s3_rc" "0" "10578 postcap-fix-free: a 20-line fix in a file an open finding cites is admitted with the delta slot used ($s3_out)"
assert_has "$s3_out" "pr-check: delta round 3 on pcf (from $cap_r3_head)" "10578 postcap-fix-free: it runs as a round past the cap"
assert_eq "$(rr_file pcf free)" "$cap_r3_head $s3_h fix" "10578 postcap-fix-free: one .free line names R, H and the class fix"
assert_eq "$(rr_file pcf round)" "3" "10578 postcap-fix-free: .round stays 3"

three_rounds pcc clean
s3_seed pcc
printf '# a note\n# another note\n' >> "$repo/pcc.txt"; git -C "$repo" commit -q -am "pcc comment"
s3_h="$(git -C "$repo" rev-parse pcc)"
s3_out="$(start_round "$s3_h" clean pcc)"; s3_rc=$?
assert_eq "$s3_rc" "0" "10578 postcap-comments-free: a comment-only head past the cap is admitted ($s3_out)"
assert_eq "$(rr_file pcc free)" "$cap_r3_head $s3_h comments" "10578 postcap-comments-free: .free records the class comments"
main_commit pcc-main.txt "main moves"
git -C "$repo" merge -q --no-edit main
printf '# after the merge\n' >> "$repo/pcc.txt"; git -C "$repo" commit -q -am "pcc comment after merge"
s3_h2="$(git -C "$repo" rev-parse pcc)"
s3_out="$(start_round "$s3_h2" clean pcc)"; s3_rc=$?
assert_eq "$s3_rc" "0" "10578 postcap-comments-free: a merge of main then a comment-only commit is admitted too ($s3_out)"
assert_eq "$(rr_file pcc free | tail -n 1)" "$s3_h $s3_h2 comments" "10578 postcap-comments-free: the second .free line is a comments round"

main_commit heredoc.sh "$(printf 'cat <<EOF\nbody\nEOF')"
three_rounds pch clean
s3_seed pch
awk 'NR == 2 { print "# injected" } { print }' "$repo/heredoc.sh" > "$tmp/heredoc.tmp" && mv "$tmp/heredoc.tmp" "$repo/heredoc.sh"
git -C "$repo" commit -q -am "pch heredoc line"
s3_h="$(git -C "$repo" rev-parse pch)"
s3_calls="$(panel_calls)"
s3_out="$(start_round "$s3_h" critical pch)"; s3_rc=$?
assert_eq "$s3_rc" "0" "10578 comments-heredoc-bounded: a # line inside a heredoc body is a comments round ($s3_out)"
assert_eq "$(rr_file pch free)" "$cap_r3_head $s3_h comments" "10578 comments-heredoc-bounded: it is recorded as comments"
assert_eq "$(rr_file pch scope)" "$s3_h comments 1" "10578 comments-heredoc-bounded: .scope marks it past the cap, so defer blocks on Critical or escape-class"
assert_eq "$(( $(panel_calls) - s3_calls ))" "1" "10578 comments-heredoc-bounded: the panel runs on the increment"

three_rounds ftf suggestion
mkdir -p "$repo/tests"
printf 'echo t\n' > "$repo/tests/s3-ftf.sh"
git -C "$repo" add tests/s3-ftf.sh; git -C "$repo" commit -q -m "ftf free tests round"
s3_e="$(git -C "$repo" rev-parse ftf)"
s3_out="$(start_round "$s3_e" clean ftf)"; s3_rc=$?
assert_eq "$s3_rc" "0" "10578 fix-through-free: the free round between a finding and its fix runs ($s3_out)"
s3_f="$(s3_f20 ftf)"
s3_out="$(start_round "$s3_f" clean ftf)"; s3_rc=$?
assert_eq "$s3_rc" "0" "10578 fix-through-free: the fix after the free round is admitted ($s3_out)"
assert_eq "$(rr_file ftf free | tail -n 1)" "$s3_e $s3_f fix" "10578 fix-through-free: it is a fix round from the free round's head"
assert_eq "$(rr_file ftf delta)" "absent" "10578 fix-through-free: the delta slot is untouched"

postcap_setup pft clean
postcap_amend pft "$postcap_d_head" stub-2 fixed
mkdir -p "$repo/tests"
printf 'echo t\n' > "$repo/tests/s3-pft.sh"; git -C "$repo" add tests/s3-pft.sh; git -C "$repo" commit -q -m "pft free tests round"
s3_e="$(git -C "$repo" rev-parse pft)"
s3_out="$(start_round "$s3_e" clean pft)"; s3_rc=$?
assert_eq "$s3_rc" "0" "10578 postcap-fixed-through-free: the free round after the delta round runs ($s3_out)"
postcap_fix pft
s3_out="$(postcap_start pft)"; s3_rc=$?
assert_eq "$s3_rc" "0" "10578 postcap-fixed-through-free: a fix after the free round is admitted as postcap-fixed ($s3_out)"
assert_has "$(rr_file pft delta)" " postcap-fixed" "10578 postcap-fixed-through-free: .delta records the postcap-fixed trigger"

three_rounds fup suggestion
s3_seed fup
printf 'one more\n' > "$repo/fup-extra.txt"; git -C "$repo" add fup-extra.txt
s3_h="$(s3_f20 fup)"
s3_out="$(start_round "$s3_h" clean fup)"; s3_rc=$?
assert_eq "$s3_rc" "8" "10578 fix-uncited-path: the same fix plus one line in an uncited file is work, refused ($s3_out)"
assert_eq "$(rr_file fup free)" "absent" "10578 fix-uncited-path: no free round recorded"

three_rounds fdo suggestion
postcap_amend fdo "$cap_r3_head" stub-1 disproved
s3_seed fdo
s3_h="$(s3_f20 fdo)"
s3_out="$(start_round "$s3_h" clean fdo)"; s3_rc=$?
assert_eq "$s3_rc" "8" "10578 fix-disproved-only: a file cited only by a disproved finding makes no fix ($s3_out)"

three_rounds whc suggestion
printf 'w1\n' >> "$repo/whc.txt"; git -C "$repo" commit -q -am "whc work 1"
s3_h="$(git -C "$repo" rev-parse whc)"
s3_out="$(start_round "$s3_h" clean whc)"; s3_rc=$?
assert_eq "$s3_rc" "0" "10578 work-hits-cap: the first work increment past the cap is admitted by the delta round ($s3_out)"
printf 'w2\n' >> "$repo/whc.txt"; git -C "$repo" commit -q -am "whc work 2"
s3_h="$(git -C "$repo" rev-parse whc)"
s3_out="$(start_round "$s3_h" clean whc)"; s3_rc=$?
assert_eq "$s3_rc" "8" "10578 work-hits-cap: the next work increment is refused ($s3_out)"
assert_has "$s3_out" "split the PR or narrow the change" "10578 refusal-names-rethink: the refusal names the rethink"
assert_has "$s3_out" "neither answers a round-3 finding nor only merges" "10578 refusal-names-rethink: today's text stays as the tail"
assert_has "$s3_out" "or a grant. $s3_h neither answers" "10578 refusal-names-rethink: the rethink comes first and today's text follows it"

sn_branch h8
git -C "$repo" checkout -q -B h8 main
printf 'redone\n' > "$repo/h8b.txt"; git -C "$repo" add h8b.txt; git -C "$repo" commit -q -m "h8 force-pushed"
s3_h="$(git -C "$repo" rev-parse h8)"
s3_out="$(start_round "$s3_h" clean h8)"; s3_rc=$?
assert_eq "$s3_rc" "0" "10578 h8-full-round-scope: a head that does not descend from R runs ($s3_out)"
assert_has "$s3_out" "pr-check: round 2 of 3 on h8" "10578 h8-full-round-scope: it is a counted round 2"
assert_lacks "$s3_out" "increment from" "10578 h8-full-round-scope: it is a full round, not an increment"
assert_eq "$(rr_file h8 scope)" "$s3_h full 0" "10578 h8-full-round-scope: .scope says full, so the tagger and pre_ok still treat it as round 2"

fi

if [ "$fails" -gt 0 ]; then
    printf 'FAIL test-pr-check-rounds (%s failures)\n' "$fails" >&2
    exit 1
fi
printf 'PASS test-pr-check-rounds\n'
