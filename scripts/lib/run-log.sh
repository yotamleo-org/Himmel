#!/usr/bin/env bash

run_log_read() {
  [ "$#" -ge 2 ] || { echo "run-log: usage: run_log_read RUN_ID JOB_NAME_PREFIX [OWNER/REPO]" >&2; return 2; }
  local id="$1" prefix="$2" repo="${3:-}" api_repo='{owner}/{repo}' jobs job name log rc=0 matched=0
  [ -z "$repo" ] || api_repo="$repo"
  # `gh run view` lists 100 jobs a page, which GitHub answers with a 502 for a large run.
  jobs=$(gh api "repos/$api_repo/actions/runs/$id/jobs?per_page=30" --paginate --jq '.jobs[] | select(.conclusion != "skipped" and (.conclusion != "cancelled" or ((.steps // []) | length) > 0)) | "\(.id)\t\(.name)"') ||
    { echo "run-log: run $id: cannot list its jobs" >&2; return 1; }
  [ -n "$jobs" ] || { echo "run-log: run $id: no job with a log is listed" >&2; return 1; }
  while IFS=$'\t' read -r job name; do
    case "$name" in "$prefix"*) ;; *) continue ;; esac
    matched=1
    if log=$(gh run view --job "$job" --log ${repo:+-R "$repo"} </dev/null) && [ -n "$log" ]; then
      printf '%s\n' "$log" || { echo "run-log: run $id: cannot write the log of job $name ($job)" >&2; rc=1; }
    else
      echo "run-log: run $id: no log for job $name ($job)" >&2
      rc=1
    fi
  done <<<"$jobs"
  [ "$matched" -eq 1 ] || { echo "run-log: run $id: no listed job name starts with '$prefix'" >&2; return 1; }
  return "$rc"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  run_log_read "$@"
fi
