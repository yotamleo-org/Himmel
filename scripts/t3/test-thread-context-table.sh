#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2086
# Promise: thread-context-table.sh keeps its legacy outputs byte for byte, adds uncached budget keys and prints no titles.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)" || exit 1
tmp_root="${HIMMEL_TEST_TMPDIR:-${TMPDIR:-${HOME}/himmel_tmp}}"
work="$(mktemp -d "${tmp_root%/}/thread-context-table.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT
export T3_CTX_DB="$work/fixture.db" T3_CTX_CACHE="$work/cache.json" T3_SEND_PROJECT="$work/himmel"
unset T3_CTX_SQLITE3 HIMMEL_T3_CHIEF_TITLES
export HIMMEL_CONFIG_DIR="$work/cfg"
mkdir "$T3_SEND_PROJECT" || exit 1
sqlite3 "$T3_CTX_DB" <<'SQL' || exit 1
CREATE TABLE projection_projects (project_id TEXT PRIMARY KEY, workspace_root TEXT, deleted_at TEXT);
INSERT INTO projection_projects VALUES ('project', '', NULL);
CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, project_id TEXT, title TEXT, active_provider_thread_id TEXT, updated_at TEXT, archived_at TEXT, deleted_at TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT PRIMARY KEY, provider TEXT, driver TEXT, provider_instance_id TEXT, payload_json TEXT, updated_at TEXT DEFAULT '2026-12-01');
CREATE TABLE orchestration_v2_projection_provider_turns (provider_turn_id TEXT PRIMARY KEY, provider_thread_id TEXT, ordinal INTEGER, payload_json TEXT);
CREATE TABLE orchestration_v2_events (sequence INTEGER PRIMARY KEY, thread_id TEXT, event_type TEXT);
INSERT INTO orchestration_v2_events VALUES (1, 't3', 'provider-turn.updated');
CREATE TABLE orchestration_events (
  sequence INTEGER PRIMARY KEY, aggregate_kind TEXT, stream_id TEXT,
  application_event_version INTEGER, event_type TEXT
);
CREATE INDEX idx_orchestration_events_agent_stream_sequence ON orchestration_events(stream_id, sequence)
WHERE application_event_version = 2 AND aggregate_kind = 'thread';
INSERT INTO orchestration_v2_projection_provider_threads (provider_thread_id, provider, driver, provider_instance_id, payload_json) VALUES
  ('1','claudeAgent_worker-docs','claudeAgent','claudeAgent_worker-docs','{}'),
  ('2','claudeAgent_claude_design','claudeAgent','claudeAgent_claude_design','{}'),
  ('3','codex','codex',NULL,'{}'),('4','antigravity','antigravity',NULL,'{}'),
  ('5','grok','grok',NULL,'{}'),('6','codex','codex',NULL,'{}'),('7','codex','codex',NULL,'{}');
INSERT INTO orchestration_v2_projection_threads
  SELECT 't'||provider_thread_id,'project','ACME-1 sample',provider_thread_id,'2026-12-01',
    NULL,NULL,'{"worktreePath":"/shared","modelSelection":{"model":"fixture"}}'
  FROM orchestration_v2_projection_provider_threads;
INSERT INTO orchestration_v2_projection_provider_turns
  SELECT provider_thread_id,provider_thread_id,1,
    json_object('tokenUsage',json_object('usedTokens',CASE provider_thread_id WHEN '2' THEN 400000 ELSE 250000 END + CAST(provider_thread_id AS INTEGER)),
                'turnTokenUsage',json_object('usageStatus',CASE WHEN driver='grok' THEN 'unavailable' ELSE 'available' END))
  FROM orchestration_v2_projection_provider_threads;
SQL
sqlite3 "$T3_CTX_DB" "UPDATE projection_projects SET workspace_root = CAST(X'$(printf '%s' "$T3_SEND_PROJECT" | od -An -v -tx1 | tr -d ' \n')' AS TEXT)" || exit 1
sqlite3 "$T3_CTX_DB" <<'SQL' || exit 1
ALTER TABLE projection_projects ADD COLUMN title TEXT;
ALTER TABLE orchestration_v2_projection_threads ADD COLUMN provider_instance_id TEXT;
ALTER TABLE orchestration_v2_projection_threads ADD COLUMN default_provider TEXT;
ALTER TABLE orchestration_v2_projection_threads ADD COLUMN created_at TEXT;
ALTER TABLE orchestration_v2_projection_provider_threads ADD COLUMN thread_id TEXT;
ALTER TABLE orchestration_v2_projection_provider_turns ADD COLUMN run_attempt_id TEXT;
CREATE TABLE orchestration_v2_projection_runs (run_id TEXT PRIMARY KEY, thread_id TEXT, ordinal INTEGER, provider TEXT, provider_thread_id TEXT, status TEXT, requested_at TEXT, completed_at TEXT, payload_json TEXT, provider_instance_id TEXT);
CREATE TABLE orchestration_v2_projection_turn_items (turn_item_id TEXT PRIMARY KEY, thread_id TEXT, run_id TEXT, provider_thread_id TEXT, ordinal INTEGER, type TEXT, status TEXT, updated_at TEXT, payload_json TEXT);
SQL
sha_before=$(sha256sum "$T3_CTX_DB" | cut -d' ' -f1)
for expected in 'scanned_threads=7 cached_threads=0' 'scanned_threads=0 cached_threads=7'; do
    bash "$HERE/thread-context-table.sh" --json --stats > "$work/rows" 2> "$work/stats" || {
        rc=$?
        cat "$work/stats" >&2
        exit "$rc"
    }
    grep -Fx "$expected" "$work/stats" || exit 1
done
[[ "$sha_before" == "$(sha256sum "$T3_CTX_DB" | cut -d' ' -f1)" ]] || exit 1
jq -e 'length == 7 and
    any(.[]; .thread_id == "t1" and .limit == 400000) and
    any(.[]; .instance_id == "claudeAgent_claude_design" and .limit == 400000) and
    any(.[]; .driver == "grok" and .reread_tokens == "unavailable") and
    ([.[].used_tokens] | unique | length) == 7' "$work/rows" || exit 1
touch "$T3_SEND_PROJECT/chief.md" || exit 1
printf '%s\n' '{"workers":[{"t3_thread":"t2"}]}' > "$T3_SEND_PROJECT/chief.fleet.json" || exit 1
rows=$(bash "$HERE/thread-context-table.sh" --doc "$T3_SEND_PROJECT/chief.md" --over-limit) || exit 1
expected=$'ACME-1\tt2\t2\tclaudeAgent/fixture\tclaude_standard\t400002\t400000\t0'
[[ "$rows" == "$expected" ]] || exit 1

sqlite3 "$T3_CTX_DB" <<'SQL' || exit 1
BEGIN;
UPDATE orchestration_v2_projection_provider_turns
SET payload_json = json_set(payload_json, '$.tokenUsage.usedTokens', 285000)
WHERE provider_turn_id = '3';
INSERT INTO orchestration_events VALUES (2, 'thread', 't3', 2, 'provider-turn.updated');
COMMIT;
INSERT INTO projection_projects (project_id, workspace_root) VALUES ('foreign', '/elsewhere');
INSERT INTO orchestration_v2_projection_threads (thread_id, project_id, title, active_provider_thread_id, updated_at, payload_json) VALUES
  ('foreign-1','foreign','ACME-2 foreign','8','2026-12-01','{}');
INSERT INTO orchestration_v2_projection_provider_threads (provider_thread_id, provider, driver, payload_json)
VALUES ('8', 'codex', 'codex', '{"contextUsage":{"usedTokens":300000}}');
SQL
bash "$HERE/thread-context-table.sh" --json --stats > "$work/rows" 2> "$work/stats" || exit 1
fails=0
if ! grep -Fx 'scanned_threads=1 cached_threads=6' "$work/stats" ||
   ! jq -e 'any(.[]; .thread_id == "t3" and .used_tokens == 285000)' "$work/rows"; then
    printf 'FAIL: projected turn revision did not invalidate its cache entry\n' >&2
    fails=$((fails + 1))
fi
printf '%s\n' '{"workers":[{"t3_thread":"t2"},{"t3_thread":"foreign-1"}]}' > "$T3_SEND_PROJECT/chief.fleet.json" || exit 1
rows=$(bash "$HERE/thread-context-table.sh" --doc "$T3_SEND_PROJECT/chief.md" --over-limit) || exit 1
if [[ "$rows" != "$expected" ]]; then
    printf 'FAIL: fleet entry from a foreign project can wake the chief\n' >&2
    fails=$((fails + 1))
fi
printf '%s\n' '{"workers":[{"t3_thread":"t3"},{"t3_thread":"foreign-1"}]}' > "$work/explicit.fleet.json" || exit 1
rows=$(bash "$HERE/thread-context-table.sh" --doc "$T3_SEND_PROJECT/chief.md" --over-limit --manifest "$work/explicit.fleet.json") || rows=""
if [[ "$rows" != $'ACME-1\tt3\t3\tcodex/fixture\tcodex_worker\t285000\t258400\t0' ]]; then
    printf 'FAIL: explicit fleet manifest did not override the sibling\n' >&2
    fails=$((fails + 1))
fi

mkdir "$work/no-flock" || exit 1
for tool in bash python3 sqlite3 dirname sh cat rm node; do
    bin=$(command -v "$tool") || exit 1
    ln -s "$bin" "$work/no-flock/$tool" || exit 1
done
for expected in 'scanned_threads=7 cached_threads=0' 'scanned_threads=0 cached_threads=7'; do
    if ! PATH="$work/no-flock" T3_CTX_CACHE="$work/portable.json" bash "$HERE/thread-context-table.sh" --json --stats > "$work/rows" 2> "$work/stats" ||
       ! grep -Fx "$expected" "$work/stats" || ! jq -e 'length == 7' "$work/rows"; then
        cat "$work/stats" >&2
        printf 'FAIL: project cache cannot be used without the flock executable\n' >&2
        fails=$((fails + 1))
        break
    fi
done
mkdir "$work/fenced.json.cache-lock" || exit 1
if ! T3_CTX_CACHE="$work/fenced.json" bash "$HERE/thread-context-table.sh" --json --stats > "$work/rows" 2> "$work/stats" ||
   ! grep -Fx 'scanned_threads=7 cached_threads=0' "$work/stats" || ! jq -e 'length == 7' "$work/rows" ||
   [ -e "$work/fenced.json" ]; then
    printf 'FAIL: a lock failure must return fresh rows without writing the cache\n' >&2
    fails=$((fails + 1))
fi
if ! bash "$HERE/thread-context-table.sh" --counts > "$work/counts" 2> "$work/stats" ||
   ! jq -e '.total == 7
        and .byProvider == {claudeAgent: 2, codex: 3, antigravity: 1, grok: 1}
        and .byRole == {claude_worker: 1, claude_standard: 1, codex_worker: 3, antigravity_worker: 1, grok_worker: 1}
        and .byProviderRole.codex == {codex_worker: 3}
        and .byProviderRole.claudeAgent == {claude_worker: 1, claude_standard: 1}' "$work/counts" >/dev/null; then
    cat "$work/counts" >&2
    printf 'FAIL: --counts did not group live threads by provider and role\n' >&2
    fails=$((fails + 1))
fi
sqlite3 "$T3_CTX_DB" "UPDATE orchestration_v2_projection_threads SET archived_at = '2026-12-02', updated_at = '2026-12-02' WHERE thread_id = 't7'" || exit 1
if ! bash "$HERE/thread-context-table.sh" --counts > "$work/counts" 2> "$work/stats" ||
   ! jq -e '.total == 6 and .byProvider.codex == 2' "$work/counts" >/dev/null; then
    printf 'FAIL: --counts counted a settled thread\n' >&2
    fails=$((fails + 1))
fi
if ! T3_CTX_DB="$work/no-such.db" bash "$HERE/thread-context-table.sh" --counts > "$work/counts" 2> "$work/stats" ||
   ! jq -e '.total == 0 and .byProvider == {} and .byRole == {} and .byProviderRole == {}' "$work/counts" >/dev/null; then
    printf 'FAIL: --counts with no database must print zero counts and exit 0\n' >&2
    fails=$((fails + 1))
fi
T3_CTX_SQLITE3="$work/no-sqlite3" bash "$HERE/thread-context-table.sh" --counts > "$work/counts" 2> "$work/stats"
if [ "$?" -ne 3 ]; then
    printf 'FAIL: --counts with a database but no sqlite3 must exit 3, not report zero threads\n' >&2
    fails=$((fails + 1))
fi
bash "$HERE/thread-context-table.sh" --counts --json > "$work/rows" 2> "$work/stats"
if [ "$?" -ne 2 ]; then
    printf 'FAIL: --counts with --json must exit 2\n' >&2
    fails=$((fails + 1))
fi
sqlite3 "$T3_CTX_DB" <<'SQL' || exit 1
UPDATE orchestration_v2_projection_threads SET archived_at = NULL WHERE thread_id = 't7';
INSERT INTO orchestration_v2_projection_runs (run_id, thread_id, ordinal, status, completed_at, payload_json) VALUES
  ('run:t2:3', 't2', 3, 'failed', '2026-12-02T01:00:00Z', '{}'),
  ('run:t2:4', 't2', 4, 'failed', '2026-12-02T00:30:00Z', '{}'),
  ('run:t3:4', 't3', 4, 'failed', '2026-12-02T02:00:00Z', '{}'),
  ('run:t3:5', 't3', 5, 'completed', '2026-12-02T03:00:00Z', '{}'),
  ('run:t5:1', 't5', 1, 'failed', '2026-12-02T04:00:00Z', '{}'),
  ('run%3A:t7:2', 't7', 2, 'failed', '2026-12-02T05:00:00Z', '{}');
INSERT INTO orchestration_v2_projection_turn_items (turn_item_id, run_id, type, payload_json, updated_at) VALUES
  ('i0', 'run:t2:3', 'error', '{"failure":{"class":"provider_error","code":"old"}}', '2026-12-02T00:10:00Z'),
  ('i1', 'run:t2:3', 'error', '{"failure":{"class":"usage_limit","code":"api_error_429","resetAt":"2026-12-03T04:00:00.000Z","message":"SECRET text"}}', '2026-12-02T00:20:00Z'),
  ('i2', 'run:t3:4', 'error', '{"failure":{"class":"provider_error","message":"SECRET text"}}', '2026-12-02T02:00:00Z'),
  ('i3', 'run:t3:5', 'error', '{"failure":{"class":"provider_error","code":"x"}}', '2026-12-02T03:00:00Z'),
  ('i4', 'run:t5:1', 'error', '{"failure":{"class":"bad class\ttab","code":"ok-1","resetAt":"soon"}}', '2026-12-02T04:00:00Z'),
  ('i5', 'run%3A:t7:2', 'error', '{"failure":{"class":"transport_error","code":-32603}}', '2026-12-02T05:00:00Z');
SQL
printf '%s\n' '{"workers":[{"t3_thread":"t2"},{"t3_thread":"t3"},{"t3_thread":"t5"},{"t3_thread":"t7"},{"t3_thread":"foreign-1"}]}' > "$T3_SEND_PROJECT/chief.fleet.json" || exit 1
rows=$(bash "$HERE/thread-context-table.sh" --doc "$T3_SEND_PROJECT/chief.md" --failed) || rows=""
want=$'ACME-1\tt2\tr4\t-\t-\t-\nACME-1\tt2\tr3\tusage_limit\tapi_error_429\t2026-12-03T04:00:00.000Z\nACME-1\tt3\tr4\tprovider_error\t-\t-\nACME-1\tt5\tr1\t-\tok-1\t-\nACME-1\tt7\tr2\ttransport_error\t-32603\t-'
if [[ "$rows" != "$want" ]]; then
    printf '%s\n' "$rows" >&2
    printf 'FAIL: --failed must print one enum-only row per failed run of an owned thread\n' >&2
    fails=$((fails + 1))
fi
if grep -q SECRET <<<"$rows"; then
    printf 'FAIL: --failed leaked message text\n' >&2
    fails=$((fails + 1))
fi
sqlite3 "$T3_CTX_DB" "UPDATE orchestration_v2_projection_threads SET archived_at = '2026-12-03' WHERE thread_id = 't2'" || exit 1
rows=$(bash "$HERE/thread-context-table.sh" --doc "$T3_SEND_PROJECT/chief.md" --failed) || rows=""
if grep -q $'\tt2\t' <<<"$rows"; then
    printf 'FAIL: --failed listed a settled thread\n' >&2
    fails=$((fails + 1))
fi
bash "$HERE/thread-context-table.sh" --failed > "$work/rows" 2> "$work/stats"
if [ "$?" -ne 2 ]; then
    printf 'FAIL: --failed without --doc must exit 2\n' >&2
    fails=$((fails + 1))
fi
T3_CTX_DB="$work/no-such.db" bash "$HERE/thread-context-table.sh" --doc "$T3_SEND_PROJECT/chief.md" --failed > "$work/rows" 2> "$work/stats"
if [ "$?" -ne 3 ]; then
    printf 'FAIL: --failed with no database must exit 3\n' >&2
    fails=$((fails + 1))
fi
tok="ghp_$(printf 'q%.0s' $(seq 1 36))"
bash "$HERE/thread-context-table.sh" --json --doc "$T3_SEND_PROJECT/chief.md" --manifest "$work/$tok.fleet.json" > "$work/rows" 2> "$work/stats"
if [ "$?" -ne 2 ] || grep -q "$tok" "$work/stats" || ! grep -q '\[REDACTED\]' "$work/stats"; then
    cat "$work/stats" >&2
    printf 'FAIL: an error naming a token-shaped path must be redacted on stderr\n' >&2
    fails=$((fails + 1))
fi
export HOME="$work/home" XDG_STATE_HOME="$work/state" T3CODE_HOME="$work/t3home" HANDOVER_DIR="$work/handover"
mkdir -p "$HOME" "$XDG_STATE_HOME" "$T3CODE_HOME/userdata" "$HANDOVER_DIR" || exit 1
printf '%s\n' '{"providerInstances":{"codex_worker":{"driver":"codex"},"codex_alt":{"driver":"codex"},"claudeAgent_x":{"driver":"claudeAgent"}}}' \
    > "$T3CODE_HOME/userdata/settings.json" || exit 1
cat > "$work/builder.py" <<'PY'
import json
import sqlite3
import sys

kind, path, root, out = sys.argv[1:5]
P = "orchestration_v2_projection_"
SCHEMA = f"""
CREATE TABLE projection_projects (project_id TEXT PRIMARY KEY, title TEXT, workspace_root TEXT, deleted_at TEXT);
CREATE TABLE {P}threads (thread_id TEXT PRIMARY KEY, project_id TEXT, title TEXT, active_provider_thread_id TEXT,
  updated_at TEXT, archived_at TEXT, deleted_at TEXT, payload_json TEXT, provider_instance_id TEXT,
  default_provider TEXT, created_at TEXT);
CREATE TABLE {P}provider_threads (provider_thread_id TEXT PRIMARY KEY, thread_id TEXT, provider TEXT, driver TEXT,
  provider_instance_id TEXT, payload_json TEXT, updated_at TEXT);
CREATE TABLE {P}provider_turns (provider_turn_id TEXT PRIMARY KEY, thread_id TEXT, provider_thread_id TEXT,
  run_attempt_id TEXT, ordinal INTEGER, payload_json TEXT);
CREATE TABLE {P}runs (run_id TEXT PRIMARY KEY, thread_id TEXT, ordinal INTEGER, provider TEXT, provider_thread_id TEXT,
  status TEXT, requested_at TEXT, completed_at TEXT, payload_json TEXT, provider_instance_id TEXT);
CREATE TABLE {P}turn_items (turn_item_id TEXT PRIMARY KEY, thread_id TEXT, run_id TEXT, provider_thread_id TEXT,
  ordinal INTEGER, type TEXT, status TEXT, updated_at TEXT, payload_json TEXT);
CREATE TABLE orchestration_events (sequence INTEGER PRIMARY KEY, aggregate_kind TEXT, stream_id TEXT,
  application_event_version INTEGER, event_type TEXT);
"""
db = sqlite3.connect(path)
db.executescript(SCHEMA)
C0 = "2026-11-30T00:00:00.000Z"
UPD = "2026-12-01T00:00:00.000Z"
count = {}


def nxt(key):
    count[key] = count.get(key, 0) + 1
    return count[key]


def project(pid, title, folder):
    db.execute("INSERT INTO projection_projects VALUES (?,?,?,NULL)", (pid, title, folder))


def thread(tid, proj, title, sel, active=None, created=C0, deleted=None, updated=UPD):
    db.execute(f"INSERT INTO {P}threads VALUES (?,?,?,?,?,NULL,?,?,?,?,?)",
               (tid, proj, title, active, updated, deleted, "{}", sel, sel, created))


def pth(pid, tid, driver, inst, created=C0, ctx=None, updated=UPD):
    body = {"createdAt": created}
    if ctx is not None:
        body["contextUsage"] = {"usedTokens": ctx}
    db.execute(f"INSERT INTO {P}provider_threads VALUES (?,?,?,?,?,?,?)",
               (pid, tid, driver, driver, inst, json.dumps(body), updated))


def turn(pid, tid, started, model=None, status="complete", inp=None, cached=None, last=None, used=None,
         effort=None, ek="reasoningEffort", legacy=False):
    n = nxt("turn:" + pid)
    body = {}
    if started is not None:
        body["startedAt"] = started
    if model is not None:
        body["model"] = model
    usage = {}
    if used is not None:
        usage["usedTokens"] = used
    if last is not None:
        usage["inputTokens"] = last
    if usage:
        body["tokenUsage"] = usage
    if status is not None:
        ttu = {"usageStatus": status}
        if inp is not None:
            ttu["inputTokens"] = inp
        if cached is not None:
            ttu["cachedInputTokens"] = cached
        body["turnTokenUsage"] = ttu
    attempt = None
    if effort is not None:
        attempt = f"att-{pid}-{n}"
        options = {"effort": effort} if legacy else [{"id": ek, "value": effort}]
        db.execute(f"INSERT INTO {P}runs VALUES (?,?,?,?,?,?,?,?,?,?)",
                   (f"run-{attempt}", tid, n, "codex", pid, "completed", UPD, UPD,
                    json.dumps({"startedAt": started, "activeAttemptId": attempt,
                                "modelSelection": {"options": options}}), None))
    db.execute(f"INSERT INTO {P}provider_turns VALUES (?,?,?,?,?,?)",
               (f"{pid}-t{n}", tid, pid, attempt, n, json.dumps(body)))


def run(rid, tid, pid, status, started=True):
    n = nxt("run:" + tid)
    body = {"startedAt": UPD} if started else {}
    db.execute(f"INSERT INTO {P}runs VALUES (?,?,?,?,?,?,?,?,?,?)",
               (rid, tid, n, "codex", pid, status, UPD, UPD, json.dumps(body), None))


def item(pid, tid, rid, status, typ="compaction"):
    n = nxt("item")
    db.execute(f"INSERT INTO {P}turn_items VALUES (?,?,?,?,?,?,?,?,?)",
               (f"item-{n}", tid, rid, pid, n, typ, status, UPD, "{}"))


def mk(tid, proj, title, inst, driver="codex", created=C0, deleted=None):
    pid = "p_" + tid
    thread(tid, proj, title, inst, active=pid, created=created, deleted=deleted)
    pth(pid, tid, driver, inst, created=created)
    return pid


project("pm", "himmel", root)
project("p2", "second", "/second")
project("ps", "scratch", "/scratch")

if kind == "ext":
    def ctxthread(tid, title, driver, inst, ctx=None, used=None, proj="pm"):
        pid = mk(tid, proj, title, inst, driver)
        if ctx is not None:
            db.execute(f"UPDATE {P}provider_threads SET payload_json = ? WHERE provider_thread_id = ?",
                       (json.dumps({"createdAt": C0, "contextUsage": {"usedTokens": ctx}}), pid))
        if used is not None:
            turn(pid, tid, UPD, used=used)
        return pid
    ctxthread("cu0", "ACME-50 cursor none", "cursor", "cursor")
    ctxthread("cu190", "ACME-51 cursor 190", "cursor", "cursor", ctx=190000)
    ctxthread("cu210", "ACME-52 cursor 210", "cursor", "cursor", ctx=210000)
    ctxthread("gk170", "ACME-53 grok 170", "grok", "grok", used=170000)
    ctxthread("gk190", "ACME-54 grok 190", "grok", "grok", used=190000)
    ctxthread("cuchief", "ACME-55-chief", "cursor", "cursor", ctx=210000)
    ctxthread("cudes", "ACME-56 design", "cursor", "antigravity_design", ctx=150000)
    ctxthread("cl1", "ACME-57 claude worker", "claudeAgent", "claudeAgent_worker-docs", used=300000)
    ctxthread("cl0", "ACME-58 claude none", "claudeAgent", "claudeAgent")
    for tid, driver, inst in (("agdes", "antigravity", "antigravity_design"), ("agcre", "antigravity", "antigravity_creative"),
                              ("cldes", "claudeAgent", "claudeAgent_design"), ("cxdes", "codex", "codex_design"), ("cxcre", "codex", "codex_creative")):
        ctxthread(tid, "ACME-66 " + tid, driver, inst)
    ctxthread("cx0", "ACME-59 codex none", "codex", "codex")
    ctxthread("ag0", "ACME-60 antigravity none", "antigravity", "antigravity")
    pid = mk("m1", "pm", "ACME-61 m1", "codex")
    turn(pid, "m1", UPD, used=100000)
    turn(pid, "m1", UPD, status=None)
    for rid, st, started in (("m1r1", "completed", True), ("m1r2", "running", True), ("m1r3", "queued", False),
                             ("m1r4", "cancelled", False), ("m1r5", "cancelled", True)):
        run(rid, "m1", pid, st, started)
    pid = mk("m2", "pm", "ACME-62 m2", "codex")
    db.execute(f"UPDATE {P}provider_threads SET payload_json = ? WHERE provider_thread_id = ?",
               (json.dumps({"createdAt": C0, "contextUsage": {"usedTokens": 120000}}), pid))
    turn(pid, "m2", UPD, used=100000)
    turn(pid, "m2", UPD, status=None)
    pid = mk("m3", "pm", "ACME-63 m3", "codex")
    turn(pid, "m3", UPD, used=0)
    thread("cp", "pm", "ACME-64 cp", "codex", active="cp1")
    pth("cp0", "cp", "codex", "codex")
    pth("cp1", "cp", "codex", "codex")
    run("cpr1", "cp", "cp1", "completed")
    run("cpr2", "cp", "cp1", "completed")
    run("cprb", "cp", "cp1", "rolled_back")
    run("cpr0", "cp", "cp0", "completed")
    item("cp1", "cp", "cpr1", "completed")
    item("cp1", "cp", "cpr2", "completed")
    for st in ("failed", "interrupted", "running"):
        item("cp1", "cp", "cpr1", st)
    item("cp1", "cp", "cprb", "completed")
    item("cp1", "cp", "cpr1", "completed", typ="reasoning")
    for _ in range(3):
        item("cp0", "cp", "cpr0", "completed")
    thread("q", "pm", "ACME-65 q", "codex_worker", active="q1")
    pth("q1", "q", "codex", "codex_worker")
    pth("q2", "q", "codex", "codex_worker")
    run("qr1", "q", "q1", "completed")
    run("qr2", "q", "q2", "completed")
    for _ in range(3):
        item("q1", "q", "qr1", "completed")
    item("q2", "q", "qr2", "completed")
    turn("q2", "q", UPD, used=5000)
    ids = [r[0] for r in db.execute(f"SELECT thread_id FROM {P}threads ORDER BY thread_id")]
    json.dump({"workers": [{"doc": f"/x/ACME-{i}-w.md", "t3_thread": t} for i, t in enumerate(ids)]},
              open(out + "/ext.fleet.json", "w"))

db.commit()
PY
fx="$work/fx"
mkdir -p "$fx" || exit 1
python3 -I "$work/builder.py" ext "$work/ext.db" "$T3_SEND_PROJECT" "$fx" || exit 1
on() {
    local name=$1
    shift
    T3_CTX_DB="$work/$name.db" T3_CTX_CACHE="$work/$name.cache.json" bash "$HERE/thread-context-table.sh" "$@"
}
check() {
    local name=$1
    shift
    if ! "$@" > "$work/check.out" 2>&1; then
        printf 'FAIL: %s\n' "$name" >&2
        fails=$((fails + 1))
    fi
}
same() { [[ "$2" == "$3" ]] || { printf 'FAIL: %s\n  want: %s\n  got:  %s\n' "$1" "$3" "$2" >&2; fails=$((fails + 1)); }; }

check P40 bash -c '! sqlite3 "$1" "SELECT name FROM pragma_table_info('"'"'orchestration_v2_projection_provider_threads'"'"')" | grep -qx created_at' _ "$work/ext.db"

sqlite3 "$work/ext.db" "UPDATE projection_projects SET workspace_root = CAST(X'$(printf '%s' "$T3_SEND_PROJECT" | od -An -v -tx1 | tr -d ' \n')' AS TEXT) WHERE project_id = 'pm'" || exit 1
golden_table=$(cat <<'GOLD'
ticket	thread_id	provider_thread_id	driver	instance_id	model	role	used_tokens	limit	threshold	turns	reread_tokens	settled
ACME-60	ag0	p_ag0	antigravity	antigravity	unknown	antigravity_worker	0	500000	-	0	0	False
ACME-66	agcre	p_agcre	antigravity	antigravity_creative	unknown	antigravity_worker	0	500000	-	0	0	False
ACME-66	agdes	p_agdes	antigravity	antigravity_design	unknown	antigravity_worker	0	500000	-	0	0	False
ACME-58	cl0	p_cl0	claudeAgent	claudeAgent	unknown	claude_standard	0	400000	-	0	0	False
ACME-57	cl1	p_cl1	claudeAgent	claudeAgent_worker-docs	unknown	claude_worker	300000	400000	-	1	0	False
ACME-66	cldes	p_cldes	claudeAgent	claudeAgent_design	unknown	claude_standard	0	400000	-	0	0	False
ACME-64	cp	cp1	codex	codex	unknown	codex_worker	0	258400	-	0	0	False
ACME-50	cu0	p_cu0	cursor	cursor	unknown	default	0	200000	-	0	0	False
ACME-51	cu190	p_cu190	cursor	cursor	unknown	default	190000	200000	-	0	0	False
ACME-52	cu210	p_cu210	cursor	cursor	unknown	default	210000	200000	-	0	0	False
ACME-55	cuchief	p_cuchief	cursor	cursor	unknown	chief	210000	450000	-	0	0	False
ACME-56	cudes	p_cudes	cursor	antigravity_design	unknown	default	150000	200000	-	0	0	False
ACME-59	cx0	p_cx0	codex	codex	unknown	codex_worker	0	258400	-	0	0	False
ACME-66	cxcre	p_cxcre	codex	codex_creative	unknown	codex_worker	0	258400	-	0	0	False
ACME-66	cxdes	p_cxdes	codex	codex_design	unknown	codex_worker	0	258400	-	0	0	False
ACME-53	gk170	p_gk170	grok	grok	unknown	grok_worker	170000	180000	-	1	0	False
ACME-54	gk190	p_gk190	grok	grok	unknown	grok_worker	190000	180000	-	1	0	False
ACME-61	m1	p_m1	codex	codex	unknown	codex_worker	0	258400	-	2	0	False
ACME-62	m2	p_m2	codex	codex	unknown	codex_worker	120000	258400	-	2	0	False
ACME-63	m3	p_m3	codex	codex	unknown	codex_worker	0	258400	-	1	0	False
ACME-65	q	q1	codex	codex_worker	unknown	codex_worker	0	258400	-	0	0	False
GOLD
)
golden_counts=$(cat <<'GOLD'
{"total": 21, "byProvider": {"antigravity": 3, "claudeAgent": 3, "codex": 8, "cursor": 5, "grok": 2}, "byRole": {"antigravity_worker": 3, "claude_standard": 2, "claude_worker": 1, "codex_worker": 8, "default": 4, "chief": 1, "grok_worker": 2}, "byProviderRole": {"antigravity": {"antigravity_worker": 3}, "claudeAgent": {"claude_standard": 2, "claude_worker": 1}, "codex": {"codex_worker": 8}, "cursor": {"default": 4, "chief": 1}, "grok": {"grok_worker": 2}}}
GOLD
)
golden_over=$(cat <<'GOLD'
ACME-52	cu210	p_cu210	cursor/unknown	default	210000	200000	0
ACME-54	gk190	p_gk190	grok/unknown	grok_worker	190000	180000	0
GOLD
)
golden_json=$(cat <<'GOLD'
[{"thread_id":"ag0","updated_at":"2026-12-01T00:00:00.000Z","provider_thread_id":"p_ag0","driver":"antigravity","instance_id":"antigravity","settled":false,"used_tokens":0,"threshold":null,"model":"unknown","turns":0,"reread_tokens":0,"ticket":"ACME-60","role":"antigravity_worker","limit":500000},{"thread_id":"agcre","updated_at":"2026-12-01T00:00:00.000Z","provider_thread_id":"p_agcre","driver":"antigravity","instance_id":"antigravity_creative","settled":false,"used_tokens":0,"threshold":null,"model":"unknown","turns":0,"reread_tokens":0,"ticket":"ACME-66","role":"antigravity_worker","limit":500000},{"thread_id":"agdes","updated_at":"2026-12-01T00:00:00.000Z","provider_thread_id":"p_agdes","driver":"antigravity","instance_id":"antigravity_design","settled":false,"used_tokens":0,"threshold":null,"model":"unknown","turns":0,"reread_tokens":0,"ticket":"ACME-66","role":"antigravity_worker","limit":500000},{"thread_id":"cl0","updated_at":"2026-12-01T00:00:00.000Z","provider_thread_id":"p_cl0","driver":"claudeAgent","instance_id":"claudeAgent","settled":false,"used_tokens":0,"threshold":null,"model":"unknown","turns":0,"reread_tokens":0,"ticket":"ACME-58","role":"claude_standard","limit":400000},{"thread_id":"cl1","updated_at":"2026-12-01T00:00:00.000Z","provider_thread_id":"p_cl1","driver":"claudeAgent","instance_id":"claudeAgent_worker-docs","settled":false,"used_tokens":300000,"threshold":null,"model":"unknown","turns":1,"reread_tokens":0,"ticket":"ACME-57","role":"claude_worker","limit":400000},{"thread_id":"cldes","updated_at":"2026-12-01T00:00:00.000Z","provider_thread_id":"p_cldes","driver":"claudeAgent","instance_id":"claudeAgent_design","settled":false,"used_tokens":0,"threshold":null,"model":"unknown","turns":0,"reread_tokens":0,"ticket":"ACME-66","role":"claude_standard","limit":400000},{"thread_id":"cp","updated_at":"2026-12-01T00:00:00.000Z","provider_thread_id":"cp1","driver":"codex","instance_id":"codex","settled":false,"used_tokens":0,"threshold":null,"model":"unknown","turns":0,"reread_tokens":0,"ticket":"ACME-64","role":"codex_worker","limit":258400},{"thread_id":"cu0","updated_at":"2026-12-01T00:00:00.000Z","provider_thread_id":"p_cu0","driver":"cursor","instance_id":"cursor","settled":false,"used_tokens":0,"threshold":null,"model":"unknown","turns":0,"reread_tokens":0,"ticket":"ACME-50","role":"default","limit":200000},{"thread_id":"cu190","updated_at":"2026-12-01T00:00:00.000Z","provider_thread_id":"p_cu190","driver":"cursor","instance_id":"cursor","settled":false,"used_tokens":190000,"threshold":null,"model":"unknown","turns":0,"reread_tokens":0,"ticket":"ACME-51","role":"default","limit":200000},{"thread_id":"cu210","updated_at":"2026-12-01T00:00:00.000Z","provider_thread_id":"p_cu210","driver":"cursor","instance_id":"cursor","settled":false,"used_tokens":210000,"threshold":null,"model":"unknown","turns":0,"reread_tokens":0,"ticket":"ACME-52","role":"default","limit":200000},{"thread_id":"cuchief","updated_at":"2026-12-01T00:00:00.000Z","provider_thread_id":"p_cuchief","driver":"cursor","instance_id":"cursor","settled":false,"used_tokens":210000,"threshold":null,"model":"unknown","turns":0,"reread_tokens":0,"ticket":"ACME-55","role":"chief","limit":450000},{"thread_id":"cudes","updated_at":"2026-12-01T00:00:00.000Z","provider_thread_id":"p_cudes","driver":"cursor","instance_id":"antigravity_design","settled":false,"used_tokens":150000,"threshold":null,"model":"unknown","turns":0,"reread_tokens":0,"ticket":"ACME-56","role":"default","limit":200000},{"thread_id":"cx0","updated_at":"2026-12-01T00:00:00.000Z","provider_thread_id":"p_cx0","driver":"codex","instance_id":"codex","settled":false,"used_tokens":0,"threshold":null,"model":"unknown","turns":0,"reread_tokens":0,"ticket":"ACME-59","role":"codex_worker","limit":258400},{"thread_id":"cxcre","updated_at":"2026-12-01T00:00:00.000Z","provider_thread_id":"p_cxcre","driver":"codex","instance_id":"codex_creative","settled":false,"used_tokens":0,"threshold":null,"model":"unknown","turns":0,"reread_tokens":0,"ticket":"ACME-66","role":"codex_worker","limit":258400},{"thread_id":"cxdes","updated_at":"2026-12-01T00:00:00.000Z","provider_thread_id":"p_cxdes","driver":"codex","instance_id":"codex_design","settled":false,"used_tokens":0,"threshold":null,"model":"unknown","turns":0,"reread_tokens":0,"ticket":"ACME-66","role":"codex_worker","limit":258400},{"thread_id":"gk170","updated_at":"2026-12-01T00:00:00.000Z","provider_thread_id":"p_gk170","driver":"grok","instance_id":"grok","settled":false,"used_tokens":170000,"threshold":null,"model":"unknown","turns":1,"reread_tokens":0,"ticket":"ACME-53","role":"grok_worker","limit":180000},{"thread_id":"gk190","updated_at":"2026-12-01T00:00:00.000Z","provider_thread_id":"p_gk190","driver":"grok","instance_id":"grok","settled":false,"used_tokens":190000,"threshold":null,"model":"unknown","turns":1,"reread_tokens":0,"ticket":"ACME-54","role":"grok_worker","limit":180000},{"thread_id":"m1","updated_at":"2026-12-01T00:00:00.000Z","provider_thread_id":"p_m1","driver":"codex","instance_id":"codex","settled":false,"used_tokens":0,"threshold":null,"model":"unknown","turns":2,"reread_tokens":0,"ticket":"ACME-61","role":"codex_worker","limit":258400},{"thread_id":"m2","updated_at":"2026-12-01T00:00:00.000Z","provider_thread_id":"p_m2","driver":"codex","instance_id":"codex","settled":false,"used_tokens":120000,"threshold":null,"model":"unknown","turns":2,"reread_tokens":0,"ticket":"ACME-62","role":"codex_worker","limit":258400},{"thread_id":"m3","updated_at":"2026-12-01T00:00:00.000Z","provider_thread_id":"p_m3","driver":"codex","instance_id":"codex","settled":false,"used_tokens":0,"threshold":null,"model":"unknown","turns":1,"reread_tokens":0,"ticket":"ACME-63","role":"codex_worker","limit":258400},{"thread_id":"q","updated_at":"2026-12-01T00:00:00.000Z","provider_thread_id":"q1","driver":"codex","instance_id":"codex_worker","settled":false,"used_tokens":0,"threshold":null,"model":"unknown","turns":0,"reread_tokens":0,"ticket":"ACME-65","role":"codex_worker","limit":258400}]
GOLD
)
same TC0b-table "$(on ext --table)" "$golden_table"
same TC0b-counts "$(on ext --counts)" "$golden_counts"
same TC0b-over-limit "$(on ext --doc "$T3_SEND_PROJECT/chief.md" --manifest "$fx/ext.fleet.json" --over-limit)" "$golden_over"
same TC0b-json "$(on ext --json | jq -c 'map(del(.budget_role, .budget_limit, .instance, .context_known, .compactions, .executed_runs))')" "$golden_json"

on ext --json > "$work/ext.json" || fails=$((fails + 1))
R='def r(i): .[] | select(.thread_id == i);'
check TC1 jq -e "$R"'(r("cu0") | .budget_role == "grok_worker" and .budget_limit == 180000 and .role == "default" and .limit == 200000)
    and (r("cu210") | .budget_role == "grok_worker" and .role == "default")
    and (r("cuchief") | .budget_role == "chief" and .budget_limit == 450000)
    and (r("cudes") | .budget_role == "grok_worker" and .budget_limit == 180000 and .role == "default")
    and (r("gk190") | .budget_role == "grok_worker" and .role == "grok_worker")
    and (r("cl1") | .budget_role == .role and .role == "claude_worker" and .budget_limit == 400000)' "$work/ext.json"
check TC1-ui jq -e "$R"'([r("agdes", "agcre", "cldes", "cxdes", "cxcre") | [.role, .limit]]
    == [["antigravity_worker",500000],["antigravity_worker",500000],["claude_standard",400000],["codex_worker",258400],["codex_worker",258400]])' "$work/ext.json"

cldes() { HIMMEL_CONFIG_DIR="$1" on ext --json 2> "$1/err" | jq -c '.[] | select(.thread_id == "cldes") | [.role, .limit, .budget_limit]'; }
local_cfg() { mkdir -p "$work/$1" && printf '%s\n' "$2" > "$work/$1/plugin-profiles.local.json" || exit 1; }
local_cfg local-raise '{"profiles":{"design":{"contextMode":"1m","autocompact":1000000}},"t3RoleLimits":{"design":900000}}'
same TC1-raise "$(cldes "$work/local-raise")" '["claude_standard",1000000,1000000]'
check TC1-deprecation grep -q 't3RoleLimits.design in plugin-profiles.local.json is deprecated' "$work/local-raise/err"
local_cfg local-1m '{"profiles":{"design":{"contextMode":"1m"}}}'
same TC1-raise-1m "$(cldes "$work/local-1m")" '["claude_standard",1000000,1000000]'
local_cfg local-lower '{"t3RoleLimits":{"claude_standard":150000}}'
same TC1-lower "$(cldes "$work/local-lower")" '["claude_standard",150000,150000]'
local_cfg local-bad '{bad'
for body in '{bad' '{"t3RoleLimits":{"claude_standard":0}}'; do
    local_cfg local-bad "$body"
    HIMMEL_CONFIG_DIR="$work/local-bad" on ext --json > /dev/null 2> "$work/local-bad/err"
    same "TC1-invalid rc $body" "$?" 2
    check "TC1-invalid says why $body" grep -q 'thread-context-table: .*local override' "$work/local-bad/err"
done

check TC2 jq -e "$R"'(r("m1") | .context_known == false and .used_tokens == 0 and .instance == "codex")
    and (r("m2") | .context_known == true and .used_tokens == 120000)
    and (r("m3") | .context_known == true and .used_tokens == 0)
    and (r("cu190") | .context_known == true)
    and ([r("cu0", "cl0", "cx0", "ag0") | .context_known] == [false, false, false, false])
    and (r("m1") | .executed_runs == 3)' "$work/ext.json"
check TC3 jq -e "$R"'(r("cp") | .compactions == 2 and .provider_thread_id == "cp1")' "$work/ext.json"

on ext --json --stats > "$work/ext.json" 2> "$work/stats" || fails=$((fails + 1))
sq() { sqlite3 "$work/ext.db" "$1" || exit 1; }
sq "INSERT INTO orchestration_v2_projection_turn_items VALUES ('item-new','cp','cpr2','cp1',99,'compaction','completed','x','{}')"
on ext --json --stats > "$work/ext.json" 2> "$work/stats"
check TC4-raise jq -e "$R"'(r("cp") | .compactions == 3)' "$work/ext.json"
check TC4-cached grep -q '^scanned_threads=0 ' "$work/stats"
on ext --doc "$T3_SEND_PROJECT/chief.md" --manifest "$fx/ext.fleet.json" --json > "$work/doc.json"
check TC4-doc jq -e "$R"'(r("cp") | .compactions == 3)' "$work/doc.json"
sq "UPDATE orchestration_v2_projection_runs SET status = 'rolled_back' WHERE run_id = 'cpr2'"
on ext --json > "$work/ext.json"
check TC4-lower jq -e "$R"'(r("cp") | .compactions == 1)' "$work/ext.json"
before=$(jq '[.[] | select(.thread_id == "cp")][0].executed_runs' "$work/ext.json")
sq "INSERT INTO orchestration_v2_projection_runs VALUES ('cprz','cp',9,'codex','cp1','completed','x','x','{\"startedAt\":\"x\"}',NULL)"
on ext --json > "$work/ext.json"
on ext --doc "$T3_SEND_PROJECT/chief.md" --manifest "$fx/ext.fleet.json" --json > "$work/doc.json"
check TC4-runs jq -e --argjson b "$before" "$R"'(r("cp") | .executed_runs == ($b + 1))' "$work/ext.json"
check TC4-runs-doc jq -e --argjson b "$before" "$R"'(r("cp") | .executed_runs == ($b + 1))' "$work/doc.json"

printf '%s\n' '{"workers":[{"doc":"/x/ACME-1-q.md","t3_thread":"q"}]}' > "$fx/q.fleet.json"
rm -f "$work/wrap.calls"
cat > "$work/sqlite-wrap.sh" <<WRAP
#!/usr/bin/env bash
echo call >> "$work/wrap.calls"
out=\$(sqlite3 "\$@"); rc=\$?
[ "\$(wc -l < "$work/wrap.calls")" -eq 1 ] && sqlite3 "$work/ext.db" "UPDATE orchestration_v2_projection_threads SET active_provider_thread_id = 'q2' WHERE thread_id = 'q'"
printf '%s\n' "\$out"
exit \$rc
WRAP
chmod +x "$work/sqlite-wrap.sh"
T3_CTX_SQLITE3="$work/sqlite-wrap.sh" on ext --doc "$T3_SEND_PROJECT/chief.md" --manifest "$fx/q.fleet.json" --json > "$work/doc.json"
check TC4b-first jq -e '.[0] | .provider_thread_id == "q1" and .compactions == 3 and .instance == "codex_worker"' "$work/doc.json"
same TC4b-calls "$(wc -l < "$work/wrap.calls" | tr -d " ")" 1
on ext --doc "$T3_SEND_PROJECT/chief.md" --manifest "$fx/q.fleet.json" --json > "$work/doc.json"
check TC4b-next jq -e '.[0] | .provider_thread_id == "q2" and .compactions == 1 and .context_known == true' "$work/doc.json"
on ext --json > "$work/ext.json"
while IFS=$'\t' read -r pth comp ex; do
    want=$(sqlite3 "$work/ext.db" "SELECT (SELECT COUNT(*) FROM orchestration_v2_projection_turn_items i LEFT JOIN orchestration_v2_projection_runs r ON r.run_id = i.run_id WHERE i.provider_thread_id = '$pth' AND i.type = 'compaction' AND i.status = 'completed' AND COALESCE(r.status, '') <> 'rolled_back'), (SELECT COUNT(*) FROM orchestration_v2_projection_runs WHERE provider_thread_id = '$pth' AND status <> 'queued' AND payload_json ->> '\$.startedAt' IS NOT NULL)")
    [[ "$want" == "$comp|$ex" ]] || { printf 'FAIL: keys for %s are %s|%s, direct %s\n' "$pth" "$comp" "$ex" "$want" >&2; fails=$((fails + 1)); }
done < <(jq -r '.[] | select(.provider_thread_id != null) | [.provider_thread_id, .compactions, .executed_runs] | @tsv' "$work/ext.json")

sqlite3 "$work/ext.db" "UPDATE orchestration_v2_projection_threads SET title = COALESCE(title, '') || ' SECRET-TITLE-MARKER'" || exit 1
{ on ext --json; on ext --table; } > "$work/titles.out" 2>&1
check TC12-no-title bash -c '! grep -q SECRET-TITLE-MARKER "$1" && grep -q codex "$1"' _ "$work/titles.out"

sqlite3 "$work/one.db" <<'SQL' || exit 1
CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, project_id TEXT, title TEXT, active_provider_thread_id TEXT, updated_at TEXT, archived_at TEXT, deleted_at TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT PRIMARY KEY, provider TEXT, driver TEXT, provider_instance_id TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_provider_turns (provider_turn_id TEXT PRIMARY KEY, provider_thread_id TEXT, ordinal INTEGER, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_runs (run_id TEXT PRIMARY KEY, thread_id TEXT, provider_thread_id TEXT, status TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_turn_items (turn_item_id TEXT PRIMARY KEY, run_id TEXT, provider_thread_id TEXT, type TEXT, status TEXT);
INSERT INTO orchestration_v2_projection_threads VALUES
  ('sa','elsewhere','sub-chief a','pa-new','2026-12-01',NULL,NULL,'{}'),
  ('nf','elsewhere','sub-chief b','pn','2026-12-01',NULL,NULL,'{}'),
  ('un','elsewhere','sub-chief c','pu','2026-12-01',NULL,NULL,'{}');
INSERT INTO orchestration_v2_projection_provider_threads VALUES
  ('pa-old','claudeAgent','claudeAgent',NULL,'{}'),('pa-new','claudeAgent','claudeAgent',NULL,'{}'),
  ('pn','grok','grok',NULL,'{}'),('pu','codex','codex',NULL,'{}');
INSERT INTO orchestration_v2_projection_provider_turns VALUES
  ('o1','pa-old',1,'{"tokenUsage":{"usedTokens":91000}}'),
  ('a1','pa-new',1,'{"tokenUsage":{"usedTokens":41000}}'),
  ('a2','pa-new',2,'{"tokenUsage":{"usedTokens":52000}}'),
  ('a3','pa-new',3,'{"tokenUsage":{"usedTokens":63000}}'),
  ('n1','pn',1,'{"turnTokenUsage":{"usageStatus":"unavailable"}}'),
  ('u1','pu',1,'{"tokenUsage":{"usedTokens":30000},"turnTokenUsage":{"usageStatus":"unavailable"}}'),
  ('u2','pu',2,'{"tokenUsage":{"usedTokens":35000},"turnTokenUsage":{"usageStatus":"unavailable"}}');
SQL
on one --thread sa --json > "$work/one.json" 2> "$work/one.err"
check TC16-one-row jq -e 'type == "object" and .thread_id == "sa" and .used_tokens == 63000 and .first_used_tokens == 41000
    and .turns == 3 and .context_known == 1' "$work/one.json"
check TC16-no-title bash -c '! grep -qF "sub-chief" "$1"' _ "$work/one.json"
on one --thread=sa --json > "$work/equals.json" 2> "$work/one.err"
check TC16-thread-equals cmp "$work/one.json" "$work/equals.json"
on one --thread nf --json > "$work/one.json" 2> "$work/one.err"
check TC16-no-figure jq -e '.context_known == 0 and .used_tokens == null and .first_used_tokens == null and .turns == 1' "$work/one.json"
on one --thread un --json > "$work/one.json" 2> "$work/one.err"
check TC16-unavailable-with-figure jq -e '.context_known == 1 and .used_tokens == 35000 and .first_used_tokens == 30000' "$work/one.json"
on one --thread nosuch --json > "$work/one.json" 2> "$work/one.err"
same TC16-unknown-thread "$?:$(wc -c < "$work/one.json")" "5:0"
on one --thread sa > /dev/null 2>&1
same TC16-needs-json "$?" 2
on one --thread sa --json --counts > /dev/null 2>&1
same TC16-not-with-counts "$?" 2
: > "$work/empty.db"
on empty --thread sa --json > "$work/one.json" 2> "$work/one.err"
same TC16-query-failed "$?:$(wc -c < "$work/one.json")" "2:0"
same TC16-query-diagnostic "$(cat "$work/one.err")" "thread-context-table: SQLite query failed for --thread"

T3_CTX_SQLITE3="echo" on one --thread sa --json > "$work/one.json" 2> "$work/one.err"
same TC16-malformed-json "$?:$(wc -c < "$work/one.json")" "2:0"
same TC16-malformed-diagnostic "$(cat "$work/one.err")" "thread-context-table: SQLite query failed for --thread"

exit "$fails"
