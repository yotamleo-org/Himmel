#!/usr/bin/env bash
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)" || exit 1
work="$(mktemp -d "${HIMMEL_TEST_TMPDIR:-${TMPDIR:-${HOME}/himmel_tmp}}/thread-context-table.XXXXXX")" || exit 1
trap 'rm -rf "$work"' EXIT
export T3_CTX_DB="$work/fixture.db" T3_CTX_CACHE="$work/cache.json" T3_SEND_PROJECT="$work/himmel"
unset T3_CTX_SQLITE3 HIMMEL_T3_CHIEF_TITLES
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
    json_object('tokenUsage',json_object('usedTokens',250000 + CAST(provider_thread_id AS INTEGER)),
                'turnTokenUsage',json_object('usageStatus',CASE WHEN driver='grok' THEN 'unavailable' ELSE 'available' END))
  FROM orchestration_v2_projection_provider_threads;
SQL
sqlite3 "$T3_CTX_DB" "UPDATE projection_projects SET workspace_root = CAST(X'$(printf '%s' "$T3_SEND_PROJECT" | od -An -v -tx1 | tr -d ' \n')' AS TEXT)" || exit 1
for expected in 'scanned_threads=7 cached_threads=0' 'scanned_threads=0 cached_threads=7'; do
    bash "$HERE/thread-context-table.sh" --json --stats > "$work/rows" 2> "$work/stats" || {
        rc=$?
        cat "$work/stats" >&2
        exit "$rc"
    }
    grep -Fx "$expected" "$work/stats" || exit 1
done
jq -e 'length == 7 and
    any(.[]; .thread_id == "t1" and .limit == 400000) and
    any(.[]; .instance_id == "claudeAgent_claude_design" and .limit == 200000) and
    any(.[]; .driver == "grok" and .reread_tokens == "unavailable") and
    ([.[].used_tokens] | unique | length) == 7' "$work/rows" || exit 1
touch "$T3_SEND_PROJECT/chief.md" || exit 1
printf '%s\n' '{"workers":[{"t3_thread":"t2"}]}' > "$T3_SEND_PROJECT/chief.fleet.json" || exit 1
rows=$(bash "$HERE/thread-context-table.sh" --doc "$T3_SEND_PROJECT/chief.md" --over-limit) || exit 1
expected=$'ACME-1\tt2\t2\tclaudeAgent/fixture\tclaude_standard\t250002\t200000\t0'
[[ "$rows" == "$expected" ]] || exit 1

sqlite3 "$T3_CTX_DB" <<'SQL' || exit 1
BEGIN;
UPDATE orchestration_v2_projection_provider_turns
SET payload_json = json_set(payload_json, '$.tokenUsage.usedTokens', 285000)
WHERE provider_turn_id = '3';
INSERT INTO orchestration_events VALUES (2, 'thread', 't3', 2, 'provider-turn.updated');
COMMIT;
INSERT INTO projection_projects VALUES ('foreign', '/elsewhere', NULL);
INSERT INTO orchestration_v2_projection_threads VALUES
  ('foreign-1','foreign','ACME-2 foreign','8','2026-12-01',NULL,NULL,'{}');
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
if [[ "$rows" != $'ACME-1\tt3\t3\tcodex/fixture\tcodex_worker\t285000\t250000\t0' ]]; then
    printf 'FAIL: explicit fleet manifest did not override the sibling\n' >&2
    fails=$((fails + 1))
fi

mkdir "$work/no-flock" || exit 1
for tool in bash python3 sqlite3 dirname sh cat rm; do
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
CREATE TABLE orchestration_v2_projection_runs (run_id TEXT PRIMARY KEY, thread_id TEXT, ordinal INTEGER, status TEXT, completed_at TEXT);
CREATE TABLE orchestration_v2_projection_turn_items (turn_item_id TEXT PRIMARY KEY, run_id TEXT, type TEXT, payload_json TEXT, updated_at TEXT);
UPDATE orchestration_v2_projection_threads SET archived_at = NULL WHERE thread_id = 't7';
INSERT INTO orchestration_v2_projection_runs VALUES
  ('run:t2:3', 't2', 3, 'failed', '2026-12-02T01:00:00Z'),
  ('run:t2:4', 't2', 4, 'failed', '2026-12-02T00:30:00Z'),
  ('run:t3:4', 't3', 4, 'failed', '2026-12-02T02:00:00Z'),
  ('run:t3:5', 't3', 5, 'completed', '2026-12-02T03:00:00Z'),
  ('run:t5:1', 't5', 1, 'failed', '2026-12-02T04:00:00Z'),
  ('run%3A:t7:2', 't7', 2, 'failed', '2026-12-02T05:00:00Z');
INSERT INTO orchestration_v2_projection_turn_items VALUES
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
exit "$fails"
