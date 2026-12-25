#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2086
# Promise: thread-context-table.sh keeps its legacy outputs byte for byte, adds uncached budget keys, and its read-only audit modes print no titles.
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


def hour(h, m=5, day=1):
    return f"2026-12-{day:02d}T{h:02d}:{m:02d}:00.000Z"


def full(pid, tid, started, model, effort="high", **kw):
    turn(pid, tid, started, model=model, inp=10, cached=5, last=10, effort=effort, **kw)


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

elif kind == "win":
    pid = mk("a1", "pm", "ACME-31 impl", "codex")
    full(pid, "a1", "2026-11-30T23:59:59.999Z", "gpt-a")
    turn(pid, "a1", "2026-12-01T00:00:00.000Z", model="gpt-a", inp=50, cached=0, last=50, effort="high")
    turn(pid, "a1", hour(1, 10), model="gpt-a", inp=100, cached=90, last=50, effort="high")
    turn(pid, "a1", hour(1, 40), model="gpt-a", inp=200, cached=100, last=100, effort="high")
    turn(pid, "a1", hour(2), model="gpt-a", status="unavailable", effort="high")
    full(pid, "a1", "2026-12-02T00:00:00.000Z", "gpt-a")
    turn(pid, "a1", None, model="gpt-a", inp=1, cached=1, last=1, effort="high")
    turn(pid, "a1", None, model="gpt-a", inp=1, cached=1, last=1, effort="high")
    pid = mk("b1", "pm", "ACME-32 doc", "claudeAgent_worker-docs", "claudeAgent")
    turn(pid, "b1", hour(3, 0), model="claude-b", inp=1000, cached=800, last=500, effort="low", ek="effort")
    turn(pid, "b1", hour(3, 30), model="claude-b", inp=600, cached=300, last=300, effort="low", ek="effort")
    pid = mk("c1", "pm", "ACME-33 odd", "codex")
    turn(pid, "c1", hour(4, 0), model="gpt\tx\ny", inp=10, cached=5, last=10, effort="hi\tgh")
    turn(pid, "c1", hour(4, 10), inp=20, cached=10, last=20)
    pid = mk("n1", "pm", "ACME-34 new", "codex", created="2026-12-01T13:00:00.000Z")
    full(pid, "n1", hour(14), "gpt-n")
    thread("n2", "pm", "ACME-35 old", "codex", active="p_n2b")
    pth("p_n2a", "n2", "codex", "codex")
    pth("p_n2b", "n2", "codex", "codex", created="2026-12-01T15:00:00.000Z")
    full("p_n2a", "n2", hour(10), "gpt-n2")
    full("p_n2b", "n2", hour(16), "gpt-n2b")
    pid = mk("i1", "pm", "ACME-36 alt", "codex_alt")
    full(pid, "i1", hour(5), "gpt-i")
    pid = mk("s1", "ps", "scratch work", "codex")
    full(pid, "s1", hour(5, 30), "gpt-s")
    pid = mk("p2t", "p2", "second proj", "codex")
    full(pid, "p2t", hour(5, 40), "gpt-p2")
    pid = mk("X", "pm", "ACME-37 x", "codex")
    turn(pid, "X", hour(6, 0), model="gpt-7", inp=100, cached=90, last=100, effort="med")
    turn(pid, "X", hour(6, 20), model="gpt-7", inp=1000, last=1000, effort="med")
    pid = mk("X2", "pm", "ACME-37 x2", "codex")
    turn(pid, "X2", hour(7, 0), model="gpt-7xy", inp=100, cached=90, last=100)
    pid = mk("Y", "pm", "ACME-37 y", "codex")
    turn(pid, "Y", hour(7, 0), model="gpt-7xy", inp=400, cached=200, last=0)
    for t in ("U", "V"):
        pid = mk(t, "pm", "ACME-37 " + t, "codex")
        turn(pid, t, hour(8, 0), model="gpt-7uv", inp=104, cached=50, last=100)
    pid = mk("W", "pm", "ACME-37 w", "codex")
    turn(pid, "W", hour(9, 0), model="gpt-7u", status="unavailable")
    pid = mk("Z", "pm", "ACME-37 z", "codex")
    turn(pid, "Z", hour(9, 0), model="gpt-7z", inp=100, cached=0, last=100)
    pid = mk("Pp", "pm", "ACME-37 p", "codex")
    turn(pid, "Pp", hour(9, 0), model="gpt-7p", inp=100, last=100)
    for i in range(5):
        pid = mk(f"R{i}", "pm", f"ACME-40 review {i}", "codex")
        for h in range(i * 4, i * 4 + 4):
            full(pid, f"R{i}", hour(h), "gpt-8")
        pid = mk(f"K{i}", "pm", f"ACME-41 impl {i}", "codex")
        for h in (range(16) if i == 0 else [16 + i]):
            full(pid, f"K{i}", hour(h), "gpt-8")
    thread("rot", "pm", "ACME-42 rot", "codex", active="rot_b")
    pth("rot_a", "rot", "claudeAgent", "claudeAgent")
    pth("rot_b", "rot", "codex", "codex")
    full("rot_a", "rot", hour(10, 0), "gpt-9", effort="low", ek="effort")
    full("rot_b", "rot", hour(10, 10), "gpt-9", effort="low")
    pid = mk("lg", "pm", "ACME-43 legacy", "codex")
    turn(pid, "lg", hour(10, 20), model="gpt-lg", inp=10, cached=5, last=10, effort="high", legacy=True)
    pop = []
    for tid, key in (("PE1", "ACME-2"), ("PE2", "ACME-4"), ("PE3", "ACME-6"), ("PE4", "ACME-8"),
                     ("PO1", "ACME-3"), ("PO2", "ACME-5"), ("PO3", "ACME-7"), ("PK", "-")):
        pid = mk(tid, "pm", f"ACME-44 {tid}", "codex")
        full(pid, tid, hour(12), "gpt-10")
        pop.append((tid, key))
    for tid, key in (("PEm", "ACME-10"), ("POm", "ACME-11")):
        pid = mk(tid, "pm", f"ACME-44 {tid}", "codex")
        full(pid, tid, hour(13, 5), "gpt-10")
        if tid == "POm":
            pth("p_POm2", tid, "codex", "codex")
            full("p_POm2", tid, hour(13, 35), "claude-10", effort="low", ek="effort")
        else:
            full(pid, tid, hour(13, 35), "claude-10", effort="low", ek="effort")
        pop.append((tid, key))
    pid = mk("nf", "pm", "ACME-13-implementation", "codex")
    full(pid, "nf", hour(12), "gpt-10")
    for i in range(20):
        tid = f"Q{i}"
        pid = mk(tid, "pm", f"ACME-45 {tid}", "codex")
        full(pid, tid, hour(14), "gpt-10b")
        pop.append((tid, f"ACME-{100 + i}"))
    open(out + "/pop.tsv", "w").write("".join(f"{t}\t{k}\n" for t, k in pop))
    pid = mk("zt", "p2", "zero turn", "codex_worker", created="2026-12-01T08:00:00.000Z")
    pid = mk("idl", "pm", "ACME-46 idle", "codex_worker", created="2026-11-20T00:00:00.000Z")
    db.execute(f"UPDATE {P}threads SET updated_at = '2026-11-25T00:00:00.000Z' WHERE thread_id = 'idl'")
    thread("sn", "pm", "ACME-47 selected only", "codex_worker")
    thread("sa", "pm", "ACME-48 moved", "codex_worker", active="sa_c")
    pth("sa_w", "sa", "codex", "codex_worker")
    pth("sa_c", "sa", "codex", "codex")
    thread("ro", "pm", "ACME-49 rotated", "codex_worker", active="ro_new")
    pth("ro_old", "ro", "codex", "codex_worker")
    pth("ro_new", "ro", "codex", "codex_worker")
    full("ro_old", "ro", hour(9, 0), "gpt-inv")
    full("ro_new", "ro", hour(10, 0), "gpt-inv")
    pid = mk("un", "pm", "ACME-50 untimed", "codex_worker")
    turn(pid, "un", None, model="gpt-inv", inp=1, cached=1, last=1)
    pid = mk("cxo", "pm", "ACME-51 codex only", "codex")
    full(pid, "cxo", hour(9, 30), "gpt-inv")
    pid = mk("sec", "p2", "SECRET-TITLE-MARKER\tmid\nend", "codex_worker")
    full(pid, "sec", hour(11), "gpt-inv")
    pid = mk("sp", "pm", "ACME-52 spaced", "codex worker")
    full(pid, "sp", hour(11, 30), "gpt-inv")

elif kind == "roster":
    def man(d, name, rows):
        import os
        os.makedirs(d, exist_ok=True)
        json.dump({"workers": rows}, open(f"{d}/{name}.fleet.json", "w"))
    def row(doc, thread, **kw):
        return {"doc": f"/x/{doc}", "t3_thread": thread, **kw}
    base = out
    man(f"{base}/r1", "m1", [row("acme-5-impl.md", "thr-a"), row("notes.md", "thr-b"),
                             row("ACME-7-x.md", "pending"), row("ACME-8-x.md", "thr-c", t3_kind="ask")])
    man(f"{base}/r1/sub", "m2", [row("acme-5-impl.md", "thr-a"), row("ACME-9-x.md", "bad id!")])
    man(f"{base}/r2", "m1", [row("ACME-5-a.md", "thr-a")])
    man(f"{base}/r2", "m2", [row("ACME-6-b.md", "thr-a")])
    import os
    os.makedirs(f"{base}/r3", exist_ok=True)
    open(f"{base}/r3/trunc.fleet.json", "w").write('{"workers": [')
    os.makedirs(f"{base}/r4", exist_ok=True)
    open(f"{base}/r4/str.fleet.json", "w").write('{"workers": "x"}')
    os.makedirs(f"{base}/r5", exist_ok=True)
    open(f"{base}/r5/legs.fleet.json", "w").write(json.dumps({"legs": [row("ACME-12-l.md", "thr-l")]}))
    man(f"{base}/S1", "m1", [row("ACME-4-e2.md", "e2"), row("ACME-2-e1.md", "e1")])
    man(f"{base}/S2", "m1", [row("ACME-2-e1.md", "e1")])
    man(f"{base}/S3", "m1", [row("ACME-1-f1.md", "f1"), row("ACME-2-x1.md", "x1"), row("ACME-3-h2.md", "h2")])
    man(f"{base}/S4", "m1", [row("ACME-4-w1.md", "w1")])
    os.makedirs(f"{base}/r6/real", exist_ok=True)
    man(f"{base}/r6/real", "m1", [row("ACME-4-z.md", "thr-z")])
    os.symlink(f"{base}/r6/real/m1.fleet.json", f"{base}/r6/link.fleet.json")

elif kind == "rt":
    CODEXI = ("codex", "codex_worker", "codex_alt")

    def worker(tid, inst, created="2026-12-01T01:00:00.000Z", turn_at="2026-12-01T02:00:00.000Z", driver="codex",
               proj="pm", pthcreated=None):
        pid = mk(tid, proj, f"ACME-70 {tid}", inst, driver, created=created)
        if turn_at:
            full(pid, tid, turn_at, "gpt-r")
        return pid
    worker("e1", "codex_worker")
    worker("o1", "codex")
    worker("e2", "codex")
    worker("n1", "codex")
    worker("n2", "codex_worker")
    worker("pre", "codex", created="2026-11-30T01:00:00.000Z")
    worker("e3", "codex_worker")
    worker("e4", "codex_alt")
    worker("e5", "codex_alt")
    worker("e6", "codex")
    worker("e7", "codex")
    worker("c1", "claudeAgent_x", driver="claudeAgent")
    worker("c2", "claudeAgent_x", driver="claudeAgent")
    worker("n3", "codex_alt")
    thread("e8", "pm", "ACME-70 e8", "codex_worker", created="2026-12-01T01:00:00.000Z")
    thread("e9", "pm", "ACME-70 e9", "codex_worker", active="e9b", created="2026-12-01T01:00:00.000Z")
    pth("e9a", "e9", "codex", "codex_alt", created="2026-12-01T01:00:00.000Z")
    pth("e9b", "e9", "codex", "codex_worker", created="2026-12-02T03:00:00.000Z")
    full("e9a", "e9", "2026-12-01T03:00:00.000Z", "gpt-r")
    full("e9b", "e9", "2026-12-02T05:00:00.000Z", "gpt-r")
    thread("e11", "pm", "ACME-70 e11", "codex_alt", created="2026-12-01T01:00:00.000Z")
    thread("e12", "pm", "ACME-70 e12", "codex_alt", created="2026-12-01T01:00:00.000Z")
    thread("e13", "pm", "ACME-70 e13", "codex_worker", active="e13b", created="2026-12-01T01:00:00.000Z")
    pth("e13a", "e13", "codex", "codex_alt", created="2026-12-01T01:00:00.000Z")
    pth("e13b", "e13", "codex", "codex_worker", created="2026-12-01T05:00:00.000Z")
    turn("e13a", "e13", None, model="gpt-r", inp=1, cached=1, last=1)
    thread("e14", "pm", "ACME-70 e14", "codex_worker", active="e14b", created="2026-12-01T01:00:00.000Z")
    pth("e14a", "e14", "codex", "codex", created="2026-12-01T01:30:00.000Z")
    pth("e14b", "e14", "codex", "codex_worker", created="2026-12-01T06:00:00.000Z")
    thread("e15", "pm", "ACME-70 e15", "mystery", created="2026-12-01T01:00:00.000Z")
    pid = worker("n4", "codex", turn_at="2026-12-01T04:00:00.000Z")
    pth("n4b", "n4", "codex", "codex_alt")
    full("n4b", "n4", "2026-12-01T04:30:00.000Z", "gpt-r")
    thread("n5", "pm", "ACME-70 n5", "codex", active="n5b", created="2026-12-01T01:00:00.000Z")
    pth("n5a", "n5", "codex", "codex_worker")
    pth("n5b", "n5", "codex", "codex")
    turn("n5a", "n5", None, model="gpt-r", inp=1, cached=1, last=1)
    full("n5b", "n5", "2026-12-01T04:00:00.000Z", "gpt-r")
    thread("n6", "pm", "ACME-70 n6", "codex", active="n6b", created="2026-12-01T01:00:00.000Z")
    pth("n6a", "n6", "codex", "codex_worker")
    pth("n6b", "n6", "codex", "codex")
    full("n6b", "n6", "2026-12-01T04:00:00.000Z", "gpt-r")
    worker("p1", "codex", created="2026-12-03T01:00:00.000Z", turn_at=None)
    worker("p2", "codex_worker", created="2026-12-03T01:00:00.000Z", turn_at="2026-12-03T02:00:00.000Z")
    worker("p3", "codex", created="2026-12-03T01:00:00.000Z", turn_at=None)
    open(out + "/rt.roster", "w").write("".join(f"{t}\t{k}\n" for t, k in sorted((
        ("e1", "ACME-2"), ("o1", "ACME-3"), ("e2", "ACME-4"), ("e3", "ACME-6"), ("e4", "ACME-10"),
        ("e5", "ACME-12"), ("e6", "ACME-14"), ("e7", "ACME-16"), ("c1", "ACME-17"), ("e8", "ACME-18"),
        ("e9", "ACME-20"), ("c2", "ACME-22"), ("e11", "ACME-23"), ("e12", "ACME-25"), ("e13", "ACME-26"),
        ("e14", "ACME-28"), ("e15", "ACME-30"), ("pre", "ACME-1"), ("p1", "ACME-32"), ("gone", "ACME-40")))))
    T = "2026-12-01T02:00:00Z"
    open(out + "/rt.ledger", "w").write("\n".join([
        "ASSIGN e1 ACME-2 codex_worker 2026-12-01T01:00:01Z",
        "ASSIGN o1 ACME-3 codex 2026-12-01T01:00:01Z",
        "ASSIGN unk ACME-99 codex 2026-12-01T01:00:01Z",
        "ASSIGN e3 ACME-8 codex_worker 2026-12-01T01:00:01Z",
        "ASSIGN e5 ACME-12 codex_worker 2026-12-01T01:00:01Z",
        "ASSIGN e6 ACME-14 codex 2026-12-01T01:00:01Z",
        "ASSIGN e7 ACME-16 codex_worker 2026-12-01T01:00:01Z",
        "ASSIGN e8 ACME-18 codex_worker 2026-12-01T01:00:01Z",
        "ASSIGN e9 ACME-20 codex_worker 2026-12-01T01:00:01Z",
        "ASSIGN pre ACME-1 codex 2026-12-01T01:00:01Z",
        "ASSIGN c2 ACME-22 codex 2026-12-01T01:00:01Z",
        "ASSIGN e12 ACME-25 codex 2026-12-01T01:00:01Z",
        "ASSIGN e13 ACME-26 codex_worker 2026-12-01T01:00:01Z",
        "ASSIGN e14 ACME-28 codex_worker 2026-12-01T01:00:01Z",
        "ASSIGN p3 ACME-34 codex 2026-12-03T01:00:01Z",
        "ASSIGN e1 ACME-2 codex_worker 2026-12-01T01:00:01Z", ""]))

elif kind == "cv":
    def cthread(tid, created="2026-12-01T10:00:00.000Z", inst="codex", proj="pm", deleted=None, driver="codex"):
        return mk(tid, proj, f"ACME-80 {tid}", inst, driver, created=created, deleted=deleted)
    for t in ("f1", "j1", "j2", "e10", "x1", "a1", "d1", "d2", "w1", "old1"):
        cthread(t)
    db.execute(f"UPDATE {P}threads SET created_at = '2026-11-29T10:00:00.000Z' WHERE thread_id = 'old1'")
    db.execute(f"UPDATE {P}threads SET deleted_at = '2026-12-01T12:00:00.000Z' WHERE thread_id IN ('d1','d2')")
    cthread("cln", inst="claudeAgent_x", driver="claudeAgent")
    cthread("clx", inst="claudeAgent_x", driver="claudeAgent")
    cthread("sc1", proj="ps")
    cthread("sc2", proj="ps")
    cthread("j3", created="2026-12-01T11:00:00.400Z")
    cthread("j4")
    cthread("a2", created="2026-12-01T23:59:58.000Z")
    cthread("p4", created="2026-12-02T01:00:00.000Z")
    thread("z1", "pm", "ACME-80 z1", "codex_worker", created="2026-12-01T10:00:00.000Z")
    thread("z2", "pm", "ACME-80 z2", "codex_worker", created="2026-12-01T10:00:00.000Z")
    for t in ("h1", "h2"):
        thread(t, "pm", f"ACME-80 {t}", "claudeAgent_x", active=f"{t}_c", created="2026-12-01T10:00:00.000Z")
        pth(f"{t}_o", t, "codex", "codex")
        pth(f"{t}_c", t, "claudeAgent", "claudeAgent_x")
    thread("u1", "pm", "ACME-80 u1", "mystery", created="2026-12-01T10:00:00.000Z")
    thread("u2", "pm", "ACME-80 u2", "mystery", created="2026-12-01T10:00:00.000Z")
    open(out + "/cv.roster", "w").write("".join(f"{t}\t{k}\n" for t, k in (
        ("f1", "ACME-1"), ("x1", "ACME-2"), ("h2", "ACME-3"))))
    open(out + "/cv.roster.w", "w").write("".join(f"{t}\t{k}\n" for t, k in (
        ("f1", "ACME-1"), ("x1", "ACME-2"), ("h2", "ACME-3"), ("w1", "ACME-4"))))
    open(out + "/cv.ledger", "w").write("\n".join([
        "NONFLEET j1 2026-12-01T10:10:00Z", "NONFLEET j2 2026-12-01T12:00:00Z", "NONFLEET x1 2026-12-01T10:05:00Z",
        "NONFLEET cln 2026-12-01T10:05:00Z", "NONFLEET sc2 2026-12-01T10:05:00Z",
        "NONFLEET j3 2026-12-01T11:00:00Z", "NONFLEET j4 2026-12-01T10:05:00Z", "NONFLEET j4 2026-12-01T13:00:00Z",
        "NONFLEET a1 2026-12-01T10:05:00Z", "ASSIGN a1 ACME-9 codex 2026-12-01T10:00:01Z",
        "NONFLEET z2 2026-12-01T10:05:00Z", "NONFLEET d2 2026-12-01T10:05:00Z", "NONFLEET u2 2026-12-01T10:05:00Z",
        "NONFLEET a2 2026-12-02T00:00:00Z", "NONFLEET p4 2026-12-02T01:00:30Z",
        "NONFLEET ghost 2026-12-01T10:05:00Z", "NONFLEET old1 2026-11-29T10:05:00Z", ""]))

db.commit()
PY
fx="$work/fx"
mkdir -p "$fx" || exit 1
for kind in ext win roster rt cv; do
    python3 -I "$work/builder.py" "$kind" "$work/$kind.db" "$T3_SEND_PROJECT" "$fx" || exit 1
done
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
F=2026-12-01T00:00:00Z
T=2026-12-02T00:00:00Z
TAB=$'\t'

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

W="--window $F $T"
on win $W > "$work/w.tsv" 2> "$work/w.err"
same TC5-header "$(head -1 "$work/w.tsv")" "driver${TAB}instance${TAB}budget_role${TAB}title_class${TAB}model${TAB}effort${TAB}threads${TAB}turns${TAB}turns_complete${TAB}input_complete${TAB}cached_known_turns${TAB}input_cached_known${TAB}cached${TAB}percall_turns${TAB}cached_percall${TAB}calls_est${TAB}thread_hours${TAB}max_thread_hours${TAB}coverage${TAB}cached_share${TAB}cached_per_call_est${TAB}max_thread_share${TAB}turns_per_thread_hour${TAB}cached_per_thread_hour"
row() { grep -F -- "$1" "$work/w.tsv" | head -1; }
same TC5-codex "$(row "gpt-a${TAB}high")" "codex${TAB}codex${TAB}codex_worker${TAB}ticket${TAB}gpt-a${TAB}high${TAB}1${TAB}4${TAB}3${TAB}350${TAB}3${TAB}350${TAB}190${TAB}3${TAB}190${TAB}5.0000${TAB}2${TAB}2${TAB}0.7500${TAB}0.5429${TAB}38.0000${TAB}1.0000${TAB}1.5000${TAB}95.0000"
same TC5-claude "$(row "claude-b${TAB}low")" "claudeAgent${TAB}claudeAgent_worker-docs${TAB}claude_worker${TAB}ticket${TAB}claude-b${TAB}low${TAB}1${TAB}2${TAB}2${TAB}1600${TAB}2${TAB}1600${TAB}1100${TAB}2${TAB}1100${TAB}4.0000${TAB}1${TAB}1${TAB}1.0000${TAB}0.6875${TAB}275.0000${TAB}1.0000${TAB}2.0000${TAB}1100.0000"
same TC5-encoded "$(row 'gpt%09x%0Ay')" "codex${TAB}codex${TAB}codex_worker${TAB}ticket${TAB}gpt%09x%0Ay${TAB}hi%09gh${TAB}1${TAB}1${TAB}1${TAB}10${TAB}1${TAB}10${TAB}5${TAB}1${TAB}5${TAB}1.0000${TAB}1${TAB}1${TAB}1.0000${TAB}0.5000${TAB}5.0000${TAB}1.0000${TAB}1.0000${TAB}5.0000"
same TC5-nomodel "$(row "ticket${TAB}%${TAB}%${TAB}1")" "codex${TAB}codex${TAB}codex_worker${TAB}ticket${TAB}%${TAB}%${TAB}1${TAB}1${TAB}1${TAB}20${TAB}1${TAB}20${TAB}10${TAB}1${TAB}10${TAB}1.0000${TAB}1${TAB}1${TAB}1.0000${TAB}0.5000${TAB}10.0000${TAB}1.0000${TAB}1.0000${TAB}10.0000"
check TC5-fields awk -F'\t' 'NF != 24 { bad = 1 } END { exit bad }' "$work/w.tsv"
on win $W --json > "$work/w.json"
check TC5-json jq -e 'def n(a; b): ((a - b) | if . < 0 then -. else . end) < 1e-12;
    (.[] | select(.model == "gpt-a" and .effort == "high")) as $a
    | n($a.cached_share; 190 / 350) and $a.calls_est == 5 and $a.cached_per_call_est == 38 and $a.turns == 4
    and (any(.[]; .model == "gpt\tx\ny" and .effort == "hi\tgh"))
    and (any(.[]; .model == null and .effort == null and .turns == 1))' "$work/w.json"

same TC6-from "$(on win --window $F 2026-12-01T00:01:00Z --json | jq -c '[.[] | select(.model == "gpt-a") | .turns]')" '[1]'
same TC6-to "$(on win --window 2026-11-30T23:00:00Z $F --json | jq -c '[.[] | select(.model == "gpt-a") | .turns]')" '[1]'
check TC6-created jq -e 'any(.[]; .model == "gpt-n") and (any(.[]; .model == "gpt-n2" or .model == "gpt-n2b" or .model == "gpt-a") | not)' <(on win $W --created-after 2026-12-01T12:00:00Z --json)
check TC6-instance jq -e 'length > 0 and all(.[]; .instance == "codex_alt") and any(.[]; .model == "gpt-i")' <(on win $W --instance codex_alt --json)
check TC6-project jq -e 'any(.[]; .model == "gpt-p2") and any(.[]; .model == "gpt-s")' "$work/w.json"
check TC6-exclude jq -e 'any(.[]; .model == "gpt-s") | not' <(on win $W --exclude-project scratch --json)
check TC6-exclude2 jq -e '(any(.[]; .model == "gpt-p2") | not) and any(.[]; .model == "gpt-s")' <(on win $W --exclude-project second --json)
check TC6-untimed grep -Fx 'window: turns_untimed=3' "$work/w.err"
on win $W --instance codex > /dev/null 2> "$work/w2.err"
check TC6-untimed2 grep -Fx 'window: turns_untimed=2' "$work/w2.err"

check TC7-x jq -e '.[] | select(.model == "gpt-7") | .input_complete == 1100 and .input_cached_known == 100 and .cached == 90 and .cached_share == 0.9' "$work/w.json"
check TC7-xy jq -e '.[] | select(.model == "gpt-7xy") | .cached_known_turns == 2 and .percall_turns == 1 and .cached == 290 and .cached_percall == 90 and .calls_est == 1 and .cached_per_call_est == 90 and .cached_share == 0.58' "$work/w.json"
check TC7-unavailable jq -e '.[] | select(.model == "gpt-7u") | .coverage == 0 and .cached_share == null and .cached_per_call_est == null and .max_thread_share == null and .turns_per_thread_hour == null' "$work/w.json"
same TC7-unavailable-tsv "$(row 'gpt-7u')" "codex${TAB}codex${TAB}codex_worker${TAB}ticket${TAB}gpt-7u${TAB}%${TAB}1${TAB}1${TAB}0${TAB}0${TAB}0${TAB}0${TAB}0${TAB}0${TAB}0${TAB}0.0000${TAB}0${TAB}0${TAB}0.0000${TAB}unavailable${TAB}unavailable${TAB}unavailable${TAB}unavailable${TAB}unavailable"
check TC7-zero jq -e '.[] | select(.model == "gpt-7z") | .cached_share == 0' "$work/w.json"
check TC7-partial jq -e '.[] | select(.model == "gpt-7p") | .input_complete == 100 and .thread_hours == 0 and .cached_share == null' "$work/w.json"

on win $W --per-thread --json > "$work/pt.json"
on win $W --per-thread --proof-strata --json > "$work/ptp.json"
on win $W --proof-strata --json > "$work/wp.json"
check TC9-calls jq -e '([.[] | select(.model == "gpt-7uv") | .calls_est] == [1.04, 1.04]) and (.[0] | true)' "$work/pt.json"
check TC9-grouped jq -e '.[] | select(.model == "gpt-7uv") | .calls_est == 2.08' "$work/w.json"
same TC9-tsv "$(row 'gpt-7uv' | cut -f16)" 2.0800
same TC9-tsv-thread "$(on win $W --per-thread | grep -F "${TAB}U${TAB}" | cut -f17)" 1.0400
RECON='def abs2: if . < 0 then -. else . end;
  def near(a; b): (a == null and b == null) or (a != null and b != null and ((a - b) | abs2) <= 1e-9 * ([(a | abs2), (b | abs2), 1] | max));
  def div(a; b): if b == 0 then null else a / b end;
  def sum(f): map(.[f]) | add;
  . as $g | $pt[0] as $rows
  | all($g[]; . as $r | ($rows | map(select(sk == ($r | sk)))) as $m
    | ($m | length) == $r.threads
    and all(("turns", "turns_complete", "input_complete", "cached_known_turns", "input_cached_known", "cached", "percall_turns", "cached_percall", "calls_est", "thread_hours"); . as $f | near($m | sum($f); $r[$f]))
    and (($m | map(.thread_hours) | max) == $r.max_thread_hours)
    and near(div($m | sum("turns_complete"); $m | sum("turns")); $r.coverage)
    and near(div($m | sum("cached"); $m | sum("input_cached_known")); $r.cached_share)
    and near(div($m | sum("cached_percall"); $m | sum("calls_est")); $r.cached_per_call_est)
    and near(div($r.max_thread_hours; $m | sum("thread_hours")); $r.max_thread_share)
    and near(div($m | sum("cached_known_turns"); $m | sum("thread_hours")); $r.turns_per_thread_hour)
    and near(div($m | sum("cached"); $m | sum("thread_hours")); $r.cached_per_thread_hour))'
check TC9-default jq -e --slurpfile pt "$work/pt.json" 'def sk: [.driver, .instance, .budget_role, .title_class, .model, .effort];'"$RECON" "$work/w.json"
check TC9-proof jq -e --slurpfile pt "$work/ptp.json" 'def sk: [.driver, .instance, .model, .effort];'"$RECON" "$work/wp.json"
check TC9-rotation jq -e '[.[] | select(.thread == "rot") | .driver] | sort == ["claudeAgent", "codex"]' "$work/pt.json"

check TC8-pooled jq -e '.[] | select(.model == "gpt-8") | .threads == 10 and .thread_hours == 40 and .max_thread_hours == 16 and .max_thread_share == 0.4 and .budget_role == "*" and .title_class == "*"' "$work/wp.json"
check TC8-split jq -e '[.[] | select(.model == "gpt-8") | [.title_class, .max_thread_share]] | sort == [["review", 0.2], ["ticket", 0.8]]' "$work/w.json"
check TC8-star grep -qF "codex${TAB}codex${TAB}*${TAB}*${TAB}gpt-8${TAB}high${TAB}10${TAB}" <(on win $W --proof-strata)
check TC8-pt jq -e '[.[] | select(.model == "gpt-8")] | length == 10 and (map(.thread_hours) | max) == 16 and (map(.thread_hours) | add) == 40' "$work/ptp.json"
check TC8-effort jq -e '(.[] | select(.model == "gpt-8") | .effort) == "high" and (.[] | select(.model == "gpt-lg") | .effort) == "high" and (.[] | select(.model == "gpt-9") | .effort) == "low"' "$work/wp.json"

pop="$fx/pop.tsv"
on win $W --population "$pop" --key-parity even --proof-strata --json > "$work/even.json"
on win $W --population "$pop" --key-parity odd --proof-strata --json > "$work/odd.json"
check TC10-even jq -e '.[] | select(.model == "gpt-10" and .effort == "high") | .threads == 5 and .turns == 5 and .turns_complete == 5 and .coverage == 1 and .thread_hours == 5 and .max_thread_share == 0.2 and .turns_per_thread_hour == 1 and .cached_per_thread_hour == 5' "$work/even.json"
check TC10-odd jq -e '.[] | select(.model == "gpt-10" and .effort == "high") | .threads == 4 and .thread_hours == 4 and .max_thread_share == 0.25 and .cached == 20 and .cached_per_thread_hour == 5' "$work/odd.json"
check TC10-switch jq -e '([.[] | select(.model == "claude-10") | .threads] == [1])' "$work/even.json"
on win $W --population "$pop" --proof-strata --per-thread --json > "$work/popt.json"
check TC10-floor jq -e '[.[] | select(.model == "gpt-10" and .effort == "high")] | (map(.thread) | unique | length) == 10 and ([.[] | select(.pop_key == "-")] | length) == 1' "$work/popt.json"
check TC10-all jq -e '(map(.thread) | unique | length) == 30' "$work/popt.json"
check TC10-keyless jq -e 'any(.[]; .thread == "PK") | not' <(on win $W --population "$pop" --key-parity even --proof-strata --per-thread --json)
check TC10-nonfleet jq -e 'any(.[]; .thread == "nf") | not' "$work/popt.json"
{ head -5 "$pop"; head -1 "$pop"; } > "$fx/popdup.tsv"
on win $W --population "$fx/popdup.tsv" > /dev/null 2> "$work/e.err"
rc=$?
check TC10-dup grep -Fx 'window: bad population line 6' "$work/e.err"
same TC10-dup-rc "$rc" 2
on win $W --key-parity even > /dev/null 2> "$work/e.err"
check TC10-parity grep -Fx 'window: --key-parity needs --population' "$work/e.err"

diag() {
    local name=$1 msg=$2
    shift 2
    on win "$@" > /dev/null 2> "$work/d.err"
    local rc=$?
    grep -Fxq -- "$msg" "$work/d.err" && [[ "$rc" == 2 ]] || { printf 'FAIL: %s (rc %s)\n' "$name" "$rc" >&2; fails=$((fails + 1)); }
}
diag TC11-bad 'window: bad timestamp 2026-13-01T00:00:00Z' --window 2026-13-01T00:00:00Z $T
diag TC11-order 'window: FROM must be before TO' --window $T $F
diag TC11-doc 'window: not with --doc' --window $F $T --doc "$T3_SEND_PROJECT/chief.md"
diag TC11-inventory 'window: not with --inventory' --window $F $T --inventory $F $T --instance codex
diag TC11-routing 'window: not with --routing' --window $F $T --routing $F $T --roster x --ledger y --restart $F --treated a --control b
diag TC11-instance 'inventory: --instance required' --inventory $F $T

on win --inventory $F $T --instance codex_worker > "$work/inv.tsv" 2> "$work/inv.err"
same TC12-header "$(head -1 "$work/inv.tsv")" "kind${TAB}thread${TAB}provider_thread${TAB}instance${TAB}selected_instance${TAB}active_instance${TAB}created_at${TAB}turns_timed${TAB}turns_untimed"
inv() { awk -F'\t' -v k="$1" -v t="$2" '$1 == k && $2 == t' "$work/inv.tsv"; }
same TC12-moved "$(inv state sa | cut -f2,3,4,5,6)" "sa${TAB}sa_c${TAB}codex_worker${TAB}codex_worker${TAB}codex"
same TC12-idle "$(inv state idl | cut -f6)" codex_worker
same TC12-none "$(inv state sn | cut -f3,6)" "none${TAB}none"
same TC12-rotated "$(inv turns ro | cut -f3 | sort | tr '\n' ' ')" 'ro_new ro_old '
check TC12-listed bash -c 'for t in zt un sec; do grep -q "^[a-z]*	$t	" "$1" || exit 1; done' _ "$work/inv.tsv"
check TC12-untimed bash -c '[ "$(awk -F"\t" '"'"'$1 == "turns" && $2 == "un" { print $9 }'"'"' "$1")" -ge 1 ]' _ "$work/inv.tsv"
check TC12-codex-only bash -c '! cut -f2 "$1" | grep -qx cxo' _ "$work/inv.tsv"
check TC12-exclude jq -e 'any(.[]; .thread == "sec") | not' <(on win --inventory $F $T --instance codex_worker --exclude-project second --json)
check TC12-fields awk -F'\t' 'NF != 9 { bad = 1 } END { exit bad }' "$work/inv.tsv"
check TC12-space grep -q "${TAB}codex%20worker${TAB}" <(on win --inventory $F $T --instance 'codex worker')
check TC12-json jq -e 'any(.[]; .kind == "state" and .thread == "sa" and .active_instance == "codex")' <(on win --inventory $F $T --instance codex_worker --json)
for args in "--inventory $F $T --instance codex_worker" "--inventory $F $T --instance codex_worker --json" "--window $F $T --per-thread" "--window $F $T --per-thread --json" "--json" "--table"; do
    # shellcheck disable=SC2086
    on win $args >> "$work/all.out" 2>&1
done
check TC12-no-title bash -c '! grep -q SECRET-TITLE-MARKER "$1" && grep -q codex_worker "$1"' _ "$work/all.out"

roster() { bash "$HERE/thread-context-table.sh" --roster "$@"; }
roster "$fx/r1" > "$work/r.out" 2> "$work/r.err"
same TC13-lines "$(cat "$work/r.out")" "thr-a${TAB}ACME-5
thr-b${TAB}-"
same TC13-stderr "$(cat "$work/r.err")" 'roster: manifests=2 rows=6 threads=2 keyless=1 pending=1 invalid=1 ask=1'
roster "$fx/r2" > /dev/null 2> "$work/r.err"
rc=$?
same TC13-conflict "$(cat "$work/r.err")" 'roster: conflicting key thr-a'
same TC13-conflict-rc "$rc" 2
roster "$fx/r3" > /dev/null 2> "$work/r.err"
rc=$?
same TC13-truncated-rc "$rc" 2
same TC13-truncated "$(cat "$work/r.err")" "roster: bad manifest $fx/r3/trunc.fleet.json"
roster "$fx/r4" > /dev/null 2> "$work/r.err"
rc=$?
same TC13-string-rc "$rc" 2
same TC13-string "$(cat "$work/r.err")" "roster: bad manifest $fx/r4/str.fleet.json"
same TC13-legs "$(roster "$fx/r5" 2> /dev/null)" "thr-l${TAB}ACME-12"
same TC13-snapshots "$(roster "$fx/S1" "$fx/S2" 2> /dev/null)" "e1${TAB}ACME-2
e2${TAB}ACME-4"
roster "$fx/r6" > /dev/null 2> "$work/r.err"
same TC13-symlink "$(cat "$work/r.err")" 'roster: manifests=1 rows=1 threads=1 keyless=0 pending=0 invalid=0 ask=0'
roster "$fx/r1" "$fx/r5" > "$fx/roster.tsv" 2> /dev/null
check TC13-population on win $W --population "$fx/roster.tsv" --json

route() { on rt --routing "${1:-2026-12-01T00:00:00Z}" 2026-12-03T00:00:00Z --roster "$fx/rt.roster" --ledger "$fx/rt.ledger" --restart 2026-12-01T00:00:00Z --treated codex_worker --control codex; }
route > "$work/rt.out" 2> "$work/rt.err"
line() { grep -F -- "$1" "$work/rt.out"; }
same TC14-e2 "$(line ' e2 ')" 'fail unassigned e2 p_e2 codex'
for want in 'ok assigned e1 ' 'ok assigned o1 ' 'ok idle e8 ' 'ok non-codex c1 ' 'ok exempt n1 ' 'ok exempt pre ' 'fail not-treated n2 ' 'fail unknown-assign unk ' 'fail conflict e3 ' \
    'fail unassigned e4 p_e4 codex_alt' 'fail wrong-instance e5 p_e5 codex_alt' 'fail wrong-parity e6 ' 'fail wrong-instance e7 p_e7 codex' \
    'fail wrong-instance e9 e9a codex_alt' 'ok non-codex c2 ' 'fail out-of-domain c2 ' 'fail out-of-domain pre ' 'fail unassigned e11 - codex_alt' \
    'fail wrong-instance e12 - codex_alt' 'fail wrong-instance e13 e13a codex_alt' 'fail wrong-instance e14 e14a codex' 'fail unresolved-instance e15 ' \
    'ok exempt n4 ' 'fail not-treated n5 n5a codex_worker' 'ok exempt n6 ' 'fail unresolved gone '; do
    check "TC14-$want" grep -qF -- "$want" "$work/rt.out"
done
for none in ' n3 ' ' p1 ' ' p2 ' ' p3 '; do
    check "TC14-silent$none" bash -c '! grep -qF -- "$1" "$2"' _ "$none" "$work/rt.out"
done
check TC14-stderr grep -Fx 'routing: rows=27 fail=18' "$work/rt.err"
on rt --routing 2026-12-02T00:00:00Z 2026-12-03T00:00:00Z --roster "$fx/rt.roster" --ledger "$fx/rt.ledger" --restart 2026-12-01T00:00:00Z --treated codex_worker --control codex > "$work/rt2.out" 2> /dev/null
check TC14-after grep -qF 'ok assigned e9 ' "$work/rt2.out"
printf 'bogus line\n' > "$fx/bad.ledger"
on rt --routing 2026-12-01T00:00:00Z 2026-12-03T00:00:00Z --roster "$fx/rt.roster" --ledger "$fx/bad.ledger" --restart 2026-12-01T00:00:00Z --treated codex_worker --control codex > /dev/null 2> "$work/r.err"
same TC14-bad-ledger "$(cat "$work/r.err")" 'routing: bad ledger line 1'
on rt --routing 2026-12-01T00:00:00Z 2026-12-03T00:00:00Z --roster "$fx/rt.roster" --ledger "$fx/rt.ledger" --restart 2026-12-01T00:00:00Z --treated codex_worker --control codex --json > "$work/rt.json" 2> /dev/null
check TC14-json jq -e 'any(.[]; .status == "fail" and .reason == "unassigned" and .thread == "e2")' "$work/rt.json"

cover() { on cv --coverage $F $T --roster "$1" --ledger "$fx/cv.ledger" --exclude-project scratch "${@:2}"; }
cover "$fx/cv.roster" > "$work/cv.out" 2> "$work/cv.err"
for want in 'fail unaccounted e10' 'ok fleet f1' 'ok nonfleet j1' 'fail late-nonfleet j2' 'fail conflict x1' 'fail stray-nonfleet cln' 'ok nonfleet j3' 'ok nonfleet j4' \
    'fail conflict a1' 'fail unaccounted z1' 'ok nonfleet z2' 'fail unaccounted h1' 'ok fleet h2' 'fail unaccounted d1' 'ok nonfleet d2' 'fail unresolved-instance u1' \
    'fail unresolved-instance u2' 'ok nonfleet a2' 'fail unaccounted w1' 'fail stray-nonfleet ghost' 'fail stray-nonfleet old1'; do
    check "TC15-$want" grep -qxF -- "$want" "$work/cv.out"
done
same TC15-u2-once "$(grep -c ' u2$' "$work/cv.out")" 1
for none in ' sc1' ' sc2' ' clx' ' p4'; do
    check "TC15-silent$none" bash -c '! grep -qF -- "$1" "$2"' _ "$none" "$work/cv.out"
done
check TC15-stderr grep -Fx 'coverage: rows=21 fail=13' "$work/cv.err"
cover "$fx/cv.roster.w" > "$work/cv.out" 2> "$work/cv.err"
check TC15-w1 grep -qxF 'ok fleet w1' "$work/cv.out"
printf 'oops\n' > "$fx/bad.ledger"
on cv --coverage $F $T --roster "$fx/cv.roster" --ledger "$fx/bad.ledger" > /dev/null 2> "$work/r.err"
same TC15-bad-ledger "$(cat "$work/r.err")" 'coverage: bad ledger line 1'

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
