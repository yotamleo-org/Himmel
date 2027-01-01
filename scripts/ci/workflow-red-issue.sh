#!/usr/bin/env bash
# scripts/ci/workflow-red-issue.sh -- maintain ONE `ci-red` issue per workflow
# and branch for the non-pull_request runs of the workflows listed in
# workflow-red-list.txt.
set -uo pipefail
case "${1:-}" in
-h|--help)
  cat <<'EOF'
workflow-red-issue.sh: keep ONE `ci-red` issue per listed workflow and branch.
Usage: workflow-red-issue.sh <run-id>
A red run opens or refreshes it; a later green run of the same workflow and branch closes it.
After that, open issues about a workflow that the list no longer names at all are closed too.
Pull request runs, unlisted workflows, other conclusions and a red manual dispatch off the default
branch are ignored.
Variables: GITHUB_REPOSITORY (required), GH_TOKEN (issues:write, actions:read),
WORKFLOW_RED_LIST (default: workflow-red-list.txt beside the script).
Exit: 0 done or nothing to do, 1 a read, write or setup step failed, 2 usage or no GITHUB_REPOSITORY.
EOF
  exit 0 ;;
esac

RUN_ID="${1:-}"
REPO="${GITHUB_REPOSITORY:-}"
LABEL="ci-red"
HERE="$(cd "$(dirname "$0")" && pwd)"
LIST="${WORKFLOW_RED_LIST:-$HERE/workflow-red-list.txt}"

case "$RUN_ID" in
  ''|*[!0-9]*) echo "usage: workflow-red-issue.sh <run-id>  (GITHUB_REPOSITORY=owner/repo)" >&2; exit 2 ;;
esac
if [ -z "$REPO" ]; then
  echo "workflow-red-issue: GITHUB_REPOSITORY is unset" >&2
  exit 2
fi

# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh" || { echo "workflow-red-issue: cannot load scripts/lib/prim.sh" >&2; exit 1; }
TMP="$(tmpdir)" || { echo "workflow-red-issue: mktemp failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT

tab="$(printf '\t')"

if ! run_line="$(gh api "repos/$REPO/actions/runs/$RUN_ID" \
    --jq '[.name, .event, .head_branch, .head_sha, (.conclusion // "none"), .html_url] | @tsv')"; then
  echo "workflow-red-issue: could not read run $RUN_ID (gh api failed)" >&2
  exit 1
fi
IFS="$tab" read -r WF EVENT BRANCH SHA CONCLUSION RUN_URL <<< "$run_line"

case "$EVENT" in
  pull_request|pull_request_target)
    echo "workflow-red-issue: run $RUN_ID is a $EVENT run -- workers own PR CI; not tracked."
    exit 0 ;;
esac

listed=0
if [ -r "$LIST" ]; then
  while IFS= read -r l; do
    case "$l" in ''|'#'*) continue ;; esac
    [ "$l" = "$WF" ] && listed=1
  done < "$LIST"
else
  echo "workflow-red-issue: workflow list '$LIST' is unreadable" >&2
  exit 1
fi
if [ "$listed" -ne 1 ]; then
  echo "workflow-red-issue: workflow '$WF' is not in $(basename "$LIST") -- ignored."
  exit 0
fi

case "$CONCLUSION" in
  failure|timed_out|startup_failure) red=1 ;;
  success)                           red=0 ;;
  *)
    echo "workflow-red-issue: run $RUN_ID concluded '$CONCLUSION' -- no verdict; nothing to report."
    exit 0 ;;
esac

if [ "$red" -eq 1 ] && [ "$EVENT" = "workflow_dispatch" ]; then
  if ! default_branch="$(gh api "repos/$REPO" --jq .default_branch)"; then
    echo "workflow-red-issue: could not read the default branch of $REPO (gh api failed)" >&2
    exit 1
  fi
  if [ "$BRANCH" != "$default_branch" ]; then
    echo "workflow-red-issue: run $RUN_ID is a $EVENT run on '$BRANCH', not the default branch '$default_branch' -- not tracked."
    exit 0
  fi
fi

SLUG="$(printf '%s' "$WF" | tr '[:upper:]' '[:lower:]' | sed -e 's/[^a-z0-9][^a-z0-9]*/-/g' -e 's/^-//' -e 's/-$//')"
WFLABEL="wf:$SLUG"
MARK="<!-- ci-red-branch: $BRANCH -->"

if ! gh api --paginate "repos/$REPO/issues?state=all&per_page=100&labels=$LABEL,$WFLABEL" \
    --jq '.[] | "\(.number)\t\(.state)\t\(.body // "" | @base64)"' > "$TMP/issues" 2>/dev/null; then
  echo "workflow-red-issue: could not query existing issues (gh lookup failed) -- not creating/closing, to avoid a duplicate or a blind close." >&2
  exit 1
fi
num=""; body=""; seen_run=0
while IFS="$tab" read -r cand state b64; do
  [ -n "$cand" ] || continue
  if ! cbody="$(printf '%s' "$b64" | base64 -d 2>/dev/null)"; then
    echo "workflow-red-issue: could not decode the body of issue #$cand -- not creating/closing, to avoid a duplicate or a blind close." >&2
    exit 1
  fi
  grep -Fxq -- "$MARK" <<< "$cbody" || continue
  r="$(printf '%s\n' "$cbody" | sed -n 's/^<!-- ci-red-run: \([0-9][0-9]*\) -->[[:space:]]*$/\1/p' | sort -n | tail -n 1)"
  [ -n "$r" ] && [ "$r" -gt "$seen_run" ] && seen_run="$r"
  if [ "$state" = "open" ] && [ -z "$num" ]; then num="$cand"; body="$cbody"; fi
done < "$TMP/issues"

if [ "$seen_run" -gt "$RUN_ID" ]; then
  echo "workflow-red-issue: this branch's issue was last written by run $seen_run, newer than $RUN_ID -- ignoring this older run."
  exit 0
fi

now() { date -u +'%Y-%m-%d %H:%M UTC' 2>/dev/null || echo "unknown-time"; }

named_in_list() {
  local l
  while IFS= read -r l; do
    case "$l" in "$1"|"# not-listed: $1 -- "*) return 0 ;; esac
  done < "$LIST"
  return 1
}

# A deleted workflow never runs again, so no green run of its own can close its issue.
close_deleted() {
  local n b64 text name bad=0
  if ! gh api --paginate "repos/$REPO/issues?state=open&per_page=100&labels=$LABEL" \
      --jq '.[] | select(.user.login == "github-actions[bot]") | "\(.number)\t\(.body // "" | @base64)"' > "$TMP/open"; then
    echo "workflow-red-issue: could not read the open $LABEL issues (gh api failed) -- closing none about a deleted workflow." >&2
    return 1
  fi
  while IFS="$tab" read -r n b64; do
    if ! text="$(printf '%s' "$b64" | base64 -d 2>/dev/null)"; then
      echo "workflow-red-issue: could not decode the body of issue #$n -- leaving it open." >&2
      bad=1
      continue
    fi
    grep -q '^<!-- ci-red-branch: .* -->' <<< "$text" || continue
    name="$(sed -n 's/^- workflow: //p' <<< "$text" | sed -e 's/[[:space:]]*$//' -e 1q)"
    [ -n "$name" ] || continue
    named_in_list "$name" && continue
    echo "workflow-red-issue: workflow '$name' no longer exists -- closing #$n"
    if ! gh issue comment "$n" --body "The workflow this issue is about no longer exists, so no green run can close this issue. Closing it." \
        || ! gh issue close "$n"; then
      echo "workflow-red-issue: failed to close #$n (see above) -- retries on the next run." >&2
      bad=1
    fi
  done < "$TMP/open"
  return "$bad"
}

if [ "$red" -eq 1 ]; then
  if ! gh api "repos/$REPO/actions/runs/$RUN_ID/jobs?per_page=100" --paginate \
      --jq '.jobs[] | "\(.conclusion // "none")\t\(.name)\t\(.id)"' > "$TMP/jobs"; then
    echo "workflow-red-issue: could not read the jobs of run $RUN_ID (gh api failed)" >&2
    exit 1
  fi
  : > "$TMP/failed"
  while IFS="$tab" read -r concl name _; do
    case "$concl" in failure|timed_out) printf '%s\n' "$name" >> "$TMP/failed" ;; esac
  done < "$TMP/jobs"
  [ -s "$TMP/failed" ] || echo "(run concluded $CONCLUSION with no failed job -- see the run)" > "$TMP/failed"

  TITLE="$WF is red on $BRANCH (ci-red)"
  {
    echo "**Automated ci-red report** -- maintained in place by workflow-red.yml. Do not open duplicates; this issue is refreshed on each red run of **$WF** on **$BRANCH** and is closed automatically by the next green run of the same workflow on the same branch."
    echo ""
    echo "- workflow: $WF"
    echo "- branch: $BRANCH"
    echo "- event: $EVENT"
    echo "- tested sha: $SHA"
    echo "- run: $RUN_URL"
    echo "- last red run: $(now)"
    echo ""
    echo "Failed jobs:"
    while IFS= read -r n; do echo "- failed: $n"; done < "$TMP/failed"
    echo ""
    echo "$MARK"
    echo "<!-- ci-red-run: $RUN_ID -->"
  } > "$TMP/body.md"
  cat "$TMP/body.md"

  mut=0
  if [ -n "$num" ]; then
    echo "workflow-red-issue: refreshing existing issue #$num"
    gh issue edit "$num" --body-file "$TMP/body.md" || mut=1
    gh issue comment "$num" --body "Still red as of $(now) at $SHA: $RUN_URL" || mut=1
  else
    echo "workflow-red-issue: opening the ci-red issue for $WF on $BRANCH"
    gh label create "$LABEL" --color B60205 \
      --description "A tracked non-PR workflow run is red (auto-maintained)" --force || mut=1
    gh label create "$WFLABEL" --color 5319E7 \
      --description "ci-red: $WF" --force || mut=1
    gh issue create --title "$TITLE" --label "$LABEL" --label "$WFLABEL" --body-file "$TMP/body.md" || mut=1
  fi
  if [ "$mut" -ne 0 ]; then
    echo "workflow-red-issue: an issue mutation failed (see above) -- failing so the red run is not silently green." >&2
    exit 1
  fi
  close_deleted
  exit
fi

if [ -z "$num" ]; then
  echo "workflow-red-issue: $WF is green on $BRANCH and has no open $LABEL issue -- nothing to do."
  close_deleted
  exit
fi
echo "workflow-red-issue: $WF is green on $BRANCH (run $RUN_ID) -- closing #$num"
mut=0
{ printf '%s\n' "$body"; echo "<!-- ci-red-run: $RUN_ID -->"; } > "$TMP/closed.md"
if ! gh issue edit "$num" --body-file "$TMP/closed.md"; then
  echo "workflow-red-issue: could not stamp run $RUN_ID into #$num -- leaving it open; retries on the next run." >&2
  exit 1
fi
gh issue comment "$num" --body "Green as of $(now) at $SHA: $WF passed on $BRANCH in $RUN_URL. Closing." || mut=1
gh issue close "$num" || mut=1
if [ "$mut" -ne 0 ]; then
  echo "workflow-red-issue: failed to close #$num (see above) -- retries on the next run." >&2
  exit 1
fi
close_deleted
