#!/usr/bin/env bash
# evidence: the --no-procs thread list of scripts/t3/thread-list.sh comes from the local database whatever version T3 names, without workflow-step threads and with no `t3 thread list` call
# verify: fix
# mutate: scripts/t3/thread-list.sh::"" list 2>&1)"; then
# not-shown: a live T3 server, its speed and the Fleet page; a CLI stub that fails and a made-up SQLite database stand in (https://github.com/pingdotgg/t3code)
set -u

fail() { echo "EVIDENCE-CLAIM fails:$1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail " no checkout"
command -v python3 >/dev/null 2>&1 || { echo "setup: no python3"; exit 2; }
w="$(mktemp -d "${TMPDIR:?}/ev-13241.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
holder=""
trap '[ -z "$holder" ] || kill "$holder" 2>/dev/null; rm -rf "$w"' EXIT
mkdir -p "$w/userdata" "$w/proj"
printf '{"version":1,"pid":%s,"ownerId":"o-1","serverVersion":"9.9.9-nightly.29991231.1"}\n' "$$" > "$w/userdata/server-runtime.json"
python3 -I -c 'import sqlite3, sys, time
c = sqlite3.connect(sys.argv[1]); c.execute("CREATE TABLE owner (id TEXT)"); c.commit(); c.execute("BEGIN EXCLUSIVE"); open(sys.argv[2], "w").close(); time.sleep(200)' "$w/userdata/server-owner.sqlite" "$w/held" >/dev/null 2>&1 &
holder=$!
for _ in $(seq 1 100); do [ -e "$w/held" ] && break; sleep 0.1; done
[ -e "$w/held" ] || { echo "setup: no ownership lock"; exit 2; }

python3 -I - "$w/userdata/statev2.sqlite" "$w/proj" <<'PY' || { echo "setup: no database"; exit 2; }
import json
import sqlite3
import sys

c = sqlite3.connect(sys.argv[1])
c.executescript("""
CREATE TABLE projection_projects (project_id TEXT, workspace_root TEXT, deleted_at TEXT);
CREATE TABLE orchestration_events (sequence INTEGER PRIMARY KEY, application_event_version INTEGER);
INSERT INTO orchestration_events VALUES (1, 2);
CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, project_id TEXT, title TEXT, updated_at TEXT, archived_at TEXT, deleted_at TEXT, provider_instance_id TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_runs (run_id TEXT, thread_id TEXT, ordinal INTEGER, status TEXT, requested_at TEXT, completed_at TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT, thread_id TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_turn_items (turn_item_id TEXT, thread_id TEXT, run_id TEXT, node_id TEXT, type TEXT, status TEXT, ordinal INTEGER, updated_at TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_messages (message_id TEXT, thread_id TEXT, role TEXT, updated_at TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_runtime_requests (runtime_request_id TEXT, thread_id TEXT, status TEXT, kind TEXT, created_at TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_subagents (subagent_id TEXT, thread_id TEXT, run_id TEXT, origin TEXT, status TEXT, completion_delivery_state TEXT);
CREATE TABLE orchestration_v2_projection_provider_sessions (provider_session_id TEXT, provider_instance_id TEXT, updated_at TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_provider_session_bindings (provider_session_id TEXT, thread_id TEXT);
""")
c.execute("INSERT INTO projection_projects VALUES ('p', ?, NULL)", (sys.argv[2],))
when = "2026-12-12T00:00:00.000Z"
body = {"title": "from the database", "createdAt": when, "updatedAt": when, "modelSelection": {"instanceId": "i", "model": "m"},
        "settledOverride": None, "snoozedUntil": None, "activeProviderThreadId": None, "lineage": {"relationshipToParent": None}}
c.execute("INSERT INTO orchestration_v2_projection_threads VALUES ('t-db', 'p', 'from the database', ?, NULL, NULL, 'i', ?)",
          (when, json.dumps(body)))
body = dict(body, title="a workflow step", lineage={"relationshipToParent": None, "workflowStep": True})
c.execute("INSERT INTO orchestration_v2_projection_threads VALUES ('t-step', 'p', 'a workflow step', ?, NULL, NULL, 'i', ?)",
          (when, json.dumps(body)))
c.commit()
PY
printf '#!/usr/bin/env bash\necho "$*" >> "%s/calls"\nexit 1\n' "$w" > "$w/t3"
chmod +x "$w/t3"

out="$(HOME="$w" T3_SEND_BIN="$w/t3" T3_SEND_PROJECT="$w/proj" T3_USERDATA="$w/userdata" bash scripts/t3/thread-list.sh --no-procs)" || fail " the listing failed"
got="$(printf '%s' "$out" | jq -c '[.threads[].title]')"
echo "titles listed with a CLI that fails: $got, wanted [\"from the database\"]"
[ "$got" = '["from the database"]' ] || fail " the list is not the database thread alone"
[ ! -e "$w/calls" ] || fail " the CLI was called"
echo "EVIDENCE-CLAIM holds"
