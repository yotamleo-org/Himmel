#!/usr/bin/env bash
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
LIST="$HERE/thread-list.sh"
# shellcheck source=../lib/timeout-bin.sh
. "$HERE/../lib/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""
unset T3_ACP_MCP_NODE T3_ACP_MCP_ENTRYPOINT T3CODE_HOME GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
T="$(mktemp -d "${TMPDIR:-/tmp}/t3list-test.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL $1"; }
expect_rc() { local n="$1" want="$2" rc; shift 2; "$@" >"$T/out" 2>"$T/err"; rc=$?; if [ "$rc" = "$want" ]; then ok "$n"; else bad "$n (rc=$rc)"; fi; }
expect_jq() { local got; got="$(jq -c "$2" "$T/out" 2>/dev/null)"; if [ "$got" = "$3" ]; then ok "$1"; else bad "$1 (got: $got want: $3)"; fi; }

cat > "$T/t3" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
  "thread list") cat "$STUB_LIST" ;;
  "thread show") [ -z "${STUB_SHOWLOG:-}" ] || echo "$3" >> "$STUB_SHOWLOG"
                 [ ! -f "$STUB_DIR/hang-$3" ] || exec sleep 30
                 if [ -n "${STUB_BUSY:-}" ]; then
                     : > "$STUB_BUSY/$3"; set -- "$1" "$2" "$3" "$STUB_BUSY"/*
                     echo $(($# - 3)) >> "$STUB_BUSY.peak"; sleep 0.3; rm -f "$STUB_BUSY/$3"
                 fi
                 cat "$STUB_DIR/show-$3.json" ;;
esac
STUB
chmod +x "$T/t3"

ago() { date -u -d "$1 minutes ago" +%Y-%m-%dT%H:%M:%S.123Z 2>/dev/null || date -u -v-"$1"M +%Y-%m-%dT%H:%M:%S.123Z; }
M90="$(ago 90)"; M5="$(ago 5)"
cat > "$T/list.json" <<JSON
[{"threadId":"t-run","title":"Build the thing","status":"running","settled":false,"blockedOnThreadWait":false,"providerInstanceId":"claudeAgent","model":"claude-opus-5-5","createdAt":"$M90","updatedAt":"$M5","pullRequestCount":1,"openPullRequestCount":1,"pendingBackgroundTasks":[{"id":"b1"}]},
 {"threadId":"t-wait","title":"Wait on a peer","status":"idle","settled":false,"blockedOnThreadWait":true,"providerInstanceId":"codex","createdAt":"$M90","updatedAt":"$M90"},
 {"threadId":"t-reply","title":"Needs a reply","status":"completed","settled":false,"blockedOnThreadWait":false,"createdAt":"$M90","updatedAt":"$M90"},
 {"threadId":"t-blk","title":"Broke","status":"error","settled":false,"blockedOnThreadWait":false,"createdAt":"$M90","updatedAt":"$M90"},
 {"threadId":"t-set","title":"Done","status":"completed","settled":true,"settledAt":"$M5","createdAt":"$M90","updatedAt":"$M5"}]
JSON
for id in t-run t-wait t-reply t-blk; do
    wt=null; [ "$id" = t-run ] && wt='"/wt/run"'
    echo "{\"thread\":{\"threadId\":\"$id\",\"worktreePath\":$wt},\"messages\":[]}" > "$T/show-$id.json"
done

mkproc() { local at="${TREE:-$T/proc}/$1"; mkdir -p "$at"; echo "$1 ($2) S $3 $1 $1 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 ${5:-$1} 0" > "$at/stat"; ln -s "$4" "$at/cwd"; }
mkdir -p "$T/proc/sys/kernel/random"
echo "boot-1" > "$T/proc/sys/kernel/random/boot_id"
mkproc 100 t3code 1 /srv
mkproc 200 claude 100 /wt/run
mkproc 201 "bash -c (x)" 200 /wt/run
mkproc 202 sleep 201 /wt/run
mkproc 210 claude 100 /wt/other
mkproc 300 bash 1 /wt/run
mkproc 301 cloudflared 100 /srv
mkproc 400 t3code 1 /srv 777
mkproc 410 claude 400 /wt/run
mkdir -p "$T/userdata/provider-processes"
echo '{"version":1,"instanceId":"a","owner":{"pid":100,"startTime":"boot-1:100"},"processes":[{"pid":200,"startTime":"boot-1:200","pgid":200},{"pid":210,"startTime":"boot-1:210","pgid":210}]}' > "$T/userdata/provider-processes/a.json"
echo '{"version":1,"instanceId":"dead","owner":{"pid":999,"startTime":"boot-1:1"},"processes":[{"pid":300,"startTime":"boot-1:300","pgid":300}]}' > "$T/userdata/provider-processes/dead.json"
echo '{"version":1,"instanceId":"reused","owner":{"pid":400,"startTime":"boot-1:5"},"processes":[{"pid":410,"startTime":"boot-1:410","pgid":410}]}' > "$T/userdata/provider-processes/reused.json"

export T3_SEND_BIN="$T/t3" T3_SEND_PROJECT="$T" STUB_LIST="$T/list.json" STUB_DIR="$T" T3_USERDATA="$T/userdata" T3_PROC="$T/proc"

expect_rc "a healthy list exits 0" 0 bash "$LIST"
expect_jq "every thread is listed" '[.threads[].threadId]' '["t-run","t-wait","t-reply","t-blk","t-set"]'
expect_jq "a running thread is running" '.threads[0] | [.state, .waitingOn]' '["running",null]'
expect_jq "a thread blocked on another thread waits on a thread" '.threads[1] | [.state, .waitingOn]' '["waiting","thread"]'
expect_jq "an unsettled finished thread waits on a reply" '.threads[2] | [.state, .waitingOn]' '["waiting","reply"]'
expect_jq "an errored thread is blocked" '.threads[3].state' '"blocked"'
expect_jq "a settled thread is settled" '.threads[4].state' '"settled"'
expect_jq "a row carries its title, provider, PR count and background tasks" '.threads[0] | [.title, .provider, .model, .pullRequests, .backgroundTasks]' '["Build the thing","claudeAgent","claude-opus-5-5",1,1]'
expect_jq "a row carries its creation and last-update times" '.threads[0] | [.createdAt, .updatedAt] | map(type)' '["string","string"]'
expect_jq "the provider, its shell and the shell's child are owned; the server's own cloudflared and an unrelated shell are not" '[.owned[].pid] | sort' '[200,201,202,210]'
expect_jq "a process whose cwd is a thread's worktree belongs to that thread" '[.owned[] | select(.pid == 202) | .thread]' '["t-run"]'
expect_jq "a process in no thread's worktree is owned with no thread" '[.owned[] | select(.pid == 210) | .thread]' '[null]'
expect_jq "a thread lists the pids it owns" '.threads[0].pids | sort' '[200,201,202]'
expect_jq "S3-L1 an unsettled thread carries its worktree path" '.threads[0].worktreePath' '"/wt/run"'
expect_jq "S3-L1 an unsettled thread whose show names no worktree carries null" '.threads[1] | [has("worktreePath"), .worktreePath]' '[true,null]'
expect_jq "S3-L1 a settled thread carries no worktreePath" '.threads[4] | has("worktreePath")' 'false'

jq -c '. + [{"threadId":"t-twin","title":"Same checkout","status":"idle","settled":false,"blockedOnThreadWait":false,"createdAt":.[0].createdAt,"updatedAt":.[0].updatedAt}]' "$T/list.json" > "$T/twin.json"
echo '{"thread":{"threadId":"t-twin","worktreePath":"/wt/run"},"messages":[]}' > "$T/show-t-twin.json"
STUB_LIST="$T/twin.json" expect_rc "two threads sharing one worktree still list" 0 bash "$LIST"
expect_jq "a process in a worktree two threads share belongs to neither" '[.owned[] | select(.pid == 202) | .thread]' '[null]'
expect_jq "a registry record whose owner pid was reused by another process owns nothing" '[.owned[].pid] | index(410)' 'null'

echo '[]' > "$T/empty.json"
STUB_LIST="$T/empty.json" expect_rc "an empty list exits 0" 0 bash "$LIST"
expect_jq "an empty list has no threads, and every owned pid has thread null" '[.threads, ([.owned[].thread] | unique)]' '[[],[null]]'

echo 'not json' > "$T/bad.json"
STUB_LIST="$T/bad.json" expect_rc "a list that is not JSON exits 2" 2 bash "$LIST"
T3_SEND_BIN="$T/missing" expect_rc "a missing t3 CLI exits 2" 2 bash "$LIST"
T3_USERDATA="$T/none" expect_rc "no provider registry still lists the threads" 0 bash "$LIST"
expect_jq "no provider registry owns no pids" '.owned' '[]'

jq -c '.[0] += {latestRunId: "run:thread:t-run:ordinal:3", snoozed: true}' "$T/list.json" > "$T/runs.json"
STUB_LIST="$T/runs.json" bash "$LIST" > "$T/with-procs.json" 2>/dev/null
STUB_LIST="$T/runs.json" expect_rc "L1 --no-procs on a fixture that owns a process exits 0" 0 bash "$LIST" --no-procs
expect_jq "L1 --no-procs has no owned processes and no pids" '[.owned, ([.threads[].pids] | unique)]' '[[],[[]]]'
got="$(jq -c '[.threads[] | del(.pids, .worktreePath)]' "$T/out")"; want="$(jq -c '[.threads[] | del(.pids, .worktreePath)]' "$T/with-procs.json")"
if [ "$got" = "$want" ]; then ok "L1 every other field equals the run without the flag"; else bad "L1 other fields differ under --no-procs"; fi

STUB_LIST="$T/runs.json" expect_rc "L2 a list with run ids exits 0" 0 bash "$LIST"
expect_jq "L2 latestRunId comes from the list, null when it has none" '[.threads[] | .latestRunId]' '["run:thread:t-run:ordinal:3",null,null,null,null]'
expect_jq "L2 snoozed is true only for a snoozed entry" '[.threads[] | .snoozed]' '[true,false,false,false,false]'
expect_jq "L2 existing fields keep their names and order" '.threads[0] | keys_unsorted | .[0:12]' '["threadId","title","state","waitingOn","provider","model","createdAt","updatedAt","pullRequests","backgroundTasks","pids","latestRunId"]'

T3_SEND_BIN="$T/missing" expect_rc "L3 --no-procs with a CLI that is not executable exits 3" 3 bash "$LIST" --no-procs
T3_SEND_BIN="$T/missing" expect_rc "L3 without a flag a missing CLI still exits 2" 2 bash "$LIST"
mkdir -p "$T/pathbin"; cp "$T/t3" "$T/pathbin/t3named"
PATH="$T/pathbin:$PATH" T3_SEND_BIN=t3named STUB_LIST="$T/runs.json" expect_rc "L3 --no-procs accepts a CLI named on PATH" 0 bash "$LIST" --no-procs

printf '#!/usr/bin/env bash\ntouch "%s/sentinel-called"\nexit 1\n' "$T" > "$T/sentinel"
chmod +x "$T/sentinel"
T3_SEND_BIN="$T/sentinel" T3_SEND_PROJECT=/x/himmel expect_rc "L4 --project exits 0" 0 bash "$LIST" --project
if [ "$(cat "$T/out")" = "/x/himmel" ]; then ok "L4 --project prints the project path"; else bad "L4 --project printed: $(cat "$T/out")"; fi
if [ ! -e "$T/sentinel-called" ]; then ok "L4 --project never calls the CLI"; else bad "L4 --project called the CLI"; fi
expect_rc "an unknown argument exits 2" 2 bash "$LIST" --nope
if grep -q 'usage: thread-list.sh \[--no-procs|--project|--census' "$T/err"; then ok "an unknown argument prints the usage line"; else bad "no usage line: $(cat "$T/err")"; fi

touch "$T/hang-t-hang"
echo '{"thread":{"threadId":"t-hang","worktreePath":"/wt/hang"},"messages":[]}' > "$T/show-t-hang.json"
jq -c '. + [{"threadId":"t-hang","title":"Stuck show","status":"idle","settled":false,"blockedOnThreadWait":false,"createdAt":.[0].createdAt,"updatedAt":.[0].updatedAt}]' "$T/list.json" > "$T/hang.json"
if [ -n "$_TIMEOUT_BIN" ]; then
    SECONDS=0
    STUB_LIST="$T/hang.json" T3_LIST_SHOW_TIMEOUT=1 expect_rc "H1 a hanging thread show still lists" 0 bash "$LIST"
    if [ "$SECONDS" -lt 20 ]; then ok "H1 the hang is bounded per call (${SECONDS}s)"; else bad "H1 took ${SECONDS}s"; fi
    expect_jq "H1 every thread is listed, the hanging one too" '[.threads[].threadId] | index("t-hang") != null and index("t-run") != null' 'true'
    expect_jq "H1 the other threads keep their pids" '.threads[0].pids | sort' '[200,201,202]'
else
    ok "H1 skipped: no GNU timeout on this host"
fi
rm -f "$T/hang-t-hang"

mkdir -p "$T/busy"
STUB_BUSY="$T/busy" THREAD_LIST_SHOW_JOBS=2 expect_rc "J1 capped thread shows still list" 0 bash "$LIST"
got="$(sort -n "$T/busy.peak" | tail -n 1)"
if [ "$got" = 2 ]; then ok "J1 at most THREAD_LIST_SHOW_JOBS shows run at once"; else bad "J1 peak concurrent shows: $got"; fi

mkproc 220 claude 100 /elsewhere
mkproc 221 "bash -c (x)" 220 /elsewhere
mkproc 222 claude 100 /elsewhere
mkdir -p "$T/userdata2/provider-processes"
cp "$T/userdata/provider-processes/a.json" "$T/userdata2/provider-processes/a.json"
echo '{"version":1,"instanceId":"named","owner":{"pid":100,"startTime":"boot-1:100"},"processes":[{"pid":220,"startTime":"boot-1:220","pgid":220,"threadId":"t-reply"}]}' > "$T/userdata2/provider-processes/named.json"
T3_USERDATA="$T/userdata2" expect_rc "P1 a registry record that names a thread with no worktree path lists" 0 bash "$LIST"
expect_jq "P1 the named process and its child belong to that thread" '[.owned[] | select(.pid == 220 or .pid == 221) | .thread]' '["t-reply","t-reply"]'
expect_jq "P1 the thread lists those pids" '.threads[2].pids | sort' '[220,221]'
expect_jq "P1 an unnamed process with the same cwd keeps thread null" '[.owned[] | select(.pid == 222) | .thread]' '[]'
expect_jq "P1 a worktree-matched thread keeps its own pids" '.threads[0].pids | sort' '[200,201,202]'
T3_USERDATA="$T/userdata2" STUB_LIST="$T/twin.json" expect_rc "P2 a registry-named process in a shared worktree still lists" 0 bash "$LIST"
expect_jq "P2 a process in a worktree two threads share, with no registry name, keeps thread null" '[.owned[] | select(.pid == 202) | .thread]' '[null]'

SID="5e55a0a0-1111-4222-8333-444455556666"
mkproc 230 claude 100 /elsewhere
mkproc 231 "bash -c (x)" 230 /elsewhere
mkproc 232 claude 100 /elsewhere
mkproc 233 claude 100 /elsewhere
printf 'claude\0--session-id=%s\0' "$SID" > "$T/proc/230/cmdline"
printf 'claude\0--session-id=%s\0' "aaaaaaaa-0000-4000-8000-000000000000" > "$T/proc/233/cmdline"
mkdir -p "$T/userdata3/provider-processes" "$T/userdata3/logs/provider"
cp "$T/userdata/provider-processes/a.json" "$T/userdata3/provider-processes/a.json"
echo '{"version":1,"instanceId":"sess","owner":{"pid":100,"startTime":"boot-1:100"},"processes":[{"pid":230,"startTime":"boot-1:230","pgid":230},{"pid":232,"startTime":"boot-1:232","pgid":232},{"pid":233,"startTime":"boot-1:233","pgid":233}]}' > "$T/userdata3/provider-processes/sess.json"
printf '[2026-12-07T06:24:10.744Z] NTIVE: {"providerSessionId":"provider-session:provider-instance:claudeAgent:thread:thread%%3Adelegated-task%%3Ax:d713e2e6","event":{"payload":{"type":"query.open","options":{"sessionId":"%s"}}}}\n' "$SID" > "$T/userdata3/logs/provider/events.thread-delegated-task-x-0123456789abcdef.log"
printf '[2026-12-07T06:24:10.744Z] NTIVE: {"providerSessionId":"provider-session:provider-instance:claudeAgent:thread:t-blk:0000","event":{"note":"started child %s"}}\n' "$SID" > "$T/userdata3/logs/provider/events.a-decoy.log"
jq -c '. + [{"threadId":"thread:delegated-task:x","title":"Null worktree","status":"idle","settled":false,"blockedOnThreadWait":false,"createdAt":.[0].createdAt,"updatedAt":.[0].updatedAt}]' "$T/list.json" > "$T/sess.json"
echo '{"thread":{"threadId":"thread:delegated-task:x","worktreePath":null},"messages":[]}' > "$T/show-thread:delegated-task:x.json"
T3_USERDATA="$T/userdata3" STUB_LIST="$T/sess.json" expect_rc "Q1 a null-worktree thread named only by a process session id lists" 0 bash "$LIST"
expect_jq "Q1 the process and its child belong to the thread its session id names" '[.owned[] | select(.pid == 230 or .pid == 231) | .thread]' '["thread:delegated-task:x","thread:delegated-task:x"]'
expect_jq "Q1 the thread lists those pids" '.threads[-1].pids | sort' '[230,231]'
expect_jq "Q1 a process with no session id, or one no log names, keeps thread null" '[.owned[] | select(.pid == 232 or .pid == 233) | .thread]' '[null,null]'
expect_jq "Q1 a worktree-matched process keeps its own thread" '[.owned[] | select(.pid == 202) | .thread]' '["t-run"]'

cuse() { printf '%s\0' "${@:2}" > "$T/proc/$1/cmdline"; }
UA="0000000a-1111-4222-8333-444455556666"; UB="0000000b-1111-4222-8333-444455556666"
UC="0000000c-1111-4222-8333-444455556666"; UD="0000000d-1111-4222-8333-444455556666"
for p in 240 241 242 243 244 245; do mkproc "$p" claude 100 /elsewhere; done
mkproc 246 claude 100 /wt/run
mkproc 247 "bash -c (x)" 240 /elsewhere
cuse 240 claude "--resume=$UA"
cuse 241 claude --resume "$UB"
cuse 242 claude --session-id "$UC"
cuse 243 claude "--session-id=$UD"
mkdir -p "$T/userdata4/logs/provider"
printf 'x: provider-session:i:claudeAgent:thread:t-reply:0 {"sessionId":"%s"}\n' "$UD" > "$T/userdata4/logs/provider/events.two.log"
cuse 244 claude --resume --verbose
cuse 245 claude "--resume=$UB" --fork-session "--session-id=$UC"
cuse 246 claude "--resume=$UA"
mkproc 248 claude 100 /elsewhere
mkproc 249 claude 100 /elsewhere
cuse 248 claude -p "$(printf 'read the log\n--resume=%s\nthen stop' "$UB")"
cuse 249 claude -p "$(printf 'one\ntwo')" "--resume=$UB"
for p in 250 252 253 254 255; do mkproc "$p" agy 100 /elsewhere; done
mkproc 251 node 250 /elsewhere
mkproc 260 agy 1 /elsewhere
mkproc 261 agy 400 /elsewhere
printf 'x conversation %s ready\ny %s\n' "$UA" "$UA" > "$T/agy-one.log"
printf 'no conversation here\n' > "$T/agy-none.log"
printf 'a %s\nb %s\n' "$UA" "$UB" > "$T/agy-two.log"
printf 'a %s\n' "$UC" > "$T/agy-sep.log"
cuse 250 agy "--log-file=$T/agy-one.log"
cuse 252 agy "--log-file=$T/agy-none.log"
cuse 253 agy "--log-file=$T/agy-two.log"
cuse 254 agy --log-file "$T/agy-sep.log"
UE="0000000e-1111-4222-8333-444455556666"
printf 'a %s\nb %s\n' "$UA" "$UE" > "$T/agy-unlisted.log"
cuse 255 agy "--log-file=$T/agy-unlisted.log"
cuse 260 agy "--log-file=$T/agy-one.log"
cuse 261 agy "--log-file=$T/agy-one.log"
mkdir -p "$T/userdata4/provider-processes"
recs=""
for p in 240 241 242 243 244 245 246 248 249; do recs="$recs${recs:+,}{\"pid\":$p,\"startTime\":\"boot-1:$p\",\"pgid\":$p}"; done
echo "{\"version\":1,\"instanceId\":\"r\",\"owner\":{\"pid\":100,\"startTime\":\"boot-1:100\"},\"processes\":[$recs]}" > "$T/userdata4/provider-processes/r.json"
cp "$T/userdata/provider-processes/reused.json" "$T/userdata4/provider-processes/reused.json"
python3 -I -c 'import json, sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, payload_json TEXT)")
c.execute("CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT, thread_id TEXT, payload_json TEXT)")
for t in ("t-run", "t-wait", "t-reply", "t-blk"):
    c.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?, ?)", (t, json.dumps({"worktreePath": "/wt/run" if t == "t-run" else None})))
ua, ub, uc, ud, ue = sys.argv[2:7]
for n, (t, u) in enumerate((("t-wait", ua), ("t-reply", ub), ("t-blk", uc), ("t-reply", ud), ("t-blk", ud), ("t-gone", ue))):
    c.execute("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?, ?, ?)", (str(n), t, json.dumps({"nativeThreadRef": {"nativeId": u}})))
c.commit()' "$T/userdata4/statev2.sqlite" "$UA" "$UB" "$UC" "$UD" "$UE"
owner_of() { expect_jq "$1" "[.owned[] | select(.pid == $2) | .thread]" "$3"; }
T3_USERDATA="$T/userdata4" expect_rc "R1 resumed and Antigravity processes list" 0 bash "$LIST"
owner_of "R1 --resume=<id> names the thread through the database, with no provider log" 240 '["t-wait"]'
owner_of "R1 the resumed process's child follows it" 247 '["t-wait"]'
owner_of "R2 the separate --resume <id> form" 241 '["t-reply"]'
owner_of "R2 the separate --session-id <id> form" 242 '["t-blk"]'
owner_of "R3 one id on two threads gives null, whatever a provider log says" 243 '[null]'
expect_jq "R3 --resume followed by a flag names nothing, and a fork's --session-id wins over --resume" '[.owned[] | select(.pid == 244 or .pid == 245) | .thread]' '[null,"t-blk"]'
expect_jq "R3 one resumed id names its thread, and a worktree match keeps priority over it" '[.owned[] | select(.pid == 240 or .pid == 246) | .thread]' '["t-wait","t-run"]'
owner_of "R4 an Antigravity process is attributed by its log" 250 '["t-wait"]'
owner_of "R4 the Antigravity process's child follows it" 251 '["t-wait"]'
owner_of "R4 the separate --log-file <path> form" 254 '["t-blk"]'
owner_of "R5 a log naming no thread gives null" 252 '[null]'
owner_of "R5 a log naming two threads gives null" 253 '[null]'
owner_of "R5 a log also naming a thread that is not listed gives null" 255 '[null]'
expect_jq "R6 an agy process not under a live T3 server is not owned" '[.owned[].pid | select(. == 250 or . == 260 or . == 261)]' '[250]'
expect_jq "R7 the thread lists the resumed and Antigravity pids" '.threads[1].pids | sort' '[240,247,250,251]'
owner_of "M1 a --resume line inside a prompt of several lines is not an argument" 248 '[null]'
owner_of "M1 the real flag after such a prompt names its thread" 249 '["t-reply"]'

mkdir -p "$T/nosqlite"
printf '#!/usr/bin/env bash\nexit 127\n' > "$T/nosqlite/sqlite3"; chmod +x "$T/nosqlite/sqlite3"
rm -f "$T/showlog"
PATH="$T/nosqlite:$PATH" STUB_SHOWLOG="$T/showlog" T3_USERDATA="$T/userdata4" expect_rc "Y1 with a sqlite3 command that fails it lists" 0 bash "$LIST"
owner_of "Y1 the database still names a resumed session's thread" 240 '["t-wait"]'
expect_jq "Y1 the database still gives the worktree path" '.threads[0].worktreePath' '"/wt/run"'
if [ ! -s "$T/showlog" ]; then ok "Y1 no thread show runs for a thread the database holds"; else bad "Y1 thread show calls: $(tr '\n' ' ' < "$T/showlog")"; fi

if command -v sqlite3 >/dev/null 2>&1; then
    mkdir -p "$T/nopython"
    printf '#!/usr/bin/env bash\nexit 127\n' > "$T/nopython/python3"; chmod +x "$T/nopython/python3"
    PATH="$T/nopython:$PATH" STUB_SHOWLOG="$T/shows-y2" T3_USERDATA="$T/userdata4" expect_rc "Y2 sqlite3 alone can match processes" 0 bash "$LIST"
    owner_of "Y2 sqlite3 identifies a resumed session without a provider log" 240 '["t-wait"]'
    owner_of "Y2 sqlite3 identifies an Antigravity conversation" 250 '["t-wait"]'
    owner_of "Y2 a worktree match still takes priority" 246 '["t-run"]'
    if [ ! -s "$T/shows-y2" ]; then ok "Y2 sqlite3 supplies all worktrees"; else bad "Y2 unexpected thread show calls"; fi

    printf '#!/usr/bin/env bash\nexit 1\n' > "$T/nopython/python3"
    PATH="$T/nopython:$PATH" STUB_SHOWLOG="$T/shows-y3" T3_USERDATA="$T/userdata4" expect_rc "Y3 Python cannot import sqlite3" 0 bash "$LIST"
    owner_of "Y3 sqlite3 identifies an Antigravity conversation" 250 '["t-wait"]'
    if [ ! -s "$T/shows-y3" ]; then ok "Y3 sqlite3 supplies all worktrees"; else bad "Y3 unexpected thread show calls"; fi

    { mv "$T/userdata4/statev2.sqlite" "$T/userdata4/target.sqlite" && ln -s target.sqlite "$T/userdata4/statev2.sqlite"; } || bad "Y4 could not put a link in the database's place"
    STUB_SHOWLOG="$T/shows-y4" T3_USERDATA="$T/userdata4" expect_rc "Y4 the process database is a symlink" 0 bash "$LIST"
    owner_of "Y4 sqlite3 identifies an Antigravity conversation through the link" 250 '["t-wait"]'
    if [ ! -s "$T/shows-y4" ]; then ok "Y4 sqlite3 supplies all worktrees"; else bad "Y4 unexpected thread show calls"; fi
fi

rm "$T/userdata4/statev2.sqlite"
printf 'x: provider-session:i:claudeAgent:thread:t-reply:0 {"sessionId":"%s"}\n' "$UA" > "$T/userdata4/logs/provider/events.t-reply.log"
T3_USERDATA="$T/userdata4" expect_rc "R8 with no database a resumed session lists" 0 bash "$LIST"
owner_of "R8 with no database the provider log names a --resume id" 240 '["t-reply"]'
mkproc 270 sometool 240 /elsewhere
mkproc 271 sleep 270 /elsewhere
mkproc 272 sometool 240 /elsewhere
mkproc 273 claude 240 /elsewhere
cuse 270 sometool --resume build-7
cuse 272 sometool --resume "z${UB#?}"
cuse 273 claude --resume "A${UB#?}"
T3_USERDATA="$T/userdata4" expect_rc "R9 a tool with its own --resume value lists" 0 bash "$LIST"
expect_jq "R9 a --resume value that names no thread and is no UUID does not hide the session above it" '[.owned[] | select(.pid == 270 or .pid == 271) | .thread]' '["t-reply","t-reply"]'
owner_of "R9 a UUID-shaped value with a non-hex digit leaves the parent session visible" 272 '["t-reply"]'
owner_of "R9 an unmatched mixed-case UUID stops the search at the child" 273 '[null]'

tok="ghp_$(printf 'q%.0s' $(seq 1 36))"
jq -c --arg t "Fix $tok now" '.[0].title = $t' "$T/list.json" > "$T/secret.json"
STUB_LIST="$T/secret.json" expect_rc "S1 a thread title holding a token lists" 0 bash "$LIST"
if jq -e . "$T/out" >/dev/null 2>&1; then ok "S1 the output is still valid JSON"; else bad "S1 output is not valid JSON"; fi
expect_jq "S1 the token is replaced inside the title" '.threads[0].title' '"Fix [REDACTED] now"'
if grep -q "$tok" "$T/out"; then bad "S1 token still in the output"; else ok "S1 the token is gone from the output"; fi
printf 'boom %s\n' "$tok" > "$T/boom.txt"
printf '#!/usr/bin/env bash\ncat "%s"\nexit 1\n' "$T/boom.txt" > "$T/boomt3"; chmod +x "$T/boomt3"
T3_SEND_BIN="$T/boomt3" expect_rc "S2 a failing list exits 2" 2 bash "$LIST"
if grep -q "$tok" "$T/err"; then bad "S2 token leaked on stderr"; else ok "S2 the token is not on stderr"; fi

cat > "$T/fakenode" <<'STUB'
#!/usr/bin/env bash
echo "ERN=${ELECTRON_RUN_AS_NODE:-} entry=$1 args=${*:2}" >> "$NODE_LOG"
shift
exec "$T3_REAL_STUB" "$@"
STUB
chmod +x "$T/fakenode"
: > "$T/entry.js"
mkdir -p "$T/home/.t3/bin"
cat > "$T/home/.t3/bin/t3" <<'STUB'
#!/usr/bin/env bash
echo "$0 $*" >> "$NODE_LOG"
cat "$STUB_LIST"
STUB
chmod +x "$T/home/.t3/bin/t3"
export NODE_LOG="$T/nodelog" T3_REAL_STUB="$T/t3"
: > "$NODE_LOG"
env -u T3_SEND_BIN HOME="$T/home" T3_ACP_MCP_NODE="$T/fakenode" T3_ACP_MCP_ENTRYPOINT="$T/entry.js" bash "$LIST" --no-procs >"$T/out" 2>"$T/err"
expect_jq "N1 an unset T3_SEND_BIN lists through the T3 node runtime" '.threads | length' '5'
if grep -q "^ERN=1 entry=$T/entry.js args=thread list --json" "$NODE_LOG"; then ok "N1 the node runtime ran with ELECTRON_RUN_AS_NODE=1"; else bad "N1 node runtime not invoked as expected: $(cat "$NODE_LOG")"; fi
: > "$NODE_LOG"
expect_rc "N2 an explicit T3_SEND_BIN lists" 0 env T3_ACP_MCP_NODE="$T/fakenode" T3_ACP_MCP_ENTRYPOINT="$T/entry.js" bash "$LIST" --no-procs
if [ ! -s "$NODE_LOG" ]; then ok "N2 an explicit T3_SEND_BIN wins over the node runtime"; else bad "N2 node runtime ran despite T3_SEND_BIN"; fi
: > "$NODE_LOG"
env -u T3_SEND_BIN HOME="$T/home" T3_ACP_MCP_NODE="$T/missing-node" T3_ACP_MCP_ENTRYPOINT="$T/entry.js" bash "$LIST" --no-procs >"$T/out" 2>"$T/err"
if grep -q "^$T/home/.t3/bin/t3 thread list" "$NODE_LOG"; then ok "N3 an unusable node runtime falls back to ~/.t3/bin/t3"; else bad "N3 no fallback: $(cat "$NODE_LOG")"; fi

cat > "$T/census-t3" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$CENSUS_ARGS"
case "$CENSUS_HOST" in
  old) case "$*" in *--unsettled*) echo "Unrecognized flag: --unsettled in command t3 thread list"; exit 1 ;; esac ;;
  no-also) case "$*" in *--also*) echo "Unrecognized flag: --also in command t3 thread list"; exit 1 ;; esac ;;
esac
cat "$STUB_LIST"
STUB
chmod +x "$T/census-t3"
jq -c '. + [{"threadId":"t-kid","title":"helper","status":"queued","settled":false,"parentThreadId":"t-run","relationshipToParent":"subagent","latestRunId":"r","pendingBackgroundTasks":[{"taskId":"k","kind":"subagent","childThreadId":"t-kid2"}]}]' "$T/list.json" > "$T/census.json"
export CENSUS_ARGS="$T/census.args"
: > "$CENSUS_ARGS"
CENSUS_HOST=new STUB_LIST="$T/census.json" T3_SEND_BIN="$T/census-t3" expect_rc "C1 census lists" 0 bash "$LIST" --census --also a,b
if grep -q -- "--unsettled --include-subagents --also a,b" "$CENSUS_ARGS"; then ok "C1 census passes its flags"; else bad "C1 flags: $(cat "$CENSUS_ARGS")"; fi
expect_jq "C1 census keeps the child fields" '.threads[-1] | [.parentThreadId, .relationshipToParent, .pendingBackgroundTasks[0].childThreadId]' '["t-run","subagent","t-kid2"]'
expect_jq "C1 census keeps the status T3 gave" '.threads[-1].status' '"queued"'
expect_jq "C1 census calls a queued thread running" '.threads[-1].state' '"running"'
STUB_LIST="$T/census.json" expect_rc "C2 a default list still lists" 0 bash "$LIST" --no-procs
expect_jq "C2 a default list carries no census fields" '.threads[-1] | [has("relationshipToParent"), has("pendingBackgroundTasks"), .state]' '[false,false,"waiting"]'
CENSUS_HOST=no-also T3_SEND_BIN="$T/census-t3" expect_rc "C3 a host without --also is refused, never asked without the bound ids" 4 bash "$LIST" --census --also a
CENSUS_HOST=old T3_SEND_BIN="$T/census-t3" expect_rc "C4 a host without the census flags is refused" 4 bash "$LIST" --census --also a
CENSUS_HOST=new T3_SEND_BIN="$T/census-t3" expect_rc "C5 --also without --census is a usage error" 2 bash "$LIST" --also a

TMPDIR="$T/no-such-dir" expect_rc "Z1 --no-procs needs no scratch folder" 0 bash "$LIST" --no-procs
TMPDIR="$T/no-such-dir" CENSUS_HOST=new STUB_LIST="$T/census.json" T3_SEND_BIN="$T/census-t3" expect_rc "Z1 --census needs no scratch folder" 0 bash "$LIST" --census
TMPDIR="$T/no-such-dir" expect_rc "Z1 the full list needs one" 2 bash "$LIST"
if grep -q 'mktemp failed' "$T/err"; then ok "Z1 the full list says why"; else bad "Z1 stderr: $(cat "$T/err")"; fi

mkdir -p "$T/proj" "$T/db"
cat > "$T/fixture.py" <<'PY'
import json, sqlite3, sys
root = sys.argv[2]
c = sqlite3.connect(sys.argv[1])
c.executescript("""
CREATE TABLE projection_projects (project_id TEXT, workspace_root TEXT, deleted_at TEXT);
CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, project_id TEXT, title TEXT, created_at TEXT, updated_at TEXT, archived_at TEXT, deleted_at TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_runs (run_id TEXT, thread_id TEXT, ordinal INTEGER, status TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT, thread_id TEXT, provider_session_id TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_provider_sessions (provider_session_id TEXT, status TEXT);
CREATE TABLE orchestration_v2_projection_turn_items (turn_item_id TEXT, thread_id TEXT, run_id TEXT, type TEXT, status TEXT, payload_json TEXT);
""")
c.execute("INSERT INTO projection_projects VALUES ('p', ?, NULL)", (root,))
when = "2026-12-12T00:00:00.000Z"
for t in json.load(sys.stdin):
    tid = t["id"]
    payload = {"settledOverride": "settled" if t.get("settled") else None,
               "settledAt": t.get("settledAt"),
               "modelSelection": {"instanceId": "i", "model": "m"},
               "pullRequests": t.get("prs", []), "activeProviderThreadId": "pt-" + tid if t.get("providerOn") else None, "worktreePath": t.get("wt"),
               "lineage": {"parentThreadId": t.get("sub"), "relationshipToParent": "subagent" if t.get("sub") else None}}
    c.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?,?,?,?,?)",
              (tid, t.get("project", "p"), t["title"], when, when, when if t.get("archived") else None,
               when if t.get("deleted") else None, json.dumps(payload)))
    for n, status in enumerate(t.get("runs", [])):
        c.execute("INSERT INTO orchestration_v2_projection_runs VALUES (?,?,?,?,?)",
                  ("run-%s-%d" % (tid, n), tid, n, status, json.dumps({"startedAt": when, "providerInstanceId": t.get("ranOn")})))
    for n, item in enumerate(t.get("items", [])):
        c.execute("INSERT INTO orchestration_v2_projection_turn_items VALUES (?,?,?,?,?,?)",
                  ("item-%s-%d" % (tid, n), tid, "run-%s-%d" % (tid, item.get("run", 0)), item["type"], item["status"], json.dumps(item)))
    if t.get("providerTasks") or t.get("providerOn"):
        sid = "ps-" + tid
        c.execute("INSERT INTO orchestration_v2_projection_provider_sessions VALUES (?,?)", (sid, t.get("providerSession", "running")))
        c.execute("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?,?,?,?)",
                  ("pt-" + tid, tid, sid, json.dumps({"pendingBackgroundTasks": t.get("providerTasks", []), "providerInstanceId": t.get("providerOn")})))
c.commit()
PY
python3 -I "$T/fixture.py" "$T/db/statev2.sqlite" "$T/proj" <<'JSON'
[
  {"id": "run", "title": "Running", "runs": ["completed", "running"], "wt": "/wt/run", "prs": [{"repository": "o/r", "number": 7, "snapshot": {"state": "open"}}, {"repository": "o/r", "number": 8, "snapshot": {"state": "merged"}}, {"repository": "o/r", "number": 9, "source": "stack-dismissed"}]},
  {"id": "par", "title": "Parent", "runs": ["completed"], "items": [{"type": "subagent", "status": "running", "childThreadId": "kid", "origin": "app_owned", "subagentId": "s1"}]},
  {"id": "kid", "title": "helper", "sub": "par", "runs": ["queued"]},
  {"id": "waits", "title": "Blocked on a peer", "runs": ["running"], "items": [{"type": "dynamic_tool", "status": "running", "toolName": "mcp__t3-code__t3_thread_wait"}]},
  {"id": "bg", "title": "Native background", "runs": ["completed"], "providerTasks": [{"taskId": "b", "kind": "command"}]},
  {"id": "bg-dead", "title": "Dead provider session", "runs": ["completed"], "providerTasks": [{"taskId": "stale", "kind": "command"}], "providerSession": "stopped"},
  {"id": "boom", "title": "Failed", "runs": ["failed"]},
  {"id": "new", "title": "Never ran"},
  {"id": "set", "title": "Settled", "settled": true, "runs": ["completed"]},
  {"id": "set-at", "title": "Settled by settledAt", "settledAt": "2026-12-12T00:00:00.000Z", "runs": ["completed"]},
  {"id": "set-also", "title": "Settled and bound", "settled": true, "runs": ["completed"]},
  {"id": "arch", "title": "Archived", "archived": true},
  {"id": "gone", "title": "Deleted", "deleted": true},
  {"id": "far", "title": "Other project", "project": "other"}
]
JSON
db_census() { CENSUS_HOST=old T3_SEND_BIN="$T/census-t3" T3_SEND_PROJECT="${CP:-$T/proj}" T3_USERDATA="${CU:-$T/db}" bash "$LIST" --census "$@"; }
before="$(cksum < "$T/db/statev2.sqlite")"
expect_rc "D1 an older host is answered from the database" 0 db_census --also set-also
expect_jq "D1 unsettled threads and subagents, plus the --also ones (settledAt excluded)" '[.threads[].threadId] | sort' '["bg","bg-dead","boom","kid","new","par","run","set-also","waits"]'
expect_jq "D1 states" '[.threads[] | {(.threadId): .state}] | add | [.run, .kid, .waits, .boom, .new, ."set-also", .par, .bg, ."bg-dead"]' '["running","running","waiting","blocked","waiting","settled","waiting","waiting","waiting"]'
expect_jq "D1 a thread wait waits on a thread" '.threads[] | select(.threadId == "waits") | .waitingOn' '"thread"'
expect_jq "D1 a parent lists its delegate child" '.threads[] | select(.threadId == "par") | [.backgroundTasks, .pendingBackgroundTasks[0].childThreadId]' '[1,"kid"]'
expect_jq "D1 a live provider background task is counted" '.threads[] | select(.threadId == "bg") | .backgroundTasks' '1'
expect_jq "D1 a dead provider session background task is ignored" '.threads[] | select(.threadId == "bg-dead") | .backgroundTasks' '0'
expect_jq "D1 subagent lineage" '.threads[] | select(.threadId == "kid") | [.parentThreadId, .relationshipToParent]' '["par","subagent"]'
expect_jq "D1 only open pull requests count" '.threads[] | select(.threadId == "run") | [.pullRequests, .latestRunId]' '[1,"run-run-1"]'
expect_jq "D1 a census row carries the record's worktree path and pull request links" '.threads[] | select(.threadId == "run") | [.worktreePath, [.linkedPullRequests[].number]]' '["/wt/run",[7,8]]'
expect_jq "D1 a thread with no run has no run id" '.threads[] | select(.threadId == "new") | .latestRunId' 'null'
if [ "$(cksum < "$T/db/statev2.sqlite")" = "$before" ]; then ok "D1 the database is unchanged"; else bad "D1 the database changed"; fi
CENSUS_HOST=new STUB_LIST="$T/census.json" T3_SEND_BIN="$T/census-t3" T3_USERDATA="$T/db" expect_rc "D2 a host with the flags lists natively" 0 bash "$LIST" --census
expect_jq "D2 the native list wins over the database" '.threads[0].threadId' '"t-run"'
CP="$T/nowhere" expect_rc "D3 a path in no project is refused" 4 db_census
mkdir -p "$T/dbsym"; ln -s "$T/db/statev2.sqlite" "$T/dbsym/statev2.sqlite"
CU="$T/dbsym" expect_rc "D4 a symlinked database is refused" 4 db_census
CU="$T/nodb" expect_rc "D5 a missing database is refused" 4 db_census
if [ ! -e "$T/nodb/statev2.sqlite" ]; then ok "D5 a missing database is not created"; else bad "D5 database was created"; fi
expect_rc "O1 --open answers from the database" 0 bash "$LIST" --open "$T/db"
expect_jq "O1 --open names the unsettled threads of every project by instance" '[.instances.i[] | capture("[(](?<id>[^()]*)[)]$").id] | sort' '["bg","bg-dead","boom","far","kid","new","par","run","waits"]'
expect_rc "O2 --open with no database answers" 0 bash "$LIST" --open "$T/nodb"
expect_jq "O2 --open with no database names no thread" '.instances' '{}'
CU="$T/dbsym" expect_rc "O3 --open refuses a symlinked database" 4 bash "$LIST" --open "$T/dbsym"
mkdir -p "$T/dbsw"
python3 -I "$T/fixture.py" "$T/dbsw/statev2.sqlite" "$T/proj" <<'JSON'
[
  {"id": "sw", "title": "Switched while it runs", "runs": ["completed", "running"], "ranOn": "a"},
  {"id": "sw-done", "title": "Switched after the run", "runs": ["completed"], "ranOn": "b", "providerOn": "b", "providerSession": "ready"},
  {"id": "sw-set", "title": "Settled while it runs", "settled": true, "runs": ["running"], "ranOn": "c"}
]
JSON
expect_rc "O4 --open answers for switched threads" 0 bash "$LIST" --open "$T/dbsw"
expect_jq "O4 --open names a working thread under the instance its run started on, and no ended run" '.instances | map_values([.[] | capture("[(](?<id>[^()]*)[)]$").id] | sort) | to_entries | sort_by(.key) | from_entries' '{"a":["sw"],"c":["sw-set"],"i":["sw","sw-done","sw-set"]}'
cat > "$T/record.py" <<'PY'
import json, sqlite3, sys
c = sqlite3.connect(sys.argv[1])
rows = (("r-ran", {"launchedFrom": {"threadId": "boss"}}, [("completed", "x")], None),
        ("r-queued", {}, [("queued", None)], None),
        ("r-never", {}, [], None),
        ("r-failed", {}, [("completed", "x"), ("failed", "x"), ("queued", None)], None),
        ("r-kid", {}, [("running", "x")], "par"),
        ("r-later-state", {}, [("made-up", "x")], None),
        ("r-cancelled", {}, [("cancelled", "x")], None),
        ("r-rolled-back", {}, [("rolled_back", "x")], None),
        ("r-interrupted", {}, [("interrupted", "x")], None),
        ("r-stopped-later", {}, [("completed", "x"), ("cancelled", "x")], None),
        ("r-later-settle", {"settledOverride": "made-up"}, [("completed", "x")], None),
        ("r-auto", {"settledAt": "x"}, [("completed", "x")], None))
for tid, extra, runs, parent in rows:
    payload = {"settledOverride": None, "lineage": {"parentThreadId": parent, "relationshipToParent": "subagent" if parent else None}, **extra}
    c.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?,?,?,?,?)", (tid, "p", tid, "x", "x", None, None, json.dumps(payload)))
    for n, (status, started) in enumerate(runs):
        c.execute("INSERT INTO orchestration_v2_projection_runs VALUES (?,?,?,?,?)", ("%s-%d" % (tid, n), tid, n, status, json.dumps({"startedAt": started})))
c.commit()
PY
python3 -I "$T/record.py" "$T/db/statev2.sqlite"
one() { T3_SEND_BIN="$T/sentinel" T3_USERDATA="$T/db" bash "$LIST" --record "$1"; }
rm -f "$T/sentinel-called"
all=1
for want in 'r-cancelled|false' 'r-rolled-back|false' 'r-interrupted|false' 'r-stopped-later|true'; do
    got="$(one "${want%%|*}" 2>"$T/err" | jq -c '.threads[0].turnRan')"
    [ "$got" = "${want#*|}" ] || { all=0; echo "     ${want%%|*}: $got $(cat "$T/err")"; }
done
if [ "$all" = 1 ]; then ok "14134 a turn that was stopped or rolled back did not run"; else bad "14134 a turn that was stopped or rolled back did not run"; fi
all=1
for want in 'r-ran|["boss",null,false,false,true,false,"waiting"]' 'r-queued|[null,null,false,false,false,true,"waiting"]' \
    'r-never|[null,null,false,false,false,false,"waiting"]' 'r-failed|[null,null,false,false,true,true,"blocked"]' \
    'r-kid|[null,"par",true,false,true,false,"running"]' 'r-later-state|[null,null,false,false,false,false,"unknown"]' \
    'r-later-settle|[null,null,false,null,true,false,"waiting"]'; do
    got="$(one "${want%%|*}" 2>"$T/err" | jq -c '.threads[0] | [.launchedFrom, .parentThreadId, .delegated, .settled, .turnRan, .queued, .state]')"
    [ "$got" = "${want#*|}" ] || { all=0; echo "     ${want%%|*}: $got $(cat "$T/err")"; }
done
[ "$(one r-none | jq -c .threads)" = '[]' ] || all=0
[ "$(one r-auto | jq -c '.threads[0] | [.closed, .settled]')" = '[true,false]' ] || all=0
[ "$(one r-ran | jq -c '.threads[0].closed')" = 'false' ] || all=0
[ ! -e "$T/sentinel-called" ] || all=0
if [ "$all" = 1 ]; then ok "12592 launched by, parent and latest turn are shown"; else bad "12592 launched by, parent and latest turn are shown"; fi
CENSUS_HOST=old T3_SEND_BIN="$T/sentinel" T3_USERDATA="$T/nodb" expect_rc "12592 a record from a missing database is refused" 4 bash "$LIST" --record r-ran

python3 -I -c 'import sqlite3, sys; c = sqlite3.connect(sys.argv[1]); c.execute("DROP TABLE orchestration_v2_projection_runs"); c.commit()' "$T/db/statev2.sqlite"
expect_rc "D6 an incompatible schema is refused" 4 db_census

python3 -I -c 'import sqlite3, sys, json
c = sqlite3.connect(sys.argv[1]); c.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, payload_json TEXT)")
for tid, wt in (("t-run", "/wt/run"), ("t-wait", None), ("t-reply", "/wt/reply")):
    c.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?, ?)", (tid, json.dumps({"worktreePath": wt})))
c.commit()' "$T/userdata/statev2.sqlite"
rm -f "$T/showlog"
STUB_SHOWLOG="$T/showlog" expect_rc "W1 a state database answers the worktree paths" 0 bash "$LIST"
expect_jq "W1 the database path reaches the thread" '[.threads[0].worktreePath, .threads[2].worktreePath]' '["/wt/run","/wt/reply"]'
expect_jq "W1 a database null stays null" '.threads[1].worktreePath' 'null'
got="$(sort "$T/showlog" 2>/dev/null | tr '\n' ' ')"
if [ "$got" = "t-blk " ]; then ok "W1 thread show runs only for the thread the database lacks"; else bad "W1 thread show calls: $got"; fi
rm -f "$T/userdata/statev2.sqlite"

BUILD=0.1.19-nightly.20261227.6898
REC="$HERE/test-thread-list.recorded-0.1.18-nightly.20261223.6701.json"
cat > "$T/listdb.py" <<'PY'
import json, sqlite3, sys
db, root = sys.argv[1:3]
bulk = int(sys.argv[3]) if len(sys.argv) > 3 else 0
c = sqlite3.connect(db)
c.executescript("""
CREATE TABLE projection_projects (project_id TEXT, workspace_root TEXT, deleted_at TEXT);
CREATE TABLE orchestration_events (sequence INTEGER PRIMARY KEY, application_event_version INTEGER);
INSERT INTO orchestration_events VALUES (1, 1), (2, 2);
CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, project_id TEXT, title TEXT, updated_at TEXT, archived_at TEXT, deleted_at TEXT, provider_instance_id TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_runs (run_id TEXT PRIMARY KEY, thread_id TEXT, ordinal INTEGER, status TEXT, requested_at TEXT, completed_at TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT, thread_id TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_turn_items (turn_item_id TEXT, thread_id TEXT, run_id TEXT, node_id TEXT, type TEXT, status TEXT, ordinal INTEGER, updated_at TEXT, payload_json TEXT);
CREATE INDEX items_thread ON orchestration_v2_projection_turn_items (thread_id, type, status);
CREATE INDEX runs_thread ON orchestration_v2_projection_runs (thread_id);
CREATE TABLE orchestration_v2_projection_messages (message_id TEXT PRIMARY KEY, thread_id TEXT, role TEXT, updated_at TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_runtime_requests (runtime_request_id TEXT, thread_id TEXT, status TEXT, kind TEXT, created_at TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_subagents (subagent_id TEXT, thread_id TEXT, run_id TEXT, origin TEXT, status TEXT, completion_delivery_state TEXT);
CREATE TABLE orchestration_v2_projection_provider_sessions (provider_session_id TEXT, provider_instance_id TEXT, updated_at TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_provider_session_bindings (provider_session_id TEXT, thread_id TEXT);
""")
c.execute("INSERT INTO projection_projects VALUES ('p', ?, NULL)", (root,))
T0 = "2026-12-01T00:00:00.000Z"


def at(minute):
    return "2026-12-12T%02d:%02d:00.000Z" % (minute // 60, minute % 60)


def thread(tid, minute, title=None, runs=(), items=(), tasks=(), payload=None, kept=False, **col):
    title = title or tid
    body = {"title": title, "createdAt": T0, "updatedAt": at(minute), "settledOverride": None, "pullRequests": [],
            "modelSelection": {"instanceId": "i", "model": "m"}, "activeProviderThreadId": None,
            "snoozedUntil": None, "snoozedAt": None,
            "lineage": {"parentThreadId": None, "relationshipToParent": None}, "worktreePath": None}
    body.update(payload or {})
    body = {k: v for k, v in body.items() if v != "absent"}
    c.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?,?,?,?,?)",
              (tid, col.get("project", "p"), title, at(minute), col.get("archived"), col.get("deleted"), "i",
               json.dumps(body)))
    for n, run in enumerate(runs):
        run = {"status": run} if isinstance(run, str) else run
        c.execute("INSERT INTO orchestration_v2_projection_runs VALUES (?,?,?,?,?,?,?)",
                  ("%s/%d" % (tid, n), tid, n, run["status"], at(n), run.get("completed"),
                   json.dumps(dict({"startedAt": at(n), "rootNodeId": "root", "userMessageId": None}, **run.get("payload", {})))))
    for n, item in enumerate(items):
        c.execute("INSERT INTO orchestration_v2_projection_turn_items VALUES (?,?,?,?,?,?,?,?,?)",
                  ("%s-item-%d" % (tid, n), tid, "%s/%d" % (tid, item.get("run", 0)), item.get("node", "n"),
                   item["type"], item["status"], n, at(n), json.dumps(item)))
    if tasks:
        c.execute("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?,?,?)",
                  ("pt-" + tid, tid, json.dumps({"pendingBackgroundTasks": list(tasks),
                                                 "rollbackKeptBackgroundWork": kept})))


def done(minute=1):
    return {"status": "completed", "completed": at(minute)}


FUTURE = "2999-01-01T00:00:00.000Z"
if bulk:
    for n in range(bulk):
        thread("thread:bulk:%05d" % n, n, runs=[done(), done(2)],
               payload={"worktreePath": "/wt/bulk%d" % n})
else:
    thread("t-title", 900, title='tab\there "quoted"\nsecond line', runs=[done()])
    thread("t-arch", 890, archived=T0)
    thread("t-step", 855,
           payload={"lineage": {"parentThreadId": "t-title", "relationshipToParent": None, "workflowStep": True}})
    thread("t-gone", 880, deleted=T0)
    thread("t-far", 870, project="other")
    thread("t-sub", 860, payload={"lineage": {"parentThreadId": "t-title", "relationshipToParent": "subagent"}})
    thread("t-side", 850, payload={"lineage": {"parentThreadId": "t-title", "relationshipToParent": "fork", "sideChat": True}})
    thread("t-fork", 840, payload={"lineage": {"parentThreadId": "t-title", "relationshipToParent": "fork"}})
    thread("t-deleg", 830, payload={"delegatedFrom": {"environmentId": "e", "threadId": "x"}})
    thread("t-set", 820, payload={"settledOverride": "settled"})
    thread("t-snooze", 810, payload={"snoozedUntil": FUTURE, "snoozedAt": at(5)})
    thread("t-card", 805, payload={"snoozedUntil": FUTURE, "snoozedAt": at(0)},
           items=[{"type": "link_request", "status": "waiting", "nodeId": "n", "startedAt": at(2), "updatedAt": at(2)}])
    thread("t-moved", 803, payload={"snoozedUntil": FUTURE, "snoozedAt": at(0)},
           items=[{"type": "link_request", "status": "waiting", "nodeId": "n", "startedAt": at(2), "updatedAt": at(2)}])
    c.execute("INSERT INTO orchestration_v2_projection_messages VALUES ('m-user','t-moved','user',?,?)",
              (at(3), json.dumps({"text": "/compact", "createdBy": "user"})))
    thread("t-past", 800, payload={"snoozedUntil": T0, "snoozedAt": T0})
    thread("t-woke", 790, payload={"snoozedUntil": FUTURE, "snoozedAt": at(0)},
           runs=[{"status": "failed", "completed": at(9)}])
    thread("t-asks", 780, payload={"snoozedUntil": FUTURE, "snoozedAt": at(5)})
    c.execute("INSERT INTO orchestration_v2_projection_runtime_requests VALUES ('q','t-asks','pending','command',?,?)",
              (at(1), json.dumps({"createdAt": at(1)})))
    thread("t-null", 770, payload={"pullRequests": "absent"})
    thread("t-tie-B", 760)
    thread("t-tie-a", 760)
    thread("t-run", 750, runs=[done(), "running"],
           payload={"worktreePath": "/wt/run", "pullRequests": [{"snapshot": {"state": "open"}},
                    {"snapshot": {"state": "merged"}}, {"source": "stack-dismissed"}]})
    thread("t-wait", 740, runs=["running"],
           items=[{"type": "dynamic_tool", "status": "running", "toolName": "mcp__t3-code__t3_thread_wait"}])
    thread("t-bg", 730, runs=[done()], tasks=[{"taskId": "b", "kind": "command"}])
    thread("t-agent", 720, runs=[done()], tasks=[{"taskId": "a", "kind": "subagent"}])
    thread("t-held", 710, runs=[done(), {"status": "queued", "payload": {"queueHeld": True}}])
    thread("t-silent", 700, runs=[done(), {"status": "running", "payload": {"userMessageId": "m-idle"}}])
    c.execute("INSERT INTO orchestration_v2_projection_messages VALUES ('m-idle','t-silent','user',?,?)",
              (at(1), json.dumps({"text": " /Compact ", "createdBy": "agent", "creationSource": "server"})))
    thread("t-limit", 690, runs=[{"status": "failed", "completed": at(3)}, "queued"],
           items=[{"type": "error", "status": "failed", "node": "root", "failure": {"class": "usage_limit", "message": "limit"}}])
    thread("t-owed", 680, runs=[{"status": "completed", "completed": at(1), "payload": {
               "delegatedCompletion": {"disposition": "open", "delivery": {"messageId": "d"}}}}],
           items=[{"type": "subagent", "status": "completed", "node": "s1", "origin": "app_owned", "subagentId": "s1"}])
    c.execute("INSERT INTO orchestration_v2_projection_subagents VALUES ('s1','t-owed','t-owed/0','app_owned','completed','claimed')")
    thread("t-legacy", 670, payload={"pullRequests": "absent", "linkedPullRequest": {"number": 1}})
    thread("t-skipped", 660, runs=[done(9), {"status": "cancelled", "completed": at(5), "payload": {"startedAt": None}}])
    thread("t-compact", 650, runs=[done(), {"status": "running", "payload": {"userMessageId": "m-failed"}}],
           items=[{"type": "compaction", "status": "failed", "run": 1}])
    c.execute("INSERT INTO orchestration_v2_projection_messages VALUES ('m-failed','t-compact','user',?,?)",
              (at(1), json.dumps({"text": "/compact", "createdBy": "agent", "creationSource": "server"})))
    thread("t-newer", 640, runs=[{"status": "failed", "completed": at(3)}, "queued"],
           items=[{"type": "error", "status": "failed", "node": "root", "failure": {"class": "usage_limit", "message": "limit"}}])
    c.execute("INSERT INTO orchestration_v2_projection_provider_sessions VALUES ('ps','i',?,?)",
              (at(9), json.dumps({"lastError": "another error"})))
    c.execute("INSERT INTO orchestration_v2_projection_provider_session_bindings VALUES ('ps','t-newer')")
    thread("t-delegwait", 630, runs=["running"],
           items=[{"type": "dynamic_tool", "status": "running", "toolName": "mcp__t3-code__delegate_task",
                   "input": {"mode": "wait"}}])
    thread("t-busywait", 620, runs=["running"],
           items=[{"type": "dynamic_tool", "status": "running", "toolName": "mcp__t3-code__t3_thread_wait"},
                  {"type": "command_execution", "status": "running"}])
    thread("t-touched", 615, payload={"updatedAt": at(1)})
    one = {"taskId": "a", "kind": "subagent"}
    two = dict(one, taskId="b", childThreadId="c1")
    far = dict(one, taskId="d", childThreadId="c9")
    thread("t-back", 610, runs=[done()], tasks=[one, dict(one, childThreadId="c1"), two, far])
    thread("t-itemback", 605, runs=[done()], tasks=[one, two],
           items=[{"type": "subagent", "status": "running", "origin": "provider_native", "childThreadId": "c1", "nativeItemRef": {"nativeId": "a"}}])
    thread("t-remote", 600, runs=[done()],
           items=[{"type": "subagent", "status": "running", "origin": "app_owned", "subagentId": s, "childThreadId": None,
                   "remoteChild": {"environmentId": "e", "threadId": t}} for s, t in (("r1", "x"), ("r2", "x"), ("r3", "y"))])
    thread("t-rewound", 590, runs=["rolled_back"], tasks=[{"taskId": "b", "kind": "command"}],
           payload={"activeProviderThreadId": "pt-t-rewound"})
    thread("t-kept", 580, runs=["rolled_back"], tasks=[{"taskId": "b", "kind": "command"}], kept=True,
           payload={"activeProviderThreadId": "pt-t-kept"})
    thread("t-time-only", 570, runs=[done()], payload={"settledAt": at(5)})
c.commit()
PY
mkdir -p "$T/listdb/provider-processes" "$T/cli-only"
python3 -I -c 'import sqlite3, sys, time
c = sqlite3.connect(sys.argv[1]); c.execute("CREATE TABLE owner (id TEXT)"); c.commit(); c.execute("BEGIN EXCLUSIVE"); open(sys.argv[2], "w").close(); time.sleep(900)' "$T/held.sqlite" "$T/held.ready" >/dev/null 2>&1 &
held=$!
trap 'kill "$held" 2>/dev/null; rm -rf "$T"' EXIT
for _ in $(seq 1 100); do [ -e "$T/held.ready" ] && break; sleep 0.1; done
[ -e "$T/held.ready" ] || bad "the shared ownership lock holder never reported ready"
live() {
    ln -sf "$T/held.sqlite" "$1/server-owner.sqlite"
    printf '{"version":1,"pid":%s,"ownerId":"o-1","startedAt":"%s","serverVersion":"%s"}\n' "$$" "$M5" "${2:-$BUILD}" > "$1/server-runtime.json"
}
live "$T/listdb"; live "$T/cli-only"
cp "$T/userdata/provider-processes/a.json" "$T/listdb/provider-processes/a.json"
python3 -I "$T/listdb.py" "$T/listdb/statev2.sqlite" "$T/proj"
db_list() { T3_SEND_BIN="$T/sentinel" T3_SEND_PROJECT="$T/proj" T3_USERDATA="${LU:-$T/listdb}" bash "$LIST" "$@"; }
cli_list() { STUB_LIST="$REC" T3_SEND_PROJECT="$T/proj" T3_USERDATA="${LU:-$T/cli-only}" bash "$LIST" --no-procs; }
rm -f "$T/sentinel-called"
cli_list >"$T/recorded" 2>/dev/null || exit 1
jq '
    def waiting($id; $time; $tasks):
        {threadId: $id, title: $id, state: "waiting", waitingOn: "reply", provider: "i", model: "m",
         createdAt: "2026-12-01T00:00:00.000Z", updatedAt: $time, pullRequests: 0, backgroundTasks: $tasks,
         pids: [], latestRunId: ($id + "/0"), snoozed: false, worktreePath: null};
    .threads += [waiting("t-rewound"; "2026-12-12T09:50:00.000Z"; 0),
                 waiting("t-kept"; "2026-12-12T09:40:00.000Z"; 1),
                 waiting("t-time-only"; "2026-12-12T09:30:00.000Z"; 0)]
' "$T/recorded" >"$T/want" || exit 1
before="$(cksum < "$T/listdb/statev2.sqlite")"
expect_rc "DB1 the list comes from the database" 0 db_list --no-procs
if diff <(jq -c '.threads[]' "$T/want") <(jq -c '.threads[]' "$T/out") >"$T/diff"; then ok "DB1 same threads, fields and order as the recording plus three independent cases"; else bad "DB1 differs from the expected list: $(cat "$T/diff")"; fi
if [ ! -e "$T/sentinel-called" ] && [ ! -s "$T/err" ]; then ok "DB1 no CLI call and nothing on stderr"; else bad "DB1 CLI called or stderr: $(cat "$T/err")"; fi
if [ "$(cksum < "$T/listdb/statev2.sqlite")" = "$before" ]; then ok "DB1 the database is unchanged"; else bad "DB1 the database changed"; fi
tasks_of() { expect_jq "$1" ".threads[] | select(.threadId == \"$2\") | .backgroundTasks" "$3"; }
expect_jq "T1 a workflow step thread is not listed" '[.threads[].threadId] | index("t-step")' 'null'
expect_jq "T2 updatedAt is the table column's, not the payload's" '.threads[] | select(.threadId == "t-touched") | .updatedAt' '"2026-12-12T10:15:00.000Z"'
tasks_of "T3 a repeated provider task gives the first its child thread, and another child still counts" t-back 2
tasks_of "T4 a turn item gives a provider task its child thread" t-itemback 1
tasks_of "T5 two tasks on one linked-environment thread count once, and another thread counts" t-remote 2
tasks_of "T6 a rewind ends the background work of its provider" t-rewound 0
tasks_of "T7 unless the provider says it kept that work" t-kept 1
expect_rc "DB2 the full list comes from the database" 0 db_list
expect_jq "DB2 it carries worktree paths and pids" '.threads[] | select(.threadId == "t-run") | [.worktreePath, (.pids | sort)]' '["/wt/run",[200,201,202]]'
mkdir -p "$T/home2"; cp -R "$T/listdb" "$T/home2/userdata"
env -u T3_USERDATA -u T3_SEND_BIN HOME="$T/home" T3CODE_HOME="$T/home2" T3_SEND_PROJECT="$T/proj" bash "$LIST" --no-procs >"$T/out" 2>"$T/err"; rc=$?
if [ "$rc" = 0 ] && [ ! -s "$T/err" ]; then ok "DB3 T3CODE_HOME lists with nothing on stderr"; else bad "DB3 rc=$rc: $(cat "$T/err")"; fi
expect_jq "DB3 T3CODE_HOME names the database" '.threads | length' "$(jq '.threads | length' "$T/want")"
mkdir -p "$T/home3/.t3"; cp -R "$T/listdb" "$T/home3/.t3/userdata"
env -u T3_USERDATA HOME="$T/home3" STUB_LIST="$T/list.json" T3_SEND_PROJECT="$T/proj" bash "$LIST" --no-procs >"$T/out" 2>"$T/err"; rc=$?
if [ "$rc" = 0 ] && [ ! -s "$T/err" ]; then ok "DB5 a named CLI lists with nothing on stderr"; else bad "DB5 rc=$rc: $(cat "$T/err")"; fi
expect_jq "DB5 a named CLI with no T3_USERDATA answers, not the home database" '.threads | length' '5'
env -u T3_USERDATA HOME="$T/home3" STUB_LIST="$T/list.json" T3_SEND_PROJECT="$T/proj" bash "$LIST" >"$T/out" 2>"$T/err"; rc=$?
if [ "$rc" = 0 ] && [ "$(jq -c '[.owned, (.threads | length)]' "$T/out")" = '[[],5]' ]; then ok "DB6 a named CLI with no T3_USERDATA lists no process of the home T3"; else bad "DB6 rc=$rc: $(jq -c .owned "$T/out") $(cat "$T/err")"; fi
if [ "$(wc -l < "$T/err" | tr -d ' ')" = 1 ] && grep -q 'without T3_USERDATA.*no process is listed' "$T/err"; then ok "DB6 one stderr line says so"; else bad "DB6 stderr: $(cat "$T/err")"; fi
env -u T3_USERDATA HOME="$T/home3" CENSUS_HOST=old T3_SEND_BIN="$T/census-t3" T3_SEND_PROJECT="$T/proj" bash "$LIST" --census >"$T/out" 2>"$T/err"; rc=$?
if [ "$rc" = 4 ] && [ ! -s "$T/out" ] && grep -q 'T3_USERDATA does not name its data folder' "$T/err"; then ok "DB7 a census of a named older CLI does not come from the home database"; else bad "DB7 rc=$rc: $(cat "$T/err")"; fi

fallback() {
    LU="$2" STUB_LIST="$REC" T3_SEND_PROJECT="${3:-$T/proj}" T3_USERDATA="$2" bash "$LIST" --no-procs >"$T/out" 2>"$T/err"; rc=$?
    if [ "$rc" = 0 ] && [ "$(jq -c '.threads' "$T/out")" = "$(jq -c '.threads' "$T/recorded")" ]; then ok "$1 falls back to the CLI list"; else bad "$1 (rc=$rc): $(cat "$T/err")"; fi
    if [ "$(wc -l < "$T/err" | tr -d ' ')" = 1 ] && grep -q 'thread-list list database: .*using the T3 CLI list' "$T/err"; then ok "$1 says so on one stderr line"; else bad "$1 stderr: $(cat "$T/err")"; fi
}
fallback "F1 with no database" "$T/cli-only"
mkdir -p "$T/locked" "$T/column" "$T/table"
for d in locked column table; do cp "$T/listdb/statev2.sqlite" "$T/$d/statev2.sqlite"; live "$T/$d"; done
python3 -I -c 'import sqlite3, sys, time
c = sqlite3.connect(sys.argv[1]); c.execute("BEGIN EXCLUSIVE"); open(sys.argv[2], "w").close(); time.sleep(60)' "$T/locked/statev2.sqlite" "$T/locked.ready" &
holder=$!
for _ in $(seq 1 100); do [ -e "$T/locked.ready" ] && break; sleep 0.1; done
if [ -e "$T/locked.ready" ]; then fallback "F2 with a locked database" "$T/locked"; else bad "F2 the lock holder never reported ready"; fi
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
python3 -I -c 'import sqlite3, sys; c = sqlite3.connect(sys.argv[1]); c.execute("ALTER TABLE orchestration_v2_projection_runs RENAME COLUMN completed_at TO ended_at"); c.commit()' "$T/column/statev2.sqlite"
fallback "F3 with a missing column" "$T/column"
python3 -I -c 'import sqlite3, sys; c = sqlite3.connect(sys.argv[1]); c.execute("DROP TABLE orchestration_v2_projection_subagents"); c.commit()' "$T/table/statev2.sqlite"
fallback "F4 with a missing table" "$T/table"

python3 -I -c 'import sqlite3, sys, time
c = sqlite3.connect(sys.argv[1]); c.execute("PRAGMA journal_mode=WAL")
c.execute("UPDATE orchestration_v2_projection_threads SET payload_json = json_set(payload_json, ?, ?) WHERE thread_id = ?", ("$.title", "committed", "t-fork")); c.commit()
c.execute("UPDATE orchestration_v2_projection_threads SET payload_json = json_set(payload_json, ?, ?) WHERE thread_id = ?", ("$.title", "uncommitted", "t-fork"))
open(sys.argv[2], "w").close(); time.sleep(60)' "$T/listdb/statev2.sqlite" "$T/wal.ready" &
holder=$!
for _ in $(seq 1 100); do [ -e "$T/wal.ready" ] && break; sleep 0.1; done
[ -e "$T/wal.ready" ] || bad "DB4 the writer never reported ready"
expect_rc "DB4 a database T3 is writing to still lists" 0 db_list --no-procs
expect_jq "C6 a changed row shows, and only once committed" '.threads[] | select(.threadId == "t-fork") | .title' '"committed"'
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null

mkdir -p "$T/bulk"
live "$T/bulk"
python3 -I "$T/listdb.py" "$T/bulk/statev2.sqlite" "$T/proj" 1200
SECONDS=0
LU="$T/bulk" expect_rc "B1 1200 threads list" 0 db_list --no-procs
took=$SECONDS
if [ "$took" -le 10 ] && [ "$(jq '.threads | length' "$T/out" 2>/dev/null)" = 1200 ]; then ok "B1 1200 threads list within 10s (${took}s)"; else bad "B1 no list of 1200 within 10s (${took}s)"; fi
expect_jq "B1 all 1200 are listed, newest first" '[(.threads | length), .threads[0].threadId]' '[1200,"thread:bulk:01199"]'
cp -R "$T/listdb/provider-processes" "$T/bulk/"
mkproc 263 bash 200 /wt/bulk1199
SECONDS=0
LU="$T/bulk" expect_rc "B2 1200 threads list with processes" 0 db_list
took=$SECONDS
if [ "$took" -le 10 ]; then ok "B2 full list within 10s (${took}s)"; else bad "B2 full list took ${took}s"; fi
expect_jq "B2 the newest thread owns its process" '[(.threads | length), .threads[0].threadId, .threads[0].pids]' '[1200,"thread:bulk:01199",[263]]'
rm -rf "$T/proc/263"

dbcopy() { mkdir -p "$T/$1"; cp "$T/home2/userdata/statev2.sqlite" "$T/$1/statev2.sqlite"; live "$T/$1"; }
sql() { python3 -I -c 'import sqlite3, sys; c = sqlite3.connect(sys.argv[1]); c.execute(sys.argv[2], sys.argv[3:]); c.commit()' "$T/$1/statev2.sqlite" "${@:2}"; }
from_db() {
    rm -f "$T/sentinel-called"
    T3_SEND_BIN="$T/sentinel" T3_SEND_PROJECT="$2" T3_USERDATA="$T/$3" bash "$LIST" --no-procs >"$T/out" 2>"$T/err"; rc=$?
    if [ "$rc" = 0 ] && [ ! -e "$T/sentinel-called" ] && [ "$(jq -c '.threads' "$T/out")" = "$(jq -c '.threads' "$T/want")" ]; then ok "$1"; else bad "$1 (rc=$rc): $(cat "$T/err")"; fi
}

dbcopy nullchild
sql nullchild "UPDATE orchestration_v2_projection_provider_threads SET payload_json = json_set(payload_json, ?, NULL) WHERE thread_id IN ('t-back', 't-itemback')" \
    '$.pendingBackgroundTasks[0].childThreadId' || bad "T8 could not set null child IDs"
from_db "T8 null and missing child IDs give the same task counts" "$T/proj" nullchild
tasks_of "T8 a repeated provider task fills a null child ID" t-back 2
tasks_of "T8 a turn item fills a null child ID" t-itemback 1

printf '#!/usr/bin/env bash\necho "server is not running" >&2\nexit 1\n' > "$T/down-t3"; chmod +x "$T/down-t3"
dbcopy stopped
printf '{"version":1,"pid":%s,"ownerId":"o-1","serverVersion":"%s"}\n' "$(sh -c 'echo $$')" "$BUILD" > "$T/stopped/server-runtime.json"
T3_SEND_BIN="$T/down-t3" T3_SEND_PROJECT="$T/proj" T3_USERDATA="$T/stopped" expect_rc "SR1 a stopped server with a run left running is left to the CLI, which refuses" 2 bash "$LIST" --no-procs
dbcopy nothreads
sql nothreads "DELETE FROM orchestration_v2_projection_threads"
fallback "SR2 with an empty thread table" "$T/nothreads"
dbcopy noruntime; rm "$T/noruntime/server-runtime.json"
fallback "SR3 with no runtime file" "$T/noruntime"
dbcopy halfruntime; printf '{"version":1,"ownerId":"o-1","serverVersion":"%s","pid":%s' "$BUILD" "$$" > "$T/halfruntime/server-runtime.json"
fallback "SR4 with a half-written runtime file" "$T/halfruntime"
dbcopy textpid; printf '{"version":1,"pid":"%s","ownerId":"o-1","serverVersion":"%s"}\n' "$$" "$BUILD" > "$T/textpid/server-runtime.json"
fallback "SR5 with a pid that is no number" "$T/textpid"
dbcopy owned; rm "$T/owned/server-owner.sqlite"
fallback "SR6 with a live pid and no ownership file" "$T/owned"
python3 -I -c 'import sqlite3, sys; c = sqlite3.connect(sys.argv[1]); c.execute("CREATE TABLE owner (id TEXT)"); c.commit()' "$T/owned/server-owner.sqlite"
fallback "SR7 with a live pid and a free ownership lock" "$T/owned"
T3_SEND_BIN="$T/down-t3" T3_SEND_PROJECT="$T/proj" T3_USERDATA="$T/owned" expect_rc "SR8 a reused pid with the CLI down is an error, not an old list" 2 bash "$LIST" --no-procs
python3 -I -c 'import sqlite3, sys, time
c = sqlite3.connect(sys.argv[1]); c.execute("BEGIN EXCLUSIVE"); open(sys.argv[2], "w").close(); time.sleep(60)' "$T/owned/server-owner.sqlite" "$T/owned.ready" &
holder=$!
for _ in $(seq 1 100); do [ -e "$T/owned.ready" ] && break; sleep 0.1; done
from_db "SR9 a held ownership lock lists from the database" "$T/proj" owned
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
dbcopy noowner; printf '{"version":1,"pid":%s,"port":1,"startedAt":"2026-12-12T00:00:00.000Z","serverVersion":"%s"}\n' "$$" "$BUILD" > "$T/noowner/server-runtime.json"
T3_SEND_BIN="$T/down-t3" T3_SEND_PROJECT="$T/proj" T3_USERDATA="$T/noowner" expect_rc "SR10 a live pid in a record that names no owner is left to the CLI, even with the lock held" 2 bash "$LIST" --no-procs

says() { if grep -q "$2" "$T/err"; then ok "$1"; else bad "$1: $(cat "$T/err")"; fi; }
dbcopy otherversion; live "$T/otherversion" 9.9.9-nightly.29991231.1
from_db "V1 a T3 version no one has seen lists from the database" "$T/proj" otherversion
if [ ! -s "$T/err" ]; then ok "V1 and says nothing on stderr"; else bad "V1 stderr: $(cat "$T/err")"; fi
dbcopy noversion; printf '{"version":1,"pid":%s,"ownerId":"o-1"}\n' "$$" > "$T/noversion/server-runtime.json"
from_db "V2 a T3 that names no version lists from the database" "$T/proj" noversion

changed() {
    rm -rf "$T/changed"; dbcopy changed
    sql changed "${@:3}" || bad "$1: the database could not be changed"
    fallback "$1" "$T/changed"
    says "$1: the line names what is new" "$2"
}
THREADS="UPDATE orchestration_v2_projection_threads SET payload_json"
changed "G1 a thread without its settle mark" 'a thread has no settledOverride' "$THREADS = json_remove(payload_json, '\$.settledOverride') WHERE thread_id = 't-set'"
changed "G2 an unknown settle mark" 'unknown settle mark: parked' "$THREADS = json_set(payload_json, '\$.settledOverride', 'parked') WHERE thread_id = 't-set'"
changed "G3 an unknown parent relation" 'unknown parent relation: helper' "$THREADS = json_set(payload_json, '\$.lineage.relationshipToParent', 'helper') WHERE thread_id = 't-sub'"
changed "G4 an unknown pull request state" 'unknown pull request state: landed' "$THREADS = json_set(payload_json, '\$.pullRequests[1].snapshot.state', 'landed') WHERE thread_id = 't-run'"
changed "G5 an unknown run status" 'unknown run status: thinking' "UPDATE orchestration_v2_projection_runs SET status = 'thinking' WHERE thread_id = 't-wait'"
changed "G6 a run without its start time" 'a run has no startedAt' "UPDATE orchestration_v2_projection_runs SET payload_json = json_remove(payload_json, '\$.startedAt') WHERE thread_id = 't-wait'"
changed "G7 an unknown item status" 'unknown turn item status: parked' "UPDATE orchestration_v2_projection_turn_items SET status = 'parked' WHERE thread_id = 't-wait'"
changed "G8 a tool call without its name" 'a dynamic_tool item has no toolName' "UPDATE orchestration_v2_projection_turn_items SET payload_json = json_remove(payload_json, '\$.toolName') WHERE thread_id = 't-wait'"
changed "G9 an unknown background task kind" 'unknown background task kind: robot' "UPDATE orchestration_v2_projection_provider_threads SET payload_json = json_set(payload_json, '\$.pendingBackgroundTasks[0].kind', 'robot') WHERE thread_id = 't-agent'"
changed "G10 an unknown subagent delivery state" 'unknown subagent delivery state: mailed' "UPDATE orchestration_v2_projection_subagents SET completion_delivery_state = 'mailed'"
changed "G11 T3 writing events of a newer version" 'unknown event version: 3' "INSERT INTO orchestration_events VALUES (3, 3)"
changed "G14 a database with no event at all" 'unknown event version: None' "DELETE FROM orchestration_events"
dbcopy oldrun
sql oldrun "UPDATE orchestration_v2_projection_runs SET payload_json = 'x' WHERE run_id = 't-run/0'"
from_db "G12 a finished run that decides nothing is not read" "$T/proj" oldrun
dbcopy pinned
sql pinned "CREATE INDEX orchestration_v2_projection_turn_items_shell_pending_idx ON orchestration_v2_projection_turn_items (thread_id, run_id) WHERE type IN ('command_execution', 'dynamic_tool', 'subagent') AND status NOT IN ('completed', 'interrupted', 'failed', 'cancelled')"
from_db "G13 T3's own index on open items gives the same list" "$T/proj" pinned

dbcopy linked
{ mv "$T/linked/statev2.sqlite" "$T/linked/target.sqlite" && ln -s target.sqlite "$T/linked/statev2.sqlite"; } || bad "LN1 could not put a link in the database's place"
from_db "LN1 a database reached through a link is read" "$T/proj" linked
dbcopy numberowner; printf '{"version":1,"pid":%s,"ownerId":7,"serverVersion":"%s"}\n' "$$" "$BUILD" > "$T/numberowner/server-runtime.json"
fallback "SR11 with an owner id that is no text" "$T/numberowner"
mkdir -p "$T/loudpython"
printf '#!/usr/bin/env bash\necho "no module named sqlite3" >&2\nexit 1\n' > "$T/loudpython/python3"; chmod +x "$T/loudpython/python3"
PATH="$T/loudpython:$PATH" fallback "SR12 with a Python that cannot ask for the ownership lock" "$T/listdb"

git init -q "$T/repo"
git -C "$T/repo" -c user.name=fixture -c user.email=fixture commit -q --allow-empty -m init
git -C "$T/repo" worktree add -q -b wt "$T/wt-out" >/dev/null 2>&1
dbcopy outside
sql outside "UPDATE projection_projects SET workspace_root = ?" "$T/repo"
from_db "WT1 a git worktree outside the project folder lists from the database" "$T/wt-out" outside

ln -s "$T/proj" "$T/link-a"; ln -s "$T/proj" "$T/link-b"
dbcopy twice
sql twice "UPDATE projection_projects SET project_id = 'empty', workspace_root = ?" "$T/link-a"
sql twice "INSERT INTO projection_projects VALUES ('p', ?, NULL)" "$T/link-b"
from_db "L5 a folder registered twice answers for the spelling that was asked" "$T/link-b" twice

REAL_PROJ="$(cd "$T/proj" && pwd -P)"
ln -s "$T/proj" "$T/link-c"
dbcopy physical
sql physical "UPDATE projection_projects SET project_id = 'empty', workspace_root = ?" "$T/link-a"
sql physical "INSERT INTO projection_projects VALUES ('p', ?, NULL)" "$REAL_PROJ"
from_db "L6 asked by a third name, the registration of the real folder answers" "$T/link-c" physical
dbcopy aliases
sql aliases "UPDATE projection_projects SET workspace_root = ?" "$T/link-a"
sql aliases "INSERT INTO projection_projects VALUES ('empty', ?, NULL)" "$T/link-b"
fallback "L7 with two other names registered and a third asked" "$T/aliases" "$T/link-c"

mkdir -p "$T/noreg"
live "$T/noreg"
TREE="$T/proc-a1"
born="$(jq -r '.startedAt | sub("[.][0-9]+Z$"; "Z") | fromdateiso8601 - 60' "$T/noreg/server-runtime.json")"
child=$(($$ + 1))
mkproc "$$" t3code 1 /srv 0
mkproc "$child" agy "$$" /elsewhere
mkdir -p "$TREE/sys/kernel/random"; echo boot-1 > "$TREE/sys/kernel/random/boot_id"
echo "btime $born" > "$TREE/stat"
a1() { T3_USERDATA="$T/noreg" T3_PROC="$TREE" expect_rc "$1" 0 bash "$LIST"; }
a1 "A1 a server named only by server-runtime.json lists"
expect_jq "A1 an Antigravity process under that server is owned" '[.owned[].pid]' "[$child]"
says "A1 the warning names the server with no registry record" "pid $$).*no provider registry record"
echo "btime $((born + 3600))" > "$TREE/stat"
a1 "A2 a process that took the server's number after the record lists"
expect_jq "A2 a process under it is not owned, although the lock is held" '[.owned[].pid]' '[]'
echo "btime $born" > "$TREE/stat"
rm "$T/noreg/server-owner.sqlite"
a1 "A1 the same record with no ownership lock lists"
expect_jq "A1 a process under a server that is not shown live is not owned" '[.owned[].pid]' '[]'
unset TREE

mkdir -p "$T/runtime/provider-processes"
echo 'btime 1700000000' > "$T/proc/stat"
runtime_ticks="$((5 * $(getconf CLK_TCK)))"
mkproc 500 t3code 1 /srv "$runtime_ticks"
mkproc 510 claude 500 /wt/run
runtime_note() { printf '{"pid":%s,"startedAt":"%s"}\n' "$1" "$2" > "$T/runtime/server-runtime.json"; }
runtime_started=2023-11-14T22:13:30.123Z
runtime_list() { T3_USERDATA="$T/runtime" bash "$LIST"; }
runtime_list > "$T/runtime-baseline.json" 2>/dev/null || bad "U1 baseline listing failed"
runtime_note 500 "$runtime_started"
expect_rc "U1 a running server with no registry record still lists" 0 runtime_list
if [ "$(grep -c 'pid 500).*no provider registry record' "$T/err")" = 1 ]; then ok "U1 one warning names the server PID"; else bad "U1 stderr: $(cat "$T/err")"; fi
if cmp -s "$T/out" "$T/runtime-baseline.json"; then ok "U1 stdout is unchanged"; else bad "U1 stdout changed"; fi
T3_USERDATA="$T/runtime" expect_rc "U2 a list without processes still lists" 0 bash "$LIST" --no-procs
if grep -q 'provider registry record' "$T/err"; then bad "U2 stderr: $(cat "$T/err")"; else ok "U2 no registry warning without a process walk"; fi

for record in '999|2023-11-14T22:13:30.123Z' '500|2023-11-14T22:13:24.000Z' '"500"|2023-11-14T22:13:30.123Z'; do
    runtime_note "${record%%|*}" "${record#*|}"
    expect_rc "U3 a stale or malformed runtime record still lists ($record)" 0 runtime_list
    if grep -q 'provider registry record' "$T/err"; then bad "U3 stderr: $(cat "$T/err")"; else ok "U3 no registry warning for $record"; fi
done

runtime_note 500 "$runtime_started"
printf '{' > "$T/runtime/provider-processes/a.json"
expect_rc "U4 a malformed registry still lists" 0 runtime_list
says "U4 the warning identifies the unverifiable record" 'pid 500).*no verifiable provider registry record'
printf '{"owner":{"pid":500,"startTime":"boot-1:%s"},"processes":[]}\n' "$runtime_ticks" > "$T/runtime/provider-processes/a.json"
expect_rc "U5 a server with a registry record lists" 0 runtime_list
if grep -q 'provider registry record' "$T/err"; then bad "U5 stderr: $(cat "$T/err")"; else ok "U5 a valid record suppresses the warning"; fi
if cmp -s "$T/out" "$T/runtime-baseline.json"; then ok "U5 an empty registry leaves stdout unchanged"; else bad "U5 stdout changed"; fi

mkdir -p "$T/scratch"
TMPDIR="$T/scratch" db_list --no-procs >/dev/null 2>&1; rc_short=$?
TMPDIR="$T/scratch" db_list >/dev/null 2>&1; rc_full=$?
if [ "$rc_short $rc_full" = "0 0" ] && [ -z "$(ls -A "$T/scratch")" ]; then ok "K1 no scratch folder is left behind"; else bad "K1 rc=$rc_short,$rc_full left: $(ls -A "$T/scratch")"; fi

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
