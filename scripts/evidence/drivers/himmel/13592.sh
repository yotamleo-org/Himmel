#!/usr/bin/env bash
# evidence: When a child thread has waited for an approval for more than five minutes, lost-runs.sh lists it with its parent, and lost-runs.sh --wake sends the parent one message about it, also when it runs again; a child that works for ten hours without a request, a child that has waited for two minutes and a thread that a person started cause no message.
# verify: fix
# mutate: scripts/t3/lost-runs.sh::rows += open_approvals(
# not-shown: A real T3 with a real child, the turn that the message starts, the timer that will run the script and the status page (https://github.com/pingdotgg/t3code is not run); a stand-in for its command line answers t3-send.sh and counts.
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo "fixture setup failed: $1" >&2; exit 2; }

base="$(mktemp -d "$HOME/ev13592.XXXXXX")" || setup_error tmpdir # prim-ok: the sandbox provides a private disk-backed HOME
trap 'rm -rf -- "$base"' EXIT
cat > "$base/build.py" <<'PY'
import json
import sqlite3
import sys
from datetime import datetime, timedelta, timezone

N = "orchestration_v2_projection_"
db = sqlite3.connect(sys.argv[1])


def ago(minutes):
    return (datetime.now(timezone.utc) - timedelta(minutes=minutes)).strftime("%Y-%m-%dT%H:%M:%S.000Z")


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
db.execute("INSERT INTO projection_projects VALUES ('p', ?, NULL)", (sys.argv[2],))
for tid, parent, status, started, asked in (("parent", None, "completed", 600, None), ("child", "parent", "running", 30, 6),
                                            ("works", "parent", "running", 600, None), ("early", "parent", "running", 30, 2),
                                            ("person", None, "running", 30, 20)):
    lineage = {"parentThreadId": parent, "relationshipToParent": "subagent" if parent else None}
    db.execute(f"INSERT INTO {N}threads VALUES (?, 'p', NULL, NULL, 'claudeAgent_worker', ?)", (tid, json.dumps({
        "activeProviderThreadId": None, "lineage": lineage, "settledOverride": None, "settledAt": None, "snoozedUntil": None, "pullRequests": []})))
    db.execute(f"INSERT INTO {N}runs VALUES (?, ?, 1, 'claudeAgent', NULL, ?, ?, ?, ?)",
               ("turn-" + tid, tid, status, ago(started), ago(30) if status == "completed" else None, json.dumps({"startedAt": ago(started)})))
    if parent:
        db.execute(f"INSERT INTO {N}subagents VALUES (?, ?, ?, 'app_owned', 'running', ?, NULL, ?, NULL)", ("task-" + tid, parent, tid, ago(started), ago(1)))
    if asked:
        db.execute(f"INSERT INTO {N}runtime_requests VALUES (?, ?, 'command', 'pending', ?)", ("request-" + tid, tid, ago(asked)))
db.commit()
PY
cat > "$base/t3" <<'SH'
#!/usr/bin/env bash
case "$2" in
    show) printf '{"thread":{"threadId":"%s","projectId":"p","title":"x","status":"completed","settled":false,"latestRunId":"turn-%s"},"messages":[]}\n' "$3" "$3" ;;
    send) printf '%s: %s\n' "$3" "$(sed -e 's/ since 20[0-9T:.-]*Z/ since <time>/')" >> "$(dirname "$0")/sent" ;;
    *) exit 1 ;;
esac
SH
chmod +x "$base/t3" || setup_error "command line"
: > "$base/sent"
mkdir -p "$base/t3home/userdata" || setup_error "T3 home"
printf '{"providerInstances":{"claudeAgent_worker":{"driver":"claudeAgent","enabled":true,"config":{}}}}\n' > "$base/t3home/userdata/settings.json"
python3 -I "$base/build.py" "$base/t3home/userdata/statev2.sqlite" "$(pwd -P)" || setup_error database

look() {
    env -u T3_SEND_DB T3_SEND_PROJECT="$(pwd -P)" XDG_STATE_HOME="$base/record" T3CODE_HOME="$base/t3home" T3_SEND_BIN="$base/t3" bash scripts/t3/lost-runs.sh "$@" > "$base/out" 2>"$base/err" \
        || { cat "$base/err"; fail "lost-runs.sh $* ended with an error"; }
    awk -F'\t' 'NF > 1 {print $1, $2, $3, $4, $5}' "$base/out"
}
listed="$(look)" || { echo "$listed"; exit 1; }
printf 'the list:\n%s\n' "$listed"
[ "$listed" = "approval wake child parent request-child" ] || fail "the list does not name the one child that waits for an approval, and its parent"
[ ! -s "$base/sent" ] || fail "listing alone sent a message"
woken="$(look --wake)" || { echo "$woken"; exit 1; }
again="$(look --wake)" || { echo "$again"; exit 1; }
printf 'after two runs with --wake:\n%s\nmessages:\n%s\n' "$again" "$(cat "$base/sent")"
[ "$(grep -c . "$base/sent")" = 1 ] || fail "there is not exactly one message"
[ "$again" = "approval already-woken child parent request-child" ] || fail "the second run does not know that the parent was told"
case "$(cat "$base/sent")" in
    "parent: "*"thread child (task task-child)"*"(command) since <time>"*"task_cancel"*) ;;
    *) fail "the message does not tell the parent which child waits, for what, since when and how to end it" ;;
esac
echo "EVIDENCE-CLAIM holds"
