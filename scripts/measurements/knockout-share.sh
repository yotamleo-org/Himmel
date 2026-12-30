#!/usr/bin/env bash
# Share of changes that changed a test and got a verdict from the knockout gate.
# Usage: knockout-share.sh [--days <n>]; exit 1 = a GitHub read failed, 2 = usage.
# standalone-cli: chief — each week, and before the knockout gate may block
set -uo pipefail
usage() { echo 'usage: knockout-share.sh [--days <n>]' >&2; exit 2; }
days=7
case $# in
    0) ;;
    2) [ "$1" = --days ] || usage
       days="$2" ;;
    *) usage ;;
esac
case "$days" in ''|*[!0-9]*) usage ;; esac
since=$(jq -rn --argjson d "$days" 'now - $d * 86400 | strftime("%Y-%m-%d")') || exit 1
die() { echo "knockout-share: GitHub read failed: $1" >&2; exit 1; }

runs=$(gh api --paginate "repos/{owner}/{repo}/actions/workflows/knockout-gate.yml/runs?per_page=100&created=%3E%3D$since" \
    --jq '.workflow_runs[] | select(.status == "completed") | [.id, "\(.head_repository.full_name):\(.head_branch)"] | @tsv') || die runs
newest_per_branch=$(printf '%s\n' "$runs" | awk -F '\t' '!seen[$2]++')
total=0
judged=0
unread=0
last_total=0
last_judged=0
while IFS=$'\t' read -r run _; do
    [ -n "$run" ] || continue
    job=$(gh api "repos/{owner}/{repo}/actions/runs/$run/jobs" --jq '.jobs[0].id // empty') || die "jobs of run $run"
    note=''
    if [ -n "$job" ]; then
        note=$(gh api "repos/{owner}/{repo}/check-runs/$job/annotations" \
            --jq '.[] | select(.title == "knockout verdict") | .message') || die "annotations of run $run"
    fi
    case "$note" in *$'\n'*) note='' ;; esac
    case "$note" in
        *tests=no*|*verdict=not-applicable*) continue ;;
        *tests=yes*) ;;
        *) unread=$((unread + 1)) ;;
    esac
    total=$((total + 1))
    got=0
    case "$note" in *verdict=can-fail*|*verdict=cannot-fail*) got=1 ;; esac
    judged=$((judged + got))
    if [ "$last_total" -lt 50 ]; then
        last_total=$((last_total + 1))
        last_judged=$((last_judged + got))
    fi
done <<EOF
$newest_per_branch
EOF
share='n/a'
[ "$total" -eq 0 ] || share="$((judged * 100 / total))%"
printf 'knockout-share: since %s: %s of %s changes that changed a test got a verdict (%s)\n' "$since" "$judged" "$total" "$share"
printf 'knockout-share: newest %s of them: %s with a verdict\n' "$last_total" "$last_judged"
printf 'knockout-share: %s of them had no record and count as no verdict\n' "$unread"
