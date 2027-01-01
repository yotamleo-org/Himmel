#!/usr/bin/env bash
# scripts/ci/main-sweep-red-issue.sh -- maintain ONE `main-red` issue for the
# push-to-main CI sweep.
#
# A sweep is a push, cron or dispatch run of ci.yml on main. Merges that land
# while a push run is busy share the next one, so completed sweeps cover
# contiguous ranges of merges. main-sweep-red.yml runs this once per
# completed sweep with the run id. A red job means "a green merge produced a red
# main" (CI red triage policy: fix main); the issue names the tested sha and the
# range since the last green sweep so the owning worker can be found by bisect.
#
#   any job failed  -> open the issue if absent, else refresh its body and add a
#                      "still red" comment. The failed set recorded in the body
#                      is (previous set minus jobs that passed now) plus the jobs
#                      that failed now.
#   no job failed   -> close the issue ONLY when it records a failed set and every
#                      recorded job ran and PASSED in this sweep. A job that was
#                      skipped, cancelled or absent proves nothing, so the issue
#                      stays open (never a false close). An issue with no recorded
#                      set (opened by hand) is never auto-closed.
#   run has 0 jobs  -> a superseded pending run (cancelled before any job
#                      started): no-op.
#
# Job identity: the job's name as the Jobs API reports it. The individual
# `shell-unit-shard (...)` jobs are dropped -- the fail-closed `shell-unit (...)`
# aggregator stands for them, and it only passes once EVERY shard passed, so
# shard membership shifting between sweeps cannot fake a clear. This script's
# own reporter job (`main-sweep-*`) is dropped too.
#
# Usage:  main-sweep-red-issue.sh <ci-run-id>
# Env:
#   GITHUB_REPOSITORY   owner/repo (required) -- set by Actions.
#   GH_TOKEN            gh auth (issues:write, actions:read) -- supplied by the workflow.
#   MAIN_RED_ISSUE_LABEL  marker label (default: main-red).
set -uo pipefail

RUN_ID="${1:-}"
REPO="${GITHUB_REPOSITORY:-}"
LABEL="${MAIN_RED_ISSUE_LABEL:-main-red}"
TITLE="main is red: the push-to-main CI sweep is failing (main-red)"
MAX_RANGE=40
CI_FILE=".github/workflows/ci.yml"
REFUSED_JOB="GitHub refuses $CI_FILE"

PUSHED=""
if [ "$RUN_ID" = --refused ]; then
  PUSHED="${2:-}"; RUN_ID=0
  case "$PUSHED" in ''|*[!0-9a-f]*) RUN_ID="" ;; esac
fi

case "$RUN_ID" in
  ''|*[!0-9]*) echo "usage: main-sweep-red-issue.sh <ci-run-id> | --refused <pushed-sha>  (GITHUB_REPOSITORY=owner/repo)" >&2; exit 2 ;;
esac
if [ -z "$REPO" ]; then
  echo "main-sweep-red-issue: GITHUB_REPOSITORY is unset" >&2
  exit 2
fi

# shellcheck source=../lib/prim.sh
. "$(CDPATH='' cd "$(dirname "$0")" && pwd)/../lib/prim.sh" || { echo "main-sweep-red-issue: cannot load scripts/lib/prim.sh" >&2; exit 1; }
TMP="$(tmpdir)" || { echo "main-sweep-red-issue: mktemp failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT

tab="$(printf '\t')"

static_name() {
  case "$1" in
    *"&& 'bwk-awk-mktemp-gate' || "*) echo bwk-awk-mktemp-gate ;;
    *"&& 'jira-cli-smoke' || "*)      echo jira-cli-smoke ;;
    *)                                printf '%s\n' "$1" ;;
  esac
}

pass_deferred() {
  if grep -Fxq ci-quick "$2"; then cat "$1" >> "$2"; fi # read-sink-ok: both paths are this script's own files under $TMP
}

if [ -n "$PUSHED" ]; then
  found=""
  for _ in 1 2 3 4 5 6; do
    if ! found="$(gh api "repos/$REPO/actions/runs?head_sha=$PUSHED&event=push&per_page=100" \
        --jq ".workflow_runs[] | select((.path | split(\"@\")[0]) == \"$CI_FILE\") | \"\(.id) \(.name)\"")"; then
      echo "main-sweep-red-issue: could not read the runs of $PUSHED (gh api failed)" >&2
      exit 1
    fi
    [ -z "$found" ] || break
    sleep 10
  done
  if [ -z "$found" ]; then
    echo "main-sweep-red-issue: no $CI_FILE run listed for $PUSHED -- cannot tell whether GitHub refused it" >&2
    exit 1
  fi
  RUN_ID="$(awk -v f="$CI_FILE" '$2 == f { print $1; exit }' <<< "$found")"
  if [ -z "$RUN_ID" ]; then
    echo "main-sweep-red-issue: no refused $CI_FILE run for $PUSHED -- nothing to report."
    exit 0
  fi
fi

if ! run_line="$(gh api "repos/$REPO/actions/runs/$RUN_ID" \
    --jq '"\(.head_sha) \(.conclusion // "none") \(.html_url)"')"; then
  echo "main-sweep-red-issue: could not read run $RUN_ID (gh api failed)" >&2
  exit 1
fi
SHA="${run_line%% *}"; rest="${run_line#* }"
RUN_CONCLUSION="${rest%% *}"; RUN_URL="${rest#* }"

if ! gh api "repos/$REPO/actions/runs/$RUN_ID/jobs?per_page=100" --paginate \
    --jq '.jobs[] | "\(.conclusion // "none")\t\(.name)\t\(.id)"' > "$TMP/jobs"; then
  echo "main-sweep-red-issue: could not read the jobs of run $RUN_ID (gh api failed)" >&2
  exit 1
fi

: > "$TMP/failed"; : > "$TMP/passed"
: > "$TMP/agg-failed"
: > "$TMP/deferred"
: > "$TMP/shard-notes"
shard_red=0; shard_ok=0; shard_cx=0
n_jobs=0
is_nightly=0
while IFS= read -r line; do
  [ -n "$line" ] || continue
  concl="${line%%"$tab"*}"; name="${line#*"$tab"}"; jid=""
  case "$name" in
    *"$tab"*) jid="${name#*"$tab"}"; name="${name%%"$tab"*}" ;;
  esac
  case "$name" in
    "shell-unit (dispatch verify) ("*) name="${name/ (dispatch verify)/}" ;;
  esac
  case "$name" in
    "shell-unit-shard"*)
      scl="$concl"
      if [ "$scl" = "cancelled" ] && [ -n "$jid" ]; then
        if notes="$(gh api "repos/$REPO/check-runs/$jid/annotations" --jq '.[].message' 2>/dev/null)"; then
          if grep -q 'exceeded the maximum execution time' <<< "$notes"; then scl="timed_out"; fi
        else
          scl="timed_out"
        fi
      fi
      case "$scl" in
        failure|timed_out)
          shard_red=$((shard_red + 1))
          [ -z "$jid" ] || gh api "repos/$REPO/check-runs/$jid/annotations" \
            --jq '.[] | select(.title == "Failed suites" or .title == "Shard ran out of time") | "\(.title): \(.message)"' 2>/dev/null |
            while IFS= read -r note; do printf -- '- %s: %s\n' "$name" "$note"; done >> "$TMP/shard-notes" ;;
        success)           shard_ok=$((shard_ok + 1)) ;;
        cancelled)         shard_cx=$((shard_cx + 1)) ;;
      esac
      continue ;;
    "main-sweep"*) continue ;;
    "guard-corpus-full"*)
      [ "$concl" = "skipped" ] || is_nightly=1
      continue ;;
  esac
  n_jobs=$((n_jobs + 1))
  static="$(static_name "$name")"
  if [ "$static" != "$name" ]; then
    name="$static"
    if [ "$concl" = "skipped" ]; then printf '%s\n' "$name" >> "$TMP/deferred"; fi
  fi
  if [ "$concl" = "cancelled" ] && [ -n "$jid" ]; then
    notes="$(gh api "repos/$REPO/check-runs/$jid/annotations" --jq '.[].message' 2>/dev/null)" || notes=""
    if grep -q 'exceeded the maximum execution time' <<< "$notes"; then concl="timed_out"; fi
  fi
  case "$concl" in
    failure|timed_out)
      case "$name:$concl" in
        "shell-unit ("*":failure") printf '%s\n' "$name" >> "$TMP/agg-failed" ;;
        *)                         printf '%s\n' "$name" >> "$TMP/failed" ;;
      esac ;;
    success)           printf '%s\n' "$name" >> "$TMP/passed" ;;
  esac
done < "$TMP/jobs"
pass_deferred "$TMP/deferred" "$TMP/passed"

if [ -s "$TMP/agg-failed" ]; then
  if [ "$shard_red" -eq 0 ] && [ "$shard_ok" -eq 0 ] && [ "$shard_cx" -gt 0 ]; then
    echo "main-sweep-red-issue: run $RUN_ID: aggregate failed only because its $shard_cx shard(s) were cancelled -- not a verdict on main."
  else
    cat "$TMP/agg-failed" >> "$TMP/failed"
  fi
fi

if [ -n "$PUSHED" ]; then
  printf '%s\n' "$REFUSED_JOB" >> "$TMP/failed"
  n_jobs=1
fi

if [ "$is_nightly" -eq 1 ]; then
  echo "main-sweep-red-issue: run $RUN_ID is the nightly (guard-corpus-full ran) -- its tier=all jobs are not the fast-sweep verdict; nothing to report."
  exit 0
fi

if [ "$n_jobs" -eq 0 ]; then
  echo "main-sweep-red-issue: run $RUN_ID has no jobs (conclusion=$RUN_CONCLUSION) -- a superseded pending sweep; nothing to report."
  exit 0
fi
if [ "$RUN_CONCLUSION" = "cancelled" ] && [ ! -s "$TMP/failed" ] && [ ! -s "$TMP/passed" ]; then
  echo "main-sweep-red-issue: run $RUN_ID was cancelled with no job finished -- not a verdict on main; nothing to report."
  exit 0
fi
[ -n "$PUSHED" ] || printf '%s\n' "$REFUSED_JOB" >> "$TMP/passed"

if ! num="$(gh issue list --label "$LABEL" --state open --limit 1 \
    --json number --jq '.[0].number // empty' 2>/dev/null)"; then
  echo "main-sweep-red-issue: could not query existing issues (gh lookup failed) -- not creating/closing, to avoid a duplicate or a blind close. Retrying next sweep." >&2
  exit 1
fi

: > "$TMP/recorded"
if [ -n "$num" ]; then
  if ! body="$(gh issue view "$num" --json body --jq .body 2>/dev/null)"; then
    echo "main-sweep-red-issue: could not read issue #$num (gh failed) -- leaving it untouched." >&2
    exit 1
  fi
  printf '%s\n' "$body" | sed -n 's/^<!-- main-red-failed: \(.*\) -->[[:space:]]*$/\1/p' > "$TMP/recorded"
  seen_run="$(printf '%s\n' "$body" | sed -n -E 's/^<!-- main-red-(closed-run|run): ([0-9][0-9]*) -->[[:space:]]*$/\2/p' | sort -n | tail -n 1)"
  if [ -n "$seen_run" ] && [ "$seen_run" -gt "$RUN_ID" ]; then
    echo "main-sweep-red-issue: #$num was last written by run $seen_run, newer than $RUN_ID -- ignoring this older run."
    exit 0
  fi
fi

if [ -z "$num" ] && [ -s "$TMP/failed" ]; then
  if ! cnums="$(gh issue list --label "$LABEL" --state closed --limit 20 \
      --json number --jq '.[].number' 2>/dev/null)"; then
    echo "main-sweep-red-issue: could not query closed issues (gh lookup failed) -- not creating, to avoid a stale report. Retrying next sweep." >&2
    exit 1
  fi
  closed_run=0
  closed_num=""
  for cnum in $cnums; do
    if ! cbody="$(gh issue view "$cnum" --json body --jq .body 2>/dev/null)"; then
      echo "main-sweep-red-issue: could not read closed issue #$cnum (gh failed) -- not creating." >&2
      exit 1
    fi
    crun="$(printf '%s\n' "$cbody" | sed -n -E 's/^<!-- main-red-(closed-run|run): ([0-9][0-9]*) -->[[:space:]]*$/\2/p' | sort -n | tail -n 1)"
    if [ -n "$crun" ] && [ "$crun" -gt "$closed_run" ]; then
      closed_run="$crun"
      closed_num="$cnum"
    fi
  done
  if [ "$closed_run" -gt "$RUN_ID" ]; then
    echo "main-sweep-red-issue: closed #$closed_num was last written by run $closed_run, newer than $RUN_ID -- ignoring this older red run."
    exit 0
  fi
fi

newer_sweep_clears() {
  local rid="$1" jl line c n
  jl="$(gh api "repos/$REPO/actions/runs/$rid/jobs?per_page=100" --paginate \
    --jq '.jobs[] | "\(.conclusion // "none")\t\(.name)"' 2>/dev/null)" || return 1
  : > "$TMP/newer-passed"; : > "$TMP/newer-deferred"
  [ -z "$jl" ] || printf '%s\n' "$REFUSED_JOB" > "$TMP/newer-passed"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    c="${line%%"$tab"*}"; n="${line#*"$tab"}"
    case "$n" in
      "shell-unit (dispatch verify) ("*) n="${n/ (dispatch verify)/}" ;;
    esac
    case "$n" in
      "guard-corpus-full"*) [ "$c" = "skipped" ] || return 1; continue ;;
    esac
    [ "$c" = "success" ] && printf '%s\n' "$n" >> "$TMP/newer-passed"
    if [ "$c" = "skipped" ] && [ "$(static_name "$n")" != "$n" ]; then
      static_name "$n" >> "$TMP/newer-deferred"
    fi
  done <<< "$jl"
  pass_deferred "$TMP/newer-deferred" "$TMP/newer-passed"
  ! grep -Fxv -f "$TMP/newer-passed" <(sort -u "$TMP/failed") > /dev/null
}

if [ -s "$TMP/failed" ]; then
  newer_q=".workflow_runs[] | select(.id > $RUN_ID and (.event == \"schedule\" or .event == \"workflow_dispatch\" or .event == \"push\") and .conclusion != \"cancelled\") | .id"
  newer_ids="$(gh api "repos/$REPO/actions/workflows/ci.yml/runs?branch=main&status=completed&per_page=100" \
    --jq "$newer_q" 2>/dev/null)" || newer_ids=""
  for nid in $newer_ids; do
    case "$nid" in ''|*[!0-9]*) continue ;; esac
    if newer_sweep_clears "$nid"; then
      echo "main-sweep-red-issue: run $RUN_ID is superseded: the newer sweep $nid passed every job this run failed -- nothing to report."
      exit 0
    fi
  done
fi

{ grep -Fxv -f "$TMP/passed" "$TMP/recorded" 2>/dev/null; cat "$TMP/failed"; } | sort -u > "$TMP/newset"
[ -s "$TMP/passed" ] || { { cat "$TMP/recorded"; cat "$TMP/failed"; } | sort -u > "$TMP/newset"; }

now() { date -u +'%Y-%m-%d %H:%M UTC' 2>/dev/null || echo "unknown-time"; }

range_text() {
  local green
  green="$(gh api "repos/$REPO/actions/workflows/ci.yml/runs?branch=main&status=success&per_page=20" \
    --jq "[.workflow_runs[] | select(.id < $RUN_ID and .event != \"pull_request\")] | .[0].head_sha // empty" 2>/dev/null)" || green=""
  if [ -z "$green" ]; then
    echo "- since last green: unknown (no earlier green main sweep was found)"
    return
  fi
  echo "- since last green: $green"
  echo "- compare: https://github.com/$REPO/compare/$green...$SHA"
  local commits
  commits="$(gh api "repos/$REPO/compare/$green...$SHA" \
    --jq '.commits[] | "\(.sha[0:9]) \(.commit.message | split("\n")[0])"' 2>/dev/null | head -n "$MAX_RANGE")" || commits=""
  if [ -n "$commits" ]; then
    echo "- commits in the range (first $MAX_RANGE):"
    while IFS= read -r c; do echo "  - $c"; done <<< "$commits"
  else
    echo "- commit listing unavailable -- use the compare link"
  fi
}

if [ -s "$TMP/failed" ]; then
  body_file="$TMP/body.md"
  {
    echo "**Automated main-red report** -- maintained in place by main-sweep-red.yml. Do not open duplicates; this issue is refreshed each completed main CI sweep (push, cron or dispatch) and is closed automatically only after a later sweep runs and passes every job listed below."
    echo ""
    echo "Policy (CI red triage): a green merge followed by a red main means **fix main**. Find the owning PR from the range below and bisect by the failed jobs."
    echo ""
    echo "- tested sha: $SHA"
    echo "- sweep: $RUN_URL"
    echo "- last red sweep: $(now)"
    range_text
    echo ""
    echo "Failed jobs (still unresolved):"
    while IFS= read -r n; do echo "- failed: $n"; done < "$TMP/newset"
    echo ""
    if [ -s "$TMP/shard-notes" ]; then
      echo "What the red shards of this sweep say:"
      cat "$TMP/shard-notes"
      echo ""
    fi
    echo "<!-- main-red-run: $RUN_ID -->"
    while IFS= read -r n; do echo "<!-- main-red-failed: $n -->"; done < "$TMP/newset"
  } > "$body_file"
  cat "$body_file"

  mut=0
  if [ -n "$num" ]; then
    echo "main-sweep-red-issue: refreshing existing issue #$num"
    gh issue edit "$num" --body-file "$body_file" || mut=1
    gh issue comment "$num" --body "Still red as of $(now) at $SHA: $RUN_URL" || mut=1
  else
    echo "main-sweep-red-issue: opening the main-red issue"
    gh label create "$LABEL" --color B60205 \
      --description "The push-to-main CI sweep is red (auto-maintained)" --force || mut=1
    gh issue create --title "$TITLE" --label "$LABEL" --body-file "$body_file" || mut=1
  fi
  if [ "$mut" -ne 0 ]; then
    echo "main-sweep-red-issue: an issue mutation failed (see above) -- failing so the red sweep is not silently green." >&2
    exit 1
  fi
  exit 0
fi

if [ -z "$num" ]; then
  echo "main-sweep-red-issue: no failed job, no open $LABEL issue -- nothing to do."
  exit 0
fi

if [ ! -s "$TMP/recorded" ]; then
  echo "main-sweep-red-issue: #$num records no failed set (not opened by this script) -- leaving it open for a human to close."
  exit 0
fi

if [ ! -s "$TMP/newset" ]; then
  echo "main-sweep-red-issue: every recorded failed job ran and passed -- closing #$num"
  mut=0
  { printf '%s\n' "$body"; echo ""; echo "<!-- main-red-closed-run: $RUN_ID -->"; } > "$TMP/closed-body.md"
  cat "$TMP/closed-body.md"
  if ! gh issue edit "$num" --body-file "$TMP/closed-body.md"; then
    echo "main-sweep-red-issue: failed to record the closing run on #$num (see above) -- retries next sweep." >&2
    exit 1
  fi
  gh issue comment "$num" --body "Green as of $(now) at $SHA: every job that was red ran and passed in $RUN_URL. Closing." || mut=1
  gh issue close "$num" || mut=1
  if [ "$mut" -ne 0 ]; then
    echo "main-sweep-red-issue: failed to close #$num (see above) -- retries next sweep." >&2
    exit 1
  fi
  exit 0
fi

echo "main-sweep-red-issue: no job failed, but these recorded jobs did not run and pass in $RUN_ID -- keeping #$num open:"
sed 's/^/  not re-run: /' "$TMP/newset"
gh issue comment "$num" --body "Sweep $RUN_URL at $SHA had no failed job, but it did not run and pass: $(tr '\n' ',' < "$TMP/newset" | sed 's/,$//'). Keeping this open until a sweep runs them green." || {
  echo "main-sweep-red-issue: comment failed (see above)" >&2
  exit 1
}
exit 0
