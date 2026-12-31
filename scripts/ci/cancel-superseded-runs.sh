#!/usr/bin/env bash
# scripts/ci/cancel-superseded-runs.sh
set -uo pipefail
case "${1:-}" in
-h|--help)
  cat <<'EOF'
cancel-superseded-runs.sh: cancel live PR CI and codeowner-review-gate runs that are not at their PR's current head.
Usage: cancel-superseded-runs.sh [--dry-run] [--branch <b>]
Never cancelled: a run at the current head, a run on a branch with no open PR or an ambiguous one, a completed run.
Every read happens before the first cancel; cancels take effect some seconds later.
Exit: 0 done, 1 a read or a cancel failed (a read failure cancels nothing), 2 usage.
EOF
  exit 0 ;;
esac

WORKFLOWS="pr.yml codeowner-review-gate.yml"
RUN_LIMIT=200

usage() { echo "usage: cancel-superseded-runs.sh [--dry-run] [--branch <b>]" >&2; exit 2; }

DRY=0; BRANCH=""
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1; shift ;;
    --branch) [ $# -ge 2 ] || usage; BRANCH="$2"; shift 2 ;;
    *) usage ;;
  esac
done

die() { echo "cancel-superseded-runs: $*; nothing cancelled" >&2; exit 1; }

# shellcheck disable=SC2016 # $-names here are jq variables, not shell
PICK='
  ($prs | group_by(.headRefName)
    | map(select(
        (.[0].headRefName | IN("main", "master") | not)
        and all(.[]; .isCrossRepository == false and (.headRefOid | type == "string" and length > 0))
        and (map(.headRefOid) | unique | length) == 1))
    | map({key: .[0].headRefName, value: .[0]}) | from_entries) as $by
  | .[]
  | select(.status | IN("queued", "pending", "in_progress", "waiting", "requested"))
  | select(.event != "schedule")
  | . as $r | $by[$r.headBranch] as $pr
  | select($pr != null and $r.headSha != $pr.headRefOid)
  | [$r.databaseId, $r.workflowName, $r.event, $r.headBranch, $r.headSha[0:8], $pr.number, $pr.headRefOid[0:8]]
  | @tsv'

all_runs="[]"
for wf in $WORKFLOWS; do
  runs="$(gh run list --workflow "$wf" --limit "$RUN_LIMIT" --json databaseId,status,event,headBranch,headSha,workflowName)" \
    || die "gh run list --workflow $wf failed"
  printf '%s' "$runs" | jq -e 'type == "array"' >/dev/null 2>&1 || die "unparseable gh run list output for $wf"
  all_runs="$(printf '%s\n%s' "$all_runs" "$runs" | jq -c -s 'add')" || die "jq merge failed for $wf"
done

pr_args=(--state open --json "number,headRefName,headRefOid,isCrossRepository" --limit 200)
[ -n "$BRANCH" ] && pr_args+=(--head "$BRANCH")
prs="$(gh pr list "${pr_args[@]}")" || die "gh pr list failed"
printf '%s' "$prs" | jq -e 'type == "array"' >/dev/null 2>&1 || die "unparseable gh pr list output"
printf '%s' "$prs" | jq -e 'length < 200' >/dev/null 2>&1 || die "gh pr list hit its 200 limit, PR heads may be hidden"

picked="$(printf '%s' "$all_runs" | jq -r --argjson prs "$prs" "$PICK")" || die "jq filter failed"
[ -n "$picked" ] && picked="$picked"$'\n'

rc=0
while IFS=$'\t' read -r id wf event branch sha pr prhead; do
  [ -n "$id" ] || continue
  desc="$id $wf $event $branch@$sha (PR #$pr head $prhead)"
  if [ "$DRY" -eq 1 ]; then
    echo "would-cancel $desc"
  elif gh run cancel "$id" >/dev/null 2>&1; then
    echo "cancel $desc"
  else
    echo "cancel-failed $desc" >&2; rc=1
  fi
done <<< "$picked"
exit "$rc"
