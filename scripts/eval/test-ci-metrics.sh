#!/usr/bin/env bash
# scripts/eval/test-ci-metrics.sh - suite for scripts/eval/ci-metrics.sh against recorded fixtures; no live API.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/ci-metrics.sh"
FIX="$HERE/fixtures/ci-metrics"
. "$HERE/../lib/portable-timeout.sh"
NOW="2026-10-14T12:00:00Z"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/ci-metrics-test.XXXXXX")" || { echo "test-ci-metrics: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/noenv" "$TMP/quota"
export GH_READ_ENV_ROOT="$TMP/noenv" GH_READ_QUIET=1 HIMMEL_QUOTA_DIR="$TMP/quota"

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1: expected '$3', got '$2'"; fi; }
has() { case "$2" in *"$3"*) pass "$1";; *) fail "$1: '$3' not in '$2'";; esac; }

OUT=$(bash "$SCRIPT" --data-dir "$FIX" --days 3 --now "$NOW" 2>&1); RC=$?
eq "fixture run: exit code" "$RC" "0"

has "headline: runs" "$OUT" "| runs | 19 |"
has "headline: jobs" "$OUT" "| jobs | 173 |"
has "headline: cancelled runs" "$OUT" "| cancelled runs | 5 |"
has "headline: runner-min total" "$OUT" "| runner-min total | 550.5 |"
has "headline: jobs cancelled before a runner" "$OUT" "| jobs cancelled before a runner took them | 89 |"
has "headline: runner-min burned by cancelled runs" "$OUT" "| runner-min in cancelled runs | 277.2 |"
has "headline: peak concurrent in_progress jobs" "$OUT" "| peak concurrent in_progress jobs | 8 |"
has "headline: no hour reaches the 20-runner cap" "$OUT" "| hours with peak >= 20 / >= 40 | 0 / 0 of 29 |"

has "cause: four CI runs superseded by newer pushes" "$OUT" "| superseded | 4 | 0.7 |"
has "cause: the scheduled run has no newer run" "$OUT" "| no newer run (manual or other) | 1 | 276.5 |"

has "per-workflow table lists CI" "$OUT" "| CI | 5 | 160 |"
has "per-trigger table lists pull_request" "$OUT" "| pull_request | 14 | 137 |"
has "per-job table lists the shard job" "$OUT" "| shell-unit-shard (ubuntu-latest, 6) | 5 | 5 |"

has "jobs per push: distinct pull_request pushes" "$OUT" "| pull_request pushes (distinct head sha) | 4 |"
has "jobs per push: max" "$OUT" "| jobs per push max | 36 |"
has "runner jobs per push: mean" "$OUT" "| runner jobs per push mean | 11.8 |"
has "runner jobs per push: median" "$OUT" "| runner jobs per push median | 4 |"
has "runner jobs per push: max" "$OUT" "| runner jobs per push max | 35 |"
has "peak table: busiest hour" "$OUT" "| 2026-10-13T05:00:00Z | 8 |"

LAST=$(jq -r '[.[] | select(.conclusion == "cancelled" and .event == "pull_request") | .created_at] | max' "$FIX/runs.json")
jq --arg c "$LAST" '[.[] | select(.created_at <= $c)]' "$FIX/runs.json" > "$TMP/runs.json"
cp "$FIX/jobs.json" "$TMP/jobs.json"
OUT2=$(bash "$SCRIPT" --data-dir "$TMP" --days 3 --now "$NOW" 2>&1)
has "cause: newest cancelled PR run is no-newer-run" "$OUT2" "| no newer run (manual or other) | 1 | 0.4 |"
has "cause: earlier cancelled PR runs stay superseded" "$OUT2" "| superseded | 3 | 0.3 |"

bash "$SCRIPT" --data-dir "$TMP" --days nope >/dev/null 2>&1; eq "bad --days exits 2" "$?" "2"
bash "$SCRIPT" --bogus >/dev/null 2>&1; eq "unknown flag exits 2" "$?" "2"
bash "$SCRIPT" --data-dir "$TMP/missing" --days 1 >/dev/null 2>&1; eq "--data-dir without runs.json and jobs.json exits 2" "$?" "2"

mk() {
  mkdir -p "$1"
  echo '[{"id":1,"node_id":"WFR_1","name":"CI","event":"pull_request","status":"completed","conclusion":"success","created_at":"2026-10-20T10:00:00Z","run_started_at":"2026-10-20T10:00:00Z","updated_at":"2026-10-20T10:00:00Z","head_sha":"aaa","head_branch":"b","run_attempt":1,"pull_requests":[]}]' > "$1/runs.json"
  echo "$2" > "$1/jobs.json"
}
jb() { printf '{"run_id":1,"name":"%s","status":"completed","conclusion":"%s","created_at":"2026-10-20T%sZ","started_at":"2026-10-20T%sZ","completed_at":"2026-10-20T%sZ"}' "$1" "$2" "$3" "$4" "$5"; }
M20=(--now 2026-10-20T12:00:00Z --days 1)

mk "$TMP/never" "[$(jb a success 10:00:00 10:00:10 10:10:10),$(jb b cancelled 10:00:00 10:00:00 10:20:00),$(jb b2 cancelled 10:00:00 10:00:01 10:20:00),$(jb e cancelled 10:00:00 10:00:30 10:01:30)]"
O=$(bash "$SCRIPT" --data-dir "$TMP/never" "${M20[@]}" 2>&1)
has "never-ran: runner-min counts only jobs that ran" "$O" "| runner-min total | 11.0 |"
has "never-ran: queue wait counts only jobs that ran" "$O" "| job queue wait p50 / p90 / max (s) | 10 / 30 / 30 |"
has "never-ran: two cancelled-in-queue jobs reported" "$O" "| jobs cancelled before a runner took them | 2 |"
has "never-ran: cancelled jobs without a REST answer are counted" "$O" "| cancelled jobs judged without a REST answer | 3 |"

mk "$TMP/skip" "[$(jb a success 10:00:00 10:00:10 10:10:10),$(jb s skipped 10:00:00 10:05:00 10:05:00)]"
O=$(bash "$SCRIPT" --data-dir "$TMP/skip" "${M20[@]}" 2>&1)
has "skipped job: no queue wait" "$O" "| job queue wait p50 / p90 / max (s) | 10 / 10 / 10 |"

mk "$TMP/cap" "[$(jb x success 10:00:00 10:00:00 11:00:00)]"
O=$(bash "$SCRIPT" --data-dir "$TMP/cap" --now 2026-10-20T10:30:00Z --days 1 2>&1)
has "now cap: runner-min stops at --now" "$O" "| runner-min total | 30.0 |"

mk "$TMP/hour" "[$(jb x success 10:00:00 10:00:00 11:00:00)]"
O=$(bash "$SCRIPT" --data-dir "$TMP/hour" "${M20[@]}" --hourly 2>&1)
has "hour boundary: the starting hour counts the job" "$O" "| 2026-10-20T10:00:00Z | 1 |"
has "hour boundary: the next hour does not" "$O" "| 2026-10-20T11:00:00Z | 0 |"
mk "$TMP/hour3" "[$(jb x success 10:00:00 10:00:00 11:00:00),$(jb y success 10:00:00 10:00:00 11:00:00),$(jb z success 10:00:00 10:00:00 11:00:00),$(jb w success 10:00:00 10:00:00 11:30:00)]"
O=$(bash "$SCRIPT" --data-dir "$TMP/hour3" "${M20[@]}" --hourly 2>&1)
has "hour boundary: three endings at once leave one in the next hour" "$O" "| 2026-10-20T11:00:00Z | 1 |"

O=$(bash "$SCRIPT" --data-dir "$TMP/hour" --now 2026-10-20T12:00:00Z --days .5 2>&1); eq "--days .5 exits 0" "$?" "0"
has "--days .5 is read as 0.5" "$O" "(0.5 days)"
O=$(bash "$SCRIPT" --data-dir "$TMP/hour" --now 2026-10-20T12:00:00Z --days 08 2>&1); eq "--days 08 exits 0" "$?" "0"
has "--days 08 is read as 8" "$O" "(8 days)"
bash "$SCRIPT" --data-dir "$TMP/hour" "${M20[@]}" --top 08 >/dev/null 2>&1; eq "--top 08 exits 0" "$?" "0"

mkdir -p "$TMP/guard"
jq -n '
  def hhmm($i): ($i | tostring | if length < 2 then "0" + . else . end);
  [range(0; 12) as $i | ("2026-10-20T10:\(hhmm($i)):00Z") as $c
    | {id: (100 + $i), node_id: "n\($i)", name: "CI", event: "push", status: "completed",
       conclusion: (if $i < 4 then "cancelled" else "success" end), created_at: $c, run_started_at: $c,
       updated_at: (if $i < 4 then ["2026-10-20T10:05:00Z", "2026-10-20T10:05:30Z", "2026-10-20T10:06:00Z", "2026-10-20T10:07:00Z"][$i] else $c end),
       head_sha: "s\($i)", head_branch: "b1", run_attempt: (if $i == 8 or $i == 9 then 2 else 1 end), pull_requests: []}]
  + [range(0; 3) as $i | ("2026-10-20T11:\(hhmm($i)):00Z") as $c
    | {id: (200 + $i), node_id: "m\($i)", name: "CI", event: "push", status: "completed", conclusion: "success",
       created_at: $c, run_started_at: $c, updated_at: $c, head_sha: "t\($i)", head_branch: "b2", run_attempt: 1, pull_requests: []}]' > "$TMP/guard/runs.json"
echo '[]' > "$TMP/guard/jobs.json"
O=$(bash "$SCRIPT" --data-dir "$TMP/guard" "${M20[@]}" 2>&1)
has "guardrail: runs per hour is information (decision 850)" "$O" "| runs per hour, max | 12 (2026-10-20T10:00:00Z) | 150 | info |"
has "guardrail: runs per rolling 24 h is information" "$O" "| runs per rolling 24 h, max | 15 | 1500 | info |"
has "guardrail: cancels per rolling 10 min is information" "$O" "| cancels per rolling 10 min, max | 4 | 30 | info |"
has "guardrail: reruns per hour is information" "$O" "| reruns per hour, max | 2 (2026-10-20T10:00:00Z) | 10 | info |"
has "guardrail: runs per branch per day is information, not OVER" "$O" "| runs per branch per day, max | 12 (b1 2026-10-20) | 6 | info |"
has "guardrail: branch-days over the line" "$O" "| branch-days over 6 runs | 1 | - | - |"
has "guardrail: no concurrent jobs reads OK" "$O" "| concurrent jobs, now (running + queued) | 0 | 499 | OK |"
has "guardrail: no startup_failure run prints 0 as info" "$O" "| GitHub refusals (startup_failure runs) | 0 | 0 | info |"

mk "$TMP/conc" "[$(for i in $(seq 1 500); do printf '{"run_id":1,"name":"j%s","status":"queued","conclusion":null,"created_at":"2026-10-20T11:00:00Z","started_at":null,"completed_at":null},' "$i"; done)$(printf '{"run_id":1,"name":"j501","status":"queued","conclusion":null,"created_at":"2026-10-20T11:00:00Z","started_at":null,"completed_at":null}')]"
O=$(bash "$SCRIPT" --data-dir "$TMP/conc" "${M20[@]}" 2>&1)
has "concurrent jobs: 501 queued reads OVER" "$O" "| concurrent jobs, now (running + queued) | 501 | 499 | OVER |"
jq 'map(select(.name != "j501"))' "$TMP/conc/jobs.json" > "$TMP/conc/j500.json"; mv "$TMP/conc/j500.json" "$TMP/conc/jobs.json"
O=$(bash "$SCRIPT" --data-dir "$TMP/conc" "${M20[@]}" 2>&1)
has "concurrent jobs: 500 queued reads OVER (500 or more)" "$O" "| concurrent jobs, now (running + queued) | 500 | 499 | OVER |"
jq 'map(select(.name != "j500"))' "$TMP/conc/jobs.json" > "$TMP/conc/j499.json"; mv "$TMP/conc/j499.json" "$TMP/conc/jobs.json"
O=$(bash "$SCRIPT" --data-dir "$TMP/conc" "${M20[@]}" 2>&1)
has "concurrent jobs: 499 queued reads OK" "$O" "| concurrent jobs, now (running + queued) | 499 | 499 | OK |"
mk "$TMP/queued-started" "[$(for i in $(seq 1 499); do printf '{"run_id":1,"name":"j%s","status":"queued","conclusion":null,"created_at":"2026-10-20T11:00:00Z","started_at":"2026-10-20T11:00:02Z","completed_at":null},' "$i"; done)$(printf '{"run_id":1,"name":"j500","status":"queued","conclusion":null,"created_at":"2026-10-20T11:00:00Z","started_at":"2026-10-20T11:00:02Z","completed_at":null}')]"
O=$(bash "$SCRIPT" --data-dir "$TMP/queued-started" "${M20[@]}" 2>&1)
has "concurrent jobs: 500 queued jobs that carry a startedAt read OVER" "$O" "| concurrent jobs, now (running + queued) | 500 | 499 | OVER |"
mk "$TMP/drained" "[$(for i in $(seq 1 501); do printf '%s,' "$(jb "j$i" success 10:00:00 10:00:00 10:20:00)"; done | sed 's/,$//')]"
O=$(bash "$SCRIPT" --data-dir "$TMP/drained" "${M20[@]}" 2>&1)
has "concurrent jobs: a drained burst of 501 reads OK now" "$O" "| concurrent jobs, now (running + queued) | 0 | 499 | OK |"
mk "$TMP/refuse-late" '[]'
jq 'map(.conclusion = "startup_failure" | .created_at = "2026-10-20T08:00:00Z" | .updated_at = "2026-10-20T11:30:00Z")' "$TMP/refuse-late/runs.json" > "$TMP/refuse-late/r.json"; mv "$TMP/refuse-late/r.json" "$TMP/refuse-late/runs.json"
O=$(bash "$SCRIPT" --data-dir "$TMP/refuse-late" --now 2026-10-20T12:00:00Z --hours 2 2>&1)
has "startup_failure: a run created before the window that ended inside it is counted, as info" "$O" "| GitHub refusals (startup_failure runs) | 1 | 0 | info |"
mk "$TMP/refuse" '[]'
jq 'map(.conclusion = "startup_failure")' "$TMP/refuse/runs.json" > "$TMP/refuse/r.json"; mv "$TMP/refuse/r.json" "$TMP/refuse/runs.json"
O=$(bash "$SCRIPT" --data-dir "$TMP/refuse" "${M20[@]}" 2>&1)
has "startup_failure: a run in the window is information, never OVER" "$O" "| GitHub refusals (startup_failure runs) | 1 | 0 | info |"
O=$(bash "$SCRIPT" --data-dir "$TMP/refuse" --now 2026-10-20T13:00:00Z --hours 2 2>&1)
has "startup_failure: a run before the window is not counted" "$O" "| GitHub refusals (startup_failure runs) | 0 | 0 | info |"

capjobs() {
  jq -n --argjson n "$1" --argjson q "$2" '
    [range(0; $n) as $i | {run_id: 1, name: "r\($i)", status: "completed", conclusion: "success", created_at: "2026-10-20T09:59:50Z", started_at: "2026-10-20T10:00:00Z", completed_at: "2026-10-20T10:30:00Z", rest: true}]
    + [range(0; $q) as $i | {run_id: 1, name: "q\($i)", status: "completed", conclusion: "success", created_at: "2026-10-20T10:00:00Z", started_at: "2026-10-20T10:30:00Z", completed_at: "2026-10-20T10:40:00Z", rest: true}]'
}
CAP=(--cap-check --hours 1 --now 2026-10-20T11:00:00Z)
mk "$TMP/cap-pass" "$(capjobs 65 0)"
O=$(bash "$SCRIPT" --data-dir "$TMP/cap-pass" "${CAP[@]}" 2>&1); RC=$?
has "cap-check PASS: verdict" "$O" "Verdict: PASS"
has "cap-check PASS: says the queue evidence is a lower bound" "$O" "queue is a lower bound"
has "cap-check PASS: per-minute row" "$O" "| 2026-10-20T10:00:00Z | 65 | 0 |"
eq "cap-check PASS: exit 0" "$RC" "0"
mk "$TMP/cap-fail" "$(capjobs 60 10)"
O=$(bash "$SCRIPT" --data-dir "$TMP/cap-fail" "${CAP[@]}" 2>&1); RC=$?
has "cap-check FAIL: verdict" "$O" "Verdict: FAIL"
has "cap-check FAIL: per-minute row" "$O" "| 2026-10-20T10:00:00Z | 60 | 10 |"
eq "cap-check FAIL: exit 1" "$RC" "1"
mk "$TMP/cap-cq" "$(jq -n --argjson r "$(capjobs 60 0)" '$r + [range(0; 10) as $i | {run_id: 1, name: "c\($i)", status: "completed", conclusion: "cancelled", created_at: "2026-10-20T10:00:00Z", started_at: "2026-10-20T10:00:00Z", completed_at: "2026-10-20T10:30:00Z", rest: true, ran: false}]')"
O=$(bash "$SCRIPT" --data-dir "$TMP/cap-cq" "${CAP[@]}" 2>&1); RC=$?
has "cap-check FAIL: jobs cancelled while queued count as queued demand" "$O" "| 2026-10-20T10:00:00Z | 60 | 10 |"
eq "cap-check FAIL with cancelled-while-queued jobs: exit 1" "$RC" "1"
mk "$TMP/cap-inc" "$(capjobs 10 0)"
O=$(bash "$SCRIPT" --data-dir "$TMP/cap-inc" "${CAP[@]}" 2>&1); RC=$?
has "cap-check INCONCLUSIVE: verdict" "$O" "Verdict: INCONCLUSIVE"
eq "cap-check INCONCLUSIVE: exit 0" "$RC" "0"
bash "$SCRIPT" --data-dir "$TMP/cap-inc" --days 1 --hours 1 >/dev/null 2>&1; eq "--days with --hours exits 2" "$?" "2"

mkdir -p "$TMP/mf"
echo '[]' > "$TMP/mf/runs.json"; echo '[]' > "$TMP/mf/jobs.json"
echo '[{"number":101,"merged_at":"2026-10-20T10:00:00Z","commits":5,"rounds":2,"truncated":false},{"number":102,"merged_at":"2026-10-20T10:30:00Z","commits":1,"rounds":0,"truncated":false},{"number":103,"merged_at":"2026-10-20T11:00:00Z","commits":3,"rounds":1,"truncated":false},{"number":104,"merged_at":"2026-10-10T11:00:00Z","commits":3,"rounds":9,"truncated":false}]' > "$TMP/mf/prs.json"
O=$(bash "$SCRIPT" --data-dir "$TMP/mf" "${M20[@]}" 2>&1)
has "merge-forward: PR merged after two rounds prints 2" "$O" "| #101 | 2 |"
has "merge-forward: merged PRs in the window" "$O" "| PRs merged in the window | 3 |"
has "merge-forward: PRs that needed a round" "$O" "| PRs merged after at least one round | 2 (66.7%) |"
has "merge-forward: rounds mean / median / max" "$O" "| rounds per merged PR mean / median / max | 1.0 / 1 / 2 |"
case "$O" in *"#104"*) fail "merge-forward: out-of-window PR listed";; *) pass "merge-forward: out-of-window PR not listed";; esac
case "$O" in *"#102"*) fail "merge-forward: zero-round PR listed as offender";; *) pass "merge-forward: zero-round PR not an offender";; esac
O=$(bash "$SCRIPT" --data-dir "$TMP/never" "${M20[@]}" 2>&1)
has "merge-forward: a dataset without prs.json says not measured" "$O" "Not measured"

LIVE="$HERE/fixtures/ci-metrics-live"
mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" <<'GH'
#!/usr/bin/env bash
echo "$*" >> "$GH_LOG"
case "$*" in
  "api graphql"*"search("*) if [ -n "${GH_PRS:-}" ]; then cat "$GH_PRS"; else echo '{"data":{"search":{"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":[]}}}'; fi;;
  "api graphql"*) if [ -n "${GH_GQL:-}" ]; then cat "$GH_GQL"; else echo "GRAPHQL CALLED" >&2; exit 1; fi;;
  *"/actions/runs/"*"/jobs"*) cat "$GH_REST_JOBS";;
  *"/actions/runs?"*) cat "$GH_RUNS";;
  *) exit 1;;
esac
GH
chmod +x "$TMP/bin/gh"
export CI_METRICS_PACE=0

echo '[{"workflow_runs":[]}]' > "$TMP/empty-runs.json"
: > "$TMP/gh-empty.log"
O=$(PATH="$TMP/bin:$PATH" GH_LOG="$TMP/gh-empty.log" GH_RUNS="$TMP/empty-runs.json" bash "$SCRIPT" --days 1 --now 2026-10-20T12:00:00Z 2>&1); RC=$?
eq "empty window: exit code" "$RC" "0"
has "empty window: zero runs" "$O" "| runs | 0 |"
eq "empty window: no GraphQL jobs call" "$(grep -c 'ids\[\]' "$TMP/gh-empty.log")" "0"
has "default repo is the org slug" "$(cat "$TMP/gh-empty.log")" "repos/yotamleo-org/Himmel/actions/runs?"

: > "$TMP/gh-live.log"
O=$(PATH="$TMP/bin:$PATH" GH_LOG="$TMP/gh-live.log" GH_RUNS="$LIVE/runs-page.json" GH_GQL="$LIVE/graphql.json" GH_REST_JOBS="$LIVE/rest-jobs.json" \
  bash "$SCRIPT" --days 0.04 --now 2026-10-20T05:45:00Z 2>&1); RC=$?
eq "live run: exit code" "$RC" "0"
has "live run: GraphQL asked for the run's node id" "$(cat "$TMP/gh-live.log")" "ids[]=WFR_kwLOS8WKNM8AAAAJKutYBA"
has "live run: REST jobs read for the cancelled run" "$(cat "$TMP/gh-live.log")" "repos/yotamleo-org/Himmel/actions/runs/39374772228/jobs"
has "live run: 50 jobs" "$O" "| jobs | 50 |"
has "live run: runner-min from the 20 jobs that ran (2298 s)" "$O" "| runner-min total | 38.3 |"
has "live run: queue wait from the job's own created_at" "$O" "| job queue wait p50 / p90 / max (s) | 2 / 2 / 2 |"
has "live run: 5 cancelled-in-queue jobs" "$O" "| jobs cancelled before a runner took them | 5 |"

jq -n '{data: {search: {issueCount: 2, pageInfo: {hasNextPage: false, endCursor: null}, nodes: [
  {number: 7, mergedAt: "2026-10-20T05:00:00Z", commits: {totalCount: 4, nodes: [{commit: {parents: {totalCount: 1}}}, {commit: {parents: {totalCount: 2}}}, {commit: {parents: {totalCount: 1}}}, {commit: {parents: {totalCount: 2}}}]}},
  {number: 8, mergedAt: "2026-10-20T05:30:00Z", commits: {totalCount: 1, nodes: [{commit: {parents: {totalCount: 1}}}]}}]}}}' > "$TMP/prs-page.json"
: > "$TMP/gh-prs.log"
rc=0
O=$(PATH="$TMP/bin:$PATH" GH_LOG="$TMP/gh-prs.log" GH_RUNS="$LIVE/runs-page.json" GH_GQL="$LIVE/graphql.json" GH_REST_JOBS="$LIVE/rest-jobs.json" GH_PRS="$TMP/prs-page.json" \
  bash "$SCRIPT" --days 0.04 --now 2026-10-20T05:45:00Z --keep "$TMP/kept" 2>&1) || rc=$?
eq "merged-PR fetch: the --keep run exits 0" "$rc" "0"
has "merged-PR fetch: PR 7 shows its two rounds" "$O" "| #7 | 2 |"
has "merged-PR fetch: two merged PRs" "$O" "| PRs merged in the window | 2 |"
eq "merged-PR fetch: --keep saves prs.json" "$(jq -c 'map([.number, .rounds])' "$TMP/kept/prs.json")" "[[7,2],[8,0]]"
has "merged-PR fetch: search is limited to merged PRs of the repo inside the window, both ends" "$(cat "$TMP/gh-prs.log")" "s=is:pr is:merged repo:yotamleo-org/Himmel merged:2026-10-20T04:47:24Z..2026-10-20T05:45:00Z"
case "$O" in *"API cap"*"merge-forward"*) fail "merged-PR fetch: no cap warning under 1000 results";; *) pass "merged-PR fetch: no cap warning under 1000 results";; esac

jq '.data.search.issueCount = 1000' "$TMP/prs-page.json" > "$TMP/prs-page-cap.json"
rc=0
O=$(PATH="$TMP/bin:$PATH" GH_LOG="$TMP/gh-prs.log" GH_RUNS="$LIVE/runs-page.json" GH_GQL="$LIVE/graphql.json" GH_REST_JOBS="$LIVE/rest-jobs.json" GH_PRS="$TMP/prs-page-cap.json" \
  bash "$SCRIPT" --days 0.04 --now 2026-10-20T05:45:00Z 2>&1) || rc=$?
eq "merged-PR fetch: the cap-warning run exits 0" "$rc" "0"
has "merged-PR fetch: 1000 results warns the window is truncated" "$O" "WARN merged PRs search returned 1000 results"

mkdir -p "$TMP/nosleep"; printf '#!/bin/sh\nexit 0\n' > "$TMP/nosleep/sleep"; chmod +x "$TMP/nosleep/sleep"
# shellcheck disable=SC2016
printf '#!/bin/sh\nPATH=${PATH#"%s":}\nexec timeout "$@"\n' "$TMP/nosleep" > "$TMP/nosleep/timeout"; chmod +x "$TMP/nosleep/timeout"
echo 'not json' > "$TMP/prs-bad.json"
rc=0
O=$(PATH="$TMP/nosleep:$TMP/bin:$PATH" GH_LOG="$TMP/gh-prs.log" GH_RUNS="$LIVE/runs-page.json" GH_GQL="$LIVE/graphql.json" GH_REST_JOBS="$LIVE/rest-jobs.json" GH_PRS="$TMP/prs-bad.json" \
  bash "$SCRIPT" --days 0.04 --now 2026-10-20T05:45:00Z --keep "$TMP/kept" 2>&1) || rc=$?
eq "merged-PR fetch: a failed fetch leaves the run successful" "$rc" "0"
has "merged-PR fetch: a failed fetch is reported as not measured" "$O" "Not measured"
eq "merged-PR fetch: --keep drops the stale prs.json after a failed fetch" "$([ -e "$TMP/kept/prs.json" ] && echo present || echo absent)" "absent"

jq '.data.search.pageInfo = {hasNextPage: true, endCursor: "CUR"}' "$TMP/prs-page.json" > "$TMP/prs-page-loop.json"
rc=0
O=$(PATH="$TMP/bin:$PATH" GH_LOG="$TMP/gh-prs.log" GH_RUNS="$LIVE/runs-page.json" GH_GQL="$LIVE/graphql.json" GH_REST_JOBS="$LIVE/rest-jobs.json" GH_PRS="$TMP/prs-page-loop.json" \
  timeout 60 bash "$SCRIPT" --days 0.04 --now 2026-10-20T05:45:00Z 2>&1) || rc=$?
eq "merged-PR fetch: a cursor that does not advance ends the run (no timeout kill)" "$rc" "0"
has "merged-PR fetch: a cursor that does not advance stops the fetch" "$O" "pagination did not advance"

: > "$TMP/gh-capcheck.log"
O=$(PATH="$TMP/bin:$PATH" GH_LOG="$TMP/gh-capcheck.log" GH_RUNS="$LIVE/runs-page.json" GH_GQL="$LIVE/graphql.json" GH_REST_JOBS="$LIVE/rest-jobs.json" GH_PRS="$TMP/prs-page.json" \
  bash "$SCRIPT" --days 0.04 --now 2026-10-20T05:45:00Z --cap-check 2>&1)
has "cap check: the run reaches its verdict" "$O" "Verdict:"
eq "cap check: no merged-PR search is made" "$(grep -c 'is:pr is:merged' "$TMP/gh-capcheck.log")" "0"

FX="$TMP/fx"; mkdir -p "$FX/scripts/eval" "$FX/scripts/lib" "$TMP/pbin"
git -C "$FX" init -q
cp "$SCRIPT" "$FX/scripts/eval/ci-metrics.sh"
for lib in "$HERE"/../lib/*.sh; do
  [ "${lib##*/}" != gh-read.sh ] || continue
  ln -s "$lib" "$FX/scripts/lib/${lib##*/}"
done
printf '. %q\n_ghr_fetch() { printf "fixture_read\\nfixture_read2\\nend"; }\n' "$HERE/../lib/gh-read.sh" > "$FX/scripts/lib/gh-read.sh"
cat > "$TMP/pbin/gh" <<GH
#!/usr/bin/env bash
bucket=core; case "\$*" in "api graphql"*) bucket=graphql ;; esac
if [ "\${GH_TOKEN:-}" = fixture_main ] || grep -q "\$bucket" "\$HIMMEL_QUOTA_DIR/quota.tsv" 2>/dev/null; then echo "gh: API rate limit exceeded for user ID 1." >&2; exit 1; fi
exec "$TMP/bin/gh" "\$@"
GH
chmod +x "$TMP/pbin/gh"
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "$1" >> "%s/slept"\nrm -f "%s/quota/quota.tsv"\n' "$TMP" "$TMP" > "$TMP/qsleep.sh"; chmod +x "$TMP/qsleep.sh"
now=$(date +%s)

: > "$TMP/gh-pool.log"
O=$(PATH="$TMP/nosleep:$TMP/pbin:$PATH" GH_TOKEN=fixture_main GH_LOG="$TMP/gh-pool.log" GH_RUNS="$LIVE/runs-page.json" GH_GQL="$LIVE/graphql.json" GH_REST_JOBS="$LIVE/rest-jobs.json" \
  bash "$FX/scripts/eval/ci-metrics.sh" --days 0.04 --now 2026-10-20T05:45:00Z 2>&1); RC=$?
eq "pool: a refused main token still completes the run" "$RC" "0"
has "pool: the report is complete" "$O" "| jobs | 50 |"

printf 'main\tcore\t0\t5000\t%s\t%s\tok\nread\tcore\t0\t5000\t%s\t%s\tok\nread2\tcore\t0\t5000\t%s\t%s\tok\n' \
  "$((now + 600))" "$now" "$((now + 700))" "$now" "$((now + 800))" "$now" > "$TMP/quota/quota.tsv"
rm -f "$TMP/slept"
O=$(PATH="$TMP/nosleep:$TMP/pbin:$PATH" CI_METRICS_SLEEP="$TMP/qsleep.sh" GH_LOG="$TMP/gh-pool.log" GH_RUNS="$LIVE/runs-page.json" GH_GQL="$LIVE/graphql.json" GH_REST_JOBS="$LIVE/rest-jobs.json" \
  bash "$FX/scripts/eval/ci-metrics.sh" --days 0.04 --now 2026-10-20T05:45:00Z 2>&1); RC=$?
eq "quota low: the run waits and completes, not dying" "$RC" "0"
has "quota low: the report is complete" "$O" "| jobs | 50 |"
has "quota low: it said it was waiting for the reset" "$O" "waiting"
eq "quota low: the wait is the earliest reset (about 600 s)" "$(awk 'NR == 1 && $1 >= 590 && $1 <= 610 { print "ok" }' "$TMP/slept")" "ok"

now=$(date +%s)
printf 'read\tgraphql\t0\t5000\t%s\t%s\tok\n' "$((now + 300))" "$now" > "$TMP/quota/quota.tsv"
rm -f "$TMP/slept"
O=$(PATH="$TMP/nosleep:$TMP/pbin:$PATH" CI_METRICS_SLEEP="$TMP/qsleep.sh" GH_LOG="$TMP/gh-pool.log" GH_RUNS="$LIVE/runs-page.json" GH_GQL="$LIVE/graphql.json" GH_REST_JOBS="$LIVE/rest-jobs.json" \
  bash "$FX/scripts/eval/ci-metrics.sh" --days 0.04 --now 2026-10-20T05:45:00Z 2>&1); RC=$?
eq "graphql quota low: the run completes" "$RC" "0"
eq "graphql quota low: the wait is the GraphQL reset (about 300 s)" "$(awk 'NR == 1 && $1 >= 290 && $1 <= 310 { print "ok" }' "$TMP/slept")" "ok"

now=$(date +%s)
printf 'main\tcore\t300\t5000\t%s\t%s\tok\nread\tcore\t300\t5000\t%s\t%s\tok\nread2\tcore\t300\t5000\t%s\t%s\tok\n' \
  "$((now + 600))" "$now" "$((now + 700))" "$now" "$((now + 800))" "$now" > "$TMP/quota/quota.tsv"
rm -f "$TMP/slept"
O=$(PATH="$TMP/nosleep:$TMP/pbin:$PATH" GHQ_SCAN_FLOOR=abc CI_METRICS_SLEEP="$TMP/qsleep.sh" GH_LOG="$TMP/gh-pool.log" GH_RUNS="$LIVE/runs-page.json" GH_GQL="$LIVE/graphql.json" GH_REST_JOBS="$LIVE/rest-jobs.json" \
  bash "$FX/scripts/eval/ci-metrics.sh" --days 0.04 --now 2026-10-20T05:45:00Z 2>&1); RC=$?
eq "a non-numeric GHQ_SCAN_FLOOR: the run completes" "$RC" "0"
eq "a non-numeric GHQ_SCAN_FLOOR reads as 500: 300 waits for the reset (about 600 s)" "$(awk 'NR == 1 && $1 >= 590 && $1 <= 610 { print "ok" }' "$TMP/slept")" "ok"

echo "ci-metrics: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
