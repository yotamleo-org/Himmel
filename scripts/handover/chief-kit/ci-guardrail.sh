#!/usr/bin/env bash
# scripts/handover/chief-kit/ci-guardrail.sh - is the fleet at the GitHub Actions limit of concurrent jobs?
set -uo pipefail

case "${1:-}" in
    -h|--help)
        cat <<'HELP'
ci-guardrail.sh - is the fleet at the GitHub Actions limit of concurrent jobs?

usage: ci-guardrail.sh [--runs FILE] [--jobs FILE] [--now ISO8601] [--state-dir DIR]

Prints, in this order:
  ciguard=ok | ciguard=OVER:<metric> | ciguard=unknown
  ALERT <metric>=<value>><limit> (<where>)   once for each crossing
  INFO <metric>=<value> (<where>)            for information, never a reason to hold
Only concurrent-jobs can read OVER. Its alert re-arms at the first reading at or below the limit;
unknown changes nothing.

  --runs FILE      replay this runs.json instead of fetching; --jobs FILE is the jobs.json beside it,
                   and without it no jobs are counted
  --now            use this time as now
  --state-dir DIR  where alerts are remembered (default: TICK_STATE_DIR, else ~/.himmel/state).
                   A replay without it uses a throwaway folder. In a replay do not name the live folder:
                   it would silence the next live alert or raise it again.

env:  CIGUARD_REPO            owner/name to read (default: this checkout's origin)
      CIGUARD_MIN_REMAINING   REST calls that must be left before a fetch (default 1500)
      CIGUARD_TTL_MIN         minutes a fetched list is reused (default 10)
      CIGUARD_SLICE_TIMEOUT   seconds for each read (default 25)
      CIGUARD_METRICS         the script that reads the runs (default scripts/eval/ci-metrics.sh)
      CIGUARD_BUDGET          the script that reads the calls left (default scripts/ci/api-budget.sh)
exit: 0 for every answer; 2 usage
HELP
        exit 0 ;;
esac

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="${REPO:-$(cd "$HERE/../../.." && pwd)}"
METRICS="${CIGUARD_METRICS:-$ROOT/scripts/eval/ci-metrics.sh}"
BUDGET="${CIGUARD_BUDGET:-$ROOT/scripts/ci/api-budget.sh}"
BRANCH_REF=10
MIN_REMAINING="${CIGUARD_MIN_REMAINING:-1500}"
TTL_MIN="${CIGUARD_TTL_MIN:-10}"
SLICE_TIMEOUT="${CIGUARD_SLICE_TIMEOUT:-25}"
case "$MIN_REMAINING" in ''|*[!0-9]*) MIN_REMAINING=1500 ;; esac
case "$TTL_MIN" in ''|*[!0-9]*) TTL_MIN=10 ;; esac
case "$SLICE_TIMEOUT" in ''|*[!0-9]*) SLICE_TIMEOUT=25 ;; esac

RUNS="" ; JOBS="" ; NOW_ISO="" ; STATE_DIR="${TICK_STATE_DIR:-$HOME/.himmel/state}" ; STATE_GIVEN=0
while [ $# -gt 0 ]; do
  case "$1" in
    --runs) [ $# -ge 2 ] || { echo "ci-guardrail: --runs needs a value" >&2; exit 2; }; RUNS="$2"; shift 2 ;;
    --jobs) [ $# -ge 2 ] || { echo "ci-guardrail: --jobs needs a value" >&2; exit 2; }; JOBS="$2"; shift 2 ;;
    --now) [ $# -ge 2 ] || { echo "ci-guardrail: --now needs a value" >&2; exit 2; }; NOW_ISO="$2"; shift 2 ;;
    --state-dir) [ $# -ge 2 ] || { echo "ci-guardrail: --state-dir needs a value" >&2; exit 2; }; STATE_DIR="$2"; STATE_GIVEN=1; shift 2 ;;
    *) echo "usage: ci-guardrail.sh [--runs FILE] [--jobs FILE] [--now ISO8601] [--state-dir DIR]" >&2; exit 2 ;;
  esac
done

unknown() { echo "ciguard=unknown"; exit 0; }
command -v jq >/dev/null 2>&1 || unknown
[ -f "$METRICS" ] || unknown

if [ -n "$NOW_ISO" ]; then
  NOW="$(jq -rn --arg n "$NOW_ISO" '$n | fromdateiso8601' 2>/dev/null)" || unknown  # swallow-ok: a bad --now reads unknown on this line
else
  NOW="$(date -u +%s)"
fi
case "$NOW" in ''|*[!0-9]*) unknown ;; esac
NOW_ISO="$(jq -rn --argjson n "$NOW" '$n | todate')"

# shellcheck source=../../lib/prim.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/prim.sh" || unknown
# shellcheck source=../../lib/git-clean.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/git-clean.sh" || unknown
# shellcheck source=../../lib/timeout-bin.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/timeout-bin.sh" 2>/dev/null  # swallow-ok: no timeout binary leaves _TIMEOUT_BIN empty, the slice read then runs unbounded

WORK="$(tmpdir)" || unknown
trap 'rm -rf "$WORK"' EXIT
[ -z "$RUNS" ] || [ "$STATE_GIVEN" = 1 ] || STATE_DIR="$WORK/state"
mkdir -p "$STATE_DIR" 2>/dev/null || true  # swallow-ok: an unwritable state dir only costs the once-per-crossing memory

fetch_runs() {
  local out="$1" jobs_out="$2" remaining slug url i a b c
  remaining="$(bash "$BUDGET" 2>/dev/null | sed -n 's#^gh-api: remaining=\([0-9][0-9]*\)/.*#\1#p')"  # swallow-ok: no parsable remaining count returns 1 on the next line
  case "$remaining" in ''|*[!0-9]*) return 1 ;; esac
  [ "$remaining" -ge "$MIN_REMAINING" ] || return 1
  slug="${CIGUARD_REPO:-}"
  if [ -z "$slug" ]; then
    url="$(git_clean -C "$ROOT" remote get-url origin 2>/dev/null)" || return 1  # swallow-ok: a failed lookup returns 1, the read is unknown
    slug="$(printf '%s' "$url" | sed -E 's#^.*[:/]([^/:]+/[^/]+)$#\1#; s#\.git$##')"
  fi
  [ -n "$slug" ] || return 1
  mkdir -p "$WORK/slices"
  for i in 1 2 3 4; do
    a="$(jq -rn --argjson n "$NOW" --argjson i "$i" '$n - 86400 + ($i - 1) * 21600 | todate')"
    b="$(jq -rn --argjson n "$NOW" --argjson i "$i" '$n - 86400 + $i * 21600 | todate')"
    ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 2 "$SLICE_TIMEOUT"} bash "$METRICS" --slice "$slug" "$WORK/slices" "$i" "$a" "$b" >/dev/null 2>&1 || return 1
  done
  jq -s 'add | unique_by(.id)
         | map({id, node_id, name, event, status, conclusion, created_at, run_started_at, updated_at, head_sha, head_branch, run_attempt})
         | sort_by(.created_at)' "$WORK"/slices/slice.*.json > "$out" 2>/dev/null || return 1
  mkdir -p "$WORK/jobs"
  jq -r '.[] | select(.status != "completed") | .node_id // empty' "$out" > "$WORK/jobs/open.txt" 2>/dev/null || return 1
  if [ -s "$WORK/jobs/open.txt" ]; then
    split -l 100 "$WORK/jobs/open.txt" "$WORK/jobs/c." || return 1
    for c in "$WORK"/jobs/c.??; do
      ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" -k 2 "$SLICE_TIMEOUT"} bash "$METRICS" --gql jobs "$c" "$c.out" >/dev/null 2>&1 || return 1
    done
    cat "$WORK"/jobs/c.??.out.ndjson | jq -s '.' > "$jobs_out" 2>/dev/null || return 1
  else
    echo '[]' > "$jobs_out"
  fi
}

if [ -z "$RUNS" ]; then
  cache="$STATE_DIR/tick-ciguard-runs.json"
  jcache="$STATE_DIR/tick-ciguard-jobs.json"
  if [ -s "$cache" ] && [ -s "$jcache" ] && [ -n "$(find "$cache" -mmin "-$TTL_MIN" 2>/dev/null)" ]; then  # swallow-ok: a failed find reads as a stale cache and refetches
    RUNS="$cache"; JOBS="$jcache"
  else
    fetch_runs "$WORK/runs.json" "$WORK/jobs.json" && [ -s "$WORK/runs.json" ] && [ -s "$WORK/jobs.json" ] || unknown
    { cp "$WORK/jobs.json" "$jcache" && cp "$WORK/runs.json" "$cache"; } 2>/dev/null || rm -f "$cache" "$jcache" 2>/dev/null || true  # swallow-ok: a failed cache write drops both files, so the next read refetches instead of pairing fresh runs with stale jobs
    RUNS="$WORK/runs.json"; JOBS="$WORK/jobs.json"
  fi
fi
[ -f "$RUNS" ] || unknown
jq -e 'type == "array"' "$RUNS" >/dev/null 2>&1 || unknown
if [ -n "$JOBS" ]; then
  [ -f "$JOBS" ] || unknown
  jq -e 'type == "array"' "$JOBS" >/dev/null 2>&1 || unknown
fi

mkdir -p "$WORK/data"
cp "$RUNS" "$WORK/data/runs.json"
if [ -n "$JOBS" ]; then cp "$JOBS" "$WORK/data/jobs.json"; else echo '[]' > "$WORK/data/jobs.json"; fi
report2="$(bash "$METRICS" --data-dir "$WORK/data" --now "$NOW_ISO" --hours 2 2>/dev/null)" || unknown  # swallow-ok: a failed report reads unknown
report24="$(bash "$METRICS" --data-dir "$WORK/data" --now "$NOW_ISO" --hours 24 2>/dev/null)" || unknown  # swallow-ok: a failed report reads unknown

row() {
  printf '%s\n' "$1" | awk -F'|' -v l="$2" '
    { k = $2; gsub(/^ +| +$/, "", k) }
    k == l {
      v = $3; gsub(/^ +| +$/, "", v)
      split(v, p, " "); c = p[1]; w = substr(v, length(c) + 2); gsub(/^\(|\)$/, "", w); if (w == "") w = "-"
      ln = $4; gsub(/ /, "", ln); st = $5; gsub(/ /, "", st)
      printf "%s\t%s\t%s\t%s\n", c, w, st, ln; exit
    }'
}

rows=""
add_row() {
  local r
  r="$(row "$2" "$3")"
  [ -n "$r" ] || unknown
  if [ "$4" = gate ]; then
    printf '%s\n' "$r" | awk -F'\t' '$1 ~ /^[0-9]+$/ && ($3 == "OK" || $3 == "OVER") && $4 ~ /^[0-9]+$/ { ok = 1 } END { exit !ok }' || unknown
  else
    printf '%s\n' "$r" | awk -F'\t' '$1 ~ /^[0-9]+$/ { ok = 1 } END { exit !ok }' || unknown
    r="$(printf '%s\n' "$r" | awk -F'\t' 'BEGIN { OFS = "\t" } { $3 = "info"; print }')"
  fi
  rows="$rows$1"$'\t'"$r"$'\n'
}
add_row concurrent-jobs "$report2" "concurrent jobs, now (running + queued)" gate
add_row gh-refusal "$report2" "GitHub refusals (startup_failure runs)" info
add_row runs-h "$report2" "runs per hour, max" info
add_row runs-day "$report24" "runs per rolling 24 h, max" info
add_row cancels-10m "$report2" "cancels per rolling 10 min, max" info
add_row reruns-h "$report2" "reruns per hour, max" info

b="$(jq -r --argjson now "$NOW" '
      map(select(.name == "CI" and .head_branch != "main" and (.created_at | fromdateiso8601) > $now - 86400 and (.created_at | fromdateiso8601) <= $now))
      | group_by(.head_branch) | map({b: .[0].head_branch, n: length}) | max_by(.n) // {b: "-", n: 0}
      | "\(.n)\t\(.b)"' "$RUNS" 2>/dev/null)" || unknown
bn="${b%%$'\t'*}"; bb="${b#*$'\t'}"
case "$bn" in ''|*[!0-9]*) unknown ;; esac
rows="${rows}branch-day"$'\t'"$bn"$'\t'"$bb"$'\t'"info"$'\t'"$BRANCH_REF"$'\n'

state="$STATE_DIR/tick-ciguard-state"
alerted="$(cat "$state" 2>/dev/null)" || alerted=""  # swallow-ok: no state file means nothing has alerted yet
over="" ; alerts="" ; keep="" ; infos=""
while IFS=$'\t' read -r metric count where status line; do
  [ -n "$metric" ] || continue
  [ "$where" != - ] || where=""
  if [ "$status" = info ]; then
    infos="$infos""INFO $metric=$count${where:+ ($where)}"$'\n'
  elif [ "$status" = OVER ]; then
    over="${over:+$over,}$metric"
    keep="$keep$metric"$'\n'
    case $'\n'"$alerted"$'\n' in
      *$'\n'"$metric"$'\n'*) ;;
      *) alerts="$alerts""ALERT $metric=$count>$line${where:+ ($where)}"$'\n' ;;
    esac
  fi
done <<< "$rows"
printf '%s' "$keep" > "$state" 2>/dev/null || true

if [ -n "$over" ]; then echo "ciguard=OVER:$over"; else echo "ciguard=ok"; fi
printf '%s' "$alerts"
printf '%s' "$infos"
exit 0
