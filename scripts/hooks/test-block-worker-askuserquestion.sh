#!/usr/bin/env bash
# Smoke suite for scripts/hooks/block-worker-askuserquestion.sh:
# a chief-spawned worker (HIMMEL_CONSOLE_LEG=1, set by the launcher)
# calling AskUserQuestion is denied — nobody answers in that window. Covers:
# marker+tool -> deny, marker unset -> allow, marker+other tool -> allow,
# malformed/empty stdin -> allow (fail-open; a hook crash must never lock an
# operator out). HIMMEL_WORKER=1 alone is not the worker marker.
#
# bash 3.2-safe. Platform guard: plain env var + jq checks, no git/path work.
set -uo pipefail

HOOKS="$(cd "$(dirname "$0")" && pwd)"
HOOK="$HOOKS/block-worker-askuserquestion.sh"

# shellcheck source=../lib/override-env.sh
# shellcheck disable=SC1091
. "$HOOKS/../lib/override-env.sh"
scrub_override_env
unset T3CODE_THREAD_ID T3CODE_HOME T3M_DB HIMMEL_GUARD_REFUSALS_LOG HIMMEL_CONSOLE_LEG
[ -f "$HOOK" ] || { echo "hook not found: $HOOK" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "SKIP: jq not on PATH"; exit 0; }

pass=0; fail=0
ok()  { pass=$((pass+1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail+1)); printf '  FAIL %s\n' "$1"; }

check() {
    local label="$1" expect="$2" json="$3"; shift 3
    local rc got
    printf '%s' "$json" | env "$@" bash "$HOOK" >/dev/null 2>&1
    rc=$?
    case "$rc" in
        0) got=allow ;;
        2) got=block ;;
        *) got="?(rc=$rc)" ;;
    esac
    if [ "$got" = "$expect" ]; then ok "$label"; else
        bad "$label - expected $expect got $got"; fi
}

echo "== marker set + AskUserQuestion -> deny =="
check "marker + AskUserQuestion -> deny" block \
    '{"tool_name":"AskUserQuestion","tool_input":{"questions":[]}}' \
    HIMMEL_CONSOLE_LEG=1
out="$(printf '%s' '{"tool_name":"AskUserQuestion","tool_input":{"questions":[]}}' | env HIMMEL_CONSOLE_LEG=1 bash "$HOOK" 2>&1 >/dev/null)"
case "$out" in
    *SendMessage*) ok "deny text names SendMessage" ;;
    *) bad "deny text missing SendMessage - got: $out" ;;
esac

echo "== marker unset -> allow (operator sessions keep the tool) =="
check "no marker + AskUserQuestion -> allow" allow \
    '{"tool_name":"AskUserQuestion","tool_input":{"questions":[]}}'

echo "== marker set + a different tool_name -> allow =="
check "marker + Write -> allow" allow \
    '{"tool_name":"Write","tool_input":{"file_path":"x.txt"}}' \
    HIMMEL_CONSOLE_LEG=1

echo "== malformed/empty stdin -> allow (fail-open) =="
check "marker + malformed JSON -> allow" allow \
    '{not json' \
    HIMMEL_CONSOLE_LEG=1
check "marker + empty stdin -> allow" allow \
    '' \
    HIMMEL_CONSOLE_LEG=1

echo "== HIMMEL_WORKER=1 is not the worker marker =="
check "HIMMEL_WORKER=1 alone + AskUserQuestion -> allow" allow \
    '{"tool_name":"AskUserQuestion","tool_input":{"questions":[]}}' \
    HIMMEL_WORKER=1

echo "== the old path forwards to this hook =="
HOOK="$HOOKS/block-worker-askuserquestion.sh"
check "old path: marker + AskUserQuestion -> deny" block \
    '{"tool_name":"AskUserQuestion","tool_input":{"questions":[]}}' \
    HIMMEL_CONSOLE_LEG=1
check "old path: no marker + AskUserQuestion -> allow" allow \
    '{"tool_name":"AskUserQuestion","tool_input":{"questions":[]}}'

echo "== T3 child thread -> deny, naming the parent =="
command -v python3 >/dev/null 2>&1 || { echo "SKIP: python3 not on PATH"; printf '\n%d passed, %d failed\n' "$pass" "$fail"; [ "$fail" -eq 0 ]; exit; }
TMP="$(mktemp -d "${TMPDIR:-$HOME}/askq.XXXXXX")" || exit 1
LOCKER=""
trap '[ -z "$LOCKER" ] || kill "$LOCKER" 2>/dev/null; rm -rf "$TMP"' EXIT
DB="$TMP/state.sqlite"
cat > "$TMP/mkdb.py" <<'PY'
import json, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, provider_instance_id TEXT, payload_json TEXT)")
def lin(rel, parent): return {"lineage": {"relationshipToParent": rel, "parentThreadId": parent, "rootThreadId": "r"}}
rows = {
    "child": lin("subagent", "T-parent"),
    "child_1.x~y": lin("subagent", "T-parent"),
    "fork": lin("fork", "T-parent"),
    "agent-top": dict(lin(None, None), createdBy="agent"),
    "main-chief": dict(lin(None, None), title="Epoch chief"),
    "operator-top": dict(lin(None, None), createdBy="user"),
    "no-lineage": {"title": "x"},
}
for t, p in rows.items():
    con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?)", (t, "i", json.dumps(p)))
con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?)", ("broken", "i", "{not json"))
con.commit()
PY
python3 -I "$TMP/mkdb.py" "$DB" || { echo "FAIL: fixture DB"; exit 1; }

Q='{"tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"MARKER-TEXT"}]}}'
LOG="$TMP/refusals.jsonl"
t3() { check "$1" "$2" "$Q" T3M_DB="$DB" HIMMEL_GUARD_REFUSALS_LOG="$LOG" T3CODE_THREAD_ID="$3"; }
# shellcheck disable=SC2069 # stderr only, on purpose
says() { printf '%s' "$Q" | env T3M_DB="$DB" T3CODE_THREAD_ID=child "$@" bash "$HOOK" 2>&1 >/dev/null; }

t3 "child thread -> deny" block child
t3 "child id with _ . ~ -> deny" block 'child_1.x~y'
out="$(says A=1)"
case "$out" in
    *"parent thread T-parent"*t3_thread_send*"end the turn"*) ok "child deny text names the parent and t3_thread_send" ;;
    *) bad "child deny text - got: $out" ;;
esac
out="$(says HIMMEL_CONSOLE_LEG=1)"
case "$out" in
    *chief-spawned*) ok "the worker marker keeps its own text in a child" ;;
    *) bad "worker marker text in a child - got: $out" ;;
esac
check "child + another tool -> allow" allow '{"tool_name":"Write","tool_input":{}}' T3M_DB="$DB" T3CODE_THREAD_ID=child
mkdir -p "$TMP/home/.t3/userdata" && cp "$DB" "$TMP/home/.t3/userdata/statev2.sqlite"
check "child found under HOME/.t3 -> deny" block "$Q" HOME="$TMP/home" T3CODE_THREAD_ID=child

echo "== Codex adapter payload =="
for name in request_user_input request_user_input_async; do
    payload='{"hook_event_name":"PreToolUse","session_id":"s","tool_use_id":"c1","tool_name":"'"$name"'","tool_input":{"questions":[{"title":"q"}]}}'
    out="$(printf '%s' "$payload" | env T3M_DB="$DB" T3CODE_THREAD_ID=child CLAUDE_PROJECT_DIR="$HOOKS/../.." RUN_HOOK_CHAIN_RUN_LOG="$TMP/runs.jsonl" bash "$HOOKS/../../.codex/codex-hook-adapter.sh" block-worker-askuserquestion.sh 2>/dev/null)"
    case "$out" in
        *'"permissionDecision":"deny"'*T-parent*) ok "codex $name in a child -> deny JSON" ;;
        *) bad "codex $name in a child - got: $out" ;;
    esac
done

echo "== not a child -> allow, silently =="
rm -f "$LOG"
check "no thread id -> allow" allow "$Q" T3M_DB="$DB" HIMMEL_GUARD_REFUSALS_LOG="$LOG"
t3 "fork -> allow" allow fork
t3 "top-level thread an agent started -> allow" allow agent-top
t3 "main chief thread -> allow" allow main-chief
t3 "thread the operator opened -> allow" allow operator-top
if [ -e "$LOG" ]; then bad "a lookup that answered wrote a log row: $(cat "$LOG")"; else ok "no log row when the lookup answered"; fi

echo "== no answer -> allow, one log row =="
logged() {
    local label="$1"; shift
    rm -f "$LOG"
    check "$label -> allow" allow "$Q" HIMMEL_GUARD_REFUSALS_LOG="$LOG" "$@"
    if [ "$(grep -c '"kind":"lookup-unknown"' "$LOG" 2>/dev/null)" = 1 ] && ! grep -q 'MARKER-TEXT' "$LOG"; then
        ok "$label -> one log row, no message text"
    else
        bad "$label - log: $(cat "$LOG" 2>/dev/null)"
    fi
}
logged "unknown thread" T3M_DB="$DB" T3CODE_THREAD_ID=nobody
logged "missing database" T3M_DB="$TMP/absent.sqlite" T3CODE_THREAD_ID=child
if [ -e "$TMP/absent.sqlite" ]; then bad "the lookup created a database"; else ok "the lookup creates no database"; fi
logged "broken JSON" T3M_DB="$DB" T3CODE_THREAD_ID=broken
logged "payload with no lineage" T3M_DB="$DB" T3CODE_THREAD_ID=no-lineage
cp "$DB" "$TMP/locked.sqlite"
python3 -I -c 'import sqlite3,sys,time
c=sqlite3.connect(sys.argv[1],isolation_level=None); c.execute("BEGIN EXCLUSIVE"); open(sys.argv[2],"w").close(); time.sleep(60)' "$TMP/locked.sqlite" "$TMP/locked.ready" &
LOCKER=$!
i=0; while [ ! -e "$TMP/locked.ready" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i+1)); done
logged "locked database" T3M_DB="$TMP/locked.sqlite" T3CODE_THREAD_ID=child
kill "$LOCKER" 2>/dev/null; LOCKER=""
mkdir -p "$TMP/nopy/lib"
cp "$HOOK" "$TMP/nopy/"; cp "$HOOKS/lib/hook-jq.sh" "$TMP/nopy/lib/"
sed 's/_t3m_bin python3/_t3m_bin python3-absent/' "$HOOKS/t3-maintainer-lib.sh" > "$TMP/nopy/t3-maintainer-lib.sh"
HOOK_REAL="$HOOK"; HOOK="$TMP/nopy/block-worker-askuserquestion.sh"
logged "no python3" T3M_DB="$DB" T3CODE_THREAD_ID=child
HOOK="$HOOK_REAL"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
