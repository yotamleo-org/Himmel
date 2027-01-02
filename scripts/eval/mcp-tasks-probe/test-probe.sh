#!/usr/bin/env bash
# scripts/eval/mcp-tasks-probe/test-probe.sh - suite for server.mjs + probe.sh.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
SERVER="$HERE/server.mjs"
PROBE="$HERE/probe.sh"
FIX="$HERE/fixtures"
. "$HERE/../../lib/timeout-bin.sh"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/mcp-tasks-probe-test.XXXXXX")" || { echo "test-probe: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$TMP"' EXIT

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1: expected '$3', got '$2'"; fi; }
has() { case "$2" in *"$3"*) pass "$1";; *) fail "$1: '$3' not in '$2'";; esac; }

init_line() {
  printf '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":%s,"clientInfo":{"name":"stub","version":"0"}}}\n' "$1"
  printf '{"jsonrpc":"2.0","method":"notifications/initialized"}\n'
}
call_line() {
  if [ -n "${3:-}" ]; then
    printf '{"jsonrpc":"2.0","id":%s,"method":"tools/call","params":{"name":"%s","arguments":{},"task":%s}}\n' "$1" "$2" "$3"
  else
    printf '{"jsonrpc":"2.0","id":%s,"method":"tools/call","params":{"name":"%s","arguments":{}}}\n' "$1" "$2"
  fi
}
run_server() {
  MCP_PROBE_LOG="$TMP/$1.log" MCP_PROBE_ELICIT_TIMEOUT_MS="$2" ${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 20} node "$SERVER" > "$TMP/$1.out" 2>/dev/null
}
row() { bash "$PROBE" summarize "$TMP/$1.log" 2>&1; }

{ init_line '{}'; call_line 2 probe_task; call_line 3 probe_elicit; } | run_server plain 1000
r=$(row plain)
has "plain client: tasks capability no" "$r" "client_tasks=no"
has "plain client: task not returned" "$r" "task=no"
has "plain client: elicitation not offered" "$r" "elicit=not-offered"

{ init_line '{"tasks":{"requests":{"tools":{"call":{}}}},"elicitation":{"form":{}}}'; call_line 2 probe_task '{"ttl":60000}'; } | run_server task 1000
r=$(row task)
has "task client: tasks capability yes" "$r" "client_tasks=yes"
has "task client: task returned" "$r" "task=yes"
has "task client: CreateTaskResult on the wire" "$(cat "$TMP/task.out")" '"taskId"'

{ init_line '{"extensions":{"io.modelcontextprotocol/tasks":{}}}'; call_line 2 probe_task
  printf '{"jsonrpc":"2.0","id":3,"method":"tasks/get","params":{"taskId":"probe-task-1"}}\n'; sleep 1
  printf '{"jsonrpc":"2.0","id":4,"method":"tasks/get","params":{"taskId":"probe-task-1"}}\n'; } | run_server ext 1000
r=$(row ext)
has "extension client: tasks capability yes" "$r" "client_tasks=yes"
has "extension client: task returned" "$r" "task=yes"
has "extension client: polled the task" "$r" "polled=yes"
has "plain client: never polled" "$(row plain)" "polled=no"
has "extension client: resultType task on the wire" "$(cat "$TMP/ext.out")" '"resultType":"task"'
has "extension client: completed task carries the result" "$(cat "$TMP/ext.out")" '"status":"completed"'
has "extension server capability declared" "$(head -1 "$TMP/ext.out")" '"io.modelcontextprotocol/tasks"'

for act in accept decline cancel; do
  { init_line '{"elicitation":{}}'; call_line 2 probe_elicit
    printf '{"jsonrpc":"2.0","id":"probe-elicit-1","result":{"action":"%s"}}\n' "$act"; } | run_server "e-$act" 5000
  has "elicit $act: recorded" "$(row "e-$act")" "elicit=$act"
done
{ init_line '{"elicitation":{}}'; call_line 2 probe_elicit; } | run_server park 1000
has "silent client: parked" "$(grep -q '"ev":"elicit_timeout"' "$TMP/park.log" && row park)" "elicit=parked"

if [ -s "$FIX/claude-initialize.json" ]; then
  { cat "$FIX/claude-initialize.json"; printf '\n'; } | run_server real 1000
  r=$(row real)
  has "real handshake: client named" "$r" "client=claude-code/2.1.309"
  has "real handshake: no tasks capability" "$r" "client_tasks=no"
  has "real handshake: elicitation capability" "$r" "client_elicit=yes"
else
  fail "real handshake fixture missing"
fi

if [ -s "$FIX/claude-initialize-2.1.310.json" ]; then
  { cat "$FIX/claude-initialize-2.1.310.json"; printf '\n'; } | run_server real310 1000
  r=$(row real310)
  has "2.1.310 handshake: client named" "$r" "client=claude-code/2.1.310"
  has "2.1.310 handshake: tasks extension seen" "$r" "client_tasks=yes"
  has "2.1.310 handshake: elicitation capability" "$r" "client_elicit=yes"
else
  fail "2.1.310 handshake fixture missing"
fi

: > "$TMP/empty.log"
bash "$PROBE" summarize "$TMP/empty.log" > /dev/null 2>&1; rc=$?
eq "empty log: refused" "$rc" "2"

out=$(bash "$PROBE" run p "$TMP/billed" 2>&1); rc=$?
eq "run without --billed: refused" "$rc" "2"
has "run without --billed: says billed" "$out" "billed"
eq "run without --billed: no client started" "$([ -e "$TMP/billed/server.log" ] && echo started || echo none)" "none"

if [ -n "$_TIMEOUT_BIN" ]; then
  for opt in --timeout --model; do
    "$_TIMEOUT_BIN" 5 bash "$PROBE" run p "$TMP/opt" --billed "$opt" > /dev/null 2>&1; rc=$?
    eq "run $opt without a value: refused" "$rc" "2"
  done
fi

mkdir -p "$TMP/bin" "$TMP/bgwd"
cat > "$TMP/bin/claude" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  agents) n=$(cat "$STOPLOG.n" 2>/dev/null || echo 0); echo $((n + 1)) > "$STOPLOG.n"
          if [ "$n" -eq 0 ]; then printf '[{"id":"old","cwd":"%s"}]\n' "$PWD"
          else printf '[{"id":"old","cwd":"%s"},{"id":"mine","cwd":"%s"},{"id":"other","cwd":"/elsewhere"}]\n' "$PWD" "$PWD"; fi ;;
  stop) echo "$2" >> "$STOPLOG" ;;
esac
exit 0
STUB
chmod +x "$TMP/bin/claude"
: > "$TMP/stoplog"
(cd "$TMP/bgwd" && PATH="$TMP/bin:$PATH" STOPLOG="$TMP/stoplog" bash "$PROBE" run bg "$TMP/bgrun" --billed --timeout 1 > /dev/null 2>&1)
eq "bg run: stops the session it started, not an earlier one in the same directory" "$(cat "$TMP/stoplog")" "mine"

printf '%s\n' '{"ev":"initialize","client":{"name":"stub","version":"0"},"caps":{"elicitation":{}}}' '{"ev":"elicit_sent","id":"probe-elicit-1"}' > "$TMP/sent.log"
has "elicit sent, no answer: parked" "$(row sent)" "elicit=parked"

{ init_line '{"tasks":{"requests":{"tools":{"call":{}}}}}'; call_line 2 probe_task '{"ttl":60000}'
  printf '{"jsonrpc":"2.0","id":3,"method":"tasks/cancel","params":{"taskId":"probe-task-1"}}\n'; sleep 1
  printf '{"jsonrpc":"2.0","id":4,"method":"tasks/get","params":{"taskId":"probe-task-1"}}\n'; } | run_server cancel 1000
has "cancelled task: still cancelled after its completion delay" "$(tail -n 1 "$TMP/cancel.out")" '"status":"cancelled"'

{ init_line '{"tasks":{"requests":{"tools":{"call":{}}}}}'; call_line 2 probe_task '{"ttl":60000}'
  printf '{"jsonrpc":"2.0","id":3,"method":"tasks/result","params":{"taskId":"probe-task-1"}}\n'
  printf '{"jsonrpc":"2.0","id":4,"method":"tasks/get","params":{"taskId":"missing"}}\n'; } | run_server taskops 1000
has "tasks/result: returns task=yes with related-task metadata" "$(cat "$TMP/taskops.out")" '"io.modelcontextprotocol/related-task":{"taskId":"probe-task-1"}'
has "missing task: returns Task not found error" "$(cat "$TMP/taskops.out")" 'Failed to retrieve task: Task not found'

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
