#!/usr/bin/env bash
# scripts/cr/pr-check-collect.sh - /pr-check collect half: step 0, panel first pass, impacted suites and thread snapshot as one packet; helpers run only from the HIMMEL_REPO anchor's himmel_dir.
# Usage: bash "$HIMMEL_REPO/scripts/cr/pr-check-collect.sh" [--prepublish]. Exit 2 invalid arguments, anchor or context missing or git status unreadable, 5 dirty, 6 head not pushed, 7 HEAD moved, 10 docs-audit lane; a helper's own refusal (3, 4, 8, ...) is relayed.
# git-env-ok: trust-path calls inherit the caller's GIT_*; the context helper scrubs it and this script only reads the same repository
set -uo pipefail

die() { echo "pr-collect: $2" >&2; exit "$1"; }

prepublish=0
if [ "${1:-}" = --prepublish ]; then prepublish=1; shift; fi
[ "$#" = 0 ] || die 2 "expected only [--prepublish]"

himmel_repo=$(printenv HIMMEL_REPO | grep .) || die 2 "HIMMEL_REPO is unset or empty; refusing to take a helper from the branch under review"
[ -f "$himmel_repo/scripts/cr/pr-check-context.sh" ] || die 2 "no anchored scripts/cr/pr-check-context.sh under HIMMEL_REPO"

errf=$(mktemp -t pr-check-collect.XXXXXX) || die 2 "cannot create a scratch file"
trap 'rm -f "$errf"' EXIT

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

if [ "$prepublish" = 1 ] && [ ! -e "$marker" ]; then
    lane=full
elif [ ! -e "$marker" ] && [ "$no_marker_review" != "yes" ]; then
    echo "pr-collect: no pending CR for $branch (HEAD=$head) - nothing to do"
    exit 0
fi
[ "$lane" != "docs-audit" ] || die 10 "docs-audit lane: run the runbook's step 2.5, not the full-matrix collect"

pan_rc=0
panel=$(bash "$cr/panel-first-pass.sh" --branch "$branch" 2> "$errf") || pan_rc=$?
panel_err=$(cat "$errf")

imp_rc=0
impacted=$(bash "$cr/impacted-suites.sh" "origin/$base..$head" 2>&1) || imp_rc=$?

threads_rc=0
threads="no PR thread data"
pr_rc=0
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
printf '%s\n' "$panel"
echo "--- panel (stderr) ---"
printf '%s\n' "$panel_err"
echo "--- impacted suites ---"
printf '%s\n' "$impacted"
echo "--- threads ---"
printf '%s\n' "$threads"

exit "$pan_rc"
