#!/usr/bin/env bash
# Re-trigger ci.yml for an open PR whose current head has no usable run.
# Closing and reopening fires a pull_request `reopened` event, which ci.yml runs on.
# A head that already has a live or finished run is left alone.
#
# Usage: retrigger-ci.sh <pr-number>
# Exit:  0 re-triggered, or the head already has a run; 1 close/reopen failed; 2 cannot evaluate; 64 usage
set -uo pipefail

case "${1:-}" in
    ''|*[!0-9]*) echo "usage: retrigger-ci.sh <pr-number>" >&2; exit 64 ;;
esac
pr=$1

view=$(gh pr view "$pr" --json url,state,headRefOid,headRefName \
    --jq '[.url, .state, .headRefOid, .headRefName] | @tsv' 2>&1) || {
    echo "retrigger-ci: cannot read PR $pr: $view" >&2; exit 2
}
IFS=$'\t' read -r url state head branch <<EOF
$view
EOF
repo=${url#https://github.com/}
repo=${repo%/pull/*}
case "$head" in
    ''|*[!0-9a-f]*) echo "retrigger-ci: incomplete PR $pr snapshot — cannot evaluate" >&2; exit 2 ;;
esac
if [ -z "$repo" ] || [ "$repo" = "$url" ] || [ -z "$branch" ]; then
    echo "retrigger-ci: incomplete PR $pr snapshot — cannot evaluate" >&2; exit 2
fi
if [ "$state" != OPEN ]; then
    echo "retrigger-ci: PR $pr is $state, not OPEN — nothing to re-trigger" >&2; exit 2
fi

row=$(gh api "repos/$repo/actions/runs" -X GET -f branch="$branch" -f event=pull_request -F per_page=100 \
    --jq '[.workflow_runs[] | select(.path == ".github/workflows/ci.yml" and .head_sha == "'"$head"'")] | sort_by(.created_at) | last // empty | [.id, .status, (.conclusion // "")] | @tsv' 2>&1) || {
    echo "retrigger-ci: cannot read the runs for PR $pr: $row" >&2; exit 2
}
if [ -n "$row" ]; then
    IFS=$'\t' read -r rid rstatus rconc <<EOF
$row
EOF
    if [ "$rconc" != cancelled ]; then
        echo "retrigger-ci: head ${head:0:8} of PR $pr already has ci.yml run $rid (${rconc:-$rstatus}) — not re-triggering"
        exit 0
    fi
fi

if ! gh pr close "$pr" >/dev/null; then
    echo "retrigger-ci: could not close PR $pr" >&2; exit 1
fi
if ! gh pr reopen "$pr" >/dev/null; then
    echo "retrigger-ci: PR $pr is now CLOSED and the reopen failed — run: gh pr reopen $pr" >&2; exit 1
fi
echo "retrigger-ci: closed and reopened PR $pr to fire ci.yml on head ${head:0:8}"
