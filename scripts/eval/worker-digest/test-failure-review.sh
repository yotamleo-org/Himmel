#!/usr/bin/env bash
# selector: tree-scan
# scripts/eval/worker-digest/test-failure-review.sh - hermetic suite for the daily failure review.
# shellcheck disable=SC2016,SC2034  # check() evals single-quoted asserts that read these vars
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=/dev/null
. "$HERE/../../lib/portable-timeout.sh"
CAD="$HERE/failure-review-cadence.sh"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/failure-review-test.XXXXXX")" || { echo "test-failure-review: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT
touch "$TMP/go"
export HIMMEL_FAILURE_ROUTES_GO="$TMP/go"
jq '.min_workers = 1 | del(.max_new, .stuck_workers)' "$HERE/failure-routes.table.json" >"$TMP/table-low.json"
FRV="$TMP/frv.py"
cat >"$FRV" <<EOF0
import runpy, sys
args = sys.argv[1:]
if "--table" not in args:
    args += ["--table", "$TMP/table-low.json"]
sys.argv = ["$HERE/failure_review.py"] + args
runpy.run_path("$HERE/failure_review.py", run_name="__main__")
EOF0
export TZ=UTC
export HOME="$TMP/home"; mkdir -p "$HOME"
export HIMMEL_WORKER_SESSION_FAILURES_LEDGER="$TMP/never-ledger.jsonl"
export HIMMEL_FAILURE_ROUTES_LOG="$TMP/never-log.jsonl"
export HIMMEL_FAILURE_ROUTES_STATE="$TMP/never-state.json"
export HIMMEL_FAILURE_INBOX="$TMP/never-inbox.md"
export HIMMEL_FAILURE_REVIEW_DIR="$TMP/never-review"
export HIMMEL_EVAL_RUNS_LEDGER="$TMP/never-runs.jsonl"
export HIMMEL_EVAL_CHANGES_LEDGER="$TMP/never-changes.jsonl"
export FAILURE_REVIEW_NOTIFY_CMD="$TMP/stub/notify"
export FAILURE_REVIEW_FRICTION_CMD=""
export JIRA_PROJECT_KEY=HIMMEL
export CADENCE_ALERT_STREAK_DIR="$TMP/skip-streak"
export CADENCE_ALERT_FILE="$TMP/cadence-alerts.log" CADENCE_ALERT_DEDUPE_DIR="$TMP/alert-sent" CADENCE_ALERT_SEND_CMD="$TMP/stub/notify" CADENCE_ALERT_SEND_FAILED_MARK="$TMP/alert-send-failed"
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
BOUND=30
exec 3>&1
hung() { if [ "$1" = 124 ]; then FAIL=$((FAIL + 1)); echo "  FAIL $2 hit the ${BOUND}s bound (rc 124): the notify lock is held or deadlocked" >&3; fi; }
NOW=2026-10-07T12:00:00Z
DAY=2026-10-07

STUB="$TMP/stub"; mkdir -p "$STUB"
printf '#!/usr/bin/env bash\nexit 0\n' >"$STUB/backfill-noop"; chmod +x "$STUB/backfill-noop"
export FAILURE_REVIEW_BACKFILL="$STUB/backfill-noop"
export FAILURE_REVIEW_SLOW_TESTS="$STUB/backfill-noop"
export WORKER_SESSION_DIGEST_STATE_DIR="$TMP/never-digest-state"
cat >"$STUB/jira" <<'EOF'
#!/usr/bin/env bash
d="$(dirname "$0")"
printf '%s\n' "$*" >>"$d/calls.log"
op="$1"; shift
case "$op" in
  list) [ -f "$d/list.fail" ] && { cat "$d/list.fail" >&2; exit 1; }; cat "$d/list.out" 2>/dev/null; exit 0 ;;
  create) n=$(( $(cat "$d/n" 2>/dev/null || echo 9000) + 1 )); echo "$n" >"$d/n"; echo "Created ACME-$n" ;;
  comment) echo "Comment added to $1" ;;
  *) exit 9 ;;
esac
EOF
cat >"$STUB/notify" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$(dirname "$0")/notify.log"
printf '%s\n' "${HIMMEL_ALERT_KIND-unset}" >>"$(dirname "$0")/notify.kind"
EOF
cat >"$STUB/route-notify" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$(dirname "$0")/route-notify.log"
EOF
chmod +x "$STUB/jira" "$STUB/notify" "$STUB/route-notify"
export FAILURE_ROUTER_NOTIFY_CMD="$STUB/route-notify"
calls() { if [ -f "$STUB/calls.log" ]; then grep -c "^$1 " "$STUB/calls.log"; else echo 0; fi; }
sends() { if [ -f "$STUB/notify.log" ]; then grep -c . "$STUB/notify.log"; else echo 0; fi; }

SEQ=0
row() {
  SEQ=$((SEQ + 1))
  jq -nc --arg worker "$2" --arg cls "$3" --argjson ir "${4:-0}" --arg ts "${5:-2026-10-07T08:00:00Z}" \
    --arg sid "$(printf '4713c1a5-0000-4000-8000-%012d' "$SEQ")" '
    {v:1, ts:$ts, host:"h", source:"scripts/eval/worker-digest/worker_ledger.py", kind:"leg-failure", session:$sid,
     leg:$worker, console:"c", ticket:"ACME-4713", pr:2030, agent:{id:"main", role:"leg", kind:"k", model:"claude-opus-5-5"},
     class:$cls, failure:($cls | split("/")[0]), count:1, identical_retry:$ir, recovered:false,
     first_ts:1, last_ts:2, tool_call_ids:["t"]} + (if ($cls | startswith("denied/")) then {stopped:true} else {} end)' >>"$1"
}
review() {
  local d="$1"; shift
  timeout "$BOUND" python3 "$FRV" --ledger "$d/ledger.jsonl" --state "$d/state.json" --log "$d/log.jsonl" --inbox "$d/inbox.md" \
    --out-dir "$d/out" --now "$NOW" --jira-bin "$STUB/jira" "$@"
  local rc=$?
  hung "$rc" "review $(basename "$d")"
  return "$rc"
}
digest() { cat "$1/out/failure-review-$DAY.md" 2>/dev/null; }

echo "0. RED guard: the review and its cadence exist"
check "failure_review.py is present" '[ -f "$FRV" ]'
check "failure-review-cadence.sh is present" '[ -f "$CAD" ]'

echo "1. a zero-failure day writes \"no failures\" and sends nothing"
C1="$TMP/c1"; mkdir -p "$C1"; : >"$C1/ledger.jsonl"
row "$C1/ledger.jsonl" N100 denied/guard-x 1 2026-10-01T08:00:00Z
review "$C1" >"$C1/run.out" 2>&1 || bad "review exits 0 on a zero-failure day: $(head -c 300 "$C1/run.out")"
check "the digest is written for the day" '[ -f "$C1/out/failure-review-$DAY.md" ]'
check "it says no failures" 'digest "$C1" | grep -q "no failures in the last 24 h"'
check "nothing is sent" '[ "$(sends)" = 0 ]'
check "no Jira call" '[ "$(calls list)" = 0 ] && [ "$(calls create)" = 0 ]'

echo "2. the default run is the router's dry-run"
C2="$TMP/c2"; mkdir -p "$C2"
row "$C2/ledger.jsonl" N100 denied/guard-pr-check-literal 1
row "$C2/ledger.jsonl" N200 denied/guard-pr-check-literal 2
review "$C2" >"$C2/run.out" 2>&1 || bad "dry-run review exits 0: $(head -c 300 "$C2/run.out")"
check "no Jira call at all, the search included" '[ ! -f "$STUB/calls.log" ]'
check "no router state, log or inbox written" '[ ! -e "$C2/state.json" ] && [ ! -e "$C2/log.jsonl" ] && [ ! -e "$C2/inbox.md" ]'
check "the digest names the mode dry-run" 'digest "$C2" | grep -q "mode: dry-run"'
check "the digest shows the would-be routing" 'digest "$C2" | grep -q "would-file denied/guard-pr-check-literal"'
check "the top classes list the class with its workers" 'digest "$C2" | grep -q "denied/guard-pr-check-literal: 2 rows, workers N100, N200"'
check "the header names the 24 h window and the routing names the 14 d one" 'digest "$C2" | grep -q "^- window: .* (24 h), mode: dry-run" && digest "$C2" | grep -q "would-file denied/guard-pr-check-literal (workers 2 in 14 d)"'

echo "a live search error is said with its cause in the digest"
C3e="$TMP/c3e"; mkdir -p "$C3e"; cp "$C2/ledger.jsonl" "$C3e/ledger.jsonl"
echo "JIRA_BASE_URL is not set" >"$STUB/list.fail"
review "$C3e" --live >"$C3e/run.out" 2>&1
rc3e=$?
rm -f "$STUB/list.fail"
dig3e="$(digest "$C3e")"
check "the digest names the search error and its cause once" '[ "$rc3e" -eq 0 ] && grep -q "^- skipped, search-error: JIRA_BASE_URL is not set: denied/guard-pr-check-literal$" <<<"$dig3e"'

echo "3. --live routes through the router and sends one line"
C3="$TMP/c3"; mkdir -p "$C3"; cp "$C2/ledger.jsonl" "$C3/ledger.jsonl"
s0="$(sends)"
review "$C3" --live >"$C3/run.out" 2>&1 || bad "live review exits 0: $(head -c 300 "$C3/run.out")"
check "exactly one create through the stub" '[ "$(calls create)" = 1 ]'
check "the digest says what was filed" 'digest "$C3" | grep -q "filed denied/guard-pr-check-literal ACME-9001"'
check "the digest names the mode live" 'digest "$C3" | grep -q "mode: live"'
check "one Telegram line, naming the routing" '[ "$(sends)" = "$((s0 + 1))" ] && tail -n 1 "$STUB/notify.log" | grep -q "1 ticket filed"'
check "the line is one line" '[ "$(tail -n 1 "$STUB/notify.log" | wc -l)" -eq 1 ]'
check "the line is sent under its own kind, failure-review" '[ "$(tail -n 1 "$STUB/notify.kind")" = failure-review ]'
check "a class the router just filed is triaged, not filed again" 'tail -n 1 "$STUB/notify.log" | grep -q "Do: open the digest and triage what the router filed" && ! tail -n 1 "$STUB/notify.log" | grep -q "file a ticket"'
review "$C3" --live >/dev/null 2>&1
check "a rerun routes nothing new: no second ticket, routed none" '[ "$(calls create)" = 1 ] && digest "$C3" | grep -q "routed: none"'

C3k="$TMP/c3k"; mkdir -p "$C3k"; cp "$C2/ledger.jsonl" "$C3k/ledger.jsonl"
n3="$(calls create)"
env -u JIRA_PROJECT_KEY timeout "$BOUND" python3 "$FRV" --ledger "$C3k/ledger.jsonl" --state "$C3k/state.json" --log "$C3k/log.jsonl" --inbox "$C3k/inbox.md" \
  --out-dir "$C3k/out" --now "$NOW" --jira-bin "$STUB/jira" --live >"$C3k/run.out" 2>&1; rc=$?
hung "$rc" "review c3k"
check "a live review with no JIRA_PROJECT_KEY fails closed and says the key is missing" '[ "$rc" = 1 ] && grep -q "JIRA_PROJECT_KEY is required" "$C3k/run.out" && digest "$C3k" | grep -q "router: failed" && [ "$(calls create)" = "$n3" ]'

echo "a --live run before the yes files nothing and repeats no alert"
yes_less() { HIMMEL_FAILURE_ROUTES_GO="$1/go" timeout "$BOUND" python3 "$HERE/failure_review.py" --ledger "$1/ledger.jsonl" --state "$1/state.json" \
  --log "$1/log.jsonl" --inbox "$1/inbox.md" --out-dir "$1/out" --now "$NOW" --jira-bin "$STUB/jira" --live >"$1/run.out" 2>&1; hung "$?" "review $(basename "$1")"; }
CY="$TMP/cy"; mkdir -p "$CY"
for i in 1 2 3; do row "$CY/ledger.jsonl" "N9$i" error/Waiting; done
sy="$(sends)"; ny="$(calls create)"
yes_less "$CY"; yes_less "$CY"
check "the new class is told once and the rerun with its would-file is quiet" '[ "$(sends)" = "$((sy + 1))" ] && digest "$CY" | grep -q "would-file error/Waiting" && [ "$(calls create)" = "$ny" ]'
CZ="$TMP/cz"; mkdir -p "$CZ"
for i in 1 2 3; do row "$CZ/ledger.jsonl" "N9$i" error/Shut; done
printf 'ACME-9200\tTask\tDone\tx\n' >"$STUB/list.out"
sz="$(sends)"
yes_less "$CZ"; yes_less "$CZ"
rm -f "$STUB/list.out"
check "a class with a closed ticket is not told again either" '[ "$(sends)" = "$((sz + 1))" ] && digest "$CZ" | grep -q "recurred-after-done error/Shut ACME-9200"'

echo "4. no daily create cap: a state file that still carries a day's create count holds nothing back"
C4="$TMP/c4"; mkdir -p "$C4"; cp "$C2/ledger.jsonl" "$C4/ledger.jsonl"
printf '{"v":1,"classes":{},"created":{"day":"%s","n":3}}\n' "$DAY" >"$C4/state.json"
review "$C4" --live >"$C4/run.out" 2>&1 || bad "live review over an old state file exits 0"
check "live: the class is filed and the digest has no capped line" '[ "$(calls create)" = 2 ] && digest "$C4" | grep -q "filed denied/guard-pr-check-literal" && ! digest "$C4" | grep -q "capped"'
C4b="$TMP/c4b"; mkdir -p "$C4b"; cp "$C2/ledger.jsonl" "$C4b/ledger.jsonl"
printf '{"v":1,"classes":{},"created":{"day":"%s","n":3}}\n' "$DAY" >"$C4b/state.json"
review "$C4b" >/dev/null 2>&1
check "dry-run: the digest says would-file and has no capped line" 'digest "$C4b" | grep -q "would-file denied/guard-pr-check-literal" && ! digest "$C4b" | grep -q "capped"'
check "an ordinary day's digest has no capped line" '! digest "$C2" | grep -q "capped"'
C4c="$TMP/c4c"; mkdir -p "$C4c"; cp "$C2/ledger.jsonl" "$C4c/ledger.jsonl"
printf '{"v":1,"classes":{"denied/guard-pr-check-literal":{"ticket":"ACME-9100"}},"created":{}}\n' >"$C4c/state.json"
review "$C4c" >/dev/null 2>&1
check "a would-comment decision is not counted as a ticket that would be filed" 'digest "$C4c" | grep -q "would-comment denied/guard-pr-check-literal" && tail -n 1 "$STUB/notify.log" | grep -q "dry run, nothing filed (0 would be)"'
C4d="$TMP/c4d"; mkdir -p "$C4d"; cp "$C2/ledger.jsonl" "$C4d/ledger.jsonl"
cp "$C4c/state.json" "$C4d/state.json"
s4="$(sends)"
printf 'ACME-9100\tTask\tOpen\tsome summary\n' >"$STUB/list.out"
review "$C4d" --live >"$C4d/run.out" 2>&1 || bad "live comment-only review exits 0: $(head -c 300 "$C4d/run.out")"
rm -f "$STUB/list.out"
check "a live run on a class that has a ticket comments on it" 'digest "$C4d" | grep -q "commented denied/guard-pr-check-literal"'
check "a live run that only commented does not tell the operator to triage what the router filed" '[ "$(sends)" = "$((s4 + 1))" ] && ! tail -n 1 "$STUB/notify.log" | grep -q "triage what the router filed"'

echo "5. the two unreliable trajectory signals never reach the digest"
C5="$TMP/c5"; mkdir -p "$C5"
row "$C5/ledger.jsonl" N100 traj/claim-unverified; row "$C5/ledger.jsonl" N200 traj/red-before-green
row "$C5/ledger.jsonl" N100 traj/identical-retry
review "$C5" >/dev/null 2>&1
check "claim-unverified and red-before-green are absent" '! digest "$C5" | grep -Eq "claim-unverified|red-before-green"'
check "the other trajectory signals are listed" 'digest "$C5" | grep -q "traj/identical-retry: 1"'
check "the exclusion is stated" 'digest "$C5" | grep -q "excluded for now"'
C5b="$TMP/c5b"; mkdir -p "$C5b"
row "$C5b/ledger.jsonl" N100 traj/claim-unverified
review "$C5b" >/dev/null 2>&1
check "a day with only the excluded signals is a no-failure day" 'digest "$C5b" | grep -q "no failures in the last 24 h"'

echo "6. new vs recurring; a quiet day sends nothing"
C6="$TMP/c6"; mkdir -p "$C6"
row "$C6/ledger.jsonl" N100 error/Edit 0 2026-10-03T08:00:00Z
row "$C6/ledger.jsonl" N200 error/Edit
s0="$(sends)"
review "$C6" >/dev/null 2>&1
check "a class seen before the window is recurring" 'digest "$C6" | grep -q "error/Edit: 1 rows, workers N200 (recurring)"'
check "a quiet day (no new class, nothing routed) sends nothing" '[ "$(sends)" = "$s0" ]'
row "$C6/ledger.jsonl" N300 blocked/merge-hold
review "$C6" >/dev/null 2>&1
check "a class first seen today is new" 'digest "$C6" | grep -q "blocked/merge-hold: 1 rows, workers N300 (new)"'
check "a new class sends one line naming it" '[ "$(sends)" = "$((s0 + 1))" ] && tail -n 1 "$STUB/notify.log" | grep -q "1 new class first seen today .*: blocked/merge-hold (1 failure)"'
C6p="$TMP/c6p"; mkdir -p "$C6p"
for i in 1 2 3 4 5; do row "$C6p/ledger.jsonl" "N5$i" error/Bash:usage:check-doc-links; done
for i in 1 2 3 4; do row "$C6p/ledger.jsonl" "N6$i" error/Edit; done
for i in 1 2 3; do row "$C6p/ledger.jsonl" "N7$i" blocked/merge-hold; done
row "$C6p/ledger.jsonl" N81 error/Read
review "$C6p" >/dev/null 2>&1
plain="$(tail -n 1 "$STUB/notify.log")"
check "the line is the plain shape" 'printf "%s\n" "$plain" | grep -qE "^failure review $DAY \(dry-run\): 13 failures in 4 classes over 24 h; dry run, nothing filed \([0-9]+ would be\)\. Cause: .* Do: .* Log: $C6p/out/failure-review-$DAY\.md$"'
check "the top three new classes carry their counts" 'printf "%s\n" "$plain" | grep -q "error/Bash:usage:check-doc-links (5 failures), error/Edit (4 failures), blocked/merge-hold (3 failures) and 1 more"'
check "the line gives a next step and drops the word routed" 'printf "%s\n" "$plain" | grep -q "Do: open the digest and file a ticket" && ! printf "%s\n" "$plain" | grep -qi "routed"'
C6d="$TMP/c6d"; mkdir -p "$C6d"
row "$C6d/ledger.jsonl" N400 suite/test-green-again.sh
row "$C6d/ledger.jsonl" N400 suite/test-left-red.sh
jq -c 'if .class == "suite/test-left-red.sh" then . + {final_red:true} else . + {final_red:false} end' "$C6d/ledger.jsonl" >"$C6d/l2" && mv "$C6d/l2" "$C6d/ledger.jsonl"
review "$C6d" >/dev/null 2>&1
rc=$?
check "the suite fixture review exits 0" '[ "$rc" -eq 0 ]'
check "a suite class that went red then green is not new" 'digest "$C6d" | grep -q "suite/test-green-again.sh: 1 rows, workers N400 (recurring)"'
check "a suite class left red at wrap is new" 'digest "$C6d" | grep -q "suite/test-left-red.sh: 1 rows, workers N400 (new)"'
check "only the ended-red class is named as new" 'tail -n 1 "$STUB/notify.log" | grep -q "1 new class first seen today .*: suite/test-left-red.sh (1 failure)\. Do: " && ! tail -n 1 "$STUB/notify.log" | grep -q test-green-again'
C6c="$TMP/c6c"; mkdir -p "$C6c"
row "$C6c/ledger.jsonl" N100 error/Read 0 2026-10-06T11:59:59.500000Z
row "$C6c/ledger.jsonl" N200 error/Read
review "$C6c" >/dev/null 2>&1
check "a row in the last second before the window still makes the class recurring" 'digest "$C6c" | grep -q "error/Read: 1 rows, workers N200 (recurring)"'
printf '#!/usr/bin/env bash\nexit 1\n' >"$STUB/notify-fail"; chmod +x "$STUB/notify-fail"
C6b="$TMP/c6b"; mkdir -p "$C6b"
row "$C6b/ledger.jsonl" N400 error/Bash
review "$C6b" --notify-cmd "$STUB/notify-fail" >"$C6b/run.out" 2>&1; rc=$?
check "an undelivered line fails the run (rc 3), the digest still written" '[ "$rc" = 3 ] && [ -f "$C6b/out/failure-review-$DAY.md" ] && grep -q "NOT delivered" "$C6b/run.out"'

echo "the review hands its gh stand-in to the router, and names the route of a collapsed class"
CG="$TMP/cg"; mkdir -p "$CG/bin"
for d in 09-30 10-05; do row "$CG/ledger.jsonl" N100 error/Other 0 "2026-${d}T10:00:00Z"; done
jq -c '.leg = null' "$CG/ledger.jsonl" >"$CG/l.tmp" && mv "$CG/l.tmp" "$CG/ledger.jsonl"
for i in 1 2 3; do row "$CG/ledger.jsonl" "N8$i" denied/classifier:aa; done
printf '{"v":1,"classes":{"suite/test-quiet.sh":{"ticket":"ACME-9"}}}\n' >"$CG/state.json"
printf 'ACME-9\tTask\tBacklog\tt\n' >"$STUB/list.out"
printf '#!/usr/bin/env bash\necho "$*" >>"%s"\nexit 1\n' "$CG/path-gh.log" >"$CG/bin/gh"
printf '#!/usr/bin/env bash\necho "$*" >>"%s"\nexit 1\n' "$CG/stub-gh.log" >"$CG/stub-gh"
chmod +x "$CG/bin/gh" "$CG/stub-gh"
HIMMEL_FAILURE_ROUTES_GO="$CG/go" PATH="$CG/bin:$PATH" FAILURE_REVIEW_GH="$CG/stub-gh" review "$CG" --live >"$CG/run.out" 2>&1
rm -f "$STUB/list.out"
check "before the yes no gh from PATH is called, only the stand-in" '[ -s "$CG/stub-gh.log" ] && [ ! -e "$CG/path-gh.log" ]'
check "the json carries the route of a collapsed class" 'jq -e ".classes[] | select(.class == \"denied/classifier:aa\") | .route == \"would-comment\"" "$CG/out/failure-review-$DAY.json" >/dev/null'

echo "7. the daily-note section is upserted, never duplicated"
V="$TMP/vault"; mkdir -p "$V/50-Journal/Daily"
printf '# %s\n\n## Morning\n\nkeep me\n' "$DAY" >"$V/50-Journal/Daily/$DAY.md"
review "$C2" --vault "$V" >/dev/null 2>&1
review "$C2" --vault "$V" >/dev/null 2>&1
check "one Failure review section" '[ "$(grep -c "^## Failure review" "$V/50-Journal/Daily/$DAY.md")" = 1 ]'
check "the rest of the note is kept" 'grep -q "keep me" "$V/50-Journal/Daily/$DAY.md" && grep -q "^## Morning" "$V/50-Journal/Daily/$DAY.md"'
check "the section carries the digest" 'grep -q "would-file denied/guard-pr-check-literal" "$V/50-Journal/Daily/$DAY.md"'
V2="$TMP/vault2"; mkdir -p "$V2"
review "$C2" --vault "$V2" >/dev/null 2>&1
check "a missing daily note is created" 'grep -q "^## Failure review" "$V2/50-Journal/Daily/$DAY.md"'

echo "8. the cadence"
CR="$TMP/cron"; mkdir -p "$CR"
cat >"$STUB/crontab" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "-l" ]; then [ -f "$CR/tab" ] && { cat "$CR/tab"; exit 0; }; echo "no crontab for test" >&2; exit 1; fi
[ -f "$CR/fail" ] && exit 1
cat >"$CR/tab"
EOF
chmod +x "$STUB/crontab"
export FAILREV_CRONTAB="$STUB/crontab" FAILREV_RUNNER_DIR="$TMP/runner"
bash "$CAD" arm --vault "$V" --dry-run >"$TMP/arm-dry.out" 2>&1
check "arm --dry-run writes nothing" '[ ! -f "$CR/tab" ] && grep -q "DRY failure-review-cadence" "$TMP/arm-dry.out"'
bash "$CAD" arm --vault "$V" >"$TMP/arm.out" 2>&1 || bad "arm exits 0: $(cat "$TMP/arm.out")"
check "one tagged crontab entry" '[ "$(grep -c "# HIMMEL-FailureReview" "$CR/tab")" = 1 ]'
check "the runner routes dry-run by default" '[ -x "$TMP/runner/failure-review-cadence.sh" ] && ! grep -q -- "--live" "$TMP/runner/failure-review-cadence.sh"'
bash "$CAD" arm --vault "$V" >/dev/null 2>&1; rc=$?
check "a second arm without --force refuses (rc 3)" '[ "$rc" = 3 ]'
env -u JIRA_PROJECT_KEY bash "$CAD" arm --vault "$V" --live --force >"$TMP/arm-nokey.out" 2>&1; rc=$?
check "arm --live with no JIRA_PROJECT_KEY refuses (rc 2) and changes nothing" '[ "$rc" = 2 ] && grep -q JIRA_PROJECT_KEY "$TMP/arm-nokey.out" && ! grep -q -- "--live" "$TMP/runner/failure-review-cadence.sh"'
JIRA_PROJECT_KEY=bad-key bash "$CAD" arm --vault "$V" --live --force >/dev/null 2>&1; rc=$?
check "arm --live with a non-project key refuses (rc 2)" '[ "$rc" = 2 ]'
env -u JIRA_PROJECT_KEY bash "$CAD" arm --vault "$V" --force >/dev/null 2>&1; rc=$?
check "a dry-run arm needs no key and bakes none" '[ "$rc" = 0 ] && ! grep -q JIRA_PROJECT_KEY "$TMP/runner/failure-review-cadence.sh"'
bash "$CAD" arm --vault "$V" --live --force >/dev/null 2>&1
check "--live is baked only on request, with the key, still one entry" 'grep -q -- "--live" "$TMP/runner/failure-review-cadence.sh" && grep -q "JIRA_PROJECT_KEY=HIMMEL" "$TMP/runner/failure-review-cadence.sh" && [ "$(grep -c "# HIMMEL-FailureReview" "$CR/tab")" = 1 ]'
check "status shows it armed" 'bash "$CAD" status | grep -q "^ARMED .*HIMMEL-FailureReview"'
touch "$CR/fail"
bash "$CAD" arm --vault "$V" --force >/dev/null 2>&1; rc=$?
rm -f "$CR/fail"
check "a failed crontab install keeps the old runner (still --live), no temp left" '[ "$rc" = 4 ] && grep -q -- "--live" "$TMP/runner/failure-review-cadence.sh" && [ "$(ls "$TMP/runner" | grep -c "failure-review-cadence.sh")" = 1 ]'
(cd "$TMP" && bash "$CAD" arm --vault vault --force >/dev/null 2>&1)
check "a relative --vault is baked as an absolute path" 'grep -qF -- "--vault $V" "$TMP/runner/failure-review-cadence.sh"'
MVF="$TMP/mvfail"; mkdir -p "$MVF"; printf '#!/usr/bin/env bash\nexit 1\n' >"$MVF/mv"; chmod +x "$MVF/mv"
cp "$CR/tab" "$TMP/tab.before"
PATH="$MVF:$PATH" bash "$CAD" arm --vault "$V" --time 07:30 --live --force >/dev/null 2>&1; rc=$?
check "a failed runner swap restores the previous crontab (rc 4)" '[ "$rc" = 4 ] && cmp -s "$CR/tab" "$TMP/tab.before" && ! grep -q -- "--live" "$TMP/runner/failure-review-cadence.sh"'
bash "$CAD" disarm >/dev/null 2>&1
check "disarm removes the entry and the runner" '! grep -q "HIMMEL-FailureReview" "$CR/tab" && [ ! -f "$TMP/runner/failure-review-cadence.sh" ]'
seed_tab() {
    printf '%s\n' '0 3 * * * /usr/bin/backup' '' '15 6 * * * /opt/x/runner.sh # HIMMEL-FailureReviewOther' \
        '#30 7 * * * /old/runner.sh # HIMMEL-FailureReview' '' '45 8 * * * /old/failure-review-cadence.sh # HIMMEL-FailureReview' \
        '5 9 * * * /usr/bin/last' >"$CR/tab"
    cp "$CR/tab" "$TMP/seed.tab"
}
seed_tab
bash "$CAD" arm --vault "$V" --force >/dev/null 2>&1; rc=$?
diff "$TMP/seed.tab" "$CR/tab" >"$TMP/seed.diff"
check "arm --force replaces only the exact live row: one line changed, lookalike/commented/unrelated/blank lines byte-identical" \
    '[ "$rc" = 0 ] && [ "$(grep -c "^<" "$TMP/seed.diff")" = 1 ] && [ "$(grep -c "^>" "$TMP/seed.diff")" = 1 ] && grep -q "^< 45 8 .* # HIMMEL-FailureReview$" "$TMP/seed.diff"'
seed_tab
bash "$CAD" disarm >/dev/null 2>&1
diff "$TMP/seed.tab" "$CR/tab" >"$TMP/seed.diff"
check "disarm removes only the exact live row and keeps lookalike, commented, unrelated and blank lines" \
    '[ "$(grep -c "^<" "$TMP/seed.diff")" = 1 ] && [ "$(grep -c "^>" "$TMP/seed.diff")" = 0 ] && grep -q "^< 45 8 " "$TMP/seed.diff"'
seed_tab
printf '%s\n' '50 9 * * * /dup/runner.sh # HIMMEL-FailureReview' >>"$CR/tab"; cp "$CR/tab" "$TMP/seed.tab"
bash "$CAD" arm --vault "$V" --force >"$TMP/arm-dup.out" 2>&1; rc=$?
check "two live exact-tag rows: arm refuses (rc 5), names the duplicate, crontab untouched" \
    '[ "$rc" = 5 ] && cmp -s "$TMP/seed.tab" "$CR/tab" && grep -q "/dup/runner.sh" "$TMP/arm-dup.out"'
rm -f "$CR/tab"
printf '#!/usr/bin/env bash\necho SKIPPED-BANK\n' >"$STUB/preflight"; chmod +x "$STUB/preflight"
C8="$TMP/c8"; mkdir -p "$C8"
FAILURE_REVIEW_PREFLIGHT="$STUB/preflight" HIMMEL_FAILURE_REVIEW_DIR="$C8/out" HIMMEL_WORKER_SESSION_FAILURES_LEDGER="$C2/ledger.jsonl" \
  timeout "$BOUND" bash "$CAD" run >"$C8/run.out" 2>&1; rc=$?
hung "$rc" "cadence run (skipped-bank)"
check "a SKIPPED-BANK preflight skips the run, rc 0, no digest" '[ "$rc" = 0 ] && grep -q "SKIPPED-BANK" "$C8/run.out" && [ ! -d "$C8/out" ]'
printf '#!/usr/bin/env bash\necho PROCEED\n' >"$STUB/preflight"
FAILURE_REVIEW_PREFLIGHT="$STUB/preflight" HIMMEL_FAILURE_REVIEW_DIR="$C8/out" HIMMEL_WORKER_SESSION_FAILURES_LEDGER="$C2/ledger.jsonl" \
  HIMMEL_FAILURE_ROUTES_STATE="$C8/state.json" timeout "$BOUND" bash "$CAD" run >"$C8/run2.out" 2>&1; rc=$?
hung "$rc" "cadence run (proceed)"
check "a PROCEED preflight runs the review dry-run" '[ "$rc" = 0 ] && ls "$C8/out"/failure-review-*.md >/dev/null 2>&1 && [ ! -e "$C8/state.json" ]'
BFLOG="$TMP/bf.log"; printf '#!/usr/bin/env bash\necho "$*" >>%q\n' "$BFLOG" >"$STUB/backfill"; chmod +x "$STUB/backfill"
C8d="$TMP/c8d"; mkdir -p "$C8d"
FAILURE_REVIEW_BACKFILL="$STUB/backfill" FAILURE_REVIEW_PREFLIGHT="$STUB/preflight" HIMMEL_FAILURE_REVIEW_DIR="$C8d/out" HIMMEL_WORKER_SESSION_FAILURES_LEDGER="$C2/ledger.jsonl" \
  HIMMEL_FAILURE_ROUTES_STATE="$C8d/state.json" timeout "$BOUND" bash "$CAD" run >"$C8d/run.out" 2>&1; rc=$?
hung "$rc" "cadence run (session digest)"
SINCE="$(date -u -d '7 days ago' +%F 2>/dev/null || date -u -v-7d +%F)"
check "a run digests the last seven days of sessions before the review, past a resumed session's idle window" '[ "$rc" = 0 ] && grep -qxF "backfill --since $SINCE --live-minutes 360 --budget-seconds 1710" "$BFLOG" && ls "$C8d/out"/failure-review-*.md >/dev/null 2>&1'
check "the ledger's default state dir is WORKER_SESSION_DIGEST_STATE_DIR when set" '[ "$(WORKER_SESSION_DIGEST_STATE_DIR="$TMP/envstate" python3 -c "import sys; sys.path.insert(0, sys.argv[1]); import worker_ledger as w; print(w.default_state_dir())" "$HERE")" = "$TMP/envstate" ]'
printf '#!/usr/bin/env bash\nexit 5\n' >"$STUB/backfill-fail"; chmod +x "$STUB/backfill-fail"
C8e="$TMP/c8e"; mkdir -p "$C8e"
FAILURE_REVIEW_BACKFILL="$STUB/backfill-fail" FAILURE_REVIEW_PREFLIGHT="$STUB/preflight" HIMMEL_FAILURE_REVIEW_DIR="$C8e/out" HIMMEL_WORKER_SESSION_FAILURES_LEDGER="$C2/ledger.jsonl" \
  HIMMEL_FAILURE_ROUTES_STATE="$C8e/state.json" timeout "$BOUND" bash "$CAD" run >"$C8e/run.out" 2>&1; rc=$?
hung "$rc" "cadence run (session digest fails)"
check "a failed session digest is logged and the review still runs" '[ "$rc" = 0 ] && grep -q "session digest failed (exit 5)" "$C8e/run.out" && ls "$C8e/out"/failure-review-*.md >/dev/null 2>&1'
check "a failed session digest is its own cadence alert" 'grep -q "failure-review-digest the daily session digest failed (exit 5)" "$CADENCE_ALERT_FILE"'
printf '#!/usr/bin/env bash\nexec sleep 30\n' >"$STUB/backfill-hung"; chmod +x "$STUB/backfill-hung"
C8h="$TMP/c8h"; mkdir -p "$C8h"
FAILURE_REVIEW_DIGEST_BOUND=1 FAILURE_REVIEW_BACKFILL="$STUB/backfill-hung" FAILURE_REVIEW_PREFLIGHT="$STUB/preflight" HIMMEL_FAILURE_REVIEW_DIR="$C8h/out" HIMMEL_WORKER_SESSION_FAILURES_LEDGER="$C2/ledger.jsonl" \
  HIMMEL_FAILURE_ROUTES_STATE="$C8h/state.json" timeout "$BOUND" bash "$CAD" run >"$C8h/run.out" 2>&1; rc=$?
hung "$rc" "cadence run (session digest hangs)"
check "a hung session digest is cut at the bound, logged as rc 124, alerted, and the review still runs" '[ "$rc" = 0 ] && grep -q "session digest failed (exit 124)" "$C8h/run.out" && grep -q "failure-review-digest the daily session digest failed (exit 124)" "$CADENCE_ALERT_FILE" && ls "$C8h/out"/failure-review-*.md >/dev/null 2>&1'
printf '#!/usr/bin/env bash\nprintf "bound-args:%%s\\n" "$*"\n' >"$STUB/backfill-args"; chmod +x "$STUB/backfill-args"
C8b="$TMP/c8b"; mkdir -p "$C8b"
FAILURE_REVIEW_DIGEST_BOUND=5m FAILURE_REVIEW_BACKFILL="$STUB/backfill-args" FAILURE_REVIEW_PREFLIGHT="$STUB/preflight" HIMMEL_FAILURE_REVIEW_DIR="$C8b/out" HIMMEL_WORKER_SESSION_FAILURES_LEDGER="$C2/ledger.jsonl" \
  HIMMEL_FAILURE_ROUTES_STATE="$C8b/state.json" timeout "$BOUND" bash "$CAD" run >"$C8b/run.out" 2>&1; rc=$?
hung "$rc" "cadence run (non-numeric digest bound)"
check "a non-numeric digest bound falls back to 1800 and the digest still runs with its budget" '[ "$rc" = 0 ] && grep -q "bound-args:backfill .*--budget-seconds 1710" "$C8b/run.out" && ! grep -q "session digest failed" "$C8b/run.out"'
C8s="$TMP/c8s"; mkdir -p "$C8s/home/.claude/projects/proj" "$C8s/badbun"
RSID=8942c1a5-0000-4000-8000-000000000001
YDAY="$(date -u -d '1 day ago' +%FT%T.000Z 2>/dev/null || date -u -v-1d +%FT%T.000Z)"
printf '{"type":"user","timestamp":"%s","cwd":"%s","sessionId":"%s","message":{"role":"user","content":"go"}}\n' "$YDAY" "$TMP/w" "$RSID" >"$C8s/home/.claude/projects/proj/$RSID.jsonl"
printf '#!/usr/bin/env bash\nexit 3\n' >"$C8s/badbun/bun"; chmod +x "$C8s/badbun/bun"
real_run() {
  env -u FAILURE_REVIEW_BACKFILL HOME="$C8s/home" PATH="$1$PATH" WORKER_SESSION_DIGEST_STATE_DIR="$C8s/state" FAILURE_REVIEW_PREFLIGHT="$STUB/preflight" HIMMEL_FAILURE_REVIEW_DIR="$C8s/out" \
    HIMMEL_WORKER_SESSION_FAILURES_LEDGER="$C8s/ledger.jsonl" HIMMEL_EVAL_RUNS_LEDGER="$C8s/runs.jsonl" HIMMEL_FAILURE_ROUTES_STATE="$C8s/state.json" timeout "$BOUND" bash "$CAD" run >"$C8s/run.out" 2>&1
}
digest_alert_open() { ls "$CADENCE_ALERT_DEDUPE_DIR"/failure-review-digest.* >/dev/null 2>&1; }
real_run "$C8s/badbun:"; rc=$?
hung "$rc" "cadence run (real backfill, broken digest)"
check "the real backfill with a broken digest says failed=1, exits 1 into the cadence and opens the alert" '[ "$rc" = 0 ] && grep -q "^backfill: journals=1 .* failed=1" "$C8s/run.out" && grep -q "session digest failed (exit 1)" "$C8s/run.out" && digest_alert_open'
real_run ""; rc=$?
hung "$rc" "cadence run (real backfill, retry)"
check "with the seam unset the real digest retries on a scratch HOME, writes its marker in the named state dir only, and clears the alert" '[ "$rc" = 0 ] && grep -q "^backfill: journals=1 .* settled=1 failed=0" "$C8s/run.out" && [ -f "$C8s/state/$RSID.json" ] && [ ! -e "$C8s/home/.himmel/state/leg-digest" ] && ! digest_alert_open'
printf '#!/usr/bin/env bash\nexit 3\n' >"$STUB/backfill-partial"; chmod +x "$STUB/backfill-partial"
alert_run() {
  rm -rf "$TMP/c8a"; mkdir -p "$TMP/c8a"
  FAILURE_REVIEW_BACKFILL="$STUB/$1" FAILURE_REVIEW_PREFLIGHT="$STUB/preflight" HIMMEL_FAILURE_REVIEW_DIR="$TMP/c8a/out" HIMMEL_WORKER_SESSION_FAILURES_LEDGER="$C2/ledger.jsonl" \
    HIMMEL_FAILURE_ROUTES_STATE="$TMP/c8a/state.json" timeout "$BOUND" bash "$CAD" run >"$TMP/c8a/run.out" 2>&1
}
alert_run backfill-fail
check "a failed backfill leaves the alert open" 'digest_alert_open'
alert_run backfill-partial
check "a backfill that only deferred work (exit 3) logs no failed digest and leaves an open alert open" 'digest_alert_open && ! grep -q "session digest failed" "$TMP/c8a/run.out"'
alert_run backfill-noop
check "a clean backfill clears it" '! digest_alert_open'
alert_run backfill-partial
check "a backfill that only deferred work opens no alert" '! digest_alert_open'
printf '#!/usr/bin/env bash\njq -nc --arg ts "$(date -u +%%FT%%TZ)" %q >>"$HIMMEL_WORKER_SESSION_FAILURES_LEDGER"\n' \
  '{v:1, ts:$ts, host:"h", source:"scripts/eval/worker-digest/worker_ledger.py", kind:"leg-failure", session:"4713c1a5-0000-4000-8000-00000000f00d", leg:"N1", console:"c", ticket:"ACME-1", pr:1, agent:{id:"main", role:"leg", kind:"k", model:"claude-opus-5-5"}, class:"error/OrderProbe", failure:"error", count:1, identical_retry:0, recovered:false, first_ts:1, last_ts:2, tool_call_ids:["t"]}' >"$STUB/backfill-order"
chmod +x "$STUB/backfill-order"
C8o="$TMP/c8o"; mkdir -p "$C8o"; : >"$C8o/ledger.jsonl"
FAILURE_REVIEW_BACKFILL="$STUB/backfill-order" FAILURE_REVIEW_PREFLIGHT="$STUB/preflight" HIMMEL_FAILURE_REVIEW_DIR="$C8o/out" HIMMEL_WORKER_SESSION_FAILURES_LEDGER="$C8o/ledger.jsonl" \
  HIMMEL_FAILURE_ROUTES_STATE="$C8o/state.json" timeout "$BOUND" bash "$CAD" run >"$C8o/run.out" 2>&1; rc=$?
hung "$rc" "cadence run (order)"
check "the digest runs before the review: a row the backfill writes is in that run's review" '[ "$rc" = 0 ] && grep -q "error/OrderProbe" "$C8o/out"/failure-review-*.md'
. "$HERE/../../lib/timeout-bin.sh"
if [ -z "${_TIMEOUT_BIN:-}" ]; then echo "  skip the -k 10 bound: no timeout binary on this host"; else
printf '#!/usr/bin/env bash\ntrap "" TERM\nfor i in $(seq 1 25); do sleep 1; done\n' >"$STUB/backfill-deaf"; chmod +x "$STUB/backfill-deaf"
C8k="$TMP/c8k"; mkdir -p "$C8k"
FAILURE_REVIEW_DIGEST_BOUND=1 FAILURE_REVIEW_BACKFILL="$STUB/backfill-deaf" FAILURE_REVIEW_PREFLIGHT="$STUB/preflight" HIMMEL_FAILURE_REVIEW_DIR="$C8k/out" HIMMEL_WORKER_SESSION_FAILURES_LEDGER="$C2/ledger.jsonl" \
  HIMMEL_FAILURE_ROUTES_STATE="$C8k/state.json" timeout "$BOUND" bash "$CAD" run >"$C8k/run.out" 2>&1; rc=$?
hung "$rc" "cadence run (digest ignores TERM)"
check "a digest that ignores TERM is killed by the -k 10 bound (rc 137), and the review still runs" '[ "$rc" = 0 ] && grep -q "session digest failed (exit 137)" "$C8k/run.out" && ls "$C8k/out"/failure-review-*.md >/dev/null 2>&1'
fi
mkdir -p "$STUB/nodate"; REALDATE="$(command -v date)"
printf '#!/usr/bin/env bash\ncase "$*" in *"7 days ago"*|*-v-7d*) exit 1;; esac\nexec %q "$@"\n' "$REALDATE" >"$STUB/nodate/date"; chmod +x "$STUB/nodate/date"
: >"$BFLOG"; C8x="$TMP/c8x"; mkdir -p "$C8x"
PATH="$STUB/nodate:$PATH" FAILURE_REVIEW_BACKFILL="$STUB/backfill" FAILURE_REVIEW_PREFLIGHT="$STUB/preflight" HIMMEL_FAILURE_REVIEW_DIR="$C8x/out" HIMMEL_WORKER_SESSION_FAILURES_LEDGER="$C2/ledger.jsonl" \
  HIMMEL_FAILURE_ROUTES_STATE="$C8x/state.json" timeout "$BOUND" bash "$CAD" run >"$C8x/run.out" 2>&1; rc=$?
hung "$rc" "cadence run (no date for the window)"
check "a host with no date for the window skips the digest, says so, and the review still runs" '[ "$rc" = 0 ] && grep -q "session digest skipped, no date for the window" "$C8x/run.out" && [ ! -s "$BFLOG" ] && ls "$C8x/out"/failure-review-*.md >/dev/null 2>&1'
printf '#!/usr/bin/env bash\necho SKIPPED-BANK\n' >"$STUB/preflight-skip"; chmod +x "$STUB/preflight-skip"
: >"$BFLOG"
FAILURE_REVIEW_BACKFILL="$STUB/backfill" FAILURE_REVIEW_PREFLIGHT="$STUB/preflight-skip" timeout "$BOUND" bash "$CAD" run >/dev/null 2>&1
check "a SKIPPED-BANK night digests nothing either" '[ ! -s "$BFLOG" ]'
echo "8r. the run log keeps seven runs under a runner that keeps only .prev"
C8r="$TMP/c8r"; mkdir -p "$C8r"; RLOG="$C8r/failure-review-cadence.log"
printf '#!/usr/bin/env bash\necho SKIPPED-BANK\n' >"$STUB/preflight-skip"; chmod +x "$STUB/preflight-skip"
kept_runs() { cat "$RLOG" "$RLOG".[2-9] 2>/dev/null | sed -n 's/^\[run \([0-9]*\)\]$/\1/p' | tr '\n' ' '; } # read-sink-ok: the fixture log this block writes under $TMP
for i in 1 2 3 4 5 6 7 8 9; do
  [ ! -f "$RLOG" ] || mv -f "$RLOG" "$RLOG.prev"
  echo "[run $i]" >"$RLOG"
  FAILREV_RUNNER_DIR="$C8r" FAILURE_REVIEW_PREFLIGHT="$STUB/preflight-skip" timeout "$BOUND" bash "$CAD" run >>"$RLOG" 2>&1
done
check "after nine runs the newest seven are still readable, in order, and no eighth file exists" '[ "$(kept_runs)" = "9 8 7 6 5 4 3 " ] && [ ! -e "$RLOG.8" ]'
FAILREV_RUNNER_DIR="$C8r" FAILURE_REVIEW_PREFLIGHT="$STUB/preflight-skip" timeout "$BOUND" bash "$CAD" run >/dev/null 2>&1
rc=$?
check "a second run by hand over the same .prev drops nothing" '[ "$rc" = 0 ] && [ "$(kept_runs)" = "9 8 7 6 5 4 3 " ]'
if [ "$(id -u)" -ne 0 ]; then
  echo "[run 10]" >"$RLOG.prev"; chmod 000 "$RLOG.prev"
  FAILREV_RUNNER_DIR="$C8r" FAILURE_REVIEW_PREFLIGHT="$STUB/preflight-skip" timeout "$BOUND" bash "$CAD" run >"$C8r/out" 2>&1; rc=$?
  chmod 644 "$RLOG.prev"
  check "an unreadable .prev moves no older run" '[ "$rc" = 0 ] && [ "$(kept_runs)" = "9 8 7 6 5 4 3 " ] && grep -q "older run logs stay" "$C8r/out"'
fi

echo "8s. a skipped night writes an alert row"
C8s="$TMP/c8s"; mkdir -p "$C8s"
fr_run() {
  printf '#!/usr/bin/env bash\necho "%s"\n' "$1" >"$STUB/preflight-v"; chmod +x "$STUB/preflight-v"
  rm -rf "$C8s/out"
  FAILURE_REVIEW_BACKFILL="$STUB/backfill" FAILURE_REVIEW_PREFLIGHT="$STUB/preflight-v" HIMMEL_FAILURE_REVIEW_DIR="$C8s/out" \
    HIMMEL_WORKER_SESSION_FAILURES_LEDGER="$C2/ledger.jsonl" HIMMEL_FAILURE_ROUTES_STATE="$C8s/state.json" timeout "$BOUND" bash "$CAD" run >"$C8s/run.out" 2>&1
}
fr_skip_rows() { local n; n="$(grep -c "failure-review-skip" "$TMP/cadence-alerts.log" 2>/dev/null)"; echo "${n:-0}"; }
fr_reset() { rm -f "$TMP/cadence-alerts.log" "$STUB/notify.log"; rm -rf "$TMP/skip-streak" "$TMP/alert-sent"; }
fr_reset; fr_run SKIPPED-BANK; rc=$?
check "SKIPPED-BANK: rc 0, no run, and one alert row naming failure-review-skip and the verdict" \
  '[ "$rc" = 0 ] && [ ! -d "$C8s/out" ] && [ "$(fr_skip_rows)" = 1 ] && grep -q "failure-review-skip skipped:SKIPPED-BANK" "$TMP/cadence-alerts.log"'
check "one skip sends nothing to the chief" '[ "$(sends)" = 0 ]'
fr_run SKIPPED-BANK
check "a second skip in a row adds a row and reaches the chief once" '[ "$(fr_skip_rows)" = 2 ] && [ "$(sends)" = 1 ]'
fr_run SKIPPED-BANK
check "a third skip adds a row and does not send again" '[ "$(fr_skip_rows)" = 3 ] && [ "$(sends)" = 1 ]'
check "the chief message is CRITICAL" 'grep -q "^\[CRITICAL\] failure-review-skip: skipped-in-a-row" "$STUB/notify.log"'
for v in PROCEED BANK-STALE BANK-UNKNOWN; do
  fr_reset; fr_run "$v"; rc=$?
  check "verdict '$v' runs the review: rc 0, digest written, no skip row" \
    '[ "$rc" = 0 ] && ls "$C8s/out"/failure-review-*.md >/dev/null 2>&1 && [ "$(fr_skip_rows)" = 0 ] && [ "$(sends)" = 0 ]'
done
export CADENCE_PREFLIGHT_RETRY_SECS=0
printf '%s\n' '#!/usr/bin/env bash' "n=\$(cat '$C8s/pf.n' 2>/dev/null || echo 0); n=\$((n + 1)); echo \"\$n\" > '$C8s/pf.n'" \
  "[ \"\$n\" -ge \"\$(cat '$C8s/pf.answer-at')\" ] && { echo PROCEED; exit 0; }" 'echo "usage-preflight.sh: seam refused" >&2; exit 96' >"$STUB/preflight-silent"
fr_silent() {
  fr_reset; rm -rf "$C8s/out"; rm -f "$C8s/pf.n"; echo "$1" >"$C8s/pf.answer-at"
  FAILURE_REVIEW_BACKFILL="$STUB/backfill" FAILURE_REVIEW_PREFLIGHT="$STUB/preflight-silent" HIMMEL_FAILURE_REVIEW_DIR="$C8s/out" \
    HIMMEL_WORKER_SESSION_FAILURES_LEDGER="$C2/ledger.jsonl" HIMMEL_FAILURE_ROUTES_STATE="$C8s/state.json" timeout "$BOUND" bash "$CAD" run >"$C8s/run.out" 2>&1
}
fr_silent 9; rc=$?
check "a silent check skips: rc 0, no digest" '[ "$rc" = 0 ] && [ ! -d "$C8s/out" ]'
check "a silent check logs its exit code and error line" 'grep -q "exit 96, usage-preflight.sh: seam refused" "$C8s/run.out"'
check "a silent check alerts the first time" 'grep -q "failure-review-skip bank preflight gave no answer twice" "$TMP/cadence-alerts.log" && [ "$(sends)" = 1 ]'
fr_silent 2
check "one silent answer then PROCEED runs the review and writes no alert row" 'ls "$C8s/out"/failure-review-*.md >/dev/null 2>&1 && [ "$(fr_skip_rows)" = 0 ]'
printf '#!/usr/bin/env bash\necho "WARN usage-cache-producer: not advanced" >&2\necho BANK-STALE\n' >"$STUB/preflight-silent"
fr_silent 0
check "a BANK-STALE answer passes its reason on to the log" 'grep -q "WARN usage-cache-producer: not advanced" "$C8s/run.out"'
for v in SKIPPED-BANK SKIPPED-FLEET; do
  fr_reset; fr_run "$v"; rc=$?
  check "verdict '${v:-<empty>}' skips: rc 0, no digest, one skip row" \
    '[ "$rc" = 0 ] && [ ! -d "$C8s/out" ] && [ "$(fr_skip_rows)" = 1 ] && [ "$(sends)" = 0 ]'
done
fr_reset; fr_run SKIPPED-BANK; fr_run PROCEED; fr_run SKIPPED-BANK
check "a run between two skips resets the streak: no send" '[ "$(fr_skip_rows)" = 2 ] && [ "$(sends)" = 0 ]'
C8n="$TMP/c8n"; mkdir -p "$C8n"; row "$C8n/ledger.jsonl" N900 error/Notify 0 "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
FAILURE_REVIEW_PREFLIGHT="$STUB/preflight" FAILURE_REVIEW_NOTIFY_CMD="$STUB/notify-fail" HIMMEL_FAILURE_REVIEW_DIR="$C8n/out" HIMMEL_WORKER_SESSION_FAILURES_LEDGER="$C8n/ledger.jsonl" \
  HIMMEL_FAILURE_ROUTES_STATE="$C8n/state.json" timeout "$BOUND" bash "$CAD" run >"$C8n/run.out" 2>&1; rc=$?
hung "$rc" "cadence run (send fails)"
check "a failed Telegram send is its own alert: digest written, only the send failed" '[ "$rc" = 3 ] && ls "$C8n/out"/failure-review-*.md >/dev/null 2>&1 && tail -n 1 "$STUB/notify.log" | grep -q "Telegram message was not delivered (exit 3)\. Cause: the digest is written; only the send failed\. Do: nothing, the undelivered line is sent again at the next run"'

echo "9. delivery is persisted: a failed line is retried, a delivered one is not repeated"
C9="$TMP/c9"; mkdir -p "$C9"
row "$C9/ledger.jsonl" N050 denied/guard-recur 1 2026-10-03T08:00:00Z
row "$C9/ledger.jsonl" N100 denied/guard-recur 1
row "$C9/ledger.jsonl" N200 denied/guard-recur 1
review "$C9" --live --notify-cmd "$STUB/notify-fail" >"$C9/run1.out" 2>&1; rc=$?
check "a recurring class routed live with a failed send: rc 3" '[ "$rc" = 3 ] && digest "$C9" | grep -q "filed denied/guard-recur"'
s0="$(sends)"
review "$C9" --live >"$C9/run2.out" 2>&1; rc=$?
check "the retry sends the undelivered routing although the router routes nothing new" '[ "$rc" = 0 ] && [ "$(sends)" = "$((s0 + 1))" ] && tail -n 1 "$STUB/notify.log" | grep -q "filed denied/guard-recur"'
review "$C9" --live >/dev/null 2>&1
check "once delivered it is not sent again" '[ "$(sends)" = "$((s0 + 1))" ]'
C9b="$TMP/c9b"; mkdir -p "$C9b"
row "$C9b/ledger.jsonl" N400 error/Glob
s0="$(sends)"
review "$C9b" >/dev/null 2>&1
review "$C9b" >/dev/null 2>&1
check "a new class delivered once is not repeated by a rerun in the window" '[ "$(sends)" = "$((s0 + 1))" ]'
row "$C9b/ledger.jsonl" N500 error/Grep
review "$C9b" >/dev/null 2>&1
check "a second new class still sends, naming only itself" '[ "$(sends)" = "$((s0 + 2))" ] && tail -n 1 "$STUB/notify.log" | grep -q "1 new class first seen today .*: error/Grep (1 failure)\. Do: "'
s0="$(sends)"
review "$C6b" >"$C6b/run2.out" 2>&1; rc=$?
check "a new class whose send failed is retried by the next run" '[ "$rc" = 0 ] && [ "$(sends)" = "$((s0 + 1))" ] && tail -n 1 "$STUB/notify.log" | grep -q "error/Bash (1 failure)"'
C9c="$TMP/c9c"; mkdir -p "$C9c"
row "$C9c/ledger.jsonl" N600 error/Edit
echo 'not json' >"$C9c/state.json.notify.json"
review "$C9c" --notify-cmd "$STUB/notify-fail" >"$C9c/run1.out" 2>&1; rc=$?
check "an unreadable notify state is kept aside, never overwritten" '[ "$rc" = 3 ] && [ "$(cat "$C9c"/state.json.notify.json.unreadable.*)" = "not json" ]'
s0="$(sends)"
review "$C9c" >/dev/null 2>&1; rc=$?
check "a failed send over an unreadable state is still retried" '[ "$rc" = 0 ] && [ "$(sends)" = "$((s0 + 1))" ] && tail -n 1 "$STUB/notify.log" | grep -q "error/Edit (1 failure)"'
C9d="$TMP/c9d"; mkdir -p "$C9d"
row "$C9d/ledger.jsonl" N700 error/Write
echo '{"v":1,"pending":[1],"sent":{}}' >"$C9d/state.json.notify.json"
review "$C9d" >"$C9d/run.out" 2>&1; rc=$?
check "a non-string pending entry is an unreadable state, not a crash" '[ "$rc" = 0 ] && ls "$C9d"/state.json.notify.json.unreadable.* >/dev/null 2>&1 && ! grep -q Traceback "$C9d/run.out"'
echo 'still not json' >"$C9c/state.json.notify.json"
review "$C9c" >/dev/null 2>&1
check "a second unreadable state does not overwrite the first one kept aside" '[ "$(ls "$C9c"/state.json.notify.json.unreadable.* | wc -l)" -eq 2 ]'
C9e="$TMP/c9e"; mkdir -p "$C9e"
row "$C9e/ledger.jsonl" N050 denied/guard-kill 1 2026-10-03T08:00:00Z
row "$C9e/ledger.jsonl" N100 denied/guard-kill 1
row "$C9e/ledger.jsonl" N200 denied/guard-kill 1
printf '#!/usr/bin/env bash\nkill -9 "$PPID"\n' >"$STUB/notify-kill"; chmod +x "$STUB/notify-kill"
review "$C9e" --live --notify-cmd "$STUB/notify-kill" >/dev/null 2>&1
s0="$(sends)"
review "$C9e" --live >/dev/null 2>&1; rc=$?
check "a review killed during the send still retries its routing on the next run" '[ "$rc" = 0 ] && [ "$(sends)" = "$((s0 + 1))" ] && tail -n 1 "$STUB/notify.log" | grep -q "undelivered earlier: filed denied/guard-kill"'
C9f="$TMP/c9f"; mkdir -p "$C9f"
row "$C9f/ledger.jsonl" N050 denied/guard-crash 1 2026-10-03T08:00:00Z
row "$C9f/ledger.jsonl" N100 denied/guard-crash 1
row "$C9f/ledger.jsonl" N200 denied/guard-crash 1
touch "$C9f/not-a-vault"
review "$C9f" --live --vault "$C9f/not-a-vault" >/dev/null 2>&1
s0="$(sends)"
review "$C9f" --live >/dev/null 2>&1; rc=$?
check "a review that dies after routing, before its send, still sends that routing next run" '[ "$rc" = 0 ] && [ "$(sends)" = "$((s0 + 1))" ] && tail -n 1 "$STUB/notify.log" | grep -q "undelivered earlier: filed denied/guard-crash"'
C9g="$TMP/c9g"; mkdir -p "$C9g"
row "$C9g/ledger.jsonl" N800 error/Read
: >"$C9g/other-ledger.jsonl"
review "$C9g" --notify-cmd "$STUB/notify-fail" >/dev/null 2>&1
s0="$(sends)"
review "$C9g" --ledger "$C9g/other-ledger.jsonl" --state "$C9g/other.json" >/dev/null 2>&1
check "a router state file in the same directory does not take another one's pending line" '[ "$(sends)" = "$s0" ] && [ -f "$C9g/state.json.notify.json" ]'
C9h="$TMP/c9h"; mkdir -p "$C9h"
row "$C9h/ledger.jsonl" N900 error/Task
: >"$C9h/other-ledger.jsonl"
review "$C9h" --state "$C9h/routes.json" --notify-cmd "$STUB/notify-fail" >/dev/null 2>&1
s0="$(sends)"
review "$C9h" --ledger "$C9h/other-ledger.jsonl" --state "$C9h/routes.state" >/dev/null 2>&1
check "two router states differing only in extension keep separate pending lines" '[ "$(sends)" = "$s0" ] && [ -f "$C9h/routes.json.notify.json" ] && [ ! -e "$C9h/routes.state.notify.json" ]'
C9i="$TMP/c9i"; mkdir -p "$C9i"
row "$C9i/ledger.jsonl" N910 error/Skill
printf '{"v":1,"pending":["filed denied/old-class"],"sent":{}}\n' >"$C9i/state.notify.json"
s0="$(sends)"
review "$C9i" >/dev/null 2>&1
check "a pending line in the old-name notify file is sent once and the file moves to the new name" '[ "$(sends)" = "$((s0 + 1))" ] && tail -n 1 "$STUB/notify.log" | grep -q "undelivered earlier: filed denied/old-class" && [ -f "$C9i/state.json.notify.json" ] && [ ! -e "$C9i/state.notify.json" ]'
C9j="$TMP/c9j"; mkdir -p "$C9j"
row "$C9j/ledger.jsonl" N920 error/Monitor
: >"$C9j/other-ledger.jsonl"
review "$C9j" --state "$C9j/routes.json" --notify-cmd "$STUB/notify-fail" >/dev/null 2>&1
s0="$(sends)"
review "$C9j" --ledger "$C9j/other-ledger.jsonl" --state "$C9j/routes.json.state" >/dev/null 2>&1
check "a state named like another's sidecar stem does not migrate that sidecar away" '[ "$(sends)" = "$s0" ] && [ -f "$C9j/routes.json.notify.json" ]'
C9k="$TMP/c9k"; mkdir -p "$C9k"
row "$C9k/ledger.jsonl" N930 error/Task
review "$C9k" --state "$C9k/routes" >/dev/null 2>&1
check "an extensionless router state finishes (its legacy and new sidecar names coincide)" '[ -f "$C9k/routes.notify.json" ]'

echo
echo "friction subsection"
CF="$TMP/cf"; mkdir -p "$CF"; : >"$CF/ledger.jsonl"
printf '#!/usr/bin/env bash\nprintf "### Friction (last 7 days)\\n\\n- hook:x / y: 3 refusals\\n"\n' >"$STUB/friction-ok"
printf '#!/usr/bin/env bash\nexit 7\n' >"$STUB/friction-bad"
chmod +x "$STUB/friction-ok" "$STUB/friction-bad"
FAILURE_REVIEW_FRICTION_CMD="$STUB/friction-ok" review "$CF" >"$CF/run.out" 2>&1
check "the digest carries the friction subsection" 'digest "$CF" | grep -q "^- hook:x / y: 3 refusals"'
CG="$TMP/cg"; mkdir -p "$CG"; : >"$CG/ledger.jsonl"
cg_rc=0
FAILURE_REVIEW_FRICTION_CMD="$STUB/friction-bad" review "$CG" >"$CG/run.out" 2>&1 || cg_rc=$?
check "a failing friction command does not fail the review" '[ "$cg_rc" -eq 0 ]'
check "a failing friction command leaves one line and the review still exits 0" 'digest "$CG" | grep -q "unavailable: rc 7"'
CH="$TMP/ch"; mkdir -p "$CH"; : >"$CH/ledger.jsonl"
review "$CH" >"$CH/run.out" 2>&1
check "an empty command turns the subsection off" '! digest "$CH" | grep -q "Friction"'

echo "the review also writes failure-review-<date>.json beside the markdown"
J2="$C2/out/failure-review-$DAY.json"
cat >"$TMP/golden-c2.md" <<'EOF'
## Failure review

- window: 2026-10-06T12:00:00Z to 2026-10-07T12:00:00Z (24 h), mode: dry-run
- failures: 2 rows, 1 classes, 2 workers

### Top classes

- denied/guard-pr-check-literal: 2 rows, workers N100, N200 (new)

### Routing (dry-run)

- would-file denied/guard-pr-check-literal (workers 2 in 14 d)

### Trajectory signals

- none
- excluded for now: red_before_green, verify_before_claim

### Eval feedback

- no change and nothing to re-measure
EOF
check "control: the markdown is byte-identical to the pre-sidecar output" 'cmp -s "$TMP/golden-c2.md" "$C2/out/failure-review-$DAY.md"'
check "the JSON file is written beside the markdown" '[ -f "$J2" ]'
check "the JSON parses" 'jq -e . "$J2" >/dev/null 2>&1'
C92="$TMP/c92"; mkdir -p "$C92"
row "$C92/ledger.jsonl" N100 error/Edit 0 2026-10-03T08:00:00Z
for i in 1 2 3 4 5 6 7; do row "$C92/ledger.jsonl" "N10$i" error/Edit; done
for i in 01 02 03 04 05 06 07 08 09 10 11; do row "$C92/ledger.jsonl" "N2$i" "blocked/c$i"; done
review "$C92" >"$C92/run.out" 2>&1 || bad "review exits 0 on the 12-class fixture: $(head -c 300 "$C92/run.out")"
J92="$C92/out/failure-review-$DAY.json"
md_top="$(digest "$C92" | awk '/^### Top classes/{f=1;next} /^### /{f=0} f && /^- [^ ]+: [0-9]+ rows/{sub(/^- /,""); sub(/:/,""); print $1, $2}')"
js_top="$(jq -r '.classes[:10][] | "\(.class) \(.rows)"' "$J92" 2>/dev/null)"
check "the JSON class rows equal the markdown top classes" '[ -n "$md_top" ] && [ "$(wc -l <<<"$md_top")" -eq 10 ] && [ "$md_top" = "$js_top" ]'
check "the JSON lists every class, not only the top ten" '[ "$(jq ".classes | length" "$J92" 2>/dev/null)" = 12 ]'
check "the class carries kind, workers count and at most 5 sample names" \
  '[ "$(jq -r ".classes[0] | [.class, .kind, .workers, (.workers_sample | length)] | @csv" "$J92" 2>/dev/null)" = "\"error/Edit\",\"error\",7,5" ] && jq -e "[.classes[] | (.workers_sample | length) <= 5] | all" "$J92" >/dev/null 2>&1'
check "the sample names the first workers in the markdown order" '[ "$(jq -r ".classes[0].workers_sample | join(\",\")" "$J92" 2>/dev/null)" = "N101,N102,N103,N104,N105" ]'
check "recurring is true for a class seen before the window, false for a new one" \
  '[ "$(jq -r "[.classes[0].recurring, .classes[1].recurring] | @csv" "$J92" 2>/dev/null)" = "true,false" ]'
check "the route is the router decision for the class, null when it has none" \
  '[ "$(jq -r ".classes[0].route" "$J92" 2>/dev/null)" = "would-file" ] && [ "$(jq -r ".classes[1].route" "$J92" 2>/dev/null)" = "null" ]'
check "the routing list holds the decision, class, ticket and workers" \
  'digest "$C92" | grep -q "would-file error/Edit (workers 8 in 14 d)" && jq -e ".routing | any(.decision == \"would-file\" and .class == \"error/Edit\" and .workers == 8 and has(\"ticket\"))" "$J92" >/dev/null 2>&1'
check "the window is the digest header window and spans 24 hours" \
  '[ "$(jq -r "\"window: \" + .window.start + \" to \" + .window.end + \" (24 h), mode: \" + .mode" "$J92" 2>/dev/null)" = "$(digest "$C92" | grep -o "window: .* (24 h), mode: [a-z-]*")" ] && [ "$(jq "(.window.end | fromdateiso8601) - (.window.start | fromdateiso8601)" "$J92" 2>/dev/null)" = 86400 ]'
check "the totals match the markdown failures line" \
  '[ "$(jq -r "[.totals.rows, .totals.classes, .totals.workers] | @csv" "$J92" 2>/dev/null)" = "18,12,18" ] && digest "$C92" | grep -q "^- failures: 18 rows, 12 classes, 18 workers$"'
check "no worker name beyond the sample reaches the JSON" '[ -f "$J92" ] && ! grep -q "N107" "$J92"'

check "no skip-streak state lands under the home directory" '[ -z "$(find "$HOME/.himmel" -type f 2>/dev/null)" ]'

echo "10. the chief notice reaches a T3 chief that has no kit inbox"
NT="$HERE/failure-route-notify.sh"; N3="$TMP/n3"; mkdir -p "$N3/consoles"
T3ID=4842b4c3-6ad4-4f7f-b9b4-009772e580c8
printf '{"thread":"%s"}' "$T3ID" >"$N3/consoles/chief-neon.t3.json"
: >"$N3/sweep"
printf '#!/usr/bin/env bash\ncat "%s/sweep"\n' "$N3" >"$N3/sweep.sh"
printf '#!/usr/bin/env bash\necho "no inbox for $1" >&2\nexit 1\n' >"$N3/inbox-fail.sh"
printf '#!/usr/bin/env bash\nprintf "%%s|%%s\\n" "$1" "$(cat)" >>"%s/t3.log"\n' "$N3" >"$N3/t3stub.sh"
printf '#!/usr/bin/env bash\nexit 1\n' >"$N3/t3-fail.sh"
chmod +x "$N3"/*.sh
export CADENCE_ALERT_FILE="$N3/alerts.log" CADENCE_ALERT_DEDUPE_DIR="$N3/alert-sent" CADENCE_ALERT_SEND_FAILED_MARK="$N3/send-failed"
FAILURE_ROUTE_SWEEP_CMD="$N3/sweep.sh" FAILURE_ROUTE_INBOX_SEND="$N3/inbox-fail.sh" FAILURE_ROUTE_CONSOLES_DIR="$N3/consoles" FAILURE_ROUTE_T3_SEND="$N3/t3stub.sh" \
  bash "$NT" chief "failure-router: filed ACME-9 (denied/z)" >"$N3/out" 2>&1; rc=$?
check "with no kit inbox and no live lock, the line goes to the registered T3 chief thread and exits 0" '[ "$rc" = 0 ] && [ "$(cat "$N3/t3.log")" = "$T3ID|failure-router: filed ACME-9 (denied/z)" ] && [ ! -s "$N3/alerts.log" ]'
: >"$N3/t3.log"
FAILURE_ROUTE_SWEEP_CMD="$N3/sweep.sh" FAILURE_ROUTE_INBOX_SEND="$N3/inbox-fail.sh" FAILURE_ROUTE_CONSOLES_DIR="$N3/none" FAILURE_ROUTE_T3_SEND="$N3/t3stub.sh" \
  bash "$NT" chief "failure-router: filed ACME-10 (denied/z)" >"$N3/out2" 2>&1; rc=$?
check "with no T3 chief registered and no inbox, it still exits 1 and alerts" '[ "$rc" = 1 ] && [ ! -s "$N3/t3.log" ] && grep -q "failure-review-route .*ACME-10" "$N3/alerts.log"'
printf 'slug=u__himmel__kit-chief session=s3 host=h age=30s status=OK\n' >"$N3/sweep"
printf '#!/usr/bin/env bash\nprintf "%%s|%%s\\n" "$1" "$2" >>"%s/inbox.log"\n' "$N3" >"$N3/inbox-ok.sh"; chmod +x "$N3/inbox-ok.sh"
FAILURE_ROUTE_SWEEP_CMD="$N3/sweep.sh" FAILURE_ROUTE_INBOX_SEND="$N3/inbox-ok.sh" FAILURE_ROUTE_CONSOLES_DIR="$N3/consoles" FAILURE_ROUTE_T3_SEND="$N3/t3-fail.sh" \
  bash "$NT" chief "failure-router: filed ACME-11 (denied/z)" >"$N3/out3" 2>&1; rc=$?
check "a T3 send that fails falls back to the kit inbox of a live chief" '[ "$rc" = 0 ] && [ "$(cat "$N3/inbox.log")" = "kit-chief|failure-router: filed ACME-11 (denied/z)" ]'

echo
echo "test-failure-review:$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
