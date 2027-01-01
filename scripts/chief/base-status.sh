#!/usr/bin/env bash
# scripts/chief/base-status.sh — base verification.
#
# Chief ruling 66: arm a worker on a fence only when every merged PR that
# touched it already carries its after-report SUMMARY comment. This lists the
# merged PRs on the repo's default branch that touched a given fence and are
# NOT clean: PENDING (no after-report SUMMARY comment yet) or RED (a SUMMARY
# comment with a nonzero FAIL count). A clean PR is not printed — this is a
# "what's blocking the arm" list, not a full status dump.
#
# The after-report this looks for is the LITERAL block
# scripts/ci/run-shell-tests.sh posts: a comment
# containing '== Summary ==', a 'PASS:' line, a 'head: <sha>' line
# matching the PR's CURRENT headRefOid exactly (a report from an earlier
# revision does not certify the head that actually merged), AND a
# 'scope: <scan-root>' line that IS this fence or an ancestor of it (a
# scoped run's clean PASS must not be read as
# certifying an unrelated or narrower fence; checked per touched fence,
# since a report can cover one of a PR's touched
# fences but not another). A TRUNCATED report (budget-expired run), a
# CHANGED-SINCE report (conditionally filtered suites), or one whose FAIL
# count cannot be parsed is never read as clean
# either. NOT author-bound (see the
# comment at the summary match below): this repo's multi-session,
# multi-machine architecture means the poster and the checker need not share
# a gh identity, so author-binding would silently and permanently reject
# legitimate reports; residual risk (another repo collaborator forging the
# exact markers + head) is accepted on this PRIVATE, access-controlled repo.
# Prose that merely TALKS about test results (a hand-written "80/80 pass"
# note, a CodeRabbit review) does not count — PENDING means "the
# machine-posted after-report isn't here yet", not "nobody mentioned tests"
#
# Usage: base-status.sh <fence-path> [<fence-path> ...]
#   fence-path   a repo-relative dir (matches itself and everything under it)
#                or file path, e.g. scripts/hooks or scripts/ci/run-shell-tests.sh
#
# Output (stdout), one line per non-clean PR, greppable:
#   PENDING PR <n> fence=<path> head=<sha>: no after-report SUMMARY comment
#   RED PR <n> fence=<path> head=<sha> FAIL=<n>
# On a query error (stderr): QUERY-ERROR PR <n>: <detail>
#
# Exit: 0 if every PR was queried successfully (whatever PENDING/RED lines
# resulted — that is data, not a failure); nonzero if any PR hit a
# QUERY-ERROR, the merged-PR list may be truncated (cannot
# certify "every merged PR" was checked), or the repo/default-branch could
# not be resolved (fail-closed, same posture as sweep-cr-threads.sh).
#
# Env: GH_CMD overrides the `gh` binary (test seam, matches
# scripts/chief/sweep-cr-threads.sh). GH_TIMEOUT_SECS bounds each `gh`
# call (default 30s) so an unattended arm can't hang indefinitely on a
# GitHub network stall; skipped when
# `timeout` isn't on PATH rather than failing the call outright.
set -uo pipefail

_gh() {
    if command -v timeout >/dev/null 2>&1; then
        timeout "${GH_TIMEOUT_SECS:-30}" "${GH_CMD:-gh}" "$@"
    else
        "${GH_CMD:-gh}" "$@"
    fi
}

command -v jq >/dev/null 2>&1 || { echo "base-status: jq is required" >&2; exit 1; }

if [ "$#" -eq 0 ]; then
    echo "base-status: usage: base-status.sh <fence-path> [<fence-path> ...]" >&2
    exit 1
fi

_fence_args=""
for _f in "$@"; do
    _f="${_f%/}"
    _f="${_f#./}"
    [ -n "$_f" ] || _f="."
    _fence_args="$_fence_args $_f"
done
# shellcheck disable=SC2086
set -- $_fence_args
unset _fence_args _f

default_branch=$(_gh repo view --json defaultBranchRef --jq '.defaultBranchRef.name // ""' 2>/dev/null) || {
    echo "base-status: 'gh repo view' failed — cannot resolve the default branch, aborting (fail-closed)" >&2
    exit 1
}
[ -n "$default_branch" ] || { echo "base-status: could not determine the repo default branch — aborting" >&2; exit 1; }

LOOKBACK_DAYS="${BASE_STATUS_LOOKBACK_DAYS:-30}"
PR_LIST_LIMIT=200
slice_days=$(python3 -I -c \
    'import datetime,sys; t=datetime.datetime.now(datetime.timezone.utc).date(); print("\n".join((t - datetime.timedelta(days=d)).isoformat() for d in range(int(sys.argv[1]), -1, -1)))' \
    "$LOOKBACK_DAYS" 2>/dev/null)
if [ -z "$slice_days" ]; then
    echo "base-status: could not compute the ${LOOKBACK_DAYS}-day lookback dates (python3 missing?) — falling back to an unscoped merged-PR query, limit $PR_LIST_LIMIT" >&2
    slice_days="-"
fi
slice_limit_hit=0
all_pages=""
for day in $slice_days; do
    if [ "$day" = "-" ]; then
        page=$(_gh pr list --state merged --base "$default_branch" --limit "$PR_LIST_LIMIT" \
            --json number,headRefOid,files 2>&1) || {
            echo "base-status: 'gh pr list' failed — aborting (fail-closed): $page" >&2
            exit 1
        }
    else
        page=$(_gh pr list --state merged --base "$default_branch" --search "merged:$day" \
            --limit "$PR_LIST_LIMIT" --json number,headRefOid,files 2>&1) || {
            echo "base-status: 'gh pr list' failed for merge date $day — aborting (fail-closed): $page" >&2
            exit 1
        }
    fi
    page_count=$(printf '%s' "$page" | jq 'if type == "array" then length else "not-an-array" end' 2>/dev/null)
    case "$page_count" in
        ''|*[!0-9]*)
            echo "base-status: 'gh pr list' returned unparseable or wrong-shaped JSON — aborting (fail-closed)" >&2
            exit 1
            ;;
    esac
    if [ "$page_count" -ge "$PR_LIST_LIMIT" ]; then
        echo "QUERY-ERROR: merged-PR list hit the $PR_LIST_LIMIT-result limit (merge date $day) — older merged PRs on this fence were not checked, cannot certify clean" >&2
        slice_limit_hit=1
    fi
    all_pages="$all_pages$page"
done
prs_json=$(printf '%s' "$all_pages" | jq -cs 'add // [] | unique_by(.number)' 2>/dev/null) || prs_json=""

_touches_fence() {
    printf '%s' "$1" | jq -e --arg f "$2" \
        'any(.[]?; $f == "." or .path == $f or (.path | startswith($f + "/")))' >/dev/null 2>&1
}

_scope_covers_fence() {
    [ "$1" = "$2" ] && return 0
    case "$2" in
        "$1"/*) return 0 ;;
    esac
    return 1
}

had_error=0
count=$(printf '%s' "$prs_json" | jq 'if type == "array" then length else "not-an-array" end' 2>/dev/null)
case "$count" in
    ''|*[!0-9]*)
        echo "base-status: 'gh pr list' returned unparseable or wrong-shaped JSON — aborting (fail-closed)" >&2
        exit 1
        ;;
esac

had_error=$slice_limit_hit

i=0
while [ "$i" -lt "$count" ]; do
    pr=$(printf '%s' "$prs_json" | jq -c ".[$i]")
    num=$(printf '%s' "$pr" | jq -r '.number')
    head=$(printf '%s' "$pr" | jq -r '.headRefOid')
    files=$(printf '%s' "$pr" | jq -c '.files')
    i=$((i + 1))

    matched_fences=""
    for f in "$@"; do
        if _touches_fence "$files" "$f"; then
            matched_fences="$matched_fences$f
"
        fi
    done
    [ -n "$matched_fences" ] || continue

    comments_json=$(_gh pr view "$num" --json comments 2>&1)
    rc=$?
    if [ "$rc" -ne 0 ]; then
        echo "QUERY-ERROR PR $num: could not read comments: $comments_json" >&2
        had_error=1
        continue
    fi

    summary_rc=0
    summary=$(printf '%s' "$comments_json" | jq -r --arg head "$head" \
        '[.comments[]?.body | select(contains("== Summary ==") and test("PASS:") and contains("head: " + $head))] | last // ""' \
        2>/dev/null) || summary_rc=$?
    if [ "$summary_rc" -ne 0 ]; then
        echo "QUERY-ERROR PR $num: comments JSON did not parse" >&2
        had_error=1
        continue
    fi
    if [ -z "$summary" ] || [ "$summary" = "null" ]; then
        printf '%s' "$matched_fences" | while IFS= read -r mf; do
            [ -n "$mf" ] || continue
            echo "PENDING PR $num fence=$mf head=$head: no after-report SUMMARY comment at this head"
        done
        continue
    fi

    case "$summary" in
        *TRUNCATED:*)
            printf '%s' "$matched_fences" | while IFS= read -r mf; do
                [ -n "$mf" ] || continue
                echo "PENDING PR $num fence=$mf head=$head: after-report is TRUNCATED (budget-expired run), not certified clean"
            done
            continue
            ;;
    esac

    case "$summary" in
        *CHANGED-SINCE:*)
            printf '%s' "$matched_fences" | while IFS= read -r mf; do
                [ -n "$mf" ] || continue
                echo "PENDING PR $num fence=$mf head=$head: after-report used --changed-since (conditionally filtered), not certified clean"
            done
            continue
            ;;
    esac

    fail_n=$(printf '%s\n' "$summary" | grep -oE 'FAIL: *[0-9]+' | tail -1 | grep -oE '[0-9]+')
    if [ -z "$fail_n" ]; then
        printf '%s' "$matched_fences" | while IFS= read -r mf; do
            [ -n "$mf" ] || continue
            echo "PENDING PR $num fence=$mf head=$head: after-report carries no parseable FAIL count, not certified clean"
        done
        continue
    fi

    scope=$(printf '%s\n' "$summary" | grep -oE 'scope: [^ ]+' | tail -1 | cut -d' ' -f2)
    printf '%s' "$matched_fences" | while IFS= read -r mf; do
        [ -n "$mf" ] || continue
        if [ -z "$scope" ]; then
            echo "PENDING PR $num fence=$mf head=$head: after-report carries no scope line, cannot certify this fence"
            continue
        fi
        if ! _scope_covers_fence "$scope" "$mf"; then
            echo "PENDING PR $num fence=$mf head=$head: after-report only covers scope=$scope, not this fence"
            continue
        fi
        if [ "$fail_n" -gt 0 ]; then
            echo "RED PR $num fence=$mf head=$head FAIL=$fail_n"
        fi
    done
done

exit "$had_error"
