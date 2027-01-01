#!/usr/bin/env bash
# scripts/eval/worker-digest/test-failure-router.sh - hermetic suite for the failure router (P5).
# shellcheck disable=SC2016,SC2034,SC2012  # check() evals single-quoted asserts that read these vars
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REAL="$HERE/failure_router.py"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/failure-router-test.XXXXXX")" || { echo "test-failure-router: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT
jq '.min_workers = 1 | del(.max_new, .stuck_workers)' "$HERE/failure-routes.table.json" >"$TMP/table-low.json"
touch "$TMP/go"
export HIMMEL_FAILURE_ROUTES_GO="$TMP/go"
FR="$TMP/fr.py"
cat >"$FR" <<EOF0
import runpy, sys
args = sys.argv[1:]
if args[:1] == ["route"] and "--table" not in args:
    args += ["--table", "$TMP/table-low.json"]
sys.argv = ["$REAL"] + args
runpy.run_path("$REAL", run_name="__main__")
EOF0
export HIMMEL_WORKER_SESSION_FAILURES_LEDGER="$TMP/never-ledger.jsonl"
export HIMMEL_FAILURE_ROUTES_LOG="$TMP/never-log.jsonl"
export HIMMEL_FAILURE_ROUTES_STATE="$TMP/never-state.json"
export HIMMEL_FAILURE_INBOX="$TMP/never-inbox.md"
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
lines() { if [ -f "$1" ]; then grep -c . "$1"; else echo 0; fi; }
dlines() { if [ -f "$1" ]; then grep -c '"kind":"route-decision"' "$1"; else echo 0; fi; }
decs() { jq -c 'select(.kind == "route-decision")' "$1"; }
CANARY=CANARY4670zq
export JIRA_PROJECT_KEY=ACME
NOW=2026-10-07T12:00:00Z

STUB="$TMP/stub"; mkdir -p "$STUB"
cat >"$STUB/jira" <<'EOF'
#!/usr/bin/env bash
d="$(dirname "$0")"
printf '%s\n' "$*" >>"$d/calls.log"
op="$1"; shift
# With LOGPROBE set, record how many intent lines the log held when a send arrived.
case "$op" in create|comment) [ -n "${LOGPROBE:-}" ] && { grep -c route-intent "$LOGPROBE" 2>/dev/null; true; } >>"$d/intent-seen.log" ;; esac
grab() { while [ $# -gt 0 ]; do case "$1" in --desc-file|--comment-file) cp "$2" "$d/body.$op.$(wc -l <"$d/calls.log")"; shift 2 ;; *) shift ;; esac; done; }
case "$op" in
  list) if [ -f "$d/needs-git-cwd" ] && ! git rev-parse --git-dir >/dev/null 2>&1; then echo "JIRA_BASE_URL is not set" >&2; exit 1; fi
        [ -f "$d/list.err" ] && cat "$d/list.err" >&2
        lbl="$(printf '%s' "$*" | sed -n 's/.*labels = "\([^"]*\)".*/\1/p')"; [ -f "$d/list.$lbl" ] && cat "$d/list.$lbl"; exit "$(cat "$d/list.rc" 2>/dev/null || echo 0)" ;;
  transition) [ -f "$d/transition.fail" ] && exit 1; echo "$*" >>"$d/transitions.log" ;;
  create) grab "$@"
        f=""; lbl=""; sec=""; ttl=""; all="$*"
        while [ $# -gt 0 ]; do case "$1" in --desc-file) f="$2"; shift 2 ;; --labels) lbl="$2"; shift 2 ;; --sector) sec="$2"; shift 2 ;; --title) ttl="$2"; shift 2 ;; *) shift ;; esac; done
        printf '%s\n' "$ttl" >>"$d/titles.log"
        [ -f "$d/create.err" ] && { cat "$d/create.err" >&2; exit 1; }
        [ -f "$d/break-batch" ] && { b="$(cat "$d/break-batch")"; rm -f "$b" 2>/dev/null; mkdir -p "$b"; }
        for h in Impact What Why Plan DoD "Agent detail"; do
          grep -q "^## $h\$" "$f" || { echo "jira: refused: ticket body lacks the ticket shape: missing \"## $h\"" >&2; exit 1; }
        done
        for h in Plan DoD; do
          awk -v h="## $h" '$0 == h {s = 1; next} /^## / {s = 0} s && /^([-*]|[0-9]+[.)]) [^<]/ {ok = 1} END {exit !ok}' "$f" \
            || { echo "jira: refused: \"## $h\" has no bullet or numbered line" >&2; exit 1; }
        done
        case ",$lbl," in *,standalone,*) ;; *) echo "jira: refused: a Task needs --parent or --labels standalone" >&2; exit 1 ;; esac
        [ -n "$sec" ] || { echo "jira: refused: no Sector, pass --sector" >&2; exit 1; }
        # What the real CLI refuses: a Task with no placement (create.ts placeAtFiling), after the title warning.
        case " $all " in
          *" --proposed-version "*|*" --fix-version "*) ;;
          *) printf 'jira: warning: title does not fit the template: it is too long (99 characters, keep it at most 90) (filing anyway)\nTicket title (system or user-facing):\n  system:       <Sector>: <the result>\nA Task needs a placement (sector: %s): pass --proposed-version <v> to file it with a proposed version\n' "$sec" >&2; exit 1 ;;
        esac
        printf '%s\n' "$sec" >>"$d/sectors.log"
        printf '%s\n' "$all" >>"$d/creates.log"
        [ "$(wc -c <"$f")" -gt 8000 ] && { echo "HTTP 400: The entered text is too long. It exceeds the allowed limit" >&2; exit 1; }
        n=$(( $(cat "$d/n" 2>/dev/null || echo 9000) + 1 )); echo "$n" >"$d/n"; echo "Created ACME-$n" ;;
  comment) grab "$@"; echo "Comment added to $1" ;;
  *) exit 9 ;;
esac
EOF
chmod +x "$STUB/jira"
cat >"$STUB/notify" <<'EOF2'
#!/usr/bin/env bash
case "${1:-}:$#" in
  chief:2|intake:3) ;;
  *) exit 64 ;;
esac
printf '%s\n' "$*" >>"$(dirname "$0")/notify.log"
EOF2
chmod +x "$STUB/notify"
export FAILURE_ROUTER_NOTIFY_CMD="$STUB/notify"

LED="$TMP/ledger.jsonl"; ST="$TMP/state.json"; LOG="$TMP/routes.log.jsonl"; INBOX="$TMP/inbox.md"
calls() { if [ -f "$STUB/calls.log" ]; then grep -c "^$1 " "$STUB/calls.log"; else echo 0; fi; }
route() { python3 "$FR" route --ledger "$LED" --state "$ST" --log "$LOG" --inbox "$INBOX" --now "$NOW" --jira-bin "$STUB/jira" "$@"; }
SEQ=0
again() { tail -n 1 "$LED" >"$TMP/last.jsonl"; cat "$TMP/last.jsonl" >>"$LED"; }
row() {
  SEQ=$((SEQ + 1))
  local worker="$1" cls="$2" ir="${3:-0}" rec="${4:-false}" role="${5:-worker}" ts="${6:-2026-10-06T10:00:00Z}" fr="${7:-}"
  local id=main; [ "$role" = worker ] || id="agent-$SEQ"
  jq -nc --arg worker "$worker" --arg cls "$cls" --argjson ir "$ir" --argjson rec "$rec" --arg role "$role" --arg id "$id" \
    --arg ts "$ts" --arg fr "$fr" --arg sid "$(printf '4670c1a5-0000-4000-8000-%012d' "$SEQ")" --arg c "$CANARY" '
    {v:1, ts:$ts, host:"h", source:"scripts/eval/worker-digest/worker_ledger.py", kind:"leg-failure", session:$sid,
     leg:(if $worker == "null" then null else $worker end), console:$c, ticket:"ACME-4670", pr:1990,
     agent:{id:$id, role:$role, kind:$c, model:"claude-opus-5-5"}, class:$cls, failure:($cls | split("/")[0]),
     count:2, identical_retry:$ir, recovered:$rec, first_ts:1, last_ts:2, tool_call_ids:[$c]}
    + (if $fr == "" then {} else {final_red:($fr == "true")} end)
    + (if ($cls | startswith("denied/")) then {stopped:true} else {} end)' >>"$LED"
}

echo "0. RED guard: the router exists"
check "failure_router.py is present" '[ -f "$FR" ]'

echo "a. two distinct workers with identical retry file exactly one ticket"
row N100 denied/guard-pr-check-literal 1
row N200 denied/guard-pr-check-literal 2
row N500 denied/guard-gh 1
again
row N100 traj/claim-unverified; row N200 traj/claim-unverified
row N100 traj/red-before-green; row N200 traj/red-before-green
row N100 blocked/-; row N200 blocked/-
row N100 suite/test-tick.sh 0 false worker 2026-10-06T10:00:00Z false; row N200 suite/test-tick.sh 0 false worker 2026-10-06T10:00:00Z false
row N100 run_error/overloaded; row N200 run_error/overloaded
row N100 denied/block-git-stash 1 false subagent; row N200 denied/block-git-stash 1 false subagent
row N100 denied/guard-relay-writes 1; row N200 denied/guard-relay-writes 1 false worker 2026-09-01T10:00:00Z
row null denied/check-push-target 1; again
route >"$TMP/a.out" 2>&1 || bad "route exits 0: $(head -c 400 "$TMP/a.out")"
check "exactly one create through the stub" '[ "$(calls create)" = 1 ]'
check "a label search ran before the create, over every status" 'grep -q "^list --jql project = ACME AND labels = \"fl-denied-guard-pr-check-literal\" --limit 5" "$STUB/calls.log"'
check "the create carries the two labels, Task, no fixVersion" 'grep -q -- "^create .*--type Task" "$STUB/calls.log" && grep -q -- "^create .*--labels failure-loop,fl-denied-guard-pr-check-literal" "$STUB/calls.log" &&! grep -q -- "--fix-version" "$STUB/calls.log"'
body="$(ls "$STUB"/body.create.* 2>/dev/null | head -n 1)"
check "the ticket body passes the alphabet check" '[ -n "$body" ] && python3 "$FR" check-body "$body" >/dev/null'
check "the body carries the seven ticket sections, Proof among them" '[ "$(grep -c "^## " "$body")" = 7 ] && grep -q "^## Proof$" "$body"'
check "the create names the standalone label and the table sector" 'grep -q -- "^create .*--labels failure-loop,fl-denied-guard-pr-check-literal,standalone" "$STUB/calls.log" && grep -q -F -- "--sector Quality & proof" "$STUB/calls.log" && [ "$(cat "$STUB/sectors.log")" = "Quality & proof" ]'
check "the body names the class, the worker count and both workers" 'grep -q "denied/guard-pr-check-literal" "$body" && grep -q "distinct workers (14 d): 2" "$body" && grep -q "N100, N200" "$body"'
check "no canary in the body, the call log, the state or the decision log" '! grep -q "$CANARY" "$body" "$STUB/calls.log" "$ST" "$LOG"'
check "one filed line, carrying the ticket" '[ "$(dlines "$LOG")" = 1 ] && decs "$LOG" | jq -e "select(.class == \"denied/guard-pr-check-literal\") | .decision == \"filed\" and .ticket == \"ACME-9001\" and .workers == 2 and (.ts | test(\"^2026-10-07T12:00:00\"))" >/dev/null'
check "e. two rows of one session count as one worker: no decision" '! grep -q "denied/guard-gh" "$LOG"'
check "signal-only, never-routed and run_error classes log nothing" '! grep -Eq "traj/|blocked/|suite/test-tick|run_error/" "$LOG"'
check "a subagent-role denial does not count" '! grep -q "block-git-stash" "$LOG"'
check "a row older than 14 days does not count" '! grep -q "guard-relay-writes" "$LOG"'
check "one session with no old label is one worker" '! grep -q "check-push-target" "$LOG"'
check "the state file maps the class to its ticket" 'jq -e ".classes[\"denied/guard-pr-check-literal\"].ticket == \"ACME-9001\"" "$ST" >/dev/null'

echo "b. a third worker comments once; no new worker writes nothing"
route >"$TMP/b0.out" 2>&1
check "a rerun with no new worker makes no call and no line" '[ "$(calls create)" = 1 ] && [ "$(calls comment)" = 0 ] && [ "$(dlines "$LOG")" = 1 ]'
GL="$STUB/list.fl-denied-guard-pr-check-literal"
printf 'ACME-9001\tTask\tTo Do\tlegs retype past guard-pr-check-literal\n' >"$GL"
row N300 denied/guard-pr-check-literal 1
route >"$TMP/b.out" 2>&1 || bad "route exits 0 on the third worker"
check "one comment on the ticket, no new create" '[ "$(calls comment)" = 1 ] && [ "$(calls create)" = 1 ] && grep -q "^comment ACME-9001 --comment-file " "$STUB/calls.log"'
cbody="$(ls "$STUB"/body.comment.* 2>/dev/null | head -n 1)"
check "the comment body passes the alphabet check and has the new count" '[ -n "$cbody" ] && python3 "$FR" check-body "$cbody" >/dev/null && grep -q "distinct workers (14 d): 3" "$cbody"'
check "one commented line" '[ "$(dlines "$LOG")" = 2 ] && [ "$(decs "$LOG" | jq -r "select(.decision == \"commented\") | .ticket")" = ACME-9001 ]'
row N400 denied/guard-pr-check-literal 1
route >/dev/null 2>&1
check "a fourth worker the same day does not comment twice" '[ "$(calls comment)" = 1 ] && [ "$(decs "$LOG" | jq -r "select(.workers == 4) | .decision")" = skipped:comment-daily ]'

echo "c + d. a 4th class the same day and the memory-inbox candidate"
row N100 suite/test-board.sh 0 false worker 2026-10-06T10:00:00Z true; row N200 suite/test-board.sh 0 false worker 2026-10-06T10:00:00Z true
row N100 denied/permission-prompt; row N200 denied/permission-prompt
route >/dev/null 2>&1
check "two more classes file (3 today)" '[ "$(calls create)" = 3 ] && [ "$(decs "$LOG" | jq -r "select(.decision == \"filed\") | .class" | sort -u | wc -l)" -eq 3 ]'
row N100 denied/classifier:merge-without-review; row N200 denied/classifier:merge-without-review
route >"$TMP/c.out" 2>&1 || bad "route exits 0 on the 4th class"
check "c. the 4th class files its own ticket and writes one filed line" '[ "$(calls create)" = 4 ] && [ "$(decs "$LOG" | jq -r "select(.class == \"denied/classifier:all\") | .decision")" = filed ]'
check "d. the classifier recurrence writes one memory-inbox candidate" '[ "$(grep -c "^- " "$INBOX")" = 1 ] && grep -q "denied/classifier:all" "$INBOX" && grep -q "shell-and-gate-traps.md" "$INBOX"'
check "the inbox line carries no canary" '! grep -q "$CANARY" "$INBOX"'
check "only the classifier class writes to the inbox" '! grep -Eq "permission-prompt|test-board|guard-pr-check" "$INBOX"'
route >/dev/null 2>&1
check "a rerun with no new worker adds no inbox line and no log line" '[ "$(grep -c "^- " "$INBOX")" = 1 ] && [ "$(dlines "$LOG")" = 6 ]'
route --now 2026-10-08T12:00:00Z >/dev/null 2>&1
check "the next day the open ticket gets its daily comment and nothing new is filed" '[ "$(calls create)" = 4 ] && [ "$(calls comment)" = 2 ] && [ "$(decs "$LOG" | jq -r "select(.class == \"denied/classifier:all\") | .decision")" = filed ]'
check "and it still writes no second inbox candidate" '[ "$(grep -c "^- " "$INBOX")" = 1 ]'

echo "f. every decision has exactly one decision-log line"
check "the log is 7 lines, one per decision, in order" '[ "$(dlines "$LOG")" = 7 ] && [ "$(decs "$LOG" | jq -r .decision | tr "\n" " ")" = "filed commented skipped:comment-daily filed filed filed commented " ]'
check "every line is the standard envelope plus {class,workers,decision,ticket}" '[ "$(decs "$LOG" | jq -c "keys" | sort -u)" = "[\"class\",\"decision\",\"host\",\"kind\",\"source\",\"ticket\",\"ts\",\"v\",\"workers\"]" ] && decs "$LOG" | jq -e -s "length > 0 and all(.[]; .v == 1 and .kind == \"route-decision\" and .source == \"scripts/eval/worker-digest/failure_router.py\" and (.host | length) > 0)" >/dev/null'
check "every route-intent line is the standard envelope plus {class,workers,intent}, and each one precedes a decision line" '[ "$(jq -c "select(.kind == \"route-intent\") | keys" "$LOG" | sort -u)" = "[\"class\",\"host\",\"intent\",\"kind\",\"source\",\"ts\",\"v\",\"workers\"]" ] && [ "$(jq -r .kind "$LOG" | grep -c route-intent)" = "$(( $(dlines "$LOG") - $(decs "$LOG" | jq -r .decision | grep -Ec "^(skipped|capped|recurred)") ))" ]'

echo "dry-run writes nothing and calls no Jira"
row N600 denied/guard-pr-check-literal 1
row N100 error/Edit; row N200 error/Edit; row N300 error/Edit
before="$(cat "$ST" "$LOG" "$INBOX" | sha256sum)"; ncalls="$(lines "$STUB/calls.log")"
route --now 2026-10-09T12:00:00Z --dry-run >"$TMP/dry.out" 2>&1 || bad "route --dry-run exits 0"
check "no call, no state, log or inbox change" '[ "$(lines "$STUB/calls.log")" = "$ncalls" ] && [ "$(cat "$ST" "$LOG" "$INBOX" | sha256sum)" = "$before" ]'
check "it prints what it would do" 'grep -q "would-comment" "$TMP/dry.out" && grep -q "would-file" "$TMP/dry.out" && grep -q "error/Edit" "$TMP/dry.out"'

echo "a Done ticket is never re-filed or reopened"
printf 'ACME-9001\tTask\tDone\tlegs retype past guard-pr-check-literal\n' >"$GL"
route --now 2026-10-09T12:00:00Z >/dev/null 2>&1
check "recurred-after-done, no comment and no create for it" '[ "$(decs "$LOG" | jq -r "select(.class == \"denied/guard-pr-check-literal\") | .decision" | tail -n 1)" = recurred-after-done ] && [ "$(calls comment)" = 2 ] && [ "$(grep -c "fl-denied-guard-pr-check-literal" "$STUB/calls.log")" -ge 1 ] && [ "$(grep "^create " "$STUB/calls.log" | grep -c "fl-denied-guard-pr-check-literal")" = 1 ]'

echo "fail closed for Jira"
F2="$TMP/f2"; mkdir -p "$F2"; cp "$LED" "$F2/l.jsonl"
printf 'not json' >"$F2/state.json"; n0="$(calls create)"
python3 "$FR" route --ledger "$F2/l.jsonl" --state "$F2/state.json" --log "$F2/log" --inbox "$F2/inbox" --now "$NOW" --jira-bin "$STUB/jira" >/dev/null 2>&1
check "an unreadable state file calls nothing and logs skipped:state-unreadable" '[ "$(calls create)" = "$n0" ] && [ "$(jq -r .decision "$F2/log" | sort -u)" = skipped:state-unreadable ] && [ ! -f "$F2/inbox" ]'
echo 1 >"$STUB/list.rc"
python3 "$FR" route --ledger "$F2/l.jsonl" --state "$F2/fresh.json" --log "$F2/log2" --inbox "$F2/inbox" --now "$NOW" --jira-bin "$STUB/jira" >/dev/null 2>&1
check "a search error files nothing and logs skipped:search-error" '[ "$(calls create)" = "$n0" ] && [ "$(jq -r .decision "$F2/log2" | sort -u)" = skipped:search-error ]'
rm -f "$STUB/list.rc"
printf -- '- class: denied/x\n- note: %s\n' "$CANARY" >"$TMP/badbody"
check "check-body refuses a line outside the alphabet" '! python3 "$FR" check-body "$TMP/badbody" >/dev/null 2>&1'
printf -- '- class: denied/x\n- workers: N1, rm -rf /\n' >"$TMP/badbody2"
check "check-body refuses a value outside its label's alphabet" '! python3 "$FR" check-body "$TMP/badbody2" >/dev/null 2>&1'

F3="$TMP/f3"; mkdir -p "$F3"; n0="$(calls create)"
SAVE="$LED"; LED="$F3/l.jsonl"; row N1 denied/guard-x 1; row N2 denied/guard-x 1; LED="$SAVE"
printf 'Error: unexpected response\n' >"$STUB/list.fl-denied-guard-x"
python3 "$FR" route --ledger "$F3/l.jsonl" --state "$F3/s.json" --log "$F3/log" --inbox "$F3/inbox" --now "$NOW" --jira-bin "$STUB/jira" >/dev/null 2>&1
check "search output that is not ticket rows files nothing and logs skipped:search-error" '[ "$(calls create)" = "$n0" ] && [ "$(jq -r .decision "$F3/log")" = skipped:search-error ]'

echo "a recurrence in new workers after the old ones aged out still acts"
F4="$TMP/f4"; mkdir -p "$F4"
SAVE="$LED"; LED="$F4/l.jsonl"
row N1 denied/guard-y 1 false worker 2026-10-01T10:00:00Z; row N2 denied/guard-y 1 false worker 2026-10-01T10:00:00Z
f4() { python3 "$FR" route --ledger "$F4/l.jsonl" --state "$F4/s.json" --log "$F4/log" --inbox "$F4/inbox" --jira-bin "$STUB/jira" "$@" >/dev/null 2>&1; }
f4 --now 2026-10-02T12:00:00Z
k4="$(decs "$F4/log" | jq -r .ticket | head -n 1)"
printf '%s\tTask\tTo Do\tlegs retype past guard-y\n' "$k4" >"$STUB/list.fl-denied-guard-y"
row N3 denied/guard-y 1 false worker 2026-10-20T10:00:00Z; row N4 denied/guard-y 1 false worker 2026-10-20T10:00:00Z
LED="$SAVE"
f4 --now 2026-10-21T12:00:00Z
check "filed on N1+N2, then commented on N3+N4 once N1+N2 left the window" '[ "$(decs "$F4/log" | jq -r .decision | paste -sd " " -)" = "filed commented" ]'
c4="$(calls comment)"
SAVE="$LED"; LED="$F4/l.jsonl"
row N5 denied/guard-y 1 false worker 2026-11-05T10:00:00Z; row N6 denied/guard-y 1 false worker 2026-11-05T10:00:00Z
LED="$SAVE"
f4 --now 2026-11-06T12:00:00Z
check "a comment on new workers at the same worker count still writes its decision line" '[ "$(calls comment)" = "$((c4 + 1))" ] && [ "$(decs "$F4/log" | jq -r .decision | paste -sd " " -)" = "filed commented commented" ]'

echo "ledger rows dated after the routing time do not count"
F5="$TMP/f5"; mkdir -p "$F5"; n5="$(calls create)"
SAVE="$LED"; LED="$F5/l.jsonl"
row N1 denied/guard-z 1 false worker 2026-10-20T10:00:00Z; row N2 denied/guard-z 1 false worker 2026-10-20T10:00:00Z
LED="$SAVE"
python3 "$FR" route --ledger "$F5/l.jsonl" --state "$F5/s.json" --log "$F5/log" --inbox "$F5/inbox" --now "$NOW" --jira-bin "$STUB/jira" >/dev/null 2>&1
check "two future-dated workers file nothing and log nothing" '[ "$(calls create)" = "$n5" ] && [ ! -s "$F5/log" ]'

echo "a decision-log write that fails leaves the class unacted, so the next run decides again"
F6="$TMP/f6"; mkdir -p "$F6/log"
SAVE="$LED"; LED="$F6/l.jsonl"; row N1 denied/guard-w 1; row N2 denied/guard-w 1; LED="$SAVE"
python3 "$FR" route --ledger "$F6/l.jsonl" --state "$F6/s.json" --log "$F6/log" --inbox "$F6/inbox" --now "$NOW" --jira-bin "$STUB/jira" >"$F6/out" 2>&1; rc6=$?
check "the route call exits non-zero with the log-write error" '[ "$rc6" != 0 ] && grep -q "Is a directory" "$F6/out"'
check "no acted workers are saved for a decision whose log line failed" '[ -z "$(jq -r ".classes[\"denied/guard-w\"].acted // empty" "$F6/s.json" 2>/dev/null)" ]'
python3 "$FR" route --ledger "$F6/l.jsonl" --state "$F6/s.json" --log "$F6/ok.jsonl" --inbox "$F6/inbox" --now "$NOW" --jira-bin "$STUB/jira" >/dev/null 2>&1
check "a rerun with a writable log decides the class again, with one decision line" '[ "$(dlines "$F6/ok.jsonl")" = 1 ] && decs "$F6/ok.jsonl" | jq -e ".class == \"denied/guard-w\" and .decision == \"filed\"" >/dev/null'

echo "no send without a logged decision"
F7="$TMP/f7"; mkdir -p "$F7"
SAVE="$LED"; LED="$F7/l.jsonl"; row N1 denied/guard-v 1; row N2 denied/guard-v 1; LED="$SAVE"
rm -f "$STUB/intent-seen.log"; n7="$(calls create)"
LOGPROBE="$F7/log" python3 "$FR" route --ledger "$F7/l.jsonl" --state "$F7/s.json" --log "$F7/log" --inbox "$F7/inbox" --now "$NOW" --jira-bin "$STUB/jira" >/dev/null 2>&1
check "an intent line is already in the log when the create arrives" '[ "$(calls create)" = "$((n7 + 1))" ] && [ "$(tail -n 1 "$STUB/intent-seen.log")" = 1 ]'
check "the intent line is a route-intent row with the envelope and no decision, and the decision line follows" '[ "$(jq -r .kind "$F7/log" | paste -sd " " -)" = "route-intent route-decision" ] && jq -e -s ".[0] | .v == 1 and (.host | length) > 0 and .class == \"denied/guard-v\" and .intent == \"file\" and (has(\"decision\") | not)" "$F7/log" >/dev/null'
k7="$(decs "$F7/log" | jq -r .ticket | head -n 1)"; printf "%s\tTask\tTo Do\tx\n" "$k7" >"$STUB/list.fl-denied-guard-v"
SAVE="$LED"; LED="$F7/l.jsonl"; row N3 denied/guard-v 1; LED="$SAVE"
rm -f "$STUB/intent-seen.log"
LOGPROBE="$F7/log" python3 "$FR" route --ledger "$F7/l.jsonl" --state "$F7/s.json" --log "$F7/log" --inbox "$F7/inbox" --now "$NOW" --jira-bin "$STUB/jira" >/dev/null 2>&1
check "a comment is preceded by its own intent line too" '[ "$(tail -n 1 "$STUB/intent-seen.log")" = 2 ] && [ "$(jq -r .intent "$F7/log" | grep -c comment)" = 1 ]'
F8="$TMP/f8"; mkdir -p "$F8/log"
SAVE="$LED"; LED="$F8/l.jsonl"; row N1 denied/guard-u 1; row N2 denied/guard-u 1; LED="$SAVE"
n8="$(calls create)"
python3 "$FR" route --ledger "$F8/l.jsonl" --state "$F8/s.json" --log "$F8/log" --inbox "$F8/inbox" --now "$NOW" --jira-bin "$STUB/jira" >/dev/null 2>&1
check "an unwritable log means no create is sent" '[ "$(calls create)" = "$n8" ]'
SAVE="$LED"; LED="$F7/l.jsonl"; row N4 denied/guard-v 1; LED="$SAVE"
c8="$(calls comment)"
python3 "$FR" route --now 2026-10-08T12:00:00Z --ledger "$F7/l.jsonl" --state "$F7/s.json" --log "$F8/log" --inbox "$F7/inbox" --jira-bin "$STUB/jira" >/dev/null 2>&1
check "an unwritable log means no comment is sent" '[ "$(calls comment)" = "$c8" ]'

echo "no JIRA_PROJECT_KEY fails closed"
F9="$TMP/f9"; mkdir -p "$F9"
SAVE="$LED"; LED="$F9/l.jsonl"; row N1 denied/guard-t 1; row N2 denied/guard-t 1; LED="$SAVE"
n9="$(lines "$STUB/calls.log")"
env -u JIRA_PROJECT_KEY python3 "$FR" route --ledger "$F9/l.jsonl" --state "$F9/s.json" --log "$F9/log" --inbox "$F9/inbox" --now "$NOW" --jira-bin "$STUB/jira" >"$TMP/nokey.out" 2>&1; rc9=$?
check "an unset key exits non-zero, names the key, calls nothing and writes nothing" '[ "$rc9" != 0 ] && grep -q JIRA_PROJECT_KEY "$TMP/nokey.out" && [ "$(lines "$STUB/calls.log")" = "$n9" ] && [ ! -e "$F9/log" ] && [ ! -e "$F9/s.json" ]'
JIRA_PROJECT_KEY='' python3 "$FR" route --ledger "$F9/l.jsonl" --state "$F9/s.json" --log "$F9/log" --inbox "$F9/inbox" --now "$NOW" --jira-bin "$STUB/jira" >/dev/null 2>&1; rc9=$?
check "an empty key fails closed the same way" '[ "$rc9" != 0 ] && [ "$(lines "$STUB/calls.log")" = "$n9" ]'
env -u JIRA_PROJECT_KEY python3 "$FR" route --dry-run --ledger "$F9/l.jsonl" --state "$F9/s.json" --log "$F9/log" --now "$NOW" >"$TMP/nokey-dry.out" 2>&1; rc9=$?
check "--dry-run still works without a key" '[ "$rc9" = 0 ] && grep -q would-file "$TMP/nokey-dry.out"'

echo "error/Bash sub-classes file one actionable ticket each"
F10="$TMP/f10"; mkdir -p "$F10"
SAVE="$LED"; LED="$F10/l.jsonl"
for c in error/Bash:usage:impacted-suites error/Bash:zsh-nomatch error/Bash:no-such-file error/Bash error/Edit; do
  row N1 "$c"; row N2 "$c"; row N3 "$c"
done
for n in N1 N2 N3 N4 N5; do row "$n" error/Bash:cr-gate-exit-14; done
row N1 denied/guard-leg-context-handoff 1; row N2 denied/guard-leg-context-handoff 1
LED="$SAVE"
DRY10="$TMP/dry10.out"
python3 "$FR" route --dry-run --ledger "$F10/l.jsonl" --state "$F10/s.json" --log "$F10/log" --inbox "$F10/inbox" --now "$NOW" >"$DRY10" 2>&1
wf10() { jq -e --arg c "$1" "select(.class == \$c and .decision == \"would-file\")" "$DRY10" >/dev/null; }
check "each sub-class would be filed under its own class" '[ -z "$(for c in error/Bash:usage:impacted-suites error/Bash:zsh-nomatch error/Bash:no-such-file error/Bash:cr-gate-exit-14; do wf10 "$c" || echo "$c"; done)" ]'
check "the usage ticket names the script and the fix, not just Bash errors" 'jq -er ".routes[] | select(.match == \"error/Bash:usage:*\") | .summary" "$HERE/failure-routes.table.json" | grep -q "{sub}" && ! jq -er ".routes[] | select(.match == \"error/Bash:usage:*\") | .summary" "$HERE/failure-routes.table.json" | grep -q "errors recur"'
check "every error/Bash:* row carries its own summary, none is the generic one" '[ "$(jq "[.routes[] | select(.match | startswith(\"error/Bash:\")) | .summary] | map(select(contains(\"errors recur\"))) | length" "$HERE/failure-routes.table.json")" = 0 ] && [ "$(jq "[.routes[] | select(.match | startswith(\"error/Bash:\"))] | length" "$HERE/failure-routes.table.json")" -ge 4 ]'
check "the sub-class rows sit before the generic error/* row" '[ "$(jq "[.routes[].match] | (index(\"error/Bash:usage:*\") != null) and index(\"error/Bash:usage:*\") < index(\"error/*\")" "$HERE/failure-routes.table.json")" = true ]'
check "a plain error/Bash and error/Edit still route through the generic row" 'wf10 error/Bash && wf10 error/Edit'
check "the context-guard denial is routed as its own named hook" 'wf10 denied/guard-worker-context-handoff'
check "ok/no-match is never a routable class: the ledger refuses it and the table has no ticket row for it" '! grep -q "\"ok/" "$DRY10" && ! python3 -c "import sys; sys.path.insert(0, sys.argv[1]); import failure_router as f, json; t = json.load(open(sys.argv[2])); sys.exit(0 if any(r[\"route\"] == \"ticket\" and f.fits(r[\"match\"], \"ok/no-match\") for r in t[\"routes\"]) else 1)" "$HERE" "$HERE/failure-routes.table.json"'

echo "two classes sharing one fl-<slug> label never adopt each other's ticket"
F11="$TMP/f11"; mkdir -p "$F11"
SAVE="$LED"; LED="$F11/l.jsonl"
row N1 denied/Guard.Q 1; row N2 denied/Guard.Q 1; row N1 denied/guard-q 1; row N2 denied/guard-q 1
LED="$SAVE"
check "the two class names really share one slug" 'python3 -c "import sys; sys.path.insert(0, sys.argv[1]); import failure_router as f; sys.exit(0 if f.slug(\"denied/Guard.Q\") == f.slug(\"denied/guard-q\") else 1)" "$HERE"'
printf 'ACME-8888\tTask\tTo Do\tthe other class\n' >"$STUB/list.fl-denied-guard-q"
n11="$(calls create)"; c11="$(calls comment)"
python3 "$FR" route --ledger "$F11/l.jsonl" --state "$F11/s.json" --log "$F11/log" --inbox "$F11/inbox" --now "$NOW" --jira-bin "$STUB/jira" >/dev/null 2>&1
check "a slug collision files nothing, comments nowhere and logs skipped:slug-collision for both" '[ "$(calls create)" = "$n11" ] && [ "$(calls comment)" = "$c11" ] && [ "$(decs "$F11/log" | jq -r .decision | sort -u)" = skipped:slug-collision ] && [ "$(dlines "$F11/log")" = 2 ]'
rm -f "$STUB/list.fl-denied-guard-q"

F12="$TMP/f12"; mkdir -p "$F12"
SAVE="$LED"; LED="$F12/l.jsonl"
row N1 denied/Guard.Q 1; row N2 denied/Guard.Q 1
LED="$SAVE"
printf '{"v":1,"classes":{"denied/guard-q":{}},"created":{"day":null,"n":0}}\n' >"$F12/s.json"
n12="$(calls create)"
python3 "$FR" route --ledger "$F12/l.jsonl" --state "$F12/s.json" --log "$F12/log" --inbox "$F12/inbox" --now "$NOW" --jira-bin "$STUB/jira" >/dev/null 2>&1
check "a colliding class known only from the state file also files nothing" '[ "$(calls create)" = "$n12" ] && [ "$(decs "$F12/log" | jq -r .decision | sort -u)" = skipped:slug-collision ]'

echo "distinct-worker share route: a guard that denies many workers files, regardless of retry or recovery"
F13="$TMP/f13"; mkdir -p "$F13"
SAVE="$LED"; LED="$F13/l.jsonl"
for n in 1 2 3 4 5 6 7 8 9 10; do row "N$n" denied/guard-wide; done
for n in 1 2 3 4 5 6 7 8 9; do row "N$n" denied/guard-narrow; done
LED="$SAVE"
n13="$(calls create)"
python3 "$FR" route --ledger "$F13/l.jsonl" --state "$F13/s.json" --log "$F13/log" --inbox "$F13/inbox" --now "$NOW" --jira-bin "$STUB/jira" >/dev/null 2>&1
check "10 distinct workers of one denied/<hook> file exactly one ticket" '[ "$(calls create)" = "$((n13 + 1))" ] && [ "$(decs "$F13/log" | jq -r "select(.class == \"denied/guard-wide\") | .decision")" = filed ]'
check "9 distinct workers of another denied/<hook> file nothing" '[ -z "$(decs "$F13/log" | jq -r "select(.class == \"denied/guard-narrow\") | .decision")" ]'

echo "65 firing classes in one day file all 65, and a dry run shows all 65 as would-file"
F14="$TMP/f14"; mkdir -p "$F14"
SAVE="$LED"; LED="$F14/l.jsonl"
for i in $(seq 1 62); do c="error/A$(printf '%02d' "$i")"; row N1 "$c"; row N2 "$c"; row N3 "$c"; done
for n in 1 2 3 4 5 6 7 8 9; do row "N$n" error/Zwide9; done
for n in 1 2 3 4 5 6 7 8; do row "N$n" error/Zwide8; done
for n in 1 2 3 4 5 6 7; do row "N$n" error/Zwide7; done
LED="$SAVE"
DRY14="$TMP/dry14.out"
python3 "$FR" route --dry-run --ledger "$F14/l.jsonl" --state "$F14/s.json" --log "$F14/log" --inbox "$F14/inbox" --now "$NOW" >"$DRY14" 2>&1
check "the dry run would file all 65 classes" '[ "$(jq -r "select(.decision == \"would-file\") | .class" "$DRY14" | grep -c .)" = 65 ]'
check "the dry run prints no would-cap" '! grep -q would-cap "$DRY14"'
n14="$(calls create)"
python3 "$FR" route --ledger "$F14/l.jsonl" --state "$F14/s.json" --log "$F14/log" --inbox "$F14/inbox" --now "$NOW" --jira-bin "$STUB/jira" >/dev/null 2>&1
check "a live run files all 65 classes and logs no capped line" '[ "$(calls create)" = "$((n14 + 65))" ] && [ "$(decs "$F14/log" | jq -r "select(.decision == \"filed\") | .class" | grep -c .)" = 65 ] && ! decs "$F14/log" | grep -q capped'

echo "no daily create cap: four distinct firing classes in one UTC day file four tickets"
F23="$TMP/f23"; mkdir -p "$F23"
SAVE="$LED"; LED="$F23/l.jsonl"
for c in denied/cap-one denied/cap-two denied/cap-three denied/cap-four; do row N1 "$c" 1; row N2 "$c" 1; done
LED="$SAVE"
DRY23="$TMP/dry23.out"
python3 "$FR" route --dry-run --ledger "$F23/l.jsonl" --state "$F23/s.json" --log "$F23/log" --inbox "$F23/inbox" --now "$NOW" >"$DRY23" 2>&1
check "the dry run prints would-file for all four classes and no would-cap" '[ "$(jq -r "select(.decision == \"would-file\") | .class" "$DRY23" | grep -c .)" = 4 ] && ! grep -q would-cap "$DRY23"'
n23="$(calls create)"
python3 "$FR" route --ledger "$F23/l.jsonl" --state "$F23/s.json" --log "$F23/log" --inbox "$F23/inbox" --now "$NOW" --jira-bin "$STUB/jira" >/dev/null 2>&1
check "a live run makes four creates and logs four filed lines and no capped line" '[ "$(calls create)" = "$((n23 + 4))" ] && [ "$(decs "$F23/log" | jq -r "select(.decision == \"filed\") | .class" | grep -c .)" = 4 ] && ! decs "$F23/log" | grep -q capped'
nr23="$(calls comment)"
python3 "$FR" route --ledger "$F23/l.jsonl" --state "$F23/s.json" --log "$F23/log" --inbox "$F23/inbox" --now "$NOW" --jira-bin "$STUB/jira" >/dev/null 2>&1; rc23=$?
check "negative control: a rerun the same day with no new worker exits 0, files nothing and comments nothing" '[ "$rc23" = 0 ] && [ "$(calls create)" = "$((n23 + 4))" ] && [ "$(calls comment)" = "$nr23" ]'
LED="$F23/l.jsonl"; row N3 denied/cap-one 1; LED="$SAVE"
printf 'ACME-9101\tTask\tTo Do\tcap-one\n' >"$STUB/list.fl-denied-cap-one"
jq '.classes["denied/cap-one"].ticket = "ACME-9101"' "$F23/s.json" >"$F23/s.tmp" && mv "$F23/s.tmp" "$F23/s.json"
nc23="$(calls comment)"
python3 "$FR" route --ledger "$F23/l.jsonl" --state "$F23/s.json" --log "$F23/log" --inbox "$F23/inbox" --now "$NOW" --jira-bin "$STUB/jira" >/dev/null 2>&1
check "negative control: the same class routed again the same day comments once and never creates a second ticket" '[ "$(calls create)" = "$((n23 + 4))" ] && [ "$(calls comment)" = "$((nc23 + 1))" ] && [ "$(decs "$F23/log" | jq -r "select(.class == \"denied/cap-one\") | .decision" | tr "\n" " ")" = "filed commented " ]'
F24="$TMP/f24"; mkdir -p "$F24"
SAVE="$LED"; LED="$F24/l.jsonl"; row N1 denied/cap-done 1; row N2 denied/cap-done 1; LED="$SAVE"
printf 'ACME-9102\tTask\tDone\tcap-done\n' >"$STUB/list.fl-denied-cap-done"
n24="$(calls create)"; nc24="$(calls comment)"
python3 "$FR" route --ledger "$F24/l.jsonl" --state "$F24/s.json" --log "$F24/log" --inbox "$F24/inbox" --now "$NOW" --jira-bin "$STUB/jira" >/dev/null 2>&1
check "negative control: a Done ticket is still never reopened or re-filed" '[ "$(calls create)" = "$n24" ] && [ "$(calls comment)" = "$nc24" ] && [ "$(decs "$F24/log" | jq -r .decision)" = recurred-after-done ]'
rm -f "$STUB/list.fl-denied-cap-one" "$STUB/list.fl-denied-cap-done"

echo "the search runs from the primary checkout, says why it fails, and a filed class reaches the chief and the release manager"
F15="$TMP/f15"; mkdir -p "$F15"
SAVE="$LED"; LED="$F15/l.jsonl"
row N1 denied/guard-seven 1; row N2 denied/guard-seven 1
row N1 denied/guard-nine 1; row N2 denied/guard-nine 1
LED="$SAVE"
touch "$STUB/needs-git-cwd"
: >"$STUB/notify.log"
( cd "$F15" && python3 "$FR" route --ledger "$F15/l.jsonl" --state "$F15/s.json" --log "$F15/log" --inbox "$F15/inbox" --now "$NOW" --jira-bin "$STUB/jira" ) >"$F15/out" 2>&1
rc15=$?
check "a router run from a cwd outside any git repo still searches and files" '[ "$rc15" -eq 0 ] && [ "$(decs "$F15/log" | jq -r "select(.class == \"denied/guard-seven\") | .decision")" = filed ]'
rm -f "$STUB/needs-git-cwd"
k7="$(decs "$F15/log" | jq -r 'select(.class == "denied/guard-seven") | .ticket')"
check "a filed class sends ONE chief summary line naming its key and class" '[ "$(grep -c "^chief " "$STUB/notify.log")" = 1 ] && grep -q "^chief .*$k7 .*denied/guard-seven" "$STUB/notify.log"'
check "a filed class asks for its release-manager INTAKE" 'grep -q "^intake $k7 .*denied/guard-seven" "$STUB/notify.log"'
check "the two filed classes sent two intakes and still one chief line" '[ "$(grep -c "^intake " "$STUB/notify.log")" = 2 ] && [ "$(grep -c "^chief " "$STUB/notify.log")" = 1 ]'
F16="$TMP/f16"; mkdir -p "$F16"
SAVE="$LED"; LED="$F16/l.jsonl"
row N1 denied/guard-eight 1; row N2 denied/guard-eight 1
LED="$SAVE"
: >"$STUB/notify.log"
echo "boom: connection refused" >"$STUB/list.err"; echo 1 >"$STUB/list.rc"
python3 "$FR" route --ledger "$F16/l.jsonl" --state "$F16/s.json" --log "$F16/log" --inbox "$F16/inbox" --now "$NOW" --jira-bin "$STUB/jira" >"$F16/out" 2>&1
rc16=$?
rm -f "$STUB/list.err" "$STUB/list.rc"
check "a search error says why: the stderr excerpt follows the skipped line" '[ "$rc16" -eq 0 ] && grep -q "^failure-router: denied/guard-eight reason: boom: connection refused$" "$F16/out"'
check "a skipped class sends nothing to the chief or the release manager" '[ ! -s "$STUB/notify.log" ]'
F17="$TMP/f17"; mkdir -p "$F17"
SAVE="$LED"; LED="$F17/l.jsonl"
row N1 denied/guard-ten 1; row N2 denied/guard-ten 1
LED="$SAVE"
printf 'ACME-9500\tTask\tTo Do\tlegs retype past guard-ten\n' >"$STUB/list.fl-denied-guard-ten"
: >"$STUB/notify.log"
python3 "$FR" route --ledger "$F17/l.jsonl" --state "$F17/s.json" --log "$F17/log" --inbox "$F17/inbox" --now "$NOW" --jira-bin "$STUB/jira" >"$F17/out" 2>&1
rc17=$?
check "a commented class reaches the chief with its key and no INTAKE" '[ "$rc17" -eq 0 ] && [ "$(grep -c "^chief " "$STUB/notify.log")" = 1 ] && grep -q "^chief .*ACME-9500" "$STUB/notify.log" && ! grep -q "^intake " "$STUB/notify.log"'
: >"$STUB/notify.log"
python3 "$FR" route --dry-run --ledger "$F17/l.jsonl" --state "$F17/s2.json" --log "$F17/log2" --inbox "$F17/inbox" --now "$NOW" --jira-bin "$STUB/jira" >/dev/null 2>&1
rc17d=$?
check "a dry run notifies nobody" '[ "$rc17d" -eq 0 ] && [ ! -s "$STUB/notify.log" ]'
F18="$TMP/f18"; mkdir -p "$F18"
SAVE="$LED"; LED="$F18/l.jsonl"
row N1 denied/guard-eleven 1; row N2 denied/guard-eleven 1
LED="$SAVE"
: >"$STUB/notify.log"
echo 'jira: refused: ticket body lacks the ticket shape: missing "## Impact"' >"$STUB/create.err"
python3 "$FR" route --ledger "$F18/l.jsonl" --state "$F18/s.json" --log "$F18/log" --inbox "$F18/inbox" --now "$NOW" --jira-bin "$STUB/jira" >"$F18/out" 2>&1
rc18=$?
rm -f "$STUB/create.err"
check "a refused create says why, after the skipped line" '[ "$rc18" -eq 0 ] && grep -q "^failure-router: denied/guard-eleven workers=2 skipped:jira-error$" "$F18/out" && grep -q "^failure-router: denied/guard-eleven reason: jira: refused: ticket body lacks the ticket shape: missing \"## Impact\"$" "$F18/out"'
check "a refused create sends nothing to the chief or the release manager" '[ ! -s "$STUB/notify.log" ]'

echo "failure-route-notify.sh reaches the newest live chief and files the INTAKE request"
N="$HERE/failure-route-notify.sh"; N1="$TMP/n1"; mkdir -p "$N1"
cat >"$N1/sweep" <<'EOF2'
slug=u__himmel__old-chief session=s1 host=h age=900s status=IDLE-HELD?
slug=u__himmel__ACME-1-N1-worker-2026 session=s2 host=h age=5s status=OK
slug=u__himmel__newest-chief session=s3 host=h age=30s status=OK
slug=u__himmel__dead-chief session=s4 host=h age=1s status=STALE
EOF2
printf '#!/usr/bin/env bash\ncat "%s/sweep"\n' "$N1" >"$N1/sweep.sh"
printf '#!/usr/bin/env bash\nprintf "%%s|%%s\\n" "$1" "$2" >>"%s/sent.log"\n' "$N1" >"$N1/inbox-send.sh"
cat >"$N1/jira" <<'EOF2'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$(dirname "$0")/jira.log"
case "$1" in
  versions) printf 'v1.0.0\ttrue\t2026-09-09\tfalse\nv1.1.3\tfalse\t2026-10-22\tfalse\nv1.1.4\tfalse\t\tfalse\n' ;;
  release) [ -f "$(dirname "$0")/release.fail" ] && { echo "release: set USER_SLUG" >&2; exit 1; }; echo "REQ R-1" ;;
esac
EOF2
chmod +x "$N1/sweep.sh" "$N1/inbox-send.sh" "$N1/jira"
export CADENCE_ALERT_FILE="$N1/alerts.log" CADENCE_ALERT_DEDUPE_DIR="$N1/alert-sent" CADENCE_ALERT_SEND_CMD="$STUB/notify" CADENCE_ALERT_SEND_FAILED_MARK="$N1/send-failed"
FAILURE_ROUTE_SWEEP_CMD="$N1/sweep.sh" FAILURE_ROUTE_INBOX_SEND="$N1/inbox-send.sh" bash "$N" chief "failure-router: filed ACME-1 (denied/x)" >/dev/null 2>&1
check "the chief line goes to the newest held *-chief lock, not a worker or a stale lock" '[ "$(cat "$N1/sent.log")" = "newest-chief|failure-router: filed ACME-1 (denied/x)" ]'
ND="$N1/default/scripts"; mkdir -p "$ND/eval/worker-digest" "$ND/lib" "$ND/handover"
cp "$N" "$ND/eval/worker-digest/"; printf 'exit 0\n' >"$ND/lib/test-run-guard"
printf 'printf "%%s|%%s\\n" "$1" "$2" >"%s/default.log"\n' "$N1" >"$ND/handover/inbox-send.sh"
FAILURE_ROUTE_SWEEP_CMD="$N1/sweep.sh" env -u FAILURE_ROUTE_INBOX_SEND bash "$ND/eval/worker-digest/failure-route-notify.sh" chief "by default" >/dev/null 2>&1
check "with no override the chief line goes through scripts/handover/inbox-send.sh" '[ "$(cat "$N1/default.log")" = "newest-chief|by default" ]'
: >"$N1/sweep"
FAILURE_ROUTE_SWEEP_CMD="$N1/sweep.sh" FAILURE_ROUTE_INBOX_SEND="$N1/inbox-send.sh" bash "$N" chief "failure-router: filed ACME-2 (denied/y)" >/dev/null 2>&1; rcn=$?
check "no live chief: exit 1, nothing sent, one cadence alert naming the line" '[ "$rcn" = 1 ] && [ "$(grep -c . "$N1/sent.log")" = 1 ] && grep -q "failure-review-route .*ACME-2" "$N1/alerts.log"'
FAILURE_ROUTE_JIRA="$N1/jira" bash "$N" intake ACME-5 "the daily failure review filed it" >/dev/null 2>&1
check "the INTAKE request is backlog to the earliest unreleased version, for the key" 'grep -q "^release request v1.1.3 --verb INTAKE --key ACME-5 --from backlog --to v1.1.3 --why the daily failure review filed it$" "$N1/jira.log"'
touch "$N1/release.fail"
FAILURE_ROUTE_JIRA="$N1/jira" bash "$N" intake ACME-6 "why" >/dev/null 2>&1; rci=$?
check "a failed INTAKE request exits 1 and alerts with the cause" '[ "$rci" = 1 ] && grep -q "failure-review-route .*ACME-6" "$N1/alerts.log"'
rm -f "$N1/release.fail"
: >"$N1/sweep"
rcl=0; lc="$(FAILURE_ROUTE_SWEEP_CMD="$N1/sweep.sh" bash "$N" live-chief 2>/dev/null)" || rcl=$?
check "live-chief with no live chief prints nothing and exits 1" '[ "$rcl" = 1 ] && [ -z "$lc" ]'
printf 'slug=u__himmel__newest-chief session=s3 host=h age=30s status=OK\nslug=u__himmel__old-chief session=s1 host=h age=900s status=OK\n' >"$N1/sweep"
rcl=0; lc="$(FAILURE_ROUTE_SWEEP_CMD="$N1/sweep.sh" bash "$N" live-chief 2>/dev/null)" || rcl=$?
check "live-chief prints the newest live chief's session name and exits 0" '[ "$rcl" = 0 ] && [ "$lc" = newest-chief ]'

echo "an unparseable notify command is said on stderr and never fails the run"
F17="$TMP/f17"; mkdir -p "$F17"
SAVE="$LED"; LED="$F17/l.jsonl"
row N1 denied/guard-eleven 1; row N2 denied/guard-eleven 1
LED="$SAVE"
python3 "$FR" route --ledger "$F17/l.jsonl" --state "$F17/s.json" --log "$F17/log" --inbox "$F17/inbox" --now "$NOW" --jira-bin "$STUB/jira" --notify-cmd "'unterminated" >"$F17/out" 2>&1; rc17=$?
check "a malformed --notify-cmd exits 0, still files, and names the failed notify" '[ "$rc17" = 0 ] && [ "$(decs "$F17/log" | jq -r "select(.class == \"denied/guard-eleven\") | .decision")" = filed ] && grep -q "notify intake failed" "$F17/out" && grep -q "notify chief failed" "$F17/out"'

echo "a class seen in over a thousand workers still files"
F18="$TMP/f18"; mkdir -p "$F18"
jq -nc --arg c "$CANARY" 'range(1; 1501) as $i | {v:1, ts:"2026-10-06T10:00:00Z", host:"h", source:"scripts/eval/worker-digest/worker_ledger.py", kind:"leg-failure",
  session:("4670c1a5-0000-4000-8000-" + ($i | tostring | ("000000000000" + .)[-12:])), leg:("N" + ($i | tostring)), console:$c, ticket:"ACME-4670", pr:1990,
  agent:{id:"main", role:"leg", kind:$c, model:"claude-opus-5-5"}, class:"denied/guard-wide", failure:"denied", stopped:true, count:2, identical_retry:1,
  recovered:false, first_ts:1, last_ts:2, tool_call_ids:[$c]}' >"$F18/l.jsonl"
python3 "$FR" route --ledger "$F18/l.jsonl" --state "$F18/s.json" --log "$F18/log" --inbox "$F18/inbox" --now "$NOW" --jira-bin "$STUB/jira" >"$F18/out" 2>&1
check "the 1500-worker class files, not skipped:jira-error" '[ "$(decs "$F18/log" | jq -r "select(.class == \"denied/guard-wide\") | .decision")" = filed ]'
b18="$(ls -t "$STUB"/body.create.* | head -n 1)"
check "the body counts all 1500 workers and lists exactly 300 of them" 'grep -q "distinct workers (14 d): 1500" "$b18" && [ "$(grep "^- workers: " "$b18" | tr -cd N | wc -c)" -eq 300 ] && python3 "$FR" check-body "$b18" >/dev/null'

echo "a class whose ticket and PR lists are long still files, with the cut counted"
F19="$TMP/f19"; mkdir -p "$F19"
jq -nc --arg c "$CANARY" 'range(1; 1501) as $i | {v:1, ts:"2026-10-06T10:00:00Z", host:"h", source:"scripts/eval/worker-digest/worker_ledger.py", kind:"leg-failure",
  session:("4670c1a5-0000-4000-8000-" + ($i | tostring | ("000000000000" + .)[-12:])), leg:("N" + ($i | tostring)), console:$c, ticket:("ACME-" + (10000 + $i | tostring)), pr:(1000 + $i),
  agent:{id:"main", role:"leg", kind:$c, model:"claude-opus-5-5"}, class:"error/Bash", failure:"error", count:2, identical_retry:1,
  recovered:false, first_ts:1, last_ts:2, tool_call_ids:[$c]}' >"$F19/l.jsonl"
python3 "$FR" route --ledger "$F19/l.jsonl" --state "$F19/s.json" --log "$F19/log" --inbox "$F19/inbox" --now "$NOW" --jira-bin "$STUB/jira" >"$F19/out" 2>&1
check "the class with 1500 tickets and PRs files, not skipped:jira-error" '[ "$(decs "$F19/log" | jq -r "select(.class == \"error/Bash\") | .decision")" = filed ]'
b19="$(ls -t "$STUB"/body.create.* | head -n 1)"
check "the body lists 200 tickets and 200 PRs, counts the rest, and passes the alphabet" '[ "$(grep "^- tickets: " "$b19" | tr -cd A | wc -c)" -eq 200 ] && [ "$(grep "^- PRs: " "$b19" | tr -cd "#" | wc -c)" -eq 200 ] && grep -q "^- not listed: 2600 more tickets or PRs, see the digest$" "$b19" && python3 "$FR" check-body "$b19" >/dev/null'

echo "a filing carries a placement, a template-fit title, and a refusal is logged by its own line"
F20="$TMP/f20"; mkdir -p "$F20"
SAVE="$LED"; LED="$F20/l.jsonl"
row N1 error/Bash:usage:check-host-file-read-sinks; row N2 error/Bash:usage:check-host-file-read-sinks; row N3 error/Bash:usage:check-host-file-read-sinks
LED="$SAVE"
: >"$STUB/titles.log"; : >"$STUB/creates.log"
python3 "$FR" route --ledger "$F20/l.jsonl" --state "$F20/s.json" --log "$F20/log" --inbox "$F20/inbox" --now "$NOW" --jira-bin "$STUB/jira" >"$F20/out" 2>&1
check "a Task the CLI would refuse for placement is filed with one" '[ "$(decs "$F20/log" | jq -r "select(.class == \"error/Bash:usage:check-host-file-read-sinks\") | .decision")" = filed ] && grep -q -- "--proposed-version backlog" "$STUB/creates.log" && grep -q -- "--backlog" "$STUB/creates.log" && grep -q -- "--why [^-]" "$STUB/creates.log"'
t20="$(head -n 1 "$STUB/titles.log")"
check "the title opens with the Sector, is at most 90 characters and has no internal name" '[ -n "$t20" ] && [ "${#t20}" -le 90 ] && case "$t20" in "Quality & proof: "*) true ;; *) false ;; esac && ! printf %s "$t20" | grep -Eq "Bash:|[a-z]+_[a-z_]+|--[a-z]|\.(sh|py|ts|md)\b"'
F21="$TMP/f21"; mkdir -p "$F21"
SAVE="$LED"; LED="$F21/l.jsonl"; row N1 denied/guard-twelve 1; row N2 denied/guard-twelve 1; LED="$SAVE"
printf 'jira: warning: title does not fit the template: it is too long (99 characters, keep it at most 90) (filing anyway)\nTicket title (system or user-facing):\n  system:       <Sector>: <the result>\nSectors: A, B\nLeave out commit prefixes.\nA Task needs a placement (sector: Quality & proof): pass --proposed-version <v>\n' >"$STUB/create.err"
python3 "$FR" route --ledger "$F21/l.jsonl" --state "$F21/s.json" --log "$F21/log" --inbox "$F21/inbox" --now "$NOW" --jira-bin "$STUB/jira" >"$F21/out" 2>&1
rm -f "$STUB/create.err"
check "a warning followed by a refusal logs the refusal, not the warning" 'grep -q "^failure-router: denied/guard-twelve reason: A Task needs a placement" "$F21/out" && ! grep -q "reason: jira: warning" "$F21/out"'

F22="$TMP/f22"; mkdir -p "$F22"
SAVE="$LED"; LED="$F22/l.jsonl"; row N1 denied/guard-thirteen 1; row N2 denied/guard-thirteen 1; LED="$SAVE"
jq '.sector = "Visibility"' "$TMP/table-low.json" >"$F22/table.json"
: >"$STUB/titles.log"
python3 "$FR" route --table "$F22/table.json" --ledger "$F22/l.jsonl" --state "$F22/s.json" --log "$F22/log" --inbox "$F22/inbox" --now "$NOW" --jira-bin "$STUB/jira" >/dev/null 2>&1
check "the title opens with the table's Sector, not a fixed one" 'case "$(head -n 1 "$STUB/titles.log")" in "Visibility: "*) true ;; *) false ;; esac'

echo "the routing table is data"
check "failure-routes.table.json parses and names every spec 4.2 key pattern" 'jq -e "[.routes[].match] | index(\"denied/classifier:*\") and index(\"suite/*\") and index(\"error/*\") and index(\"traj/claim-unverified\")" "$HERE/failure-routes.table.json" >/dev/null'
check "the window is 14 days and the table has no daily_cap key" 'jq -e ".window_days == 14 and (has(\"daily_cap\") | not)" "$HERE/failure-routes.table.json" >/dev/null'

echo "refreshed rows keep their original time: an old session's refresh decides nothing, an in-window one still counts"
LED_SAVE="$LED"; LED="$TMP/refresh-ledger.jsonl"; : >"$LED"
REFRESH_META='{"digest_id":"0123456789abcdef0123456789abcdef","refreshed_at":"2026-10-09T11:00:00Z"}'
row N700 denied/guard-refresh-old 1 false worker 2026-09-01T10:00:00Z; row N701 denied/guard-refresh-old 1 false worker 2026-09-01T10:00:00Z
row N702 denied/guard-refresh-new 1 false worker 2026-10-06T10:00:00Z; row N703 denied/guard-refresh-new 1 false worker 2026-10-06T10:00:00Z
jq -c --argjson m "$REFRESH_META" '.meta = $m' "$LED" >"$LED.m" && mv "$LED.m" "$LED"
before_calls="$(calls create)"
route --now 2026-10-09T12:00:00Z --dry-run >"$TMP/refresh-dry.out" 2>&1 || bad "route --dry-run over refreshed rows exits 0: $(head -c 300 "$TMP/refresh-dry.out")"
check "refreshed rows are still valid ledger rows" 'python3 "$HERE/worker_ledger.py" validate "$LED" >/dev/null'
check "an older-than-window session refresh makes no filing or comment decision" '! grep -q "guard-refresh-old" "$TMP/refresh-dry.out" && [ -s "$TMP/refresh-dry.out" ]'
check "a refreshed row inside the window is still read by the router" 'grep -q "would-file.*guard-refresh-new\|guard-refresh-new.*would-file" "$TMP/refresh-dry.out"'
check "the preview made no Jira call" '[ "$(calls create)" = "$before_calls" ]'
LED="$LED_SAVE"

echo "backfill: a class capped and never filed is routed once, a class filed after its capped row is not replayed"
FBF="$TMP/fbf"; mkdir -p "$FBF"
BF_SEEN=2026-09-20T10:00:00Z; BF_CAPPED=2026-09-21T10:00:00Z
SAVE="$LED"; LED="$FBF/l.jsonl"
for c in denied/guard-bf-new denied/guard-bf-control denied/guard-bf-open denied/guard-bf-done denied/guard-bf-fixed; do
  row N1 "$c" 1 false worker "$BF_SEEN"; row N2 "$c" 1 false worker "$BF_SEEN"
done
row N1 suite/test-bf-noise.sh 0 false worker "$BF_SEEN"; row N2 suite/test-bf-noise.sh 0 false worker "$BF_SEEN"
LED="$SAVE"
bfrow() { jq -nc --arg c "$1" --arg d "$2" --arg t "${3:-}" --arg ts "$4" '{v:1, ts:$ts, host:"h", source:"scripts/eval/worker-digest/failure_router.py",
  kind:"route-decision", class:$c, workers:2, decision:$d, ticket:(if $t == "" then null else $t end)}' >>"$FBF/log"; }
for c in denied/guard-bf-new denied/guard-bf-control denied/guard-bf-open denied/guard-bf-done denied/guard-bf-fixed suite/test-bf-noise.sh denied/guard-bf-noev; do bfrow "$c" capped "" "$BF_CAPPED"; done
bfrow denied/guard-bf-control filed ACME-9400 2026-09-22T10:00:00Z
printf 'ACME-9500\tTask\tTo Do\tan open ticket\n' >"$STUB/list.fl-denied-guard-bf-open"
printf 'ACME-9501\tTask\tDone\ta done ticket\n' >"$STUB/list.fl-denied-guard-bf-done"
printf 'denied/guard-bf-fixed\tabc1234def\n' >"$FBF/covered.tsv"
bf() { python3 "$FR" route --ledger "$FBF/l.jsonl" --state "$FBF/s.json" --log "$FBF/log" --inbox "$FBF/inbox" --now "$NOW" --jira-bin "$STUB/jira" "$@"; }
pending() { jq -s -r '[.[] | select(.kind == "route-decision")] | group_by(.class) | map(select((map(.decision) | index("capped")) != null)
  | (map(.decision) | rindex("capped")) as $c | select(([.[($c + 1):][] | .decision] | map(select(. == "filed" or . == "commented" or . == "recurred-after-done"
  or . == "skipped:noise" or . == "skipped:covered")) | length) == 0)) | length' "$1"; }
cp "$FBF/log" "$FBF/log.orig"
check "before: 6 classes are capped and never filed (the control was filed after its capped row)" '[ "$(pending "$FBF/log")" = 6 ]'
nc="$(lines "$STUB/calls.log")"
python3 "$FR" route --ledger "$FBF/l.jsonl" --state "$FBF/plain.json" --log "$FBF/plain.log" --inbox "$FBF/inbox" --now "$NOW" --jira-bin "$STUB/jira" >"$FBF/plain.out" 2>&1
check "without --backfill the router makes no decision for a capped class outside the window" '[ "$(lines "$FBF/plain.log")" = 0 ] && [ "$(lines "$STUB/calls.log")" = "$nc" ]'
bf --backfill --dry-run --covered "$FBF/covered.tsv" >"$FBF/dry.out" 2>&1; rc=$?
check "backfill --dry-run exits 0 and names what it would do for each pending class" '[ "$rc" = 0 ] && grep -q "\"class\":\"denied/guard-bf-new\".*would-file" "$FBF/dry.out" && grep -q "\"class\":\"suite/test-bf-noise.sh\".*skipped:noise" "$FBF/dry.out" && grep -q "\"class\":\"denied/guard-bf-fixed\".*skipped:covered.*abc1234def" "$FBF/dry.out" && ! grep -q "guard-bf-control" "$FBF/dry.out"'
check "backfill --dry-run writes no log, state or inbox and calls no Jira" '[ "$(cat "$FBF/log" | sha256sum)" = "$(cat "$FBF/log.orig" | sha256sum)" ] && [ ! -e "$FBF/s.json" ] && [ "$(lines "$STUB/calls.log")" = "$nc" ]'
ncreate="$(calls create)"; ncomment="$(calls comment)"; nintake="$(grep -c '^intake ' "$STUB/notify.log" 2>/dev/null || true)"; nchief="$(grep -c '^chief ' "$STUB/notify.log" 2>/dev/null || true)"
bf --backfill --covered "$FBF/covered.tsv" --intake-batch "$FBF/batch.tsv" >"$FBF/bf.out" 2>&1; rc=$?
check "backfill exits 0" '[ "$rc" = 0 ] || { head -c 600 "$FBF/bf.out"; false; }'
bfdec() { decs "$FBF/log" | jq -r --arg c "$1" 'select(.class == $c and (.ts | startswith("2026-10-07"))) | "\(.decision) \(.ticket // "")"'; }
check "a capped, never-filed class files one ticket" 'bfdec denied/guard-bf-new | grep -Eq "^filed ACME-[0-9]+\$" && [ "$(calls create)" = "$((ncreate + 1))" ]'
check "a class filed after its capped row is not replayed" '[ -z "$(bfdec denied/guard-bf-control)" ] && ! grep -q "fl-denied-guard-bf-control" "$STUB/calls.log"'
check "a class with an open ticket gets a comment on it, not a second ticket" '[ "$(bfdec denied/guard-bf-open)" = "commented ACME-9500" ] && [ "$(calls comment)" = "$((ncomment + 1))" ]'
check "a class whose ticket is Done is recorded recurred-after-done, never reopened" '[ "$(bfdec denied/guard-bf-done)" = "recurred-after-done ACME-9501" ]'
check "a class the table no longer routes ends skipped:noise, with no Jira call" '[ "$(bfdec suite/test-bf-noise.sh)" = "skipped:noise " ] && ! grep -q "fl-suite-test-bf-noise" "$STUB/calls.log"'
check "a class named in --covered ends skipped:covered carrying its sha, with no Jira call" '[ "$(bfdec denied/guard-bf-fixed)" = "skipped:covered abc1234def" ] && ! grep -q "fl-denied-guard-bf-fixed" "$STUB/calls.log"'
check "a class with no ledger row in its window ends skipped:no-evidence, not noise, with no Jira call" '[ "$(bfdec denied/guard-bf-noev)" = "skipped:no-evidence " ] && ! grep -q "fl-denied-guard-bf-noev" "$STUB/calls.log"'
check "after: only the no-evidence class is left with a capped row, and nothing else" '[ "$(pending "$FBF/log")" = 1 ] && jq -s -e "[.[] | select(.kind == \"route-decision\" and .class == \"denied/guard-bf-noev\")] | last.decision == \"skipped:no-evidence\"" "$FBF/log" >/dev/null'
check "--intake-batch sends no per-ticket intake: one summary line for the filed ticket, its class and last-seen date" '[ "$(grep -c "^intake " "$STUB/notify.log" 2>/dev/null || true)" = "$nintake" ] && [ "$(lines "$FBF/batch.tsv")" = 1 ] && grep -Eq "^ACME-[0-9]+	denied/guard-bf-new	2026-09-20$" "$FBF/batch.tsv"'
check "--intake-batch still sends the one chief summary" '[ "$(grep -c "^chief " "$STUB/notify.log")" = "$((nchief + 1))" ]'
nd="$(dlines "$FBF/log")"; nc="$(lines "$STUB/calls.log")"
bf --backfill --covered "$FBF/covered.tsv" >"$FBF/bf2.out" 2>&1
check "a second backfill makes no decision and no Jira call: it runs once" '[ "$(dlines "$FBF/log")" = "$nd" ] && [ "$(lines "$STUB/calls.log")" = "$nc" ]'
bfrow denied/guard-bf-late capped "" "$BF_CAPPED"
SAVE="$LED"; LED="$FBF/l.jsonl"; row N1 denied/guard-bf-late 1 false worker "$BF_SEEN"; row N2 denied/guard-bf-late 1 false worker "$BF_SEEN"; LED="$SAVE"
nc="$(lines "$STUB/calls.log")"; nd="$(dlines "$FBF/log")"
bf --backfill --intake-batch "$FBF/no-such-dir/batch.tsv" >"$FBF/nb.out" 2>&1; rc=$?
check "an unwritable --intake-batch path is refused before any Jira call: exit 1, nothing filed, no decision line" '[ "$rc" = 1 ] && grep -q "intake batch" "$FBF/nb.out" && [ "$(lines "$STUB/calls.log")" = "$nc" ] && [ "$(dlines "$FBF/log")" = "$nd" ]'
printf 'denied/guard-bf-new\tnot-a-ref\n' >"$FBF/bad.tsv"
bf --backfill --dry-run --covered "$FBF/bad.tsv" >"$FBF/bad.out" 2>&1; rc=$?
check "a --covered line with no Jira key or sha is refused: exit 1, nothing routed" '[ "$rc" = 1 ] && grep -q "covered" "$FBF/bad.out"'

echo "sessions with no old label count, and the body names them by session"
F29="$TMP/f29"; mkdir -p "$F29"
SAVE="$LED"; LED="$F29/l.jsonl"; row null error/Threads; row null error/Threads; row null error/Threads; LED="$SAVE"
n29="$(calls create)"
python3 "$FR" route --ledger "$F29/l.jsonl" --state "$F29/s.json" --log "$F29/log" --inbox "$F29/inbox" --now "$NOW" --jira-bin "$STUB/jira" >/dev/null 2>&1
b29="$(ls -t "$STUB"/body.create.* | head -n 1)"
check "three sessions with no old label file one ticket naming three sessions" '[ "$(calls create)" = "$((n29 + 1))" ] && grep -q "distinct workers (14 d): 3\$" "$b29" && grep -Eq "^- workers: [0-9a-f]{8}, [0-9a-f]{8}, [0-9a-f]{8}\$" "$b29"'

echo "a closed kind that comes back is filed again, a guard refusal is not"
F30="$TMP/f30"; mkdir -p "$F30"
f30() { python3 "$FR" route --ledger "$F30/l.jsonl" --state "$F30/s.json" --log "$F30/log" --inbox "$F30/inbox" --jira-bin "$STUB/jira" "$@" >/dev/null 2>&1; }
back() { for c in error/Back denied/guard-back error/Wont; do for _ in 1 2 3; do row null "$c" 1 false worker "$1"; done; done; }
last30() { decs "$F30/log" | jq -r --arg c "$1" 'select(.class == $c) | .decision' | tail -n 1; }
SAVE="$LED"; LED="$F30/l.jsonl"; back 2026-10-05T10:00:00Z
printf 'ACME-9700\tTask\tDone\tx\n' >"$STUB/list.fl-error-back"
printf 'ACME-9701\tTask\tDone\tx\n' >"$STUB/list.fl-denied-guard-back"
printf 'ACME-9702\tTask\twont do\tx\n' >"$STUB/list.fl-error-wont"
n30="$(calls create)"
f30 --now "$NOW"
check "rows from before the ticket was seen closed file nothing" '[ "$(calls create)" = "$n30" ] && [ "$(last30 error/Back)" = recurred-after-done ]'
back 2026-10-08T10:00:00Z; LED="$SAVE"
jq -c 'if .ts == "2026-10-08T10:00:00Z" then .last_ts = 1791453600000 else . end' "$F30/l.jsonl" >"$F30/l.tmp" && mv "$F30/l.tmp" "$F30/l.jsonl"
f30 --now 2026-10-09T12:00:00Z
check "new rows after the close reopen the error ticket and file nothing" '[ "$(calls create)" = "$n30" ] && [ "$(last30 error/Back)" = reopened ] && grep -q "^ACME-9700 Backlog\$" "$STUB/transitions.log"'
check "a returning guard refusal is commented and stays closed, a dropped one gets nothing" '[ "$(last30 denied/guard-back)" = commented ] && [ "$(last30 error/Wont)" = recurred-after-done ] && ! grep -Eq "ACME-970[12]" "$STUB/transitions.log"'
check "the reopening comment counts only the sessions since the close" 'grep -q "distinct workers (14 d): 3\$" "$(ls -t "$STUB"/body.comment.* | head -n 1)"'
rm -f "$STUB/list.fl-error-back" "$STUB/list.fl-denied-guard-back" "$STUB/list.fl-error-wont"

echo "the shipped bar: three workers, one ticket per cause, an existing ticket is found by name"
F32="$TMP/f32"; mkdir -p "$F32"
SAVE="$LED"; LED="$F32/l.jsonl"
row null denied/guard-two 1; row null denied/guard-two 1
row null denied/classifier:one; row null denied/classifier:two; row null denied/classifier:three
for _ in 1 2 3; do row null denied/guard-stuck; done
for _ in 1 2 3; do row null denied/guard-named 1; row null suite/test-named.sh 0 false worker 2026-10-06T10:00:00Z true; done
LED="$SAVE"
printf 'ACME-9800\tTask\tTo Do\tQuality: workers retype past guard-named its refusal text\nACME-9801\tTask\tDone\tQuality: test-named sh left red at wrap in 2 workers\nACME-9802\tTask\tTo Do\tQuality: test-named-more sh left red at wrap\n' >"$STUB/list.failure-loop"
n32="$(calls create)"
python3 "$REAL" route --ledger "$F32/l.jsonl" --state "$F32/s.json" --log "$F32/log" --inbox "$F32/inbox" --now "$NOW" --jira-bin "$STUB/jira" >"$F32/out" 2>&1
check "three workers a guard stopped file a ticket without a retry" 'grep -q "denied/guard-stuck workers=3 filed" "$F32/out"'
check "two workers file nothing; three classifier categories are one ticket" '[ "$(calls create)" = "$((n32 + 2))" ] && grep -q "denied/guard-two workers=2 skipped:under-bar" "$F32/out" && grep -q "denied/classifier:all workers=3 filed" "$F32/out"'
check "an open ticket naming the guard gets the comment" 'grep -q "denied/guard-named workers=3 commented ACME-9800" "$F32/out"'
check "a closed ticket naming the suite is found, not the longer name" 'grep -q "suite/test-named.sh workers=3 recurred-after-done ACME-9801" "$F32/out"'

echo "only workers that never got past count, ten new tickets a run, an open ticket on the script first"
F34="$TMP/f34"; mkdir -p "$F34"
SAVE="$LED"; LED="$F34/l.jsonl"
for _ in 1 2 3 4; do row null denied/guard-passed 1; done
jq -c 'if .class == "denied/guard-passed" then .stopped = false else . end' "$LED" >"$F34/l.tmp" && mv "$F34/l.tmp" "$LED"
for n in 01 02 03 04 05 06 07 08 09 10 11 12; do for _ in 1 2 3; do row null "error/Lim$n"; done; done
for _ in 1 2 3; do row null error/Bash:usage:named-script; done
for _ in 1 2 3 4 5; do row null error/Biggest; done
LED="$SAVE"
printf 'ACME-9900\tTask\tTo Do\tQuality: named-script prints its usage\n' >"$STUB/list."
n34="$(calls create)"
python3 "$REAL" route --ledger "$F34/l.jsonl" --state "$F34/s.json" --log "$F34/log" --inbox "$F34/inbox" --now "$NOW" --jira-bin "$STUB/jira" >"$F34/out" 2>&1
check "one run files ten, the largest first, and leaves the rest for later" '[ "$(calls create)" = "$((n34 + 10))" ] && [ "$(grep -c " filed " "$F34/out")" = 10 ] && [ "$(grep -c skipped:run-limit "$F34/out")" = 3 ] && grep -m 1 " filed " "$F34/out" | grep -q error/Biggest'
check "refusals that were all got past file nothing" 'grep -q "denied/guard-passed workers=4 skipped:under-bar" "$F34/out"'
check "an open ticket that names the script gets the comment" 'grep -q "named-script workers=3 commented ACME-9900" "$F34/out"'
python3 "$REAL" route --ledger "$F34/l.jsonl" --state "$F34/s.json" --log "$F34/log" --inbox "$F34/inbox" --now "$NOW" --jira-bin "$STUB/jira" >"$F34/out2" 2>&1
check "the next run files the three that waited" '[ "$(calls create)" = "$((n34 + 13))" ]'
rm -f "$STUB/list."

echo "before the yes: the list is written and Jira is only read"
F33="$TMP/f33"; mkdir -p "$F33"
writes() { echo "$(( $(calls create) + $(calls comment) ))"; }
w33="$(writes)"; : >"$STUB/notify.log"
HIMMEL_FAILURE_ROUTES_GO="$F33/go" python3 "$REAL" route --ledger "$F32/l.jsonl" --state "$F33/s.json" --log "$F33/log" --inbox "$F33/inbox" --now "$NOW" --jira-bin "$STUB/jira" --gh-bin /bin/false >"$F33/out" 2>&1; rc=$?
check "no create, no comment, no state, log or inbox" '[ "$rc" = 0 ] && [ "$(writes)" = "$w33" ] && [ ! -e "$F33/s.json" ] && [ ! -e "$F33/log" ] && [ ! -e "$F33/inbox" ]'
check "the plan lists would file, would comment, under the bar and would close" 'p="$F33/s.json.plan.md"; grep -q "^## Would file (2)\$" "$p" && grep -q "^## Would comment (1)\$" "$p" && grep -q "^## Counted only, no ticket (1)\$" "$p" && grep -q "^## Would close" "$p"'
check "the chief is told once, with the way to say yes" '[ "$(grep -c "^chief " "$STUB/notify.log")" = 1 ] && grep -q "touch $F33/go" "$STUB/notify.log"'
w33="$(writes)"
HIMMEL_FAILURE_ROUTES_GO="$F33" python3 "$REAL" route --ledger "$F32/l.jsonl" --state "$F33/s2.json" --log "$F33/log2" --inbox "$F33/inbox2" --now "$NOW" --jira-bin "$STUB/jira" --gh-bin /bin/false >"$F33/out2" 2>&1
check "a directory at the go path is not a yes" '[ "$(writes)" = "$w33" ] && [ ! -e "$F33/s2.json" ]'
rm -f "$STUB/list.failure-loop"

echo "guards: only main-agent sessions count, the guard that stopped more workers goes first"
F35="$TMP/f35"; mkdir -p "$F35"
SAVE="$LED"; LED="$F35/l.jsonl"
for _ in 1 2 3 4 5 6; do row null denied/guard-aaa; done
jq -c 'if .class == "denied/guard-aaa" then .stopped = false else . end' "$LED" >"$F35/l.tmp" && mv "$F35/l.tmp" "$LED"
for _ in 1 2 3; do row null denied/guard-aaa; done
for _ in 1 2 3 4 5; do row null denied/guard-zzz; done
row null denied/guard-zzz 0 false subagent; row null denied/guard-zzz 0 false subagent
LED="$SAVE"
python3 "$REAL" route --ledger "$F35/l.jsonl" --state "$F35/s.json" --log "$F35/log" --inbox "$F35/inbox" --now "$NOW" --jira-bin "$STUB/jira" >"$F35/out" 2>&1
check "subagent-only sessions are not counted for a stopped guard" 'grep -q "denied/guard-zzz workers=5 filed" "$F35/out"'
check "the guard that stopped five goes before the one that stopped three of nine" 'grep -m 1 " filed " "$F35/out" | grep -q guard-zzz'

echo "a ticket closed after the router last saw it open comes back with the next wave"
F36="$TMP/f36"; mkdir -p "$F36"
f36() { python3 "$REAL" route --ledger "$F36/l.jsonl" --state "$F36/s.json" --log "$F36/log" --inbox "$F36/inbox" --jira-bin "$STUB/jira" "$@" >"$F36/out" 2>&1; }
wave() { SAVE="$LED"; LED="$F36/l.jsonl"; for _ in 1 2 3; do row null error/Wave 0 false worker "$1"; done; LED="$SAVE"; jq -c '.last_ts = ((.ts | fromdate) * 1000)' "$F36/l.jsonl" >"$F36/l.tmp" && mv "$F36/l.tmp" "$F36/l.jsonl"; }
wave 2026-10-05T10:00:00Z
printf 'ACME-9950\tTask\tTo Do\tx\n' >"$STUB/list.fl-error-wave"
f36 --now "$NOW"
printf 'ACME-9950\tTask\tDone\tx\n' >"$STUB/list.fl-error-wave"
wave 2026-10-08T10:00:00Z
: >"$STUB/transition.fail"; c36="$(calls comment)"
f36 --now 2026-10-09T12:00:00Z
check "a failed move to the backlog posts no comment to repeat" '[ "$(calls comment)" = "$c36" ]'
rm -f "$STUB/transition.fail"
f36 --now 2026-10-09T13:00:00Z
check "the wave that was there when the closure was first seen reopens it" 'grep -q "error/Wave workers=6 reopened ACME-9950\|error/Wave workers=3 reopened ACME-9950" "$F36/out"'
rm -f "$STUB/list.fl-error-wave"

echo "a closed ticket that was adopted by its title is still known"
F37="$TMP/f37"; mkdir -p "$F37"
SAVE="$LED"; LED="$F37/l.jsonl"; for _ in 1 2 3; do row null error/Adopt; done; LED="$SAVE"
jq -n '{v:1, classes:{"error/Adopt":{ticket:"ACME-9960"}}}' >"$F37/s.json"
printf 'ACME-9960\tTask\tDone\tx\n' >"$STUB/list."
python3 "$REAL" route --ledger "$F37/l.jsonl" --state "$F37/s.json" --log "$F37/log" --inbox "$F37/inbox" --now "$NOW" --jira-bin "$STUB/jira" >"$F37/out" 2>&1
check "it is read by its key, not reported as unverified" 'grep -q "error/Adopt workers=3 recurred-after-done ACME-9960" "$F37/out"'
rm -f "$STUB/list."

echo "a backfill spends the cap on the largest kind first"
F38="$TMP/f38"; mkdir -p "$F38"
SAVE="$LED"; LED="$F38/l.jsonl"; for _ in 1 2 3; do row null error/Aaa; done; for _ in 1 2 3 4 5; do row null error/Zzz; done; LED="$SAVE"
for c in error/Aaa error/Zzz; do jq -nc --arg c "$c" '{v:1, ts:"2026-10-07T00:00:00Z", host:"h", source:"scripts/eval/worker-digest/failure_router.py", kind:"route-decision", class:$c, workers:3, decision:"capped", ticket:null}'; done >"$F38/log"
python3 "$REAL" route --backfill --ledger "$F38/l.jsonl" --state "$F38/s.json" --log "$F38/log" --inbox "$F38/inbox" --now "$NOW" --jira-bin "$STUB/jira" >"$F38/out" 2>&1
check "the larger capped kind is filed before the smaller" 'grep -m 1 " filed " "$F38/out" | grep -q error/Zzz'

echo "filing a guard ticket records every worker of the window, so a rerun with nothing new says nothing"
F39="$TMP/f39"; mkdir -p "$F39"
SAVE="$LED"; LED="$F39/l.jsonl"
row null denied/guard-quiet
jq -c '.stopped = false' "$LED" >"$F39/l.tmp" && mv "$F39/l.tmp" "$LED"
for _ in 1 2 3; do row null denied/guard-quiet; done
LED="$SAVE"
f39() { python3 "$REAL" route --ledger "$F39/l.jsonl" --state "$F39/s.json" --log "$F39/log" --inbox "$F39/inbox" --now "$NOW" --jira-bin "$STUB/jira" >"$F39/out" 2>&1; }
f39
key39="$(sed -n 's/.* filed \(ACME-[0-9]*\)$/\1/p' "$F39/out")"
printf '%s\tTask\tTo Do\tx\n' "$key39" >"$STUB/list.fl-denied-guard-quiet"
c39="$(calls comment)"
f39
check "three stopped workers and one that got past file one ticket, and the rerun posts and logs nothing" '[ -n "$key39" ] && [ "$(calls comment)" = "$c39" ] && [ "$(dlines "$F39/log")" = 1 ]'
rm -f "$STUB/list.fl-denied-guard-quiet"

echo "a reopened ticket counts its next closing from the reopening"
F40="$TMP/f40"; mkdir -p "$F40"
r40() { SAVE="$LED"; LED="$F40/l.jsonl"; row null error/Twice 0 false worker "$1"; LED="$SAVE"; jq -c '.last_ts = ((.ts | fromdate) * 1000)' "$F40/l.jsonl" >"$F40/l.tmp" && mv "$F40/l.tmp" "$F40/l.jsonl"; }
f40() { printf 'ACME-9970\tTask\t%s\tx\n' "$1" >"$STUB/list.fl-error-twice"; python3 "$REAL" route --ledger "$F40/l.jsonl" --state "$F40/s.json" --log "$F40/log" --inbox "$F40/inbox" --now "$2" --jira-bin "$STUB/jira" >"$F40/out" 2>&1; }
for _ in 1 2 3; do r40 2026-10-05T10:00:00Z; done
f40 "To Do" 2026-10-07T12:00:00Z
for _ in 1 2 3; do r40 2026-10-08T10:00:00Z; done
f40 Done 2026-10-09T12:00:00Z
check "the wave after the close reopens the ticket" 'grep -q "error/Twice workers=6 reopened ACME-9970" "$F40/out"'
r40 2026-10-10T10:00:00Z
t40="$(lines "$STUB/transitions.log")"
f40 Done 2026-10-11T12:00:00Z
check "closed again, one failure does not reopen it on the earlier wave" 'grep -q "error/Twice workers=7 recurred-after-done ACME-9970" "$F40/out" && [ "$(lines "$STUB/transitions.log")" = "$t40" ]'
rm -f "$STUB/list.fl-error-twice"

echo "a guard ticket's route line is true of the three workers that filed it"
F41="$TMP/f41"; mkdir -p "$F41"
SAVE="$LED"; LED="$F41/l.jsonl"; for _ in 1 2 3; do row null denied/guard-echo 1; row null denied/guard-mute; done; LED="$SAVE"
python3 "$REAL" route --ledger "$F41/l.jsonl" --state "$F41/s.json" --log "$F41/log" --inbox "$F41/inbox" --now "$NOW" --jira-bin "$STUB/jira" >"$F41/out" 2>&1
becho="$(grep -l -- '^- class: denied/guard-echo$' "$STUB"/body.create.*)"
bmute="$(grep -l -- '^- class: denied/guard-mute$' "$STUB"/body.create.*)"
check "with identical retries it takes the retry route and its playbook line" 'grep -q "^- route: denied/<hook> with identical retry recurred" "$becho" && grep -q "^- playbook entry names the hook: no\$" "$becho"'
check "without them it says the workers were stopped, not ten or more" 'grep -q "^- route: denied/<hook> stopped 3 or more workers" "$bmute" && ! grep -q "10 or more" "$bmute"'

echo "a failed failure-loop list is said with its reason, and an unreadable state file calls no Jira"
F42="$TMP/f42"; mkdir -p "$F42"
SAVE="$LED"; LED="$F42/l.jsonl"; for _ in 1 2 3; do row null error/Deaf; done; LED="$SAVE"
cat >"$F42/jira" <<EOF6
#!/usr/bin/env bash
case "\$*" in *'labels = "failure-loop" '*) echo "HTTP 503: the list is down" >&2; exit 1 ;; esac
exec "$STUB/jira" "\$@"
EOF6
chmod +x "$F42/jira"
python3 "$REAL" route --ledger "$F42/l.jsonl" --state "$F42/s.json" --log "$F42/log" --inbox "$F42/inbox" --now "$NOW" --jira-bin "$F42/jira" >"$F42/out" 2>&1
check "the reason of the failed list is said" 'grep -q "error/Deaf workers=3 skipped:search-error" "$F42/out" && grep -q "error/Deaf reason: HTTP 503" "$F42/out"'
echo "not json" >"$F42/bad.json"; n42="$(calls list)"
python3 "$REAL" route --ledger "$F42/l.jsonl" --state "$F42/bad.json" --log "$F42/log2" --inbox "$F42/inbox" --now "$NOW" --jira-bin "$STUB/jira" >"$F42/out2" 2>&1
check "an unreadable state file asks Jira for nothing" 'grep -q "skipped:state-unreadable" "$F42/out2" && [ "$(calls list)" = "$n42" ]'

echo "a worker from before a ticket closed is recorded with the comment, so the next day says nothing"
F43="$TMP/f43"; mkdir -p "$F43"
SAVE="$LED"; LED="$F43/l.jsonl"
row null denied/guard-once 1 false worker 2026-10-04T10:00:00Z
for _ in 1 2 3; do row null denied/guard-once 1; done
LED="$SAVE"
jq -c '.last_ts = ((.ts | fromdate) * 1000)' "$F43/l.jsonl" >"$F43/l.tmp" && mv "$F43/l.tmp" "$F43/l.jsonl"
jq -n '{v:1, classes:{"denied/guard-once":{ticket:"ACME-9980", done_since:"2026-10-05T00:00:00Z"}}}' >"$F43/s.json"
printf 'ACME-9980\tTask\tDone\tx\n' >"$STUB/list.fl-denied-guard-once"
f43() { python3 "$REAL" route --ledger "$F43/l.jsonl" --state "$F43/s.json" --log "$F43/log" --inbox "$F43/inbox" --now "$1" --jira-bin "$STUB/jira" >"$F43/out" 2>&1; }
c43="$(calls comment)"
f43 "$NOW"
check "the first run comments on the closed guard ticket" '[ "$(calls comment)" = "$((c43 + 1))" ]'
f43 2026-10-08T12:00:00Z
check "the next day with nothing new posts no second comment" '[ "$(calls comment)" = "$((c43 + 1))" ]'
rm -f "$STUB/list.fl-denied-guard-once"

echo "a closed guard ticket gets no comment for workers that got past"
F44="$TMP/f44"; mkdir -p "$F44"
SAVE="$LED"; LED="$F44/l.jsonl"
for _ in 1 2 3; do row null denied/guard-fled 0 true worker 2026-10-06T10:00:00Z; done
jq -c '.stopped = false' "$LED" >"$F44/l.tmp" && mv "$F44/l.tmp" "$LED"
for _ in 1 2 3; do row null denied/guard-fled 0 false worker 2026-10-04T10:00:00Z; done
LED="$SAVE"
jq -c '.last_ts = ((.ts | fromdate) * 1000)' "$F44/l.jsonl" >"$F44/l.tmp" && mv "$F44/l.tmp" "$F44/l.jsonl"
jq -n '{v:1, classes:{"denied/guard-fled":{ticket:"ACME-9981", done_since:"2026-10-05T00:00:00Z"}}}' >"$F44/s.json"
printf 'ACME-9981\tTask\tDone\tx\n' >"$STUB/list.fl-denied-guard-fled"
c44="$(calls comment)"
python3 "$REAL" route --ledger "$F44/l.jsonl" --state "$F44/s.json" --log "$F44/log" --inbox "$F44/inbox" --now "$NOW" --jira-bin "$STUB/jira" >"$F44/out" 2>&1
check "nobody stuck since the close: recorded, not commented" '[ "$(calls comment)" = "$c44" ] && grep -q "denied/guard-fled workers=6 recurred-after-done ACME-9981" "$F44/out"'
rm -f "$STUB/list.fl-denied-guard-fled"

echo "before the yes a failed Jira list is shown with its reason"
F45="$TMP/f45"; mkdir -p "$F45"
SAVE="$LED"; LED="$F45/l.jsonl"; for _ in 1 2 3; do row null error/Mute; done; LED="$SAVE"
: >"$STUB/notify.log"
HIMMEL_FAILURE_ROUTES_GO="$F45/go" python3 "$REAL" route --ledger "$F45/l.jsonl" --state "$F45/s.json" --log "$F45/log" --inbox "$F45/inbox" --now "$NOW" --jira-bin "$F42/jira" --gh-bin /bin/false >"$F45/out" 2>&1
check "the reason is printed" 'grep -q "^failure-router: error/Mute reason: HTTP 503" "$F45/out"'
check "the list for the chief names the kind that was not checked, and why" 'p="$F45/s.json.plan.md"; grep -q "^## Not checked (1)\$" "$p" && grep -q "^- error/Mute: search-error, HTTP 503" "$p"'
check "the chief message says the list is incomplete" 'grep -q "^chief .*1 not checked" "$STUB/notify.log"'

echo "a ticket ended won't do ends the search: no other ticket is commented"
F46="$TMP/f46"; mkdir -p "$F46"
SAVE="$LED"; LED="$F46/l.jsonl"; for _ in 1 2 3; do row null denied/guard-nope 1; row null denied/guard-never 1; done; LED="$SAVE"
jq -n '{v:1, classes:{"denied/guard-never":{ticket:"ACME-101"}}}' >"$F46/s.json"
printf "ACME-100\tTask\tWon't Do\tx\n" >"$STUB/list.fl-denied-guard-nope"
printf "ACME-101\tTask\tWon't Do\tx\nACME-200\tTask\tTo Do\tQuality: guard-nope and guard-never print their usage\n" >"$STUB/list."
c46="$(calls comment)"
python3 "$REAL" route --ledger "$F46/l.jsonl" --state "$F46/s.json" --log "$F46/log" --inbox "$F46/inbox" --now "$NOW" --jira-bin "$STUB/jira" >"$F46/out" 2>&1
check "found by its label" 'grep -q "denied/guard-nope workers=3 recurred-after-done ACME-100\$" "$F46/out"'
check "known from the state file only" 'grep -q "denied/guard-never workers=3 recurred-after-done ACME-101\$" "$F46/out"'
check "the unrelated open ticket gets no comment" '[ "$(calls comment)" = "$c46" ]'
rm -f "$STUB/list.fl-denied-guard-nope" "$STUB/list."

echo "a ticket titled with a guard's old -leg- name is the ticket of the renamed guard"
F47="$TMP/f47"; mkdir -p "$F47"
SAVE="$LED"; LED="$F47/l.jsonl"; for _ in 1 2 3; do row null denied/guard-worker-handoff 1; done; LED="$SAVE"
printf 'ACME-9990\tTask\tTo Do\tQuality: workers retype past guard-leg-handoff its refusal text\n' >"$STUB/list.failure-loop"
n47="$(calls create)"
python3 "$REAL" route --ledger "$F47/l.jsonl" --state "$F47/s.json" --log "$F47/log" --inbox "$F47/inbox" --now "$NOW" --jira-bin "$STUB/jira" >"$F47/out" 2>&1
check "it is commented and no second ticket is filed" '[ "$(calls create)" = "$n47" ] && grep -q "denied/guard-worker-handoff workers=3 commented ACME-9990\$" "$F47/out"'
rm -f "$STUB/list.failure-loop"

echo "a backfill of a -leg- class finds the renamed guard's ticket, and an unreadable state does not stop it"
F48="$TMP/f48"; mkdir -p "$F48"
SAVE="$LED"; LED="$F48/l.jsonl"; for _ in 1 2 3; do row null denied/guard-leg-bfold 1; done; LED="$SAVE"
capped() { jq -nc --arg c "$1" '{v:1, ts:"2026-10-07T00:00:00Z", host:"h", source:"scripts/eval/worker-digest/failure_router.py", kind:"route-decision", class:$c, workers:3, decision:"capped", ticket:null}'; }
capped denied/guard-leg-bfold >"$F48/log"
jq -n '{v:1, classes:{"denied/guard-worker-bfold":{ticket:"ACME-9991"}}}' >"$F48/s.json"
printf 'ACME-9991\tTask\tTo Do\tx\n' >"$STUB/list.failure-loop"
n48="$(calls create)"
python3 "$REAL" route --backfill --ledger "$F48/l.jsonl" --state "$F48/s.json" --log "$F48/log" --inbox "$F48/inbox" --now "$NOW" --jira-bin "$STUB/jira" >"$F48/out" 2>&1
check "it is commented and no second ticket is filed" '[ "$(calls create)" = "$n48" ] && grep -q "denied/guard-leg-bfold workers=3 commented ACME-9991\$" "$F48/out"'
rm -f "$STUB/list.failure-loop"
capped error/Norows >"$F48/log2"; echo "not json" >"$F48/bad.json"
python3 "$REAL" route --backfill --ledger "$F48/l.jsonl" --state "$F48/bad.json" --log "$F48/log2" --inbox "$F48/inbox2" --now "$NOW" --jira-bin "$STUB/jira" >"$F48/out2" 2>&1; rc=$?
check "a pending class with no rows and an unreadable state is skipped, exit 0" '[ "$rc" = 0 ] && grep -q "error/Norows workers=0 skipped:state-unreadable" "$F48/out2"'

echo "state kept under a cause's old class names carries over to the one kind"
F49="$TMP/f49"; mkdir -p "$F49"
SAVE="$LED"; LED="$F49/l.jsonl"; row null denied/classifier:one; row null denied/classifier:two; row null denied/classifier:three; LED="$SAVE"
jq -n '{v:1, classes:{"denied/classifier:one":{inbox:true, ticket:"ACME-9992", last_comment_day:"2026-10-07"}, "denied/classifier:two":{ticket:"ACME-9993", last_comment_day:"2026-10-01"}}}' >"$F49/s.json"
printf 'ACME-9992\tTask\tTo Do\tx\n' >"$STUB/list.failure-loop"
c49="$(calls comment)"
python3 "$REAL" route --ledger "$F49/l.jsonl" --state "$F49/s.json" --log "$F49/log" --inbox "$F49/inbox" --now "$NOW" --jira-bin "$STUB/jira" >"$F49/out" 2>&1
check "today's comment is remembered: no second one" '[ "$(calls comment)" = "$c49" ] && grep -q "denied/classifier:all workers=3 skipped:comment-daily ACME-9992\$" "$F49/out"'
check "the inbox line is not written again" '[ "$(lines "$F49/inbox")" = 0 ]'
rm -f "$STUB/list.failure-loop"

echo "after a comment on a closed guard ticket the same stopped sessions do not count again"
F50="$TMP/f50"; mkdir -p "$F50"
SAVE="$LED"; LED="$F50/l.jsonl"
for _ in 1 2 3; do row null denied/guard-held 0 false worker 2026-10-06T10:00:00Z; done
LED="$SAVE"
jq -c '.last_ts = ((.ts | fromdate) * 1000)' "$F50/l.jsonl" >"$F50/l.tmp" && mv "$F50/l.tmp" "$F50/l.jsonl"
jq -n '{v:1, classes:{"denied/guard-held":{ticket:"ACME-9982", done_since:"2026-10-05T00:00:00Z"}}}' >"$F50/s.json"
printf 'ACME-9982\tTask\tDone\tx\n' >"$STUB/list.fl-denied-guard-held"
f50() { python3 "$REAL" route --ledger "$F50/l.jsonl" --state "$F50/s.json" --log "$F50/log" --inbox "$F50/inbox" --now "$1" --jira-bin "$STUB/jira" >"$F50/out" 2>&1; }
c50="$(calls comment)"
f50 "$NOW"
SAVE="$LED"; LED="$F50/new.jsonl"; row null denied/guard-held 0 true worker 2026-10-08T10:00:00Z; LED="$SAVE"
jq -c '.stopped = false | .last_ts = ((.ts | fromdate) * 1000)' "$F50/new.jsonl" >>"$F50/l.jsonl"
f50 2026-10-08T12:00:00Z
check "one comment, and none the next day for a session that got past" '[ "$(calls comment)" = "$((c50 + 1))" ] && grep -q "denied/guard-held workers=4 recurred-after-done ACME-9982" "$F50/out"'
rm -f "$STUB/list.fl-denied-guard-held"

echo "closable: a list for a person, each with its proof"
F31="$TMP/f31"; mkdir -p "$F31"
SAVE="$LED"; LED="$F31/l.jsonl"
row null error/Gone 0 false worker 2026-09-10T10:00:00Z
row null suite/test-tick.sh 0 false worker 2026-09-10T10:00:00Z true
row null suite/test-bank-preflight.sh 0 false worker 2026-09-10T10:00:00Z true
row null error/Still 0 false worker 2026-10-06T10:00:00Z
row null suite/release.test.ts 0 false worker 2026-09-10T10:00:00Z true
row null denied/classifier:aa 0 false worker 2026-09-10T10:00:00Z
row null denied/classifier:bb 0 false worker 2026-10-06T10:00:00Z
for d in 09-26 10-01 10-06; do row null error/Other 0 false worker "2026-${d}T10:00:00Z"; done
LED="$SAVE"
jq -n '{v:1, classes:{"error/Gone":{ticket:"ACME-1"}, "suite/test-tick.sh":{ticket:"ACME-2"}, "suite/test-bank-preflight.sh":{ticket:"ACME-3"}, "error/Still":{ticket:"ACME-4"}, "suite/release.test.ts":{ticket:"ACME-5"}, "denied/classifier:aa":{ticket:"ACME-6"}}}' >"$F31/s.json"
printf 'shard\tRun\t2026-10-07T01:00:00Z ^[[32m✓^[[39m src/commands/release.test.ts ^[[2m(^[[22m175 tests)\n' >"$STUB/js.log"
tick="$(git -C "$HERE" ls-files --full-name ':/*/test-tick.sh')"; bank="$(git -C "$HERE" ls-files --full-name ':/*/test-bank-preflight.sh')"
cat >"$STUB/gh" <<EOF3
#!/usr/bin/env bash
case "\$*" in
  *"run list"*"ci.yml"*) echo '[{"databaseId":7,"conclusion":"failure","createdAt":"2026-10-07T01:00:00Z"}]' ;;
  *"run list"*) echo '[]' ;;
  "api repos/{owner}/{repo}/actions/runs/7/jobs?per_page=30 --paginate --jq "*) echo '{"jobs":[{"id":71,"name":"shard","conclusion":"success"}]}' | jq -r "\$5" ;;
  *"--job 71 --log"*) printf 'shard\tRun\t2026-10-07T01:00:00Z [PASS] $tick (3s)\nshard\tRun\t2026-10-07T01:00:00Z [FAIL] $bank (rc=1)\n'; cat "$STUB/js.log" ;;
esac
EOF3
chmod +x "$STUB/gh"
for k in 1 2 3 4 5 6; do printf 'ACME-%s\tTask\tBacklog\tt\n' "$k"; done >"$STUB/list.failure-loop"
cl() { python3 "$FR" closable --ledger "$F31/l.jsonl" --state "$F31/s.json" --log "$F31/log" --now "$NOW" --jira-bin "$STUB/jira" --gh-bin "$STUB/gh"; }
nw="$(( $(calls create) + $(calls comment) ))"
before="$(cat "$F31/l.jsonl" "$F31/s.json" | sha256sum)"
cl >"$F31/out" 2>&1; rc=$?
check "exit 0, nothing written, no create and no comment" '[ "$rc" = 0 ] && [ "$(cat "$F31/l.jsonl" "$F31/s.json" | sha256sum)" = "$before" ] && [ ! -e "$F31/log" ] && [ "$(( $(calls create) + $(calls comment) ))" = "$nw" ]'
check "a quiet kind is proposed with its last row and the counter proof" 'grep -q "^- ACME-1: error/Gone, last row 2026-09-10" "$F31/out" && grep -q "counter: " "$F31/out"'
check "a quiet suite that is green in the newest run is proposed with that run" 'grep -q "^- ACME-2: .*green in run 7" "$F31/out"'
check "a test file named in a coloured job log is read as green" 'grep -q "^- ACME-5: .*release.test.ts green in run 7" "$F31/out"'
check "a kind whose cause still has rows under another name is not proposed" '[ -s "$F31/out" ] && ! grep -q "^- ACME-6:" "$F31/out"'
check "a red suite and a kind that still has rows are not proposed" '[ -s "$F31/out" ] && ! grep -q "^- ACME-3:" "$F31/out" && ! grep -q "^- ACME-4:" "$F31/out" && grep -q "ACME-3" "$F31/out"'
cat >"$STUB/gh2" <<EOF4
#!/usr/bin/env bash
case "\$*" in
  *"run list"*"ci.yml"*) echo '[{"databaseId":8,"conclusion":"success","createdAt":"2026-10-07T02:00:00Z"}]' ;;
  *"run list"*) echo '[{"databaseId":7,"conclusion":"success","createdAt":"2026-10-07T01:00:00Z"}]' ;;
  *"/runs/8/jobs"*) exit 1 ;;
  *) exec "$STUB/gh" "\$@" ;;
esac
EOF4
chmod +x "$STUB/gh2"
python3 "$FR" closable --ledger "$F31/l.jsonl" --state "$F31/s.json" --log "$F31/log" --now "$NOW" --jira-bin "$STUB/jira" --gh-bin "$STUB/gh2" >"$F31/nolog" 2>&1
check "a newest run whose log cannot be read proves no suite green" '! grep -q "^- ACME-2:" "$F31/nolog" && grep -q "ACME-2" "$F31/nolog"'
cat >"$STUB/gh3" <<EOF5
#!/usr/bin/env bash
case "\$*" in
  *--log*) printf 'shard\tRun\t2026-10-07T01:00:00Z %s src/commands/release.test.ts (1 test)\n' "\$MARK" ;;
  *) exec "$STUB/gh" "\$@" ;;
esac
EOF5
chmod +x "$STUB/gh3"
for mark in × ❯; do
  MARK="$mark" python3 "$FR" closable --ledger "$F31/l.jsonl" --state "$F31/s.json" --log "$F31/log" --now "$NOW" --jira-bin "$STUB/jira" --gh-bin "$STUB/gh3" >"$F31/jsred" 2>&1
  check "a test file marked $mark in a green job is not read as green" '! grep -q "^- ACME-5:" "$F31/jsred" && grep -q "ACME-5" "$F31/jsred"'
done
grep -v -e error/Other -e error/Still "$F31/l.jsonl" >"$F31/quiet.jsonl"; cp "$F31/quiet.jsonl" "$F31/l.jsonl"
cl >"$F31/dead" 2>&1
check "negative control: with no other row in the window nothing is proposed" '! grep -q "^- ACME-" "$F31/dead" && grep -q "counter not shown working" "$F31/dead"'
rm -f "$STUB/list.failure-loop"

echo "an intake batch append that fails after filing is said, kept, and written once by the next run"
F25="$TMP/f25"; mkdir -p "$F25"
SAVE="$LED"; LED="$F25/l.jsonl"
for c in denied/guard-owed-one denied/guard-owed-two; do row N1 "$c" 1; row N2 "$c" 1; done
LED="$SAVE"
owed() { python3 "$FR" route --ledger "$F25/l.jsonl" --state "$F25/s.json" --log "$F25/log" --inbox "$F25/inbox" --jira-bin "$STUB/jira" "$@"; }
n25="$(calls create)"; nc25="$(calls comment)"; : >"$STUB/notify.log"
: >"$F25/write-only"; chmod 200 "$F25/write-only"
if [ ! -r "$F25/write-only" ]; then
    before25="$(lines "$STUB/calls.log")"
    owed --now "$NOW" --state "$F25/probe.json" --intake-batch "$F25/write-only" >"$F25/probe.out" 2>&1; probe25=$?
    check "a write-only batch is refused before filing" '[ "$probe25" = 1 ] && grep -q "intake batch" "$F25/probe.out" && [ "$(lines "$STUB/calls.log")" = "$before25" ]'
fi
printf '%s' "$F25/batch.tsv" >"$STUB/break-batch"
owed --now "$NOW" --intake-batch "$F25/batch.tsv" >"$F25/out" 2>&1; rc25=$?
rm -f "$STUB/break-batch"
k1="$(decs "$F25/log" | jq -r 'select(.class == "denied/guard-owed-one") | .ticket')"
k2="$(decs "$F25/log" | jq -r 'select(.class == "denied/guard-owed-two") | .ticket')"
check "the append really failed: the batch path is now a directory" '[ -d "$F25/batch.tsv" ]'
check "the run exits non-zero and names each ticket and the failed batch write" '[ "$rc25" = 1 ] && grep -q "^failure-router: denied/guard-owed-one $k1 .*intake batch.*Is a directory" "$F25/out" && grep -q "^failure-router: denied/guard-owed-two $k2 .*intake batch.*Is a directory" "$F25/out" && ! grep -q "nothing here needs the operator" "$F25/out"'
check "the other class was still filed and the chief line still went out for both" '[ "$(calls create)" = "$((n25 + 2))" ] && grep -q "^chief .*$k1 .*$k2 " "$STUB/notify.log"'
owed --now 2026-10-08T12:00:00Z >"$F25/plain.out" 2>&1
printf '%s\tdenied/guard-owed-one\t2026-10-06\n' "$k1" >"$F25/good.tsv"
owed --now 2026-11-20T12:00:00Z --intake-batch "$F25/good.tsv" >"$F25/out2" 2>&1; rc25b=$?
check "the next --intake-batch run writes each owed line once, even after the class left the window" '[ "$rc25b" = 0 ] && [ "$(lines "$F25/good.tsv")" = 2 ] && [ "$(grep -c "^$k1	denied/guard-owed-one	2026-10-06$" "$F25/good.tsv")" = 1 ] && [ "$(grep -c "^$k2	denied/guard-owed-two	2026-10-06$" "$F25/good.tsv")" = 1 ]'
owed --now 2026-11-21T12:00:00Z --intake-batch "$F25/good.tsv" >/dev/null 2>&1; rc25c=$?
check "a later run writes nothing more, and no ticket was filed or commented twice" '[ "$rc25c" = 0 ] && [ "$(lines "$F25/good.tsv")" = 2 ] && [ "$(calls create)" = "$((n25 + 2))" ] && [ "$(calls comment)" = "$nc25" ]'

echo "a part-written intake batch line is taken back, so the retry leaves no fragment"
F26="$TMP/f26"; mkdir -p "$F26"; : >"$F26/l.jsonl"
printf '{"v":1,"classes":{"denied/guard-torn":{"ticket":"ACME-77","owed":"ACME-77\\tdenied/guard-torn\\t2026-10-06\\n"}}}\n' >"$F26/s.json"
printf '%0999d\n' 0 >"$F26/batch.tsv"; cp "$F26/batch.tsv" "$F26/before.tsv"
torn() { python3 "$FR" route --ledger "$F26/l.jsonl" --state "$F26/s.json" --log "$F26/log" --now "$NOW" --jira-bin "$STUB/jira" --intake-batch "$F26/batch.tsv"; }
( ulimit -f 1; torn ) >"$F26/out" 2>&1; rc26=$?
check "a write cut off by the file size limit exits 1, names the ticket and leaves the batch as it was" '[ "$rc26" = 1 ] && grep -q "^failure-router: denied/guard-torn ACME-77 .*intake batch" "$F26/out" && cmp -s "$F26/batch.tsv" "$F26/before.tsv"'
printf 'ACME-77\tdenied/guard-' >>"$F26/batch.tsv"
torn >/dev/null 2>&1
check "the retry replaces a torn prefix with the whole line once" '[ "$(lines "$F26/batch.tsv")" = 2 ] && [ "$(tail -n 1 "$F26/batch.tsv")" = "ACME-77	denied/guard-torn	2026-10-06" ]'

printf '{"v":1,"classes":{"denied/guard-torn":{"ticket":"ACME-77","owed":"ACME-77\\tdenied/guard-torn\\t2026-10-06\\n"}}}\n' >"$F26/s.json"
printf 'ACME-88\tolder' >"$F26/batch.tsv"
torn >/dev/null 2>&1; rc26b=$?
printf 'ACME-88\tolder\nACME-77\tdenied/guard-torn\t2026-10-06\n' >"$F26/expected"
check "an unrelated incomplete row is preserved separately and cannot block delivery" '[ "$rc26b" = 0 ] && cmp -s "$F26/expected" "$F26/batch.tsv"'

echo
echo "test-failure-router: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
