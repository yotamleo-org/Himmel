#!/usr/bin/env bash
# scripts/cr/pr-check-finish.sh - /pr-check finish half: verdict files in, then verdict writer, orphan check, impacted-suite record, thread gate and the clear-review-marker chokepoint; helpers run only from the HIMMEL_REPO anchor's himmel_dir.
# Usage: bash "$HIMMEL_REPO/scripts/cr/pr-check-finish.sh" [--prepublish] [--pr <N>] --head <40-hex> --verdicts <file> --suites <file> [--ledger-ops <file>] [--defer | --defer-to <TICKET>]. Exit 0 cleared, 2 usage, anchor or git status unreadable, 5 dirty, 6 not pushed, 7 head moved, 20 input refused, 21 blockers hold the marker; the chokepoint's own refusal is relayed, and a --defer or --defer-to close exits with review-round.sh defer's own code (4 for an open Critical or Important).
# git-env-ok: trust-path calls inherit the caller's GIT_*; the context helper scrubs it and this script only reads the same repository
set -uo pipefail

die() { echo "pr-finish: $2" >&2; exit "$1"; }
# shellcheck source=scripts/cr/suite-list-dir.sh
. "$(dirname "${BASH_SOURCE[0]}")/suite-list-dir.sh" || die 2 "cannot load suite-list-dir.sh"

prepublish=0 pr_given=0 pr_arg="" head_arg="" verdicts="" suites="" ops="" defer_to="" defer=0
while [ $# -gt 0 ]; do
    case "$1" in
        --prepublish) prepublish=1; shift ;;
        --pr) pr_arg="${2:-}"; pr_given=1; shift 2 || die 2 "--pr needs a value" ;;
        --head) head_arg="${2:-}"; shift 2 || die 2 "--head needs a value" ;;
        --verdicts) verdicts="${2:-}"; shift 2 || die 2 "--verdicts needs a value" ;;
        --suites) suites="${2:-}"; shift 2 || die 2 "--suites needs a value" ;;
        --ledger-ops) ops="${2:-}"; shift 2 || die 2 "--ledger-ops needs a value" ;;
        --defer-to) defer_to="${2:-}"; shift 2 || die 2 "--defer-to needs a value" ;;
        --defer) defer=1; shift ;;
        *) die 2 "unknown argument: $1" ;;
    esac
done
if [ "$pr_given" = 1 ]; then
    case "$pr_arg" in
        ""|*[!0-9]*) die 2 "--pr needs a plain PR number" ;;
    esac
fi
case "$head_arg" in
    *[!0-9a-f]*|"") die 2 "--head <40-hex sha> is required" ;;
esac
[ ${#head_arg} -eq 40 ] || die 2 "--head must be the full 40-hex sha"
[ -n "$verdicts" ] || die 2 "--verdicts <file> is required"
[ -n "$suites" ] || die 2 "--suites <file> is required"
{ [ "$defer" -eq 0 ] || [ -z "$defer_to" ]; } || die 2 "--defer and --defer-to are exclusive"
for f in "$verdicts" "$ops"; do
    [ -z "$f" ] && continue
    { [ -f "$f" ] && [ ! -L "$f" ] && [ -s "$f" ]; } || die 2 "input is missing, empty or a symlink: $f"
done
{ [ -f "$suites" ] && [ ! -L "$suites" ]; } || die 2 "suites input is missing or a symlink: $suites"

himmel_repo=$(printenv HIMMEL_REPO | grep .) || die 2 "HIMMEL_REPO is unset or empty; refusing to take a helper from the branch under review"
[ -f "$himmel_repo/scripts/cr/pr-check-context.sh" ] || die 2 "no anchored scripts/cr/pr-check-context.sh under HIMMEL_REPO"

errf=$(mktemp -t pr-check-finish.XXXXXX) || die 2 "cannot create a scratch file"
trap 'rm -f "$errf"' EXIT

ctx_rc=0
ctx=$(bash "$himmel_repo/scripts/cr/pr-check-context.sh" 2> "$errf") || ctx_rc=$?
if [ "$ctx_rc" -ne 0 ]; then
    cat "$errf" >&2
    exit "$ctx_rc"
fi
ctx_get() {
    printf '%s\n' "$ctx" | sed -n "s/^pr-check-context: $1=//p" | head -n 1
}
branch=$(ctx_get branch)
head=$(ctx_get head)
base=$(ctx_get base)
himmel_dir=$(ctx_get himmel_dir)
for need in branch head base himmel_dir; do
    eval "val=\${$need}"
    [ -n "$val" ] || die 2 "context printed no $need= line"
done
case "$himmel_dir" in /*) ;; *) die 2 "himmel_dir is not an absolute path: $himmel_dir" ;; esac
cr="$himmel_dir/scripts/cr"
[ -d "$cr" ] || die 2 "no scripts/cr under himmel_dir=$himmel_dir"

[ "$head" = "$head_arg" ] || die 7 "--head $head_arg is not the live head $head: re-run the collect on the new head"
porcelain=$(git status --porcelain) || die 2 "git status failed; cannot show the worktree is clean"
[ -z "$porcelain" ] || die 5 "worktree is dirty; the verdicts judge the committed head"
if [ -n "$pr_arg" ]; then
    pr_info=$(gh pr view "$pr_arg" --json headRefName,state,isCrossRepository --jq '[.headRefName, .state, (.isCrossRepository | tostring)] | join("\t")' 2> "$errf") || die 20 "cannot read PR $pr_arg; refusing a thread gate tied to an unverified PR"
    IFS=$'\t' read -r pr_head pr_state pr_cross <<< "$pr_info"
    [ "$pr_head" = "$branch" ] || die 20 "PR $pr_arg belongs to '$pr_head', not '$branch'; refusing its thread gate"
    [ "$pr_state" = "OPEN" ] || die 20 "PR $pr_arg is $pr_state, not OPEN; refusing its thread gate"
    [ "$pr_cross" = "false" ] || die 20 "PR $pr_arg is a cross-repository (fork) PR; refusing its thread gate"
fi
if [ "$prepublish" = 0 ]; then
    remote_head=$(git ls-remote origin "refs/heads/$branch" | cut -f1 | head -n 1)
    [ "$remote_head" = "$head" ] || die 6 "head $head is not pushed to origin/$branch"
fi

bash "$cr/write-verdicts.sh" batch --branch "$branch" --from-file "$verdicts" --check || die 20 "verdicts refused by write-verdicts.sh --check"
bash "$cr/write-verdicts.sh" batch --branch "$branch" --from-file "$verdicts" || die 20 "verdicts refused by write-verdicts.sh"

if [ -n "$ops" ]; then
    bash "$cr/ledger-append.sh" batch --ops-file "$ops" || die 20 "ledger ops refused by ledger-append.sh"
fi

blockers=0

orphan_line=$(bash "$cr/orphan-check.sh" --branch "$branch") || blockers=$((blockers + 1))
echo "$orphan_line"
orphans=$(printf '%s\n' "$orphan_line" | sed -n 's/^orphan-check: \([0-9][0-9]*\) .*/\1/p')
if [ -z "$orphans" ]; then
    orphans=1
    echo "pr-finish: orphan-check printed no count; treated as blocking" >&2
fi
[ "$orphans" -eq 0 ] || blockers=$((blockers + 1))
common=$(git rev-parse --git-common-dir)
agg_file="$common/cr-aggregate-verdicts/$branch"
blocking_verdicts=0
if [ -s "$agg_file" ]; then
    blocking_verdicts=$(grep -E '^VERDICT \[' "$agg_file" | grep -Evc '= (disproved|deferred)( |$)')
fi
echo "pr-finish: blocking_verdicts=$blocking_verdicts orphans=$orphans"
[ "$blocking_verdicts" -eq 0 ] || blockers=$((blockers + 1))

imp_rc=0
list_cr=$(suite_list_dir "$himmel_repo" "$himmel_dir" "origin/$base" "$head")
bash "$list_cr/impacted-suites.sh" --check "origin/$base..$head" --from-file "$suites" --record --branch "$branch" --head "$head" || imp_rc=$?
echo "pr-finish: impacted_rc=$imp_rc"
if [ "$imp_rc" -ne 0 ]; then
    blockers=$((blockers + 1))
    echo "pr-finish: the suite list came from $list_cr/impacted-suites.sh; when it calls a fast-local record missing, stale or invalid, run: bash $(printf '%q --fast-local %q' "$list_cr/impacted-suites.sh" "origin/$base..$head")" >&2
fi

threads_rc=2
pr_rc=0 pr_num=""
if [ -n "$pr_arg" ]; then
    threads_rc=0
    bash "$himmel_dir/scripts/check-ci.sh" "$pr_arg" --threads-only || threads_rc=$?
else
    pr_num=$(gh pr list --state open --head "$branch" --json number --jq '.[0].number' 2> "$errf") || pr_rc=$?
    if [ "$pr_rc" -ne 0 ]; then
        echo "pr-finish: gh pr list failed - thread state UNKNOWN, treated as BLOCKING" >&2
    elif [ -z "$pr_num" ]; then
        echo "pr-finish: no PR yet - thread gate NOT RUN; this run says nothing about review threads"
        threads_rc=0
    else
        threads_rc=0
        ci_args=(--threads-only)
        [ "$prepublish" = 0 ] || ci_args=("$pr_num" --threads-only)
        bash "$himmel_dir/scripts/check-ci.sh" "${ci_args[@]}" || threads_rc=$?
    fi
fi
echo "pr-finish: threads_rc=$threads_rc"
[ "$threads_rc" -eq 0 ] || blockers=$((blockers + 1))

if [ "$blockers" -ne 0 ]; then
    echo "pr-finish: $blockers blocker group(s) remain; marker stays held" >&2
    exit 21
fi

if [ -n "$defer_to" ]; then
    rm -f "$errf"
    exec bash "$cr/review-round.sh" defer --head "$head" --branch "$branch" --defer-to "$defer_to"
fi
if [ "$defer" -eq 1 ]; then
    rm -f "$errf"
    exec bash "$cr/review-round.sh" defer --head "$head" --branch "$branch"
fi
clear_rc=0
if [ "$prepublish" = 1 ]; then
    bash "$cr/clear-review-marker.sh" --pre-push --tip "$head" "$branch" || clear_rc=$?
else
    bash "$cr/clear-review-marker.sh" "$branch" || clear_rc=$?
fi
[ "$clear_rc" -eq 0 ] || exit "$clear_rc"
promote_rc=0
bash "$cr/review-round.sh" promote --branch "$branch" --head "$head" || promote_rc=$?
echo "pr-finish: promote_rc=$promote_rc"
exit "$promote_rc"
