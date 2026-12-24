#!/usr/bin/env bash
# evidence: After T3 closed the session of a thread that waited for a background run, killed another thread in its turn and left a third with a run without an end, lost-runs.sh lists all three, and lost-runs.sh --wake sends each of them one message, also when it runs again; a thread with an open question, one that T3 wakes itself and a finished one get none.
# verify: feature
# mutate: scripts/t3/lost-runs.sh::lost.update({i: {**task, "gone": now
# not-shown: A real T3 and the turn that follows a message (https://github.com/pingdotgg/t3code is not run); a stand-in for its command line answers t3-send.sh and counts.
# not-shown: Real waiting (https://docs.python.org/3/library/time.html); the times in the script's own record are moved back by two hours and eleven minutes.
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo "fixture setup failed: $1" >&2; exit 2; }

base="$(mktemp -d "$HOME/ev13503.XXXXXX")" || setup_error tmpdir # prim-ok: the sandbox provides a private disk-backed HOME
trap 'rm -rf -- "$base"' EXIT
cat > "$base/build.py" <<'PY'
import json
import sqlite3
import sys
from datetime import datetime, timedelta, timezone

N = "orchestration_v2_projection_"
db, step = sqlite3.connect(sys.argv[1]), sys.argv[2]
if step == "later":
    seen = json.load(open(sys.argv[3]))
    for thread in [t for part in seen["projects"].values() for t in part["threads"].values()]:
        thread["cut"] = thread["cut"] and thread["cut"] - 7860
        for task in [*thread["tasks"].values(), *thread["lost"].values()]:
            task.update({name: task[name] - 7860 for name in ("first", "gone") if name in task})
    json.dump(seen, open(sys.argv[3], "w"))
    sys.exit()


def ago(minutes):
    return (datetime.now(timezone.utc) - timedelta(minutes=minutes)).strftime("%Y-%m-%dT%H:%M:%S.000Z")


def roster(tid, session, *tasks):
    db.execute(f"INSERT OR REPLACE INTO {N}provider_sessions VALUES (?, ?)", ("s-" + tid, session))
    db.execute(f"INSERT OR REPLACE INTO {N}provider_threads VALUES (?, ?, 'claudeAgent', 'claudeAgent', ?, ?)",
               ("l-" + tid, tid, "s-" + tid, json.dumps({"pendingBackgroundTasks": list(tasks)})))


def turn(tid, status, **more):
    db.execute(f"INSERT OR REPLACE INTO {N}runs VALUES (?, ?, 1, 'claudeAgent', ?, ?, ?, ?, ?)",
               ("turn-" + tid, tid, "l-" + tid, status, ago(20), ago(10), json.dumps({"startedAt": ago(20), **more})))


JOB = {"taskId": "job", "kind": "command", "awaited": True}
if step == "build":
    settled = ", ".join(f"CASE WHEN json_valid(payload_json) THEN json_extract(payload_json, '$.{f}') END" for f in ("settledOverride", "settledAt"))
    db.executescript(f"""
CREATE TABLE projection_projects (project_id TEXT PRIMARY KEY, workspace_root TEXT, deleted_at TEXT);
CREATE TABLE {N}threads (thread_id TEXT PRIMARY KEY, project_id TEXT, deleted_at TEXT, archived_at TEXT, provider_instance_id TEXT, payload_json TEXT);
CREATE INDEX {N}threads_project_settled_idx ON {N}threads(project_id, deleted_at, archived_at, thread_id, {settled});
CREATE TABLE {N}runs (run_id TEXT PRIMARY KEY, thread_id TEXT, ordinal INTEGER, provider TEXT, provider_thread_id TEXT, status TEXT,
  requested_at TEXT, completed_at TEXT, payload_json TEXT);
CREATE UNIQUE INDEX {N}runs_thread_ordinal_idx ON {N}runs(thread_id, ordinal);
CREATE TABLE {N}provider_sessions (provider_session_id TEXT PRIMARY KEY, status TEXT);
CREATE TABLE {N}provider_threads (provider_thread_id TEXT PRIMARY KEY, thread_id TEXT, provider TEXT, driver TEXT, provider_session_id TEXT, payload_json TEXT);
CREATE INDEX {N}provider_threads_thread_idx ON {N}provider_threads(thread_id);
CREATE TABLE {N}runtime_requests (runtime_request_id TEXT PRIMARY KEY, thread_id TEXT, kind TEXT, status TEXT, created_at TEXT);
CREATE INDEX {N}runtime_requests_thread_status_idx ON {N}runtime_requests(thread_id, status);
CREATE TABLE {N}turn_items (thread_id TEXT, run_id TEXT, ordinal INTEGER, type TEXT, status TEXT, payload_json TEXT);
CREATE INDEX {N}turn_items_thread_type_idx ON {N}turn_items(thread_id, type, status);
CREATE TABLE {N}subagents (subagent_id TEXT, thread_id TEXT, child_thread_id TEXT, origin TEXT, status TEXT, started_at TEXT, completed_at TEXT,
  updated_at TEXT, completion_delivery_state TEXT);
CREATE INDEX {N}subagents_thread_idx ON {N}subagents(thread_id, started_at, subagent_id);
CREATE INDEX {N}subagents_child_thread_idx ON {N}subagents(child_thread_id);
CREATE TABLE {N}messages (message_id TEXT, thread_id TEXT, role TEXT, created_at TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_effect_outbox (effect_id TEXT PRIMARY KEY, status TEXT);
""")
    db.execute("INSERT INTO projection_projects VALUES ('p', ?, NULL)", (sys.argv[3],))
    for tid in ("cut-off", "endless", "finished", "lost", "question", "t3-wakes"):
        db.execute(f"INSERT INTO {N}threads VALUES (?, 'p', NULL, NULL, 'claudeAgent_worker', ?)", (tid, json.dumps({
            "activeProviderThreadId": "l-" + tid, "lineage": {"parentThreadId": None, "relationshipToParent": None},
            "settledOverride": None, "settledAt": None, "snoozedUntil": None, "pullRequests": []})))
        turn(tid, "completed")
        roster(tid, "ready", *([] if tid in ("finished", "cut-off") else [JOB]))
else:
    turn("cut-off", "failed")
    db.execute(f"INSERT INTO {N}turn_items VALUES ('cut-off', 'turn-cut-off', 1, 'error', 'failed', ?)",
               (json.dumps({"failure": {"class": "transport_error", "code": "process_killed_by_signal"}}),))
    turn("t3-wakes", "completed", restartCancelledBackgroundWork=[{"id": "job", "kind": "shell", "awaited": True}])
    for tid in ("cut-off", "finished", "lost", "question", "t3-wakes"):
        roster(tid, "stopped")
    db.execute(f"INSERT INTO {N}runtime_requests VALUES ('request', 'question', 'user_input', 'pending', ?)", (ago(1),))
db.commit()
PY
cat > "$base/t3" <<'SH'
#!/usr/bin/env bash
case "$2" in
    show) printf '{"thread":{"threadId":"%s","projectId":"p","title":"x","status":"completed","settled":false,"latestRunId":"turn-%s"},"messages":[]}\n' "$3" "$3" ;;
    send) printf '%s: %s\n' "$3" "$(sed -e 's/ at 20[0-9T:.-]*Z/ at <time>/' -e 's/ since 20[0-9T:.-]*Z/ since <time>/')" >> "$(dirname "$0")/sent" ;;
    *) exit 1 ;;
esac
SH
chmod +x "$base/t3" || setup_error "command line"
: > "$base/sent"
mkdir -p "$base/t3home/userdata" || setup_error "T3 home"
printf '{"providerInstances":{"claudeAgent_worker":{"driver":"claudeAgent","enabled":true,"config":{}}}}\n' > "$base/t3home/userdata/settings.json"
state="$base/t3home/userdata/statev2.sqlite"
record="$base/record/himmel/t3-lost-runs/seen.json"
python3 -I "$base/build.py" "$state" build "$(pwd -P)" || setup_error database

look() {
    env -u T3_SEND_DB T3_SEND_PROJECT="$(pwd -P)" XDG_STATE_HOME="$base/record" T3CODE_HOME="$base/t3home" T3_SEND_BIN="$base/t3" bash scripts/t3/lost-runs.sh "$@" > "$base/out" 2>"$base/err" \
        || { cat "$base/err"; fail "lost-runs.sh $* ended with an error"; }
    awk -F'\t' 'NF > 1 {print $1, $2, $3}' "$base/out" | LC_ALL=C sort
}
first="$(look)" || { echo "$first"; exit 1; }
[ -z "$first" ] || fail "a row before anything was lost: $first"
python3 -I "$base/build.py" "$state" break || setup_error break
look > /dev/null || fail "the look after the loss"
python3 -I "$base/build.py" "$state" later "$record" || setup_error times

listed="$(look)" || { echo "$listed"; exit 1; }
printf 'the list:\n%s\n' "$listed"
[ "$listed" = "$(printf 'cut-off wake cut-off\nlost-run open-question question\nlost-run t3-has-it t3-wakes\nlost-run wake lost\npast-limit wake endless')" ] \
    || fail "the list does not name the three threads that stand still"
[ ! -s "$base/sent" ] || fail "listing alone sent a message"
woken="$(look --wake)" || { echo "$woken"; exit 1; }
again="$(look --wake)" || { echo "$again"; exit 1; }
printf 'after two runs with --wake:\n%s\nmessages:\n%s\n' "$again" "$(cat "$base/sent")"
[ "$(cut -d: -f1 "$base/sent" | LC_ALL=C sort | tr '\n' ' ')" = "cut-off endless lost " ] || fail "not each of the three threads got exactly one message"
echo "EVIDENCE-CLAIM holds"
