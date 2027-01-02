#!/usr/bin/env bash
# scripts/ci/report-started-checks.sh - GitHub's merge rule does not count a check that was started by workflow_dispatch. So such a run writes the result of each job it waited for as a commit status with the name of that check, on the commit it ran on.
# Usage: report-started-checks.sh, in a workflow, with RESULTS (the needs of the job as JSON), GITHUB_REPOSITORY, GITHUB_SHA, GITHUB_RUN_ID and GH_TOKEN. Only "success" is written as a success. Exit 0 when every result is written, 1 when not. Platform guard: POSIX bash 3.2+, jq, gh.
set -uo pipefail

results=$(jq -er 'to_entries | if length > 0 then .[] | .key + " " + .value.result else error("no results") end' <<< "${RESULTS:-}") || { echo "started checks: no results to write" >&2; exit 1; }
[ -n "$results" ] || { echo "started checks: no results to write" >&2; exit 1; }
missing=0
while read -r name result; do
    state=failure
    if [ "$result" = success ]; then state=success; fi
    if gh api "repos/$GITHUB_REPOSITORY/statuses/$GITHUB_SHA" -f "context=$name" -f "state=$state" -f "description=started by the robot: $result" \
        -f "target_url=https://github.com/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID" < /dev/null > /dev/null; then
        echo "$name: $state"
    else
        echo "started checks: GitHub did not take the result of $name" >&2
        missing=1
    fi
done <<< "$results"
exit "$missing"
