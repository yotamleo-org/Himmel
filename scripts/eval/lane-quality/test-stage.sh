#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
STAGE="$HERE/stage.sh"
. "$HERE/../../lib/timeout-bin.sh"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/stage-test.XXXXXX")" || { echo "test-stage: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
nogrep() { grep "$@"; [ $? -eq 1 ]; }

S=claude-sonnet-5-5:high; O=claude-opus-5-5:high
mkdir -p "$TMP/bucket"
for pair in many-file:many-1 many-file:many-2 spec-backed:spec-1 spec-backed:spec-2 bug-fix:bug-1 bug-fix:bug-2 ordinary:ord-1 ordinary:ord-2; do
  mkdir -p "$TMP/tasks/${pair#*:}"
  printf '{"id": "%s", "class": "%s"}\n' "${pair#*:}" "${pair%%:*}" >"$TMP/tasks/${pair#*:}/task.json"
done
mkdir -p "$TMP/tasks/unlabelled"; printf '{"id": "unlabelled"}\n' >"$TMP/tasks/unlabelled/task.json"

cat >"$TMP/fake-run.sh" <<'FAKE'
#!/usr/bin/env bash
set -u
echo "$*" >>"$FAKE_LOG"
[ "$1" = run ] || exit 64
shift
while [ $# -gt 0 ]; do
  case "$1" in
    --model) model="$2"; shift 2 ;; --effort) effort="$2"; shift 2 ;; --tasks) task="$2"; shift 2 ;;
    --max-usd) cap="$2"; shift 2 ;; --grant-file) grant="$2"; shift 2 ;; --out) out="$2"; shift 2 ;;
    --lane|--grant-bucket|--on-timeout|--timeout) shift 2 ;; *) shift ;;
  esac
done
spent="$grant.spent.jsonl"
usd="$(jq .usd "$grant")"
sum=0; [ ! -s "$spent" ] || sum="$(jq -s 'reduce .[] as $r ({}; .[$r.id] = $r.usd) | add // 0' "$spent")"
awk -v s="$sum" -v c="$cap" -v u="$usd" 'BEGIN{exit !(s + c <= u + 0.000001)}' || exit 77
id="fake-$$-$task-$model"
jq -nc --arg id "$id" --argjson usd "$cap" '{id: $id, state: "reserved", usd: $usd}' >>"$spent"
case "$model" in *sonnet*) v="$FAKE_COST_SONNET" ;; *) v="$FAKE_COST_OPUS" ;; esac
if [ -n "${FAKE_OVERRIDE:-}" ] && [ -f "$FAKE_OVERRIDE" ]; then
  o="$(awk -v t="$task" -v m="$model" '$1 == t && $2 == m {print $3; exit}' "$FAKE_OVERRIDE")"
  [ -z "$o" ] || v="$o"
fi
status=null; state=settled
case "$v" in
  die) kill -9 $$ ;;
  hold) echo ready >"$FAKE_HOLD.ready"; read -r _ <"$FAKE_HOLD.go"; v="$FAKE_COST_SONNET" ;;
  timeout) status='"timeout"'; state=timeout; v="$cap" ;;
  refuse|refuse-529)
    # run.sh's answer to a provider refusal: a status api-error row at cost 0, exit 78
    if [ "$v" = refuse ]; then est=400; emsg="Credit balance is too low"; else est=529; emsg="Overloaded"; fi
    mkdir -p "$out"
    jq -nc --arg task "$task" --arg model "$model" --argjson est "$est" --arg emsg "$emsg" \
      '{task: $task, model: $model, cost_usd: 0, status: "api-error", plumbing: "api-error", is_error: true, api_error_status: $est, api_error_message: $emsg, accept_ok: false}' >>"$out/runs.jsonl"
    jq -nc --arg id "$id" '{id: $id, state: "settled", usd: 0}' >>"$spent"
    exit 78 ;;
esac
mkdir -p "$out"
jq -nc --arg task "$task" --arg model "$model" --arg effort "$effort" --argjson cost "$v" --argjson status "$status" \
  '{task: $task, model: $model, effort: $effort, cost_usd: $cost, status: $status, accept_ok: true}' >>"$out/runs.jsonl"
jq -nc --arg id "$id" --arg st "$state" --argjson usd "$v" '{id: $id, state: $st, usd: $usd}' >>"$spent"
FAKE
chmod +x "$TMP/fake-run.sh"

N=0
new_stage() {
  N=$((N + 1))
  GRANT="$TMP/grant-$N.json"; LOG="$TMP/calls-$N.log"; OUT="$TMP/out-$N"; SPEND="$GRANT.spent.jsonl"
  printf '{"decision": 1700, "usd": %s}\n' "$1" >"$GRANT"
  : >"$LOG"
  [ -z "${2:-}" ] || printf '{"id":"earlier","state":"settled","usd":%s}\n' "$2" >"$SPEND"
}
stage() {
  local qs="$1" qo="$2" cap="$3"; shift 3
  LQ_STAGE_RUN="$TMP/fake-run.sh" LQ_STAGE_TASKS="$TMP/tasks" FAKE_LOG="$LOG" \
    bash "$STAGE" run --cells "$S,$O" --quote "$S=$qs" --quote "$O=$qo" --cap "$cap" \
    --grant-file "$GRANT" --grant-bucket "$TMP/bucket" --out "$OUT" \
    --timeout many-file=300 --timeout spec-backed=600 --timeout bug-fix=900 --timeout ordinary=1200 "$@"
}
last() { tail -n 1; }
tasks_called() { awk '{for (i = 1; i <= NF; i++) if ($i == "--tasks") print $(i + 1)}' "$LOG" | tr '\n' ' '; }
caps_called() { awk '{for (i = 1; i <= NF; i++) if ($i == "--max-usd") print $(i + 1)}' "$LOG" | tr '\n' ' '; }
sum_spent() { jq -s 'reduce .[] as $r ({}; .[$r.id] = $r.usd) | add // 0' "$SPEND"; }

echo "1. the calls: api lane only, no judge, both cells back to back, the classes in turn"
new_stage 1000
FAKE_COST_SONNET=1 FAKE_COST_OPUS=1 stage 1 1 100 >"$TMP/s1.out" 2>&1; rc=$?
check "a stage that runs out of tasks ends complete, exit 0" '[ "$rc" -eq 0 ] && [ "$(last <"$TMP/s1.out")" = complete ]'
check "every call is one cell of one task: 16 calls, each --lane api and --no-judge" '[ "$(wc -l <"$LOG" | tr -d " ")" = 16 ] && [ "$(grep -c -- "--lane api " "$LOG")" = 16 ] && [ "$(grep -c -- "--no-judge" "$LOG")" = 16 ] && nogrep -q -- "--lane native\|--lane openrouter\|--lane claudex\|--judge-model" "$LOG"'
check "the classes are taken in turn, both cells of a task back to back" '[ "$(tasks_called)" = "many-1 many-1 spec-1 spec-1 bug-1 bug-1 ord-1 ord-1 many-2 many-2 spec-2 spec-2 bug-2 bug-2 ord-2 ord-2 " ]'
check "within a task the first cell is Sonnet and the second Opus" '[ "$(awk "{for (i = 1; i <= NF; i++) if (\$i == \"--model\") print \$(i + 1)}" "$LOG" | head -4 | tr "\n" " ")" = "claude-sonnet-5-5 claude-opus-5-5 claude-sonnet-5-5 claude-opus-5-5 " ]'
check "each class has its own timeout and every call records a timeout as an outcome" 'grep -- "--tasks many-1 " "$LOG" | grep -q -- "--timeout 300" && grep -- "--tasks ord-1 " "$LOG" | grep -q -- "--timeout 1200" && [ "$(grep -c -- "--on-timeout record" "$LOG")" = 16 ]'
check "every call names the grant file and its bucket" '[ "$(grep -c -- "--grant-file $GRANT --grant-bucket $TMP/bucket" "$LOG")" = 16 ]'
check "a task with no class is not run" 'nogrep -q unlabelled "$LOG"'
check "each call has its own result folder under the class and task" '[ -f "$OUT/many-file/many-1/claude-sonnet-5-5_high/runs.jsonl" ] && [ -f "$OUT/ordinary/ord-2/claude-opus-5-5_high/runs.jsonl" ]'

echo "2. whole tasks only at the cap"
new_stage 1000
FAKE_COST_SONNET=1 FAKE_COST_OPUS=1 stage 1 1 5 >"$TMP/s2.out" 2>&1; rc=$?
check "a stage that reaches the cap leaves two whole tasks, four calls, and ends partial" '[ "$(wc -l <"$LOG" | tr -d " ")" = 4 ] && [ "$(tasks_called)" = "many-1 many-1 spec-1 spec-1 " ]'
check "the stopped stage says partial and why, and exits 3" '[ "$rc" -eq 3 ] && last <"$TMP/s2.out" | grep -q "^partial budget" '
check "a stopped stage never ends complete" 'nogrep -qx complete "$TMP/s2.out"'
new_stage 1000
FAKE_COST_SONNET=1 FAKE_COST_OPUS=1 stage 1 1 1 >"$TMP/s2b.out" 2>&1; rc=$?
check "a cap under twice the dearest quote starts nothing" '[ "$rc" -eq 3 ] && [ ! -s "$LOG" ] && last <"$TMP/s2b.out" | grep -q "^partial budget"'

echo "3. the price probe"
new_stage 1000
FAKE_COST_SONNET=1.3 FAKE_COST_OPUS=1.3 stage 1 1 100 >"$TMP/s3.out" 2>&1; rc=$?
check "a cell at 1.3 times its quote stops the stage after the third task, six calls" '[ "$rc" -eq 3 ] && [ "$(wc -l <"$LOG" | tr -d " ")" = 6 ] && last <"$TMP/s3.out" | grep -q "^partial price probe"'
new_stage 1000
FAKE_COST_SONNET=1.1 FAKE_COST_OPUS=1.1 stage 1 1 100 >"$TMP/s3b.out" 2>&1; rc=$?
check "a cell at 1.1 times its quote goes on to the end" '[ "$rc" -eq 0 ] && [ "$(wc -l <"$LOG" | tr -d " ")" = 16 ] && [ "$(last <"$TMP/s3b.out")" = complete ]'
new_stage 1000
printf 'bug-1 claude-sonnet-5-5 1.3\n' >"$TMP/ov3"
FAKE_OVERRIDE="$TMP/ov3" FAKE_COST_SONNET=1 FAKE_COST_OPUS=1 stage 1 1 100 >"$TMP/s3c.out" 2>&1; rc=$?
check "the probe judges the mean of a cell over the three tasks, not one run" '[ "$rc" -eq 0 ] && [ "$(last <"$TMP/s3c.out")" = complete ]'

echo "4. a timed-out call is an outcome"
new_stage 1000
printf 'spec-2 claude-opus-5-5 timeout\n' >"$TMP/ov4"
FAKE_OVERRIDE="$TMP/ov4" FAKE_COST_SONNET=1 FAKE_COST_OPUS=1 stage 1 1 100 >"$TMP/s4.out" 2>&1; rc=$?
check "the stage goes on after a timeout and ends complete" '[ "$rc" -eq 0 ] && [ "$(last <"$TMP/s4.out")" = complete ] && [ "$(wc -l <"$LOG" | tr -d " ")" = 16 ]'
check "the timed-out run is recorded as timeout with the budget it reserved as its cost" 'jq -s -e "map(select(.event == \"run\" and .task == \"spec-2\" and .cell == \"$O\")) | length == 1 and .[0].status == \"timeout\" and .[0].cost_usd == 2" "$OUT/stage.jsonl" >/dev/null'
check "the spend file counts the timed-out call at its reserved budget" 'jq -s -e "map(select(.state == \"timeout\")) | length == 1 and .[0].usd == 2" "$SPEND" >/dev/null'

echo "5. each call's cap is twice the dearest quote, never above what is left"
new_stage 1000
FAKE_COST_SONNET=1 FAKE_COST_OPUS=3 stage 1 3 9 >"$TMP/s5.out" 2>&1; rc=$?
check "the fake launcher reserves the cap it was given: twice the dearest quote (6), not the whole remainder (9)" 'jq -s -e "[.[] | select(.state == \"reserved\") | .usd][0] == 6" "$SPEND" >/dev/null && [ "$(caps_called | awk "{print \$1 + 0}")" = 6 ]'
new_stage 1000
FAKE_COST_SONNET=4 FAKE_COST_OPUS=3 stage 1 3 9 >"$TMP/s5b.out" 2>&1; rc=$?
check "a call is never given more than what is left: 6, then 5 after a run that cost 4" 'jq -s -e "[.[] | select(.state == \"reserved\") | .usd] == [6, 5]" "$SPEND" >/dev/null'
check "a stage whose remainder is under twice the dearest quote stops before the next task" '[ "$rc" -eq 3 ] && [ "$(wc -l <"$LOG" | tr -d " ")" = 2 ]'
new_stage 1000
printf 'ord-1 claude-sonnet-5-5 timeout\n' >"$TMP/ov5"
FAKE_OVERRIDE="$TMP/ov5" FAKE_COST_SONNET=1 FAKE_COST_OPUS=1 stage 1 1 100 >"$TMP/s5c.out" 2>&1
check "one timeout records twice the quote as spent, not the whole cap, and the stage goes on" 'jq -s -e "map(select(.event == \"run\" and .status == \"timeout\")) | .[0].cost_usd == 2" "$OUT/stage.jsonl" >/dev/null && [ "$(wc -l <"$LOG" | tr -d " ")" = 16 ]'

new_stage 1000
printf 'spec-1 claude-sonnet-5-5 timeout\n' >"$TMP/ov5d"
FAKE_OVERRIDE="$TMP/ov5d" FAKE_COST_SONNET=1 FAKE_COST_OPUS=1 stage 1 1 4 >"$TMP/s5d.out" 2>&1; rc=$?
check "a task is admitted only when its first cell timing out at its cap still leaves the second cell its quote: the stage stops before it" '[ "$rc" -eq 3 ] && [ "$(wc -l <"$LOG" | tr -d " ")" = 2 ] && last <"$TMP/s5d.out" | grep -q "^partial budget"'
new_stage 1000
printf 'many-1 claude-sonnet-5-5 timeout\n' >"$TMP/ov5e"
FAKE_OVERRIDE="$TMP/ov5e" FAKE_COST_SONNET=1 FAKE_COST_OPUS=3 stage 1 3 8 >"$TMP/s5e.out" 2>&1; rc=$?
check "with unequal quotes a task is admitted only when the cheaper first cell timing out at twice the dearest quote still leaves the dearer cell its quote: the stage makes no call" '[ "$rc" -eq 3 ] && [ ! -s "$LOG" ] && last <"$TMP/s5e.out" | grep -q "^partial budget"'

echo "6. the grant's spend file bounds every stage under it"
new_stage 10 7
FAKE_COST_SONNET=1 FAKE_COST_OPUS=1 stage 1 1 100 >"$TMP/s6.out" 2>&1; rc=$?
check "a second stage into a new folder, under a grant that already holds spend, is capped at the rest" '[ "$(caps_called | awk "{print \$1 + 0}")" = 2 ] && [ "$(sum_spent | awk "{print \$1 + 0}")" -le 10 ]'
check "and it stops partial when what is left is under twice the dearest run" '[ "$rc" -eq 3 ] && [ "$(wc -l <"$LOG" | tr -d " ")" = 2 ] && last <"$TMP/s6.out" | grep -q "^partial budget"'
new_stage 9
printf 'many-1 claude-sonnet-5-5 die\n' >"$TMP/ov6"
FAKE_OVERRIDE="$TMP/ov6" FAKE_COST_SONNET=3 FAKE_COST_OPUS=3 stage 3 3 100 >"$TMP/s6b.out" 2>&1; rc=$?
check "a launcher killed mid-call ends the stage partial and its reservation stays on the spend file" '[ "$rc" -eq 3 ] && last <"$TMP/s6b.out" | grep -q "^partial " && [ "$(jq -s "map(select(.state == \"reserved\")) | length" "$SPEND")" = 1 ] && [ "$(sum_spent | awk "{print \$1 + 0}")" = 6 ]'
OUT1="$OUT"; GRANT1="$GRANT"
LOG="$TMP/calls-after-kill.log"; : >"$LOG"; OUT="$TMP/out-after-kill"
FAKE_COST_SONNET=3 FAKE_COST_OPUS=3 stage 3 3 100 >"$TMP/s6c.out" 2>&1; rc=$?
check "the killed call's reservation still counts: a second stage is refused, no call made, when nothing is left" '[ "$rc" -eq 3 ] && [ ! -s "$LOG" ] && last <"$TMP/s6c.out" | grep -q "^partial budget"'
new_stage 9
mkfifo "$TMP/hold.ready" "$TMP/hold.go"
printf 'many-1 claude-sonnet-5-5 hold\n' >"$TMP/ov6d"
FIRST_LOG="$LOG"; FIRST_OUT="$OUT"
( FAKE_HOLD="$TMP/hold" FAKE_OVERRIDE="$TMP/ov6d" FAKE_COST_SONNET=1 FAKE_COST_OPUS=3 stage 1 3 9 >"$TMP/s6d.out" 2>&1 ) &
first=$!
${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 20} cat "$TMP/hold.ready" >/dev/null
LOG="$TMP/calls-second.log"; : >"$LOG"; OUT="$TMP/out-second"
FAKE_COST_SONNET=1 FAKE_COST_OPUS=3 stage 1 3 9 >"$TMP/s6e.out" 2>&1; rc2=$?
${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 10} bash -c 'printf "go\n" >"$1"' _ "$TMP/hold.go"
wait "$first"; rc1=$?
check "a second stage started while the first holds its reservation is refused, no call made" '[ "$rc2" -eq 3 ] && [ ! -s "$LOG" ] && last <"$TMP/s6e.out" | grep -q "^partial budget"'
check "the first stage, released, finishes its task and stops partial at the rest" '[ "$rc1" -eq 3 ] && [ "$(wc -l <"$FIRST_LOG" | tr -d " ")" = 2 ]'

new_stage 1000 1
printf '5\n' >"$SPEND.floor"
rm -f "$SPEND"
FAKE_COST_SONNET=1 FAKE_COST_OPUS=1 stage 1 1 100 >"$TMP/s6f.out" 2>&1; rc=$?
check "a spend file deleted or cut below the line count the harness last wrote stops the stage partial before any call" '[ "$rc" -eq 3 ] && [ ! -s "$LOG" ] && last <"$TMP/s6f.out" | grep -q "^partial the spend file is unreadable"'

echo "7. refusals before any call"
new_stage 1000
LQ_STAGE_RUN="$TMP/fake-run.sh" LQ_STAGE_TASKS="$TMP/tasks" FAKE_LOG="$LOG" bash "$STAGE" run --cells "$S,$O" --quote "$S=1" --quote "$O=1" --cap 100 \
  --grant-file "$GRANT" --grant-bucket "$TMP/bucket" --out "$OUT" --timeout many-file=300 >"$TMP/s7.out" 2>&1; rc=$?
check "a class with no timeout is refused with exit 64 and no call" '[ "$rc" -eq 64 ] && grep -q "timeout" "$TMP/s7.out" && [ ! -s "$LOG" ]'
LQ_STAGE_RUN="$TMP/fake-run.sh" LQ_STAGE_TASKS="$TMP/tasks" FAKE_LOG="$LOG" bash "$STAGE" run --cells "$S,$O" --quote "$S=1" --cap 100 \
  --grant-file "$GRANT" --grant-bucket "$TMP/bucket" --out "$OUT" --timeout many-file=300 --timeout spec-backed=600 --timeout bug-fix=900 --timeout ordinary=1200 >"$TMP/s7b.out" 2>&1; rc=$?
check "a cell with no quote is refused with exit 64 and no call" '[ "$rc" -eq 64 ] && grep -q "quote" "$TMP/s7b.out" && [ ! -s "$LOG" ]'
LQ_STAGE_RUN="$TMP/fake-run.sh" LQ_STAGE_TASKS="$TMP/tasks" FAKE_LOG="$LOG" bash "$STAGE" run --cells "$S,$O" --quote "$S=1" --quote "$O=1" --cap 100 \
  --grant-file "$TMP/none.json" --grant-bucket "$TMP/bucket" --out "$OUT" --timeout many-file=300 --timeout spec-backed=600 --timeout bug-fix=900 --timeout ordinary=1200 >"$TMP/s7c.out" 2>&1; rc=$?
check "a missing grant file is refused with exit 64 and no call" '[ "$rc" -eq 64 ] && grep -q "grant file" "$TMP/s7c.out" && [ ! -s "$LOG" ]'
mkdir -p "$OUT"; : >"$OUT/stage.jsonl"
FAKE_COST_SONNET=1 FAKE_COST_OPUS=1 stage 1 1 100 >"$TMP/s7d.out" 2>&1; rc=$?
check "an output folder that already holds a stage is refused with exit 64 and no call" '[ "$rc" -eq 64 ] && grep -q "already" "$TMP/s7d.out" && [ ! -s "$LOG" ]'

new_stage 1000
LQ_STAGE_RUN="$TMP/fake-run.sh" LQ_STAGE_TASKS="$TMP/tasks" FAKE_LOG="$LOG" bash "$STAGE" run --cells "$S,$O" --quote "$S=1" --quote "$O=1" --cap 100 \
  --grant-file "$GRANT" --grant-bucket "$TMP/bucket" --out "$OUT" --timeout many-file=300 --timeout spec-backed=600 --timeout bug-fix=900 --timeout ordinary=00 >"$TMP/s7e.out" 2>&1; rc=$?
check "a timeout of zero written as 00 is refused with exit 64 and no call" '[ "$rc" -eq 64 ] && grep -q "above zero" "$TMP/s7e.out" && [ ! -s "$LOG" ]'
new_stage 1000
printf '{"decision": 1700, "usd": 1000} {bad' >"$GRANT"
FAKE_COST_SONNET=1 FAKE_COST_OPUS=1 stage 1 1 100 >"$TMP/s7h.out" 2>&1; rc=$?
check "a grant file with a valid object followed by malformed JSON is refused with exit 64 and no call" '[ "$rc" -eq 64 ] && grep -q "positive usd" "$TMP/s7h.out" && [ ! -s "$LOG" ]'
new_stage 1000
LQ_STAGE_RUN="$TMP/fake-run.sh" LQ_STAGE_TASKS="$TMP/tasks" FAKE_LOG="$LOG" bash "$STAGE" run --cells "m_a:b,m:a_b" --quote "m_a:b=1" --quote "m:a_b=1" --cap 100 \
  --grant-file "$GRANT" --grant-bucket "$TMP/bucket" --out "$OUT" --timeout many-file=300 --timeout spec-backed=600 --timeout bug-fix=900 --timeout ordinary=1200 >"$TMP/s7f.out" 2>&1; rc=$?
check "two cells that share a folder name are refused with exit 64 and no call" '[ "$rc" -eq 64 ] && grep -q "folder name" "$TMP/s7f.out" && [ ! -s "$LOG" ]'
new_stage 1000 -5
FAKE_COST_SONNET=1 FAKE_COST_OPUS=1 stage 1 1 100 >"$TMP/s7g.out" 2>&1; rc=$?
check "a spend file with a negative amount stops the stage partial before any call" '[ "$rc" -eq 3 ] && [ ! -s "$LOG" ] && last <"$TMP/s7g.out" | grep -q "^partial the spend file is unreadable"'

echo "8. the remaining budget rounds down to the cent"
new_stage 1000
FAKE_COST_SONNET=1.494 FAKE_COST_OPUS=1 stage 1 0.4 3 >"$TMP/s8.out" 2>&1
check "after a run that cost 1.494 of 3, the next call is given 1.50, not 1.51" '[ "$(caps_called | awk "{print \$1 \" \" \$2}")" = "2.00 1.50" ]'

echo "9. a call the provider refused ends the stage at once"
new_stage 1000
printf 'many-1 claude-sonnet-5-5 refuse\n' >"$TMP/ov9"
FAKE_OVERRIDE="$TMP/ov9" FAKE_COST_SONNET=1 FAKE_COST_OPUS=1 stage 1 1 100 >"$TMP/s9.out" 2>&1; rc=$?
check "a refused Credit balance is too low call: the stage makes one call and ends partial credit-exhausted, exit 3" '[ "$rc" -eq 3 ] && [ "$(wc -l <"$LOG" | tr -d " ")" = 1 ] && last <"$TMP/s9.out" | grep -q "^partial credit-exhausted"'
check "its run event is status api-error at cost 0, not accepted, with the reason" 'jq -s -e "map(select(.event == \"run\")) | length == 1 and .[0].status == \"api-error\" and .[0].accepted == false and .[0].cost_usd == 0 and (.[0].reason | test(\"Credit balance is too low\"))" "$OUT/stage.jsonl" >/dev/null'
check "no run event of the stopped stage says ok, and the stage never ends complete" 'nogrep -q "\"status\":\"ok\"" "$OUT/stage.jsonl" && nogrep -qx complete "$TMP/s9.out"'
check "the end event is partial with the reason credit-exhausted" 'jq -s -e "last | .event == \"end\" and .result == \"partial\" and (.reason | startswith(\"credit-exhausted\"))" "$OUT/stage.jsonl" >/dev/null'
new_stage 1000
printf 'many-1 claude-sonnet-5-5 refuse-529\n' >"$TMP/ov9b"
FAKE_OVERRIDE="$TMP/ov9b" FAKE_COST_SONNET=1 FAKE_COST_OPUS=1 stage 1 1 100 >"$TMP/s9b.out" 2>&1; rc=$?
check "any other provider refusal also stops the stage after one call, named api-error with its status" '[ "$rc" -eq 3 ] && [ "$(wc -l <"$LOG" | tr -d " ")" = 1 ] && last <"$TMP/s9b.out" | grep -q "^partial api-error 529" && jq -s -e "map(select(.event == \"run\")) | .[0].status == \"api-error\"" "$OUT/stage.jsonl" >/dev/null'

echo "test-stage: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
