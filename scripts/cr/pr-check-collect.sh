#!/usr/bin/env bash
# scripts/cr/pr-check-collect.sh - /pr-check collect half: step 0, panel first pass, impacted suites and thread snapshot as one packet; helpers run only from the HIMMEL_REPO anchor's himmel_dir.
# Usage: bash "$HIMMEL_REPO/scripts/cr/pr-check-collect.sh" [--prepublish [--auto-finish-clean]] [--pr <N>]. Prepublish overlaps the impacted-suite listing with the panel, runs no gh pr list without --pr, and --auto-finish-clean finishes a zero-finding round in the same pass. Exit 2 invalid arguments, anchor or context missing or git status unreadable, 5 dirty, 6 head not pushed, 7 HEAD moved, 10 docs-audit lane; a helper's own refusal (3, 4, 8, ...) is relayed. Otherwise the exit is the panel's nonzero status, else the impacted listing's; open review threads (threads_rc) are normal here, are printed for /pr-check to answer, and do not change the exit (pr-check-finish.sh gates them), but they skip --auto-finish-clean. With --auto-finish-clean the exit is pr-check-finish.sh's own (including 20 and 21), or the panel/impacted status when the finish is skipped.
# git-env-ok: trust-path calls inherit the caller's GIT_*; the context helper scrubs it and this script only reads the same repository
set -uo pipefail

die() { echo "pr-collect: $2" >&2; exit "$1"; }
# shellcheck source=scripts/cr/suite-list-dir.sh
. "$(dirname "${BASH_SOURCE[0]}")/suite-list-dir.sh" || die 2 "cannot load suite-list-dir.sh"

prepublish=0 auto_finish=0 pr_given=0 pr_arg=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --prepublish) prepublish=1; shift ;;
        --auto-finish-clean) auto_finish=1; shift ;;
        --pr) pr_arg="${2:-}"; pr_given=1; shift 2 || die 2 "--pr needs a value" ;;
        *) die 2 "expected only [--prepublish] [--auto-finish-clean] [--pr <N>]" ;;
    esac
done
if [ "$pr_given" = 1 ]; then
    case "$pr_arg" in ""|*[!0-9]*) die 2 "--pr needs a plain PR number" ;; esac
fi
[ "$auto_finish" = 0 ] || [ "$prepublish" = 1 ] || die 2 "--auto-finish-clean needs --prepublish"

himmel_repo=$(printenv HIMMEL_REPO | grep .) || die 2 "HIMMEL_REPO is unset or empty; refusing to take a helper from the branch under review"
[ -f "$himmel_repo/scripts/cr/pr-check-context.sh" ] || die 2 "no anchored scripts/cr/pr-check-context.sh under HIMMEL_REPO"

errf=$(mktemp -t pr-check-collect.XXXXXX) || die 2 "cannot create a scratch file"
panf="$errf.panel" impf="$errf.impacted" imp_pid="" pan_pid=""
# shellcheck disable=SC2329
kill_tree() {
    local c
    for c in $(pgrep -P "$1"); do kill_tree "$c"; done
    kill "$1" 2>/dev/null
}
# shellcheck disable=SC2329
reap() {
    local p
    for p in "$pan_pid" "$imp_pid"; do
        [ -z "$p" ] || { kill_tree "$p"; wait "$p" 2>/dev/null; }
    done
    rm -f "$errf" "$panf" "$impf" "$impf.err" "$errf.verdicts" "$errf.suites" "$errf.pass" "$errf.rows" "$errf.rec"
}
trap 'reap' EXIT
trap 'exit 130' INT TERM HUP

ctx_rc=0
ctx=$(bash "$himmel_repo/scripts/cr/pr-check-context.sh" 2> "$errf") || ctx_rc=$?
if [ "$ctx_rc" -ne 0 ]; then
    cat "$errf" >&2
    printf '%s\n' "$ctx"
    exit "$ctx_rc"
fi

ctx_get() {
    printf '%s\n' "$ctx" | sed -n "s/^pr-check-context: $1=//p" | head -n 1
}
branch=$(ctx_get branch)
head=$(ctx_get head)
base=$(ctx_get base)
himmel_dir=$(ctx_get himmel_dir)
marker=$(ctx_get marker)
lane=$(ctx_get lane)
no_marker_review=$(ctx_get no_marker_review)
for need in branch head base himmel_dir; do
    eval "val=\${$need}"
    [ -n "$val" ] || die 2 "context printed no $need= line"
done
case "$himmel_dir" in /*) ;; *) die 2 "himmel_dir is not an absolute path: $himmel_dir" ;; esac
cr="$himmel_dir/scripts/cr"
[ -d "$cr" ] || die 2 "no scripts/cr under himmel_dir=$himmel_dir"

live_head=$(git rev-parse HEAD) || die 2 "not a git work tree"
[ "$live_head" = "$head" ] || die 7 "HEAD $live_head is not the context head $head"
porcelain=$(git status --porcelain) || die 2 "git status failed; cannot show the worktree is clean"
[ -z "$porcelain" ] || die 5 "worktree is dirty; commit or discard before the review"
if [ "$prepublish" = 0 ]; then
    remote_head=$(git ls-remote origin "refs/heads/$branch" | cut -f1 | head -n 1)
    [ "$remote_head" = "$head" ] || die 6 "head $head is not pushed to origin/$branch (origin has '${remote_head:-nothing}'); push first"
fi

if [ -n "$pr_arg" ]; then
    pr_info=$(gh pr view "$pr_arg" --json headRefName,state,isCrossRepository --jq '[.headRefName, .state, (.isCrossRepository | tostring)] | join("\t")' 2> "$errf") || die 2 "cannot read PR $pr_arg; refusing a thread gate tied to an unverified PR"
    IFS=$'\t' read -r pr_head pr_state pr_cross <<< "$pr_info"
    [ "$pr_head" = "$branch" ] || die 2 "PR $pr_arg belongs to '$pr_head', not '$branch'"
    [ "$pr_state" = "OPEN" ] || die 2 "PR $pr_arg is $pr_state, not OPEN; refusing its thread gate"
    [ "$pr_cross" = "false" ] || die 2 "PR $pr_arg is a cross-repository (fork) PR; refusing its thread gate"
fi

if [ "$prepublish" = 1 ] && [ ! -e "$marker" ]; then
    lane=full
elif [ ! -e "$marker" ] && [ "$no_marker_review" != "yes" ]; then
    echo "pr-collect: no pending CR for $branch (HEAD=$head) - nothing to do"
    exit 0
fi
[ "$lane" != "docs-audit" ] || die 10 "docs-audit lane: run the runbook's step 2.5, not the full-matrix collect"

list_cr=$(suite_list_dir "$himmel_repo" "$himmel_dir" "origin/$base" "$head")
overlap="${PR_CHECK_OVERLAP:-$prepublish}"
if [ "$overlap" = 1 ]; then
    bash "$list_cr/impacted-suites.sh" "origin/$base..$head" > "$impf" 2> "$impf.err" &
    imp_pid=$!
fi

pan_rc=0
echo "--- panel (live) ---"
{
    { bash "$cr/panel-first-pass.sh" --branch "$branch" 2>&1 1>&3 | tee "$errf" >&2; exit "${PIPESTATUS[0]}"; } 3>&1 | tee "$panf"
    exit "${PIPESTATUS[0]}"
} &
pan_pid=$!
wait "$pan_pid" || pan_rc=$?
pan_pid=""
panel=$(cat "$panf")
panel_err=$(cat "$errf")

imp_rc=0
if [ -n "$imp_pid" ]; then
    wait "$imp_pid" || imp_rc=$?
    imp_pid=""
    impacted_out=$(cat "$impf")
else
    impacted_out=$(bash "$list_cr/impacted-suites.sh" "origin/$base..$head" 2> "$impf.err") || imp_rc=$?
fi
imp_err=$(cat "$impf.err")
if [ -n "$impacted_out" ] && [ -n "$imp_err" ]; then
    impacted="$impacted_out"$'\n'"$imp_err"
else
    impacted="$impacted_out$imp_err"
fi

threads_rc=0
threads="no PR thread data"
pr_rc=0
pr_num=""
if [ -n "$pr_arg" ]; then
    pr_num="$pr_arg"
    pr_state="open"
    threads=$(bash "$himmel_dir/scripts/check-ci.sh" "$pr_arg" --threads-only 2>&1) || threads_rc=$?
elif [ "$prepublish" = 1 ]; then
    pr_state="prepublish"
else
    pr_num=$(gh pr list --state open --head "$branch" --json number --jq '.[0].number' 2> "$errf") || pr_rc=$?
    if [ "$pr_rc" -ne 0 ]; then
        threads_rc=2
        pr_state="lookup-failed"
    elif [ -z "$pr_num" ]; then
        pr_state="none"
    else
        pr_state="open"
        threads=$(bash "$himmel_dir/scripts/check-ci.sh" --threads-only 2>&1) || threads_rc=$?
    fi
fi

diffstat=$(git diff --shortstat "origin/$base...$head")

echo "pr-collect: branch=$branch"
echo "pr-collect: head=$head"
echo "pr-collect: base=$base"
echo "pr-collect: himmel_dir=$himmel_dir"
echo "pr-collect: lane=${lane:-full}"
echo "pr-collect: diffstat=${diffstat:-empty}"
echo "pr-collect: panel_rc=$pan_rc"
echo "pr-collect: impacted_rc=$imp_rc"
echo "pr-collect: pr=${pr_num:-none} state=$pr_state"
echo "pr-collect: threads_rc=$threads_rc"
echo "--- panel (stdout) ---"
echo "(printed above, under --- panel (live) ---)"
echo "--- panel (stderr) ---"
printf '%s\n' "$panel_err"
echo "--- impacted suites ---"
printf '%s\n' "$impacted"
echo "--- threads ---"
printf '%s\n' "$threads"

first_rc="$pan_rc"
[ "$first_rc" -ne 0 ] || first_rc="$imp_rc"

if [ "$auto_finish" = 1 ]; then
    skip=""
    [ "$pan_rc" -eq 0 ] || skip="panel_rc=$pan_rc"
    [ "$imp_rc" -eq 0 ] || skip="${skip:+$skip }impacted_rc=$imp_rc"
    [ "$threads_rc" -eq 0 ] || skip="${skip:+$skip }threads_rc=$threads_rc"
    for h in "Critical Issues" "Important Issues" "Suggestions"; do
        grep -q "^## $h (0 found)\$" <<<"$panel" || skip="${skip:+$skip }open-findings"
    done
    ! grep -Eq '^## (REVIEW NOT PERFORMED|Note:|Already Dispositioned|Dropped Citations)' <<<"$panel" || skip="${skip:+$skip }panel-not-clean"
    ! grep -qx '## CodeRabbit (advice)' <<<"$panel" || skip="${skip:+$skip }coderabbit-advice"
    if [ -n "$skip" ]; then
        echo "pr-collect: auto_finish=skipped ($skip)"
        exit "$first_rc"
    fi
    printf '@aggregate\n' > "$errf.verdicts"
    : > "$errf.pass"
    rec="$(git rev-parse --git-common-dir)/fast-local/$head.tsv"
    if [ -f "$rec" ] && cp "$rec" "$errf.rec" && rec_mb=$(git merge-base "origin/$base" "$head") && list_id=$(bash "$list_cr/impacted-suites.sh" --lister-id); then
        awk -F '\t' '$1 ~ /(^|\/)test-[^\/]+\.sh$/' "$errf.rec" > "$errf.rows"
        names=$(cut -f1 "$errf.rows" | LC_ALL=C sort -u | git hash-object --stdin)
        want=$(printf 'head\t%s\nlister\t%s\nmb\t%s\nschema\t2\nstatus\tcomplete\nsuites_blob\t%s' "$head" "$list_id" "$rec_mb" "$names")
        got=$(awk -F '\t' '$1 ~ /^(head|lister|mb|schema|status|suites_blob)$/ {if ($0=="status\tpartial") $0="status\tcomplete"; print}' "$errf.rec" | LC_ALL=C sort)
        [ "$got" != "$want" ] || awk -F '\t' 'NF==6 && $2=="pass" {print $1}' "$errf.rows" > "$errf.pass"
    fi
    printf '%s\n' "$impacted_out" | grep -E '^[A-Za-z0-9._/+-]+$' \
        | awk 'FILENAME==ARGV[1] {ok[$0]; next} {print "SUITE " $0 " = " (($0 in ok) ? "PASS" : "CI")}' "$errf.pass" - > "$errf.suites"
    fin_args=(--prepublish --head "$head" --verdicts "$errf.verdicts" --suites "$errf.suites")
    [ -z "$pr_arg" ] || fin_args+=(--pr "$pr_arg")
    fin_rc=0
    bash "$himmel_repo/scripts/cr/pr-check-finish.sh" "${fin_args[@]}" || fin_rc=$?
    echo "pr-collect: auto_finish_rc=$fin_rc"
    exit "$fin_rc"
fi

exit "$first_rc"
