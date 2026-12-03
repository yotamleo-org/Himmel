#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
VERDICT="$HERE/stage_verdict.py"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/stage-verdict-test.XXXXXX")" || { echo "test-stage-verdict: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
nogrep() { grep "$@"; [ $? -eq 1 ]; }

mkrun() {
  local out="$1" class="$2" task="$3" arm="$4" code="$5" model cost accepted status plumbing d
  case "$arm" in sonnet) model=claude-sonnet-5-5; cost=6 ;; *) model=claude-opus-5-5; cost=10 ;; esac
  accepted=false; status=null; plumbing=null
  case "$code" in a) accepted=true ;; t) status='"timeout"'; plumbing='"timeout"' ;; e) plumbing='"api-error"' ;; esac
  d="$out/$class/$task/${model}_high"
  mkdir -p "$d"
  jq -nc --arg task "$task" --arg model "$model" --argjson cost "$cost" --argjson acc "$accepted" --argjson status "$status" --argjson pl "$plumbing" \
    '{task: $task, model: $model, effort: "high", cost_usd: $cost, accept_ok: $acc, status: $status, plumbing: $pl}' >"$d/runs.jsonl"
}
cls() {
  local out="$1" class="$2" son="$3" opu="$4" i=0 c
  for c in $son; do i=$((i + 1)); [ "$c" = - ] || mkrun "$out" "$class" "t$i" sonnet "$c"; done
  i=0
  for c in $opu; do i=$((i + 1)); [ "$c" = - ] || mkrun "$out" "$class" "t$i" opus "$c"; done
}
verdict_of() { grep "^| $2 |" "$1" | awk -F'|' '{gsub(/^ +| +$/, "", $NF); n = NF - 1; gsub(/^ +| +$/, "", $n); print $n}'; }
col() { grep "^| $2 |" "$1" | awk -F'|' -v n="$3" '{gsub(/^ +| +$/, "", $(n + 1)); print $(n + 1)}'; }

A="$TMP/a"
cls "$A" bug-fix "a r r r r r" "a a a a a r"
cls "$A" ordinary "a a a a a r" "a a a a a r"
cls "$A" spec-backed "a a a r r r" "a a a a r r"
cls "$A" many-file "a a r r r r" "a a a a r r"
python3 "$VERDICT" "$A" >"$TMP/a.out" 2>&1; rc=$?
check "the verdict script prints a table and exits 0" '[ "$rc" -eq 0 ] && grep -q "^| class |" "$TMP/a.out"'
check "Opus accepted on four more tasks of six, Sonnet on one: Opus first" '[ "$(verdict_of "$TMP/a.out" bug-fix)" = "Opus first" ]'
check "Opus no better than Sonnet: Sonnet first" '[ "$(verdict_of "$TMP/a.out" ordinary)" = "Sonnet first" ]'
check "a difference of one sixth with Sonnet at half: undecided" '[ "$(verdict_of "$TMP/a.out" spec-backed)" = undecided ]'
check "a difference of exactly one third with Sonnet at one third: Opus first" '[ "$(verdict_of "$TMP/a.out" many-file)" = "Opus first" ]'
check "the row carries the tasks finished and the accepted count of each cell" '[ "$(col "$TMP/a.out" bug-fix 2)" = 6 ] && [ "$(col "$TMP/a.out" bug-fix 3)" = 1 ] && [ "$(col "$TMP/a.out" bug-fix 4)" = 5 ]'
check "the row carries the mean cost of each cell" '[ "$(col "$TMP/a.out" bug-fix 5)" = 6.00 ] && [ "$(col "$TMP/a.out" bug-fix 6)" = 10.00 ]'
check "at the 1.16 judge price Sonnet first costs 6 + (5/6)(1.16 + 10) = 15.30 and Opus first 10 + (1/6)(1.16 + 10) = 11.86" '[ "$(col "$TMP/a.out" bug-fix 7)" = 15.30 ] && [ "$(col "$TMP/a.out" bug-fix 8)" = 11.86 ]'
check "at the 8.23 judge price Sonnet first costs 21.19 and Opus first 13.04" '[ "$(col "$TMP/a.out" bug-fix 9)" = 21.19 ] && [ "$(col "$TMP/a.out" bug-fix 10)" = 13.04 ]'

B="$TMP/b"
cls "$B" many-file "a a a r r r" "a a a a a r"
python3 "$VERDICT" "$B" >"$TMP/b.out" 2>&1
check "a difference of one third that Sonnet-first cost does not support is undecided under the low price" '[ "$(col "$TMP/b.out" many-file 11)" = undecided ]'
check "the same class is Opus first under the high price" '[ "$(col "$TMP/b.out" many-file 12)" = "Opus first" ]'
check "two judge prices that disagree make the class undecided" '[ "$(col "$TMP/b.out" many-file 13)" = undecided ]'

C="$TMP/c"
cls "$C" bug-fix "a a a a a a" "a a a a a t"
python3 "$VERDICT" "$C" >"$TMP/c.out" 2>&1
check "a timeout counts as finished and as not accepted: Opus accepted 5 of 6" '[ "$(col "$TMP/c.out" bug-fix 2)" = 6 ] && [ "$(col "$TMP/c.out" bug-fix 4)" = 5 ]'
check "the runs list names the timeout as its outcome" 'grep "^| bug-fix/t6 " "$TMP/c.out" | grep -q "timeout"'
D="$TMP/d"
cls "$D" bug-fix "a a a a a a" "a a a a a e"
python3 "$VERDICT" "$D" >"$TMP/d.out" 2>&1
check "a launcher error counts as finished and as not accepted" '[ "$(col "$TMP/d.out" bug-fix 2)" = 6 ] && [ "$(col "$TMP/d.out" bug-fix 4)" = 5 ] && grep "^| bug-fix/t6 " "$TMP/d.out" | grep -q "api-error"'
E="$TMP/e"
cls "$E" ordinary "a a a a a a" "a a a a a -"
python3 "$VERDICT" "$E" >"$TMP/e.out" 2>&1
check "a task with only one cell run is not finished" '[ "$(col "$TMP/e.out" ordinary 2)" = 5 ]'
check "and is listed as unfinished" 'grep -qi "unfinished" "$TMP/e.out" && grep -q "ordinary.*t6" "$TMP/e.out"'

F="$TMP/f"
cls "$F" many-file "a a r r" "a a a a"
cls "$F" bug-fix "a a a a a" "a a a a a"
cls "$F" ordinary "a a r" "a a a"
cls "$F" spec-backed "a a a a a r" "a a a a a r"
python3 "$VERDICT" "$F" >"$TMP/f.out" 2>&1
check "four finished tasks are tested" '[ "$(verdict_of "$TMP/f.out" many-file)" = "Opus first" ]'
check "five finished tasks are tested" '[ "$(verdict_of "$TMP/f.out" bug-fix)" = "Sonnet first" ]'
check "three finished tasks read not tested" '[ "$(verdict_of "$TMP/f.out" ordinary)" = "not tested" ]'
check "a class that is not tested shows no policy cost" 'grep "^| ordinary |" "$TMP/f.out" | grep -q "not tested" && nogrep -q "11\.\|15\." <(grep "^| ordinary |" "$TMP/f.out")'

echo "{\"event\":\"end\",\"result\":\"complete\",\"reason\":null}" >"$F/stage.jsonl"
python3 "$VERDICT" "$F" >"$TMP/f2.out" 2>&1
check "a stage that recorded its end as complete is reported complete" 'grep -qx "stage: complete" "$TMP/f2.out"'
echo "{\"event\":\"end\",\"result\":\"partial\",\"reason\":\"budget: 1.00 USD left\"}" >"$F/stage.jsonl"
python3 "$VERDICT" "$F" >"$TMP/f3.out" 2>&1
check "a stage that stopped is reported partial with its reason, never complete" 'grep -qx "stage: partial budget: 1.00 USD left" "$TMP/f3.out" && nogrep -qx "stage: complete" "$TMP/f3.out"'
check "a stage with no end event is reported partial" 'rm -f "$F/stage.jsonl"; python3 "$VERDICT" "$F" >"$TMP/f4.out" 2>&1; grep -q "^stage: partial" "$TMP/f4.out" && nogrep -qx "stage: complete" "$TMP/f4.out"'
check "the notes cite decision 1137 for the bank" 'grep -q "1137" "$TMP/f4.out"'
check "the notes say guard work off the trust list keeps rule W3 and that a class row keeps W3's review" 'grep -q "W3" "$TMP/f4.out" && grep -qi "review" "$TMP/f4.out"'
check "the notes state the thresholds as shares of finished tasks" 'grep -qi "share" "$TMP/f4.out"'

G="$TMP/g"
cls "$G" bug-fix "a a a a a a" "a a a a a -"
printf '{"event":"run","class":"bug-fix","task":"t6","cell":"claude-opus-5-5:high","rc":1,"status":"error","cost_usd":4,"accepted":false}\n' >"$G/stage.jsonl"
python3 "$VERDICT" "$G" >"$TMP/g.out" 2>&1
check "a launcher error recorded only in stage.jsonl is an outcome: the task is finished and not accepted" '[ "$(col "$TMP/g.out" bug-fix 2)" = 6 ] && [ "$(col "$TMP/g.out" bug-fix 4)" = 5 ] && grep "^| bug-fix/t6 " "$TMP/g.out" | grep -q "error"'
H="$TMP/h"
cls "$H" bug-fix "a a a a a a" "a a a a a a"
mkdir -p "$H/bug-fix/t1/claude-opus-5-5_medium"
jq -c '.effort = "medium"' "$H/bug-fix/t1/claude-opus-5-5_high/runs.jsonl" >"$H/bug-fix/t1/claude-opus-5-5_medium/runs.jsonl"
python3 "$VERDICT" "$H" >"$TMP/h.out" 2>&1; rc=$?
check "a task with two cells of one arm is refused with exit 2, never overwritten" '[ "$rc" -eq 2 ] && grep -q "two opus cells" "$TMP/h.out"'
I="$TMP/i"
cls "$I" bug-fix "a r r r r r" "a a a a a r"
jq -c '.cost_usd = null' "$I/bug-fix/t2/claude-sonnet-5-5_high/runs.jsonl" >"$I/x" && mv "$I/x" "$I/bug-fix/t2/claude-sonnet-5-5_high/runs.jsonl"
python3 "$VERDICT" "$I" >"$TMP/i.out" 2>&1
check "a finished run with no recorded cost makes the class undecided and says so" '[ "$(verdict_of "$TMP/i.out" bug-fix)" = undecided ] && grep -q "no recorded cost" "$TMP/i.out"'
check "and its mean costs and policy prices are not printed from the incomplete data" '[ "$(col "$TMP/i.out" bug-fix 5)" = "–" ] && [ "$(col "$TMP/i.out" bug-fix 7)" = "–" ] && [ "$(col "$TMP/i.out" bug-fix 10)" = "–" ]'
J="$TMP/j"
cls "$J" bug-fix "a a a a a a" "a a a a a -"
printf '{"event":"run","class":"bug-fix","task":"t6","cell":"claude-opus-5-5:high","rc":77,"status":"error","cost_usd":4,"accepted":false}\n' >"$J/stage.jsonl"
python3 "$VERDICT" "$J" >"$TMP/j.out" 2>&1
check "a call the grant refused before launch (exit 77) is not an outcome: the task stays unfinished" '[ "$(col "$TMP/j.out" bug-fix 2)" = 5 ] && grep -qi "unfinished" "$TMP/j.out"'
L="$TMP/l"
cls "$L" bug-fix "a a a" "a a a"
jq -c '.cost_usd = null' "$L/bug-fix/t1/claude-opus-5-5_high/runs.jsonl" >"$L/x" && mv "$L/x" "$L/bug-fix/t1/claude-opus-5-5_high/runs.jsonl"
python3 "$VERDICT" "$L" >"$TMP/l.out" 2>&1
check "a class that is not tested still prints no mean cost when a finished run is unpriced" '[ "$(verdict_of "$TMP/l.out" bug-fix)" = "not tested" ] && [ "$(col "$TMP/l.out" bug-fix 5)" = "–" ] && [ "$(col "$TMP/l.out" bug-fix 6)" = "–" ] && grep -q "bug-fix: 1 finished runs have no recorded cost, so the class shows no mean cost" "$TMP/l.out"'
M="$TMP/m"
mkdir -p "$M"
printf '{"event":"run","class":"bug-fix","task":"t1","cell":"claude-sonnet-5-5:high","rc":77,"status":"error","cost_usd":4,"accepted":false}\n{"event":"end","result":"partial","reason":"the grant refused the first call"}\n' >"$M/stage.jsonl"
python3 "$VERDICT" "$M" >"$TMP/m.out" 2>&1; rc=$?
check "a stage whose only calls were refused reports the recorded stage line, not just no output" '[ "$rc" -eq 2 ] && grep -q "stage: partial the grant refused the first call" "$TMP/m.out"'
K="$TMP/k"
cls "$K" bug-fix "a a a a a a" "a a a a a a"
printf '{"event":"run","class":"bug-fix","task":"t1","cell":"claude-opus-5-5:medium","rc":1,"status":"error","cost_usd":4,"accepted":false}\n' >"$K/stage.jsonl"
python3 "$VERDICT" "$K" >"$TMP/k.out" 2>&1; rc=$?
check "a recorded error for a second cell of an arm that already has a result is refused with exit 2" '[ "$rc" -eq 2 ] && grep -q "two opus cells" "$TMP/k.out"'

python3 "$VERDICT" "$TMP/none" >"$TMP/n.out" 2>&1; rc=$?
check "a folder with no stage output is refused with exit 2" '[ "$rc" -eq 2 ]'
mkdir -p "$TMP/empty"; python3 "$VERDICT" "$TMP/empty" >"$TMP/n2.out" 2>&1; rc=$?
check "an empty stage folder is refused with exit 2" '[ "$rc" -eq 2 ]'

echo "test-stage-verdict: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
