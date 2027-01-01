#!/usr/bin/env bash
# scripts/t3/test-t3-send.sh - fixture suite for t3-send.sh.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SEND="$HERE/t3-send.sh"
# shellcheck source=../lib/timeout-bin.sh
. "$HERE/../lib/timeout-bin.sh" 2>/dev/null || _TIMEOUT_BIN=""
unset T3_ACP_MCP_NODE T3_ACP_MCP_ENTRYPOINT
T="$(mktemp -d "${TMPDIR:-/tmp}/t3send-test.XXXXXX")" || exit 1
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); echo "ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL $1"; }
expect_rc() { local n="$1" want="$2" rc; shift 2; "$@" >"$T/out" 2>"$T/err"; rc=$?; if [ "$rc" = "$want" ]; then ok "$n"; else bad "$n (rc=$rc)"; fi; }
expect_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got: $2)"; fi; }
expect_in() { if grep -q -- "$2" "$3"; then ok "$1"; else bad "$1 (missing: $2)"; fi; }

cat > "$T/t3" <<'STUB'
#!/usr/bin/env bash
echo "$1 $2" >> "${STUB_CALLS:-/dev/null}"
case "$1 $2" in
  "thread list") [ -z "${STUB_LIST_SLEEP:-}" ] || sleep "$STUB_LIST_SLEEP"; cat "$STUB_LIST" ;;
  "thread send") echo "$*" >> "$STUB_LOG"; cat > "$STUB_STDIN"
                 [ -z "${STUB_SEND_HOOK:-}" ] || bash -c "$STUB_SEND_HOOK"
                 [ -z "${STUB_SEND_SLEEP:-}" ] || sleep "$STUB_SEND_SLEEP"
                 [ "${STUB_SEND_RC:-0}" = 0 ] || { echo "send boom ${STUB_SEND_LEAK:-}" >&2; exit "$STUB_SEND_RC"; } ;;
  "thread show") if [ "$#" -ne 6 ] || [ "$4 $5 $6" != "--messages 10 --json" ]; then echo "stub: unexpected thread show args: $*" >&2; exit 64; fi
                 [ -z "${STUB_LIST_SLEEP:-}" ] || sleep "$STUB_LIST_SLEEP"
                 if [ -n "${STUB_AFTER:-}" ] && [ -e "$STUB_AFTER" ]; then
                     [ -z "${STUB_AFTER_SLEEP:-}" ] || sleep "$STUB_AFTER_SLEEP"
                     echo "read-back boom" >&2; exit 1
                 fi
                 [ -z "${STUB_SHOW_ERR:-}" ] || { echo "$STUB_SHOW_ERR" >&2; exit 1; }
                 row="$(jq -c --arg k "$3" '[.[] | select(.threadId == $k)] | first // empty' "$STUB_LIST")"
                 [ -n "$row" ] || { echo "Thread $3 is no longer available." >&2; exit 1; }
                 msgs="$(jq -c '.messages' "${STUB_SHOW:-/dev/null}" 2>/dev/null)"
                 jq -cn --argjson t "$row" --argjson m "${msgs:-[]}" '{thread: $t, messages: $m}' ;;
esac
STUB
chmod +x "$T/t3"
cat > "$T/list.json" <<'JSON'
[{"threadId":"id-a","title":"alpha-chief","status":"idle","settled":false},
 {"threadId":"id-b","title":"  dup thread ","status":"idle","settled":false},
 {"threadId":"id-c","title":"dup thread","status":"running","settled":false}]
JSON
export T3_SEND_BIN="$T/t3" T3_SEND_PROJECT="$T" STUB_LIST="$T/list.json" STUB_LOG="$T/log" STUB_STDIN="$T/stdin"
unset HIMMEL_T3_SEND_DEDUPE_OFF T3_SEND_TIMEOUT
export T3_SEND_LEDGER="$T/ledger.jsonl" T3_SEND_LOCKDIR="$T/locks" T3_SEND_DB="$T/none.sqlite"
printf 'hello chief\n' > "$T/msg"
mkdir -p "$T/t3home/userdata"
printf '{"providerInstances":{"claudeAgent_worker-impl":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings /x/worker-impl.json"}}}}\n' > "$T/t3home/userdata/settings.json"
export T3CODE_HOME="$T/t3home"
unset T3M_DB HIMMEL_PROFILE_SETTINGS_DIR

expect_rc "id hit exits 0" 0 bash "$SEND" id-a "$T/msg"
expect_in "id hit prints sent line" "^sent id-a (alpha-chief)$" "$T/out"
expect_eq "send called with id and -" "$(cat "$T/log")" "thread send id-a -"
expect_eq "message file passed on stdin" "$(cat "$T/stdin")" "hello chief"

rm -f "$T/ledger.jsonl"
: > "$T/log"
expect_rc "exact title hit exits 0" 0 bash "$SEND" "  alpha-chief " "$T/msg"
expect_eq "title resolved to its id" "$(cat "$T/log")" "thread send id-a -"
expect_rc "partial title is not a hit" 4 bash "$SEND" "alpha" "$T/msg"

: > "$T/log"
expect_rc "ambiguous title exits 3" 3 bash "$SEND" "dup thread" "$T/msg"
expect_in "ambiguous lists first id" "id-b" "$T/err"
expect_in "ambiguous lists second id with status" "id-c  \[running\]" "$T/err"
expect_eq "ambiguous sends nothing" "$(cat "$T/log")" ""

expect_rc "missing title exits 4" 4 bash "$SEND" "no such" "$T/msg"
expect_in "missing title says so" "no thread titled 'no such'" "$T/err"
expect_rc "unreadable msg file exits 2" 2 bash "$SEND" id-a "$T/nope"
expect_rc "no args exits 2" 2 bash "$SEND"

mkdir "$T/msgdir"
: > "$T/log"
expect_rc "msg-file that is a directory exits 2" 2 bash "$SEND" id-a "$T/msgdir"
expect_eq "directory msg-file sends nothing" "$(cat "$T/log")" ""

printf '[{"threadId":"x","title":5}]' > "$T/badtitle.json"
expect_rc "title match that jq cannot read exits 1" 1 env STUB_LIST="$T/badtitle.json" bash "$SEND" wanted "$T/msg"

printf 'from stdin\n' | bash "$SEND" id-a - >"$T/out" 2>&1; rc=$?
expect_eq "stdin dash exits 0" "$rc" 0
expect_eq "stdin body forwarded" "$(cat "$T/stdin")" "from stdin"

rm -f "$T/ledger.jsonl"
STUB_SEND_RC=7 bash "$SEND" id-a "$T/msg" >"$T/out" 2>"$T/err"; rc=$?
expect_eq "CLI failure exits 1" "$rc" 1
expect_in "CLI stderr passes through" "send boom" "$T/err"

mklist() { printf '[{"threadId":"id-a","title":"%s","status":"%s","settled":false,"latestRunId":"%s"}]\n' "${2:-alpha-chief}" "${3:-idle}" "$1"; }
mklist run-1 > "$T/list-r1.json"; mklist run-2 > "$T/list-r2.json"
printf 'wake\n' > "$T/wake"
count_sends() { grep -c '^thread send' "$T/log"; }

echo "-- run-scoped default dedupe (12306)"
export STUB_LIST="$T/list-r1.json"
rm -f "$T/ledger.jsonl"; : > "$T/log"
expect_rc "D1 first wake sends" 0 bash "$SEND" id-a "$T/wake"
expect_rc "D1 same wake before a new run is ALREADY_SENT, exit 0" 0 bash "$SEND" id-a "$T/wake"
expect_in "D1 prints ALREADY_SENT" "^ALREADY_SENT id-a" "$T/out"
expect_eq "D1 t3 thread send ran once" "$(count_sends)" 1
STUB_LIST="$T/list-r2.json" expect_rc "D2 the same static wake after a new run completes sends" 0 bash "$SEND" id-a "$T/wake"
expect_in "D2 reports sent" "^sent id-a" "$T/out"
expect_eq "D2 t3 thread send ran twice" "$(count_sends)" 2
expect_rc "D2b a different message on the same run sends" 0 bash "$SEND" id-a "$T/msg"
expect_eq "D2b t3 thread send ran three times" "$(count_sends)" 3

echo "-- idempotency key (12306)"
rm -f "$T/ledger.jsonl"; : > "$T/log"
expect_rc "D3 keyed send sends" 0 bash "$SEND" --idempotency-key k1 id-a "$T/wake"
STUB_LIST="$T/list-r2.json" expect_rc "D3 same key later is ALREADY_SENT even after a new run" 0 bash "$SEND" --idempotency-key k1 id-a "$T/wake"
expect_in "D3 prints ALREADY_SENT" "^ALREADY_SENT id-a" "$T/out"
expect_eq "D3 t3 thread send ran once" "$(count_sends)" 1
expect_rc "D3 another key sends" 0 bash "$SEND" --idempotency-key k2 id-a "$T/wake"
expect_eq "D3 t3 thread send ran twice" "$(count_sends)" 2
expect_rc "D3 --idempotency-key without a value exits 2" 2 bash "$SEND" id-a "$T/wake" --idempotency-key

echo "-- kill switch and ledger window (12306)"
rm -f "$T/ledger.jsonl"; : > "$T/log"
bash "$SEND" id-a "$T/wake" >/dev/null 2>&1
HIMMEL_T3_SEND_DEDUPE_OFF=1 expect_rc "D4 kill switch sends the repeat" 0 bash "$SEND" id-a "$T/wake"
expect_eq "D4 t3 thread send ran twice" "$(count_sends)" 2
printf '{"ts":1000,"thread":"id-a","run":"run-1","sha":"x","key":"k9"}\n' > "$T/ledger.jsonl"
: > "$T/log"
expect_rc "D5 an expired ledger row does not dedupe a key" 0 bash "$SEND" --idempotency-key k9 id-a "$T/wake"
expect_eq "D5 it sent" "$(count_sends)" 1

echo "-- per-thread serialization (12306)"
rm -f "$T/ledger.jsonl"; : > "$T/log"
( STUB_SEND_SLEEP=1 bash "$SEND" id-a "$T/wake" > "$T/c1.out" 2>&1 ) &
( STUB_SEND_SLEEP=1 bash "$SEND" id-a "$T/wake" > "$T/c2.out" 2>&1 ) &
wait
expect_eq "D6 two concurrent identical sends call t3 once" "$(count_sends)" 1
expect_eq "D6 exactly one of them is ALREADY_SENT" "$(cat "$T/c1.out" "$T/c2.out" | grep -c '^ALREADY_SENT')" 1

echo "-- WRITE_STATE after a timeout or failure (12306)"
sqlite3 "$T/msgs.sqlite" 'CREATE TABLE orchestration_v2_projection_messages (message_id TEXT PRIMARY KEY, thread_id TEXT, run_id TEXT, node_id TEXT, role TEXT, streaming INTEGER, created_at TEXT, updated_at TEXT, payload_json TEXT, search_text TEXT);' || exit 1
export T3_SEND_DB="$T/msgs.sqlite"
rm -f "$T/ledger.jsonl"; : > "$T/log"
expect_rc "D7 a failed send with no new message and no new run is WRITE_STATE none, exit 1" 1 env STUB_SEND_RC=7 bash "$SEND" id-a "$T/wake"
expect_in "D7 stderr says WRITE_STATE: none" "^WRITE_STATE: none" "$T/err"
sqlite3 "$T/msgs.sqlite" "INSERT INTO orchestration_v2_projection_messages VALUES ('m0','id-a','run-0',NULL,'user',0,'2999-01-01T00:00:00.000Z','2999-01-01T00:00:00.000Z','{\"text\":\"wake\"}',NULL);" || exit 1
rm -f "$T/ledger.jsonl"
expect_rc "D7b an identical message that already existed before the send is not counted: WRITE_STATE none, exit 1" 1 env STUB_SEND_RC=7 bash "$SEND" id-a "$T/wake"
expect_in "D7b stderr says WRITE_STATE: none" "^WRITE_STATE: none" "$T/err"
sqlite3 "$T/msgs.sqlite" "DELETE FROM orchestration_v2_projection_messages;"
rm -f "$T/ledger.jsonl"
other_ins="sqlite3 $T/msgs.sqlite \"INSERT INTO orchestration_v2_projection_messages VALUES ('m1','id-a','run-2',NULL,'user',0,'2999-01-01T00:00:00.000Z','2999-01-01T00:00:00.000Z','{\\\"text\\\":\\\"other words\\\"}',NULL);\""
expect_rc "D8 a new message with a different hash is WRITE_STATE unknown, exit 1" 1 env STUB_SEND_RC=7 STUB_SEND_HOOK="$other_ins" bash "$SEND" id-a "$T/wake"
expect_in "D8 stderr says WRITE_STATE: unknown" "^WRITE_STATE: unknown" "$T/err"
sqlite3 "$T/msgs.sqlite" "DELETE FROM orchestration_v2_projection_messages;"
cp "$T/list-r1.json" "$T/list-live.json"
rm -f "$T/ledger.jsonl"
expect_rc "D9 the run advanced without a matching hash is WRITE_STATE unknown, exit 1" 1 env STUB_LIST="$T/list-live.json" STUB_SEND_RC=7 STUB_SEND_HOOK="cp $T/list-r2.json $T/list-live.json" bash "$SEND" id-a "$T/wake"
expect_in "D9 stderr says WRITE_STATE: unknown" "^WRITE_STATE: unknown" "$T/err"
land_ins="sqlite3 $T/msgs.sqlite \"INSERT INTO orchestration_v2_projection_messages VALUES ('m2','id-a','run-2',NULL,'user',0,'2999-01-01T00:00:00.000Z','2999-01-01T00:00:00.000Z','{\\\"text\\\":\\\"wake\\\"}',NULL);\""
rm -f "$T/ledger.jsonl"; : > "$T/log"
if [ -n "$_TIMEOUT_BIN" ]; then
    expect_rc "D10 a timeout whose exact message landed is WRITE_STATE sent, exit 0" 0 env STUB_SEND_SLEEP=5 T3_SEND_TIMEOUT=1 STUB_SEND_HOOK="$land_ins" bash "$SEND" id-a "$T/wake"
    expect_in "D10 stderr says WRITE_STATE: sent" "^WRITE_STATE: sent" "$T/err"
    expect_in "D10 stdout says sent" "^sent id-a (alpha-chief)$" "$T/out"
    expect_rc "D10 the same wake afterwards is ALREADY_SENT" 0 bash "$SEND" id-a "$T/wake"
    expect_in "D10 prints ALREADY_SENT" "^ALREADY_SENT id-a" "$T/out"
else
    ok "D10 skipped: no GNU timeout on this host"
    sqlite3 "$T/msgs.sqlite" "INSERT INTO orchestration_v2_projection_messages VALUES ('m2','id-a','run-2',NULL,'user',0,'2999-01-01T00:00:00.000Z','2999-01-01T00:00:00.000Z','{\"text\":\"wake\"}',NULL);" || exit 1
fi
echo "-- per-send cap (12949)"
mkdir -p "$T/capbin" "$T/nobin"
# shellcheck disable=SC2016 # the shim body expands when the shim runs
printf '#!/bin/sh\n[ "$1" = --version ] || echo "$*" >> "%s/timeout.log"\nexec "%s" "$@"\n' "$T" "$_TIMEOUT_BIN" > "$T/capbin/timeout"
printf '#!/bin/sh\nexit 1\n' > "$T/nobin/timeout"; cp "$T/nobin/timeout" "$T/nobin/gtimeout"
chmod +x "$T/capbin/timeout" "$T/nobin/timeout" "$T/nobin/gtimeout"
cap_of() { sed -n 's/^-k 5 \([0-9]*\) .* thread send .*/\1/p' "$T/timeout.log"; }
if [ -n "$_TIMEOUT_BIN" ]; then
    for v in unset:20 7:7 05:5 0:20 junk:20; do
        rm -f "$T/ledger.jsonl" "$T/timeout.log"
        if [ "${v%:*}" = unset ]; then env PATH="$T/capbin:$PATH" bash "$SEND" id-a "$T/msg" >/dev/null 2>&1
        else env PATH="$T/capbin:$PATH" T3_SEND_TIMEOUT="${v%:*}" bash "$SEND" id-a "$T/msg" >/dev/null 2>&1; fi
        expect_eq "C1 T3_SEND_TIMEOUT=${v%:*} caps the send at ${v#*:}s" "$(cap_of)" "${v#*:}"
    done
else
    ok "C1 skipped: no GNU timeout on this host"
fi
rm -f "$T/ledger.jsonl"; start_s=$SECONDS
expect_rc "C2 with no GNU timeout a stuck send is still capped, exit 1" 1 env PATH="$T/nobin:$PATH" STUB_SEND_SLEEP=8 T3_SEND_TIMEOUT=1 bash "$SEND" id-a "$T/wake"
if [ $((SECONDS - start_s)) -lt 7 ]; then ok "C2 it returned before the stuck send did"; else bad "C2 waited $((SECONDS - start_s))s"; fi
for bin in capbin nobin; do
    rm -f "$T/ledger.jsonl"; : > "$T/log"; start_s=$SECONDS
    expect_rc "C5 $bin: a stuck thread lookup is capped, exit 1" 1 env PATH="$T/$bin:$PATH" STUB_LIST_SLEEP=8 T3_SEND_TIMEOUT=1 bash "$SEND" id-a "$T/wake"
    if [ $((SECONDS - start_s)) -lt 7 ]; then ok "C5 $bin: it returned before the lookup did"; else bad "C5 $bin: waited $((SECONDS - start_s))s"; fi
    expect_eq "C5 $bin: nothing was sent" "$(grep -c '^thread send' "$T/log")" 0
done
rm -f "$T/ledger.jsonl"; : > "$T/log"
expect_rc "C3 with no GNU timeout a normal send succeeds" 0 env PATH="$T/nobin:$PATH" bash "$SEND" id-a "$T/wake"
expect_eq "C3 the message went in on stdin" "$(cat "$T/stdin")" "wake"
rm -f "$T/ledger.jsonl"
expect_rc "C4 with no GNU timeout a failing send keeps its exit 1" 1 env PATH="$T/nobin:$PATH" STUB_SEND_RC=7 bash "$SEND" id-a "$T/wake"
rm -f "$T/ledger.jsonl"
expect_rc "D11 an unreadable DB is WRITE_STATE unknown, exit 1" 1 env T3_SEND_DB="$T/missing.sqlite" STUB_SEND_RC=7 bash "$SEND" id-a "$T/wake"
expect_in "D11 stderr says WRITE_STATE: unknown" "^WRITE_STATE: unknown" "$T/err"
sqlite3 "$T/notable.sqlite" 'CREATE TABLE other (a TEXT);' || exit 1
rm -f "$T/ledger.jsonl"
expect_rc "D11b a DB whose message table cannot be read before the send is WRITE_STATE unknown, exit 1" 1 env T3_SEND_DB="$T/notable.sqlite" STUB_SEND_RC=7 bash "$SEND" id-a "$T/wake"
expect_in "D11b stderr says WRITE_STATE: unknown" "^WRITE_STATE: unknown" "$T/err"
rm -f "$T/ledger.jsonl" "$T/late.sqlite"
cp "$T/msgs.sqlite" "$T/landed.sqlite"
expect_rc "D11c a DB that only becomes readable after the send cannot prove a pre-existing match was new: WRITE_STATE unknown, exit 1" 1 env T3_SEND_DB="$T/late.sqlite" STUB_SEND_RC=7 STUB_SEND_HOOK="cp $T/landed.sqlite $T/late.sqlite" bash "$SEND" id-a "$T/wake"
expect_in "D11c stderr says WRITE_STATE: unknown" "^WRITE_STATE: unknown" "$T/err"
expect_eq "D11c the setup copy holds the matching message" "$(sqlite3 "$T/landed.sqlite" "SELECT count(*) FROM orchestration_v2_projection_messages WHERE thread_id='id-a';")" 1
expect_eq "D11c the hook put that message in the late DB during the send" "$(sqlite3 "$T/late.sqlite" "SELECT count(*) FROM orchestration_v2_projection_messages WHERE thread_id='id-a';")" 1
export T3_SEND_DB="$T/none.sqlite"

echo "-- a run already started by the earlier send (12306)"
mklist run-2 alpha-chief running > "$T/list-active.json"
wake_sha="$(printf '%s' wake | { sha256sum 2>/dev/null || shasum -a 256; } | cut -d' ' -f1)"
put_row() { printf '{"ts":%s,"thread":"id-a","run":"run-1","sha":"%s","key":"","started":"%s"}\n' "$(date +%s)" "$wake_sha" "$1" > "$T/ledger.jsonl"; }
mklist run-3 alpha-chief running > "$T/list-later.json"
put_row run-2
: > "$T/log"
STUB_LIST="$T/list-active.json" expect_rc "D12 the same wake while the run it started is still active is ALREADY_SENT" 0 bash "$SEND" id-a "$T/wake"
expect_in "D12 prints ALREADY_SENT" "^ALREADY_SENT id-a" "$T/out"
expect_eq "D12 nothing was sent" "$(count_sends)" 0
STUB_LIST="$T/list-later.json" expect_rc "D12b the same wake during a different, later active run sends" 0 bash "$SEND" id-a "$T/wake"
expect_eq "D12b it was sent" "$(count_sends)" 1
put_row ""
: > "$T/log"
STUB_LIST="$T/list-active.json" expect_rc "D12d a row whose started run is unknown does not suppress an active run nothing ties to it" 0 bash "$SEND" id-a "$T/wake"
expect_eq "D12d it was sent" "$(count_sends)" 1
put_row ""
: > "$T/log"
STUB_LIST="$T/list-r1.json" expect_rc "D12e a row whose started run is unknown still suppresses before the thread's run moves" 0 bash "$SEND" id-a "$T/wake"
expect_in "D12e prints ALREADY_SENT" "^ALREADY_SENT id-a" "$T/out"
expect_eq "D12e nothing was sent" "$(count_sends)" 0
rm -f "$T/ledger.jsonl"; : > "$T/log"
cp "$T/list-r1.json" "$T/list-live.json"
expect_rc "D12c a send that starts a run records that run" 0 env STUB_LIST="$T/list-live.json" STUB_SEND_HOOK="cp $T/list-active.json $T/list-live.json" bash "$SEND" id-a "$T/wake"
expect_in "D12c the ledger row names the started run" '"started":"run-2"' "$T/ledger.jsonl"
STUB_LIST="$T/list-active.json" expect_rc "D12c a repeat while that run is active is ALREADY_SENT" 0 bash "$SEND" id-a "$T/wake"
expect_in "D12c prints ALREADY_SENT" "^ALREADY_SENT id-a" "$T/out"
STUB_LIST="$T/list-later.json" expect_rc "D12c a repeat during a later run sends" 0 bash "$SEND" id-a "$T/wake"
expect_eq "D12c two sends in all" "$(count_sends)" 2
expect_rc "D13 an empty --idempotency-key exits 2" 2 bash "$SEND" --idempotency-key "" id-a "$T/wake"
printf 'x' > "$T/notadir"
rm -f "$T/ledger.jsonl"
expect_rc "D14 an unwritable ledger still sends" 0 env T3_SEND_LEDGER="$T/notadir/ledger.jsonl" bash "$SEND" id-a "$T/wake"
expect_in "D14 and warns that the send was not recorded" "WARNING: could not record" "$T/err"

echo "-- secrets in output are redacted (12306)"
tok="ghp_$(printf 'q%.0s' $(seq 1 36))"
rm -f "$T/ledger.jsonl"
expect_rc "R1 a failing send still exits 1" 1 env STUB_SEND_RC=7 STUB_SEND_LEAK="$tok" bash "$SEND" id-a "$T/wake"
if grep -q "$tok" "$T/err"; then bad "R1 token leaked on stderr"; else ok "R1 token is not on stderr"; fi
expect_in "R1 stderr carries [REDACTED]" "\[REDACTED\]" "$T/err"
mklist run-1 "chief $tok" > "$T/list-secret.json"
rm -f "$T/ledger.jsonl"
STUB_LIST="$T/list-secret.json" expect_rc "R2 a thread whose title holds a token sends" 0 bash "$SEND" id-a "$T/wake"
if grep -q "$tok" "$T/out"; then bad "R2 token leaked on stdout"; else ok "R2 token is not on stdout"; fi
expect_in "R2 stdout carries [REDACTED]" "\[REDACTED\]" "$T/out"

echo "-- RETIRED warning (12302)"
printf '{"thread":{"threadId":"id-a"},"messages":[{"role":"user","text":"ping"},{"role":"assistant","text":"RETIRED: handoff written, successor owed"}]}\n' > "$T/show-retired.json"
printf '{"thread":{"threadId":"id-a"},"messages":[{"role":"assistant","text":"Working on it"}]}\n' > "$T/show-live.json"
rm -f "$T/ledger.jsonl"; : > "$T/log"
expect_rc "T1 a send to a thread whose latest reply starts RETIRED still sends" 0 env STUB_SHOW="$T/show-retired.json" bash "$SEND" id-a "$T/wake"
expect_in "T1 stderr warns RETIRED" "^t3-send: WARNING: RETIRED" "$T/err"
expect_eq "T1 it sent" "$(count_sends)" 1
rm -f "$T/ledger.jsonl"
expect_rc "T2 a live thread gets no warning" 0 env STUB_SHOW="$T/show-live.json" bash "$SEND" id-a "$T/wake"
if grep -q RETIRED "$T/err"; then bad "T2 warned on a live thread"; else ok "T2 no RETIRED warning"; fi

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
rm -f "$T/ledger.jsonl"; : > "$T/log"; : > "$NODE_LOG"
expect_rc "N1 a send with T3_SEND_BIN unset goes through the T3 node runtime" 0 env -u T3_SEND_BIN HOME="$T/home" T3_ACP_MCP_NODE="$T/fakenode" T3_ACP_MCP_ENTRYPOINT="$T/entry.js" bash "$SEND" id-a "$T/msg"
if grep -q "^ERN=1 entry=$T/entry.js args=thread send id-a -" "$NODE_LOG"; then ok "N1 the node runtime sent with ELECTRON_RUN_AS_NODE=1"; else bad "N1 node runtime not invoked as expected: $(cat "$NODE_LOG")"; fi
rm -f "$T/ledger.jsonl"; : > "$NODE_LOG"
expect_rc "N2 an explicit T3_SEND_BIN still sends" 0 env T3_ACP_MCP_NODE="$T/fakenode" T3_ACP_MCP_ENTRYPOINT="$T/entry.js" bash "$SEND" id-a "$T/msg"
if [ ! -s "$NODE_LOG" ]; then ok "N2 the node runtime was not used"; else bad "N2 node runtime ran despite T3_SEND_BIN"; fi
rm -f "$T/ledger.jsonl"; : > "$NODE_LOG"
env -u T3_SEND_BIN HOME="$T/home" T3_ACP_MCP_NODE="$T/missing-node" T3_ACP_MCP_ENTRYPOINT="$T/entry.js" bash "$SEND" id-a "$T/msg" >"$T/out" 2>"$T/err"
if grep -q "^$T/home/.t3/bin/t3 thread show" "$NODE_LOG"; then ok "N3 an unusable node runtime falls back to ~/.t3/bin/t3"; else bad "N3 no fallback: $(cat "$NODE_LOG")"; fi

echo "-- the maintainer verdict (S3)"
mkdir -p "$T/mhome/userdata"
printf '{"providerInstances":{"claudeAgent_worker-impl":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings /x/worker-impl.json"}},"claudeAgent_maintainer-hooks":{"driver":"claudeAgent","enabled":true,"config":{"launchArgs":"--settings /x/maintainer-hooks.json"}}}}\n' > "$T/mhome/userdata/settings.json"
sqlite3 "$T/threads.sqlite" 'CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, provider_instance_id TEXT, payload_json TEXT, active_provider_thread_id TEXT);' \
    "INSERT INTO orchestration_v2_projection_threads VALUES ('T-maint','claudeAgent_maintainer-hooks','{}','p1'),('T-work','claudeAgent_worker-impl','{}','p2'),('T-null',NULL,'{}','p3');" || exit 1
printf '[{"threadId":"T-maint","title":"m","status":"idle"},{"threadId":"T-work","title":"w","status":"idle"},{"threadId":"T-null","title":"n","status":"idle"},{"threadId":"T-none","title":"x","status":"idle"}]\n' > "$T/list-v.json"
export STUB_LIST="$T/list-v.json" T3_SEND_DB="$T/threads.sqlite"
rm -f "$T/ledger.jsonl"; : > "$T/log"
export T3CODE_HOME="$T/mhome"
expect_rc "T1 a send to a thread on a maintainer instance is refused, rc 5" 5 bash "$SEND" T-maint "$T/wake"
expect_in "T1 stderr names the maintainer instance" "target thread runs on a maintainer instance" "$T/err"
expect_eq "T1 no CLI send call" "$(count_sends)" 0
expect_rc "T2 a worker thread with a DB row on a non-maintainer instance sends unchanged" 0 bash "$SEND" T-work "$T/wake"
expect_eq "T2 it sent" "$(count_sends)" 1
rm -f "$T/ledger.jsonl"
expect_rc "T3 a thread with no DB row while a maintainer is configured is refused, rc 5" 5 bash "$SEND" T-none "$T/wake"
expect_in "T3 stderr says instance unknown" "target thread instance unknown" "$T/err"
expect_rc "T3b a NULL instance while a maintainer is configured is refused, rc 5" 5 bash "$SEND" T-null "$T/wake"
expect_rc "T3c an unreadable DB while a maintainer is configured is refused, rc 5" 5 env T3_SEND_DB="$T/absent.sqlite" bash "$SEND" T-work "$T/wake"
expect_rc "T3d unreadable settings are refused too (fail closed)" 5 env T3CODE_HOME="$T/nohome" bash "$SEND" T-none "$T/wake"
expect_eq "T1 T3 no further CLI send call" "$(count_sends)" 1
REAL_ROOT="$(cd "$HERE/../.." && pwd -P)"
CO="$T/co"; mkdir -p "$CO/scripts/t3" "$CO/scripts/hooks"
cp "$SEND" "$CO/scripts/t3/t3-send.sh"; ln -s "$REAL_ROOT/scripts/lib" "$CO/scripts/lib"
rm -f "$T/ledger.jsonl"; : > "$T/log"
expect_rc "T5 a checkout with no t3-maintainer-lib is refused for a worker target, rc 5" 5 env T3CODE_HOME="$T/t3home" bash "$CO/scripts/t3/t3-send.sh" T-work "$T/wake"
expect_in "T5 stderr says the lib is missing" "t3-maintainer-lib missing" "$T/err"
expect_eq "T5 no CLI send call" "$(count_sends)" 0
cp "$HERE/../hooks/t3-maintainer-lib.sh" "$CO/scripts/hooks/t3-maintainer-lib.sh"
mkdir -p "$T/fakebin"; printf '#!/bin/sh\ntouch "%s/fake-ran"\necho claudeAgent_worker-impl\n' "$T" > "$T/fakebin/python3"; chmod +x "$T/fakebin/python3"
rm -f "$T/fake-ran"
expect_rc "T6 the shipped lib ignores a fake python3 on PATH: the maintainer target stays refused" 5 env PATH="$T/fakebin:$PATH" bash "$CO/scripts/t3/t3-send.sh" T-maint "$T/wake"
expect_eq "T6 the fake binary was not run" "$([ -e "$T/fake-ran" ] && echo ran || echo absent)" absent
# shellcheck disable=SC2016 # the sed program text is literal
sed -i.bak 's#^_t3m_bin() {#_t3m_bin() { command -v "$1"; return; #' "$CO/scripts/hooks/t3-maintainer-lib.sh"
rm -f "$T/ledger.jsonl"; : > "$T/log"
expect_rc "T6 mutation control: with python3 resolved from PATH the same send goes out (so the row can fail)" 0 env PATH="$T/fakebin:$PATH" bash "$CO/scripts/t3/t3-send.sh" T-maint "$T/wake"
expect_eq "T6 mutation control: the fake binary ran" "$([ -e "$T/fake-ran" ] && echo ran || echo absent)" ran
rm -f "$T/ledger.jsonl"
expect_rc "T7 a chief-shaped environment gets no allow: still rc 5" 5 env HIMMEL_CONSOLE=1 bash "$SEND" T-maint "$T/wake"

echo "-- fast send (13240)"
sqlite3 "$T/proj.sqlite" 'CREATE TABLE projection_projects (project_id TEXT PRIMARY KEY, workspace_root TEXT, deleted_at TEXT);' \
    "INSERT INTO projection_projects VALUES ('p-here','$T',NULL);" || exit 1
printf '[{"threadId":"id-a","projectId":"p-here","title":"alpha-chief","status":"idle","settled":false}]\n' > "$T/list-here.json"
export STUB_LIST="$T/list-here.json" T3_SEND_DB="$T/proj.sqlite" T3CODE_HOME="$T/t3home" STUB_CALLS="$T/calls"
lists() { grep -c '^thread list' "$T/calls"; }
rm -f "$T/ledger.jsonl"; : > "$T/calls"
expect_rc "F1 a send to a thread id succeeds" 0 bash "$SEND" id-a "$T/wake"
expect_eq "F1 it made no thread list call" "$(lists)" 0
expect_eq "F1 one read before the send, one after" "$(tr '\n' ',' < "$T/calls")" "thread show,thread send,thread show,"
rm -f "$T/ledger.jsonl"; : > "$T/calls"
expect_rc "F2 a send by title succeeds" 0 bash "$SEND" alpha-chief "$T/wake"
expect_eq "F2 the title is looked up with one list" "$(lists)" 1

rm -f "$T/ledger.jsonl"; : > "$T/log"
printf '[{"threadId":"id-other","projectId":"p-here","title":"id-gone","status":"idle","settled":false,"latestRunId":"run-1"}]\n' > "$T/list-titled.json"
expect_rc "X1 without --exact-id a thread titled with the id is taken" 0 env STUB_LIST="$T/list-titled.json" bash "$SEND" id-gone "$T/wake"
rm -f "$T/ledger.jsonl"; : > "$T/log"
expect_rc "X2 --exact-id takes no thread by its title" 4 env STUB_LIST="$T/list-titled.json" bash "$SEND" --exact-id id-gone "$T/wake"
expect_eq "X2 nothing was sent" "$(count_sends)" 0
expect_rc "X3 --exact-id sends to the thread with that id" 0 bash "$SEND" --exact-id id-a "$T/wake"

printf '[{"threadId":"id-a","projectId":"p-here","title":"alpha-chief","status":"idle","settled":true,"latestRunId":"run-1"}]\n' > "$T/list-settled.json"
export STUB_LIST="$T/list-settled.json"
rm -f "$T/ledger.jsonl"; : > "$T/log"
expect_rc "S1 --refuse-settled on a settled target exits 6" 6 bash "$SEND" --refuse-settled id-a "$T/wake"
expect_in "S1 says it is settled" "is settled; nothing sent" "$T/err"
expect_eq "S1 nothing was sent" "$(count_sends)" 0
expect_rc "S2 without the flag a settled target is still sent to" 0 bash "$SEND" id-a "$T/wake"
expect_eq "S2 it sent" "$(count_sends)" 1
expect_rc "S3 a repeat of a delivered send stays ALREADY_SENT on a settled target" 0 bash "$SEND" --refuse-settled id-a "$T/wake"
expect_in "S3 prints ALREADY_SENT" "^ALREADY_SENT id-a" "$T/out"
export STUB_LIST="$T/list-here.json"
rm -f "$T/ledger.jsonl"
expect_rc "S4 --refuse-settled on a live target sends" 0 bash "$SEND" --refuse-settled id-a "$T/wake"

rm -f "$T/ledger.jsonl"; : > "$T/calls"; : > "$T/log"
expect_rc "F3 a thread read that fails for another reason exits 1" 1 env STUB_SHOW_ERR="server down" bash "$SEND" id-a "$T/wake"
expect_in "F3 the CLI error passes through" "server down" "$T/err"
expect_eq "F3 nothing sent, no list" "$(count_sends) $(lists)" "0 0"

rm -f "$T/ledger.jsonl" "$T/after"; : > "$T/log"
expect_rc "F4 a failed read-back after delivery is still sent, exit 0" 0 env STUB_AFTER="$T/after" STUB_SEND_HOOK="touch $T/after" bash "$SEND" id-a "$T/wake"
expect_in "F4 prints sent" "^sent id-a (alpha-chief)$" "$T/out"
rm -f "$T/ledger.jsonl" "$T/after"; : > "$T/log"; start_s=$SECONDS
expect_rc "F5 a stuck read-back after delivery is cut off, exit 0" 0 env STUB_AFTER="$T/after" STUB_AFTER_SLEEP=30 STUB_SEND_HOOK="touch $T/after" bash "$SEND" id-a "$T/wake"
if [ $((SECONDS - start_s)) -lt 15 ]; then ok "F5 the read-back is capped at 5 s"; else bad "F5 waited $((SECONDS - start_s))s"; fi
rm -f "$T/ledger.jsonl" "$T/after"; : > "$T/log"
STUB_AFTER="$T/after" STUB_AFTER_SLEEP=3 STUB_SEND_HOOK="touch $T/after" bash "$SEND" id-a "$T/wake" >/dev/null 2>&1 &
bg=$!
i=0; while [ ! -e "$T/after" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i + 1)); done
sleep 1
expect_eq "F6 the ledger row is there while the read-back still runs" "$(grep -c '"thread":"id-a"' "$T/ledger.jsonl" 2>/dev/null)" 1
wait "$bg"

rm -f "$T/ledger.jsonl"; : > "$T/log"; start_s=$SECONDS
expect_rc "F7 an inherited CAP does not lift the deadline" 1 env CAP=0 STUB_LIST_SLEEP=8 T3_SEND_TIMEOUT=1 bash "$SEND" id-a "$T/wake"
if [ $((SECONDS - start_s)) -lt 7 ]; then ok "F7 the stuck read was cut off"; else bad "F7 waited $((SECONDS - start_s))s"; fi

# shellcheck disable=SC2016 # the stub expands these when it runs
printf '#!/bin/sh\necho "$1 $2" >> "%s/calls"\ncase "$1 $2" in\n"thread list") echo "[]" ;;\n"thread show") echo %s ;;\nesac\n' "$T" \
    "'{\"thread\":{\"threadId\":\"id-x\",\"projectId\":\"p-other\",\"status\":\"idle\"},\"messages\":[]}'" > "$T/t3-other"
chmod +x "$T/t3-other"
rm -f "$T/ledger.jsonl"; : > "$T/calls"
expect_rc "X1 a thread id of another project is refused, rc 4" 4 env T3_SEND_BIN="$T/t3-other" bash "$SEND" id-x "$T/wake"
expect_eq "X1 nothing was sent" "$(grep -c '^thread send' "$T/calls")" 0
rm -f "$T/ledger.jsonl"; : > "$T/calls"; : > "$T/log"
expect_rc "X2 with no readable project table the id is confirmed in the list and sent" 0 env T3_SEND_DB="$T/none.sqlite" bash "$SEND" id-a "$T/wake"
expect_eq "X2 one list, one send" "$(lists) $(count_sends)" "1 1"

echo "-- an MCP fallback goes through the escalation policy"
export T3CODE_HOME="$T/t3home" T3_SEND_DB="$T/none.sqlite" STUB_LIST="$T/list-r1.json" HIMMEL_ESCALATION_LEDGER="$T/escalation.jsonl"
esc_reset() { rm -f "$T/ledger.jsonl" "$T/escalation.jsonl"; : > "$T/log"; }
esc_last() { tail -n 1 "$T/escalation.jsonl" | jq -r "$1"; }
fb() { bash "$SEND" --mcp-fallback "$1" --caller "$2" --harness "$3" id-a "$T/$4"; }
esc_reset
expect_rc "E1 a chief's fallback with WRITE_STATE none sends" 0 fb none chief claude wake
expect_eq "E1 it sent once" "$(count_sends)" 1
expect_eq "E1 the ledger holds the Tier B row for the thread" "$(esc_last '[.threadId, .tier, .ruleId, .from, .to] | join(" ")')" "id-a B B-mcp-send-fallback mcp t3-send.sh"
expect_rc "E2 a repeat of the same message is ALREADY_SENT" 0 fb none chief claude wake
expect_eq "E2 it spends no second step" "$(grep -c . "$T/escalation.jsonl")" 1
expect_rc "E2b a repeat with no caller and no harness is refused, not ALREADY_SENT, rc 7" 7 bash "$SEND" --mcp-fallback none id-a "$T/wake"
expect_rc "E3 a second fallback on the thread asks, rc 8" 8 fb none chief claude msg
expect_in "E3 stderr names the rule" "ask C-step-cap-spent" "$T/err"
expect_eq "E3 nothing more was sent" "$(count_sends)" 1
esc_reset
expect_rc "E4 WRITE_STATE unknown asks, rc 8" 8 fb unknown chief claude wake
expect_rc "E5 a worker is refused, rc 7" 7 fb none worker claude wake
expect_in "E5 stderr names the rule" "fail_closed A-worker-self-escalation" "$T/err"
expect_rc "E6 a harness without proven hooks is refused, rc 7" 7 fb none chief cursor wake
expect_rc "E7 no caller and no harness is refused, rc 7" 7 bash "$SEND" --mcp-fallback none id-a "$T/wake"
expect_rc "E8 a restricted corpus is refused, rc 7" 7 bash "$SEND" --mcp-fallback none --caller chief --harness claude --touches cross-project,gmail id-a "$T/wake"
expect_eq "E8 the row names the corpus rule" "$(esc_last .ruleId)" A-restricted-corpus
expect_rc "E9 --caller without --mcp-fallback is a usage error" 2 bash "$SEND" --caller chief id-a "$T/wake"
expect_rc "E9 an unknown write state is a usage error" 2 fb maybe chief claude wake
NL="$T/nolanes"; mkdir -p "$NL/scripts/t3"
cp "$SEND" "$NL/scripts/t3/t3-send.sh"; ln -s "$REAL_ROOT/scripts/lib" "$NL/scripts/lib"; ln -s "$REAL_ROOT/scripts/hooks" "$NL/scripts/hooks"
expect_rc "E10 a missing policy script is refused, rc 7" 7 bash "$NL/scripts/t3/t3-send.sh" --mcp-fallback none --caller chief --harness claude id-a "$T/wake"
expect_eq "E4-E10 nothing was sent" "$(count_sends)" 0
esc_reset
expect_rc "E11 a plain send never asks the policy" 0 bash "$SEND" id-a "$T/wake"
expect_eq "E11 no ledger row" "$([ -e "$T/escalation.jsonl" ] && echo row || echo none)" none

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" = 0 ]
