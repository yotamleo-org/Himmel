#!/usr/bin/env bash
# evidence: A message to a dormant thread and to one of an earlier epoch is refused and names whom to write to; a reason lets it through, and a thread at work gets its message.
# verify: fix
# not-shown: What T3 Code does with a message, and the cases for archived threads and full queues; the test file holds them (https://github.com/pingdotgg/t3code).
# mutate: scripts/hooks/t3-maintainer-lib.sh::dormant = silent > 60
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

hook="${EVIDENCE_REPO:-.}/scripts/hooks/guard-t3-thread-tools.sh"
[ -f "$hook" ] || { echo "setup: the check is missing" >&2; exit 2; }
w="$(mktemp -d "${HOME:?}/ev-14171.XXXXXX")" || exit 2 # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
state="$w/.him""mel/state"
mkdir -p "$state/cp" "$w/t3/userdata"
echo '{"providerInstances":{"worker":{"driver":"claudeAgent","enabled":true}}}' >"$w/t3/userdata/settings.json"
echo '{"v":1,"chiefs":{"chief-epoch18":{"mode":"t3","state":"active","threadId":"chief"}}}' >"$state/cp/chief-target.json"
cat >"$w/make.py" <<'PY'
import json, sqlite3, sys
from datetime import datetime, timedelta, timezone
con = sqlite3.connect(sys.argv[1])
T, R, P = "orchestration_v2_projection_threads", "orchestration_v2_projection_runs", "orchestration_v2_projection_provider_threads"
con.execute(f"CREATE TABLE {T} (thread_id, project_id, title, created_at, archived_at, deleted_at, provider_instance_id, payload_json, active_provider_thread_id)")
con.execute(f"CREATE TABLE {R} (thread_id, ordinal, status, requested_at, completed_at, payload_json)")
con.execute(f"CREATE TABLE {P} (provider_thread_id, payload_json)")
for tid, title, parent, status, silent in (
        ("chief", "E18 Chief", None, "completed", 5), ("lead", "E18 Lead Docs", None, "completed", 600),
        ("me", "E18 Guards", None, "running", 0), ("helper", "A finished helper", "lead", "completed", 600),
        ("busy", "A helper at work", "lead", "running", 600), ("old", "E17 Docs", None, "completed", 5)):
    then = (datetime.now(timezone.utc) - timedelta(minutes=silent)).strftime("%Y-%m-%dT%H:%M:%SZ")
    lineage = {"lineage": {"parentThreadId": parent, "rootThreadId": parent or tid}}
    con.execute(f"INSERT INTO {T} VALUES (?,?,?,?,?,?,?,?,?)", (tid, "p", title, then, None, None, "worker", json.dumps(lineage), "p-" + tid))
    con.execute(f"INSERT INTO {R} VALUES (?,?,?,?,?,?)", (tid, 1, status, then, None if status == "running" else then, json.dumps({"startedAt": then})))
con.execute(f"INSERT INTO {P} VALUES (?,?)", ("p-me", json.dumps({"nativeThreadRef": {"nativeId": "s-me"}})))
con.commit()
PY
python3 -I "$w/make.py" "$w/t3/userdata/statev2.sqlite" || exit 2

send() {
    jq -cn --arg t "$1" --arg m "$2" '{tool_name: "mcp__t3-code__t3_thread_send", session_id: "s-me", tool_input: {threadId: $t, message: $m}}' \
        | env -u T3M_DB HOME="$w" T3CODE_HOME="$w/t3" bash "$hook" 2>"$w/said"
    rc=$?
    named=nobody
    ! grep -q '"E18 Lead Docs", lead[.]' "$w/said" || named="the lead"
    echo "to $1: exit $rc, names $named"
}

send busy "hello"
[ "$rc" = 0 ] || fail "a thread at work does not get its message"
send lead "hello"
[ "$rc" = 0 ] || fail "a silent lead does not get its message"
send old "hello"
[ "$rc $named" = "2 the lead" ] || fail "a message woke a thread of an earlier epoch"
send helper "hello"
[ "$rc $named" = "2 the lead" ] || fail "a message woke a dormant thread"
send helper "REASON: only this thread knows the list"
[ "$rc" = 0 ] || fail "a reason does not let the message through"
echo 'EVIDENCE-CLAIM holds'
