#!/usr/bin/env bash
# full-run-green.sh <commit>: ends with 0 only when the newest full test run of main at that commit is finished and green.
# release.yml asks this before it builds anything. Needs GITHUB_REPOSITORY and a signed-in gh.
set -uo pipefail

sha="${1:-}"
repo="${GITHUB_REPOSITORY:?the repository, as owner/name}"
next="see 'A release asks once more' in docs/internals/enforcement.md (gh workflow run ci.yml --ref main starts a full run of the newest commit)"
[[ "$sha" =~ ^[0-9a-f]{40}$ ]] || { echo "full-run-green: not a full commit id: '$sha'" >&2; exit 2; }

if ! answer="$(gh api "repos/$repo/actions/workflows/ci.yml/runs?head_sha=$sha&branch=main&event=workflow_dispatch&per_page=100" \
    | jq -er --arg sha "$sha" '.workflow_runs
        | map(select(.head_sha == $sha and .head_branch == "main" and .event == "workflow_dispatch"))
        | sort_by(.created_at, .run_number) | last
        | if . == null then "none"
          elif .status == "completed" and .conclusion == "success" then "green \(.html_url)"
          else "is \(.status)/\(.conclusion), see \(.html_url)" end')"; then
    echo "full-run-green: GitHub's answer on the test runs of $sha cannot be read, so nothing is published: $next" >&2
    exit 1
fi
case "$answer" in
    "green "*) echo "full-run-green: green at $sha: ${answer#* }" ;;
    none) echo "full-run-green: main has no full test run at $sha, so nothing is published: $next" >&2; exit 1 ;;
    *) echo "full-run-green: the newest full test run at $sha $answer, so nothing is published: $next" >&2; exit 1 ;;
esac
