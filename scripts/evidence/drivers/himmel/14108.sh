#!/usr/bin/env bash
# verify: fix
# evidence: T3 thread-list ignores background tasks of a stopped session, and owed-events keeps an acknowledged staged notice away for 7 days
# mutate: scripts/handover/chief-kit/owed-events.py::and now - closed_epoch.get(r['id'], r.get('epoch', 0)) < 7 * 86400
# not-shown: the live T3 Code server and Jira (scratch databases and a stand-in), the repairs of lost-runs, station-checks and pipeline-cadence (shown by their test rows), and any host other than Linux
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
for req in \
    scripts/t3/thread-list.sh \
    scripts/handover/chief-kit/owed-events.py; do
    [ -f "$req" ] || fail "missing $req"
done

W="$(mktemp -d "${TMPDIR:?}/ev14108.XXXXXX")" || fail "no scratch directory" # prim-ok: driver runs alone in the sandbox
trap 'rm -rf "$W"' EXIT

mkdir -p "$W/s1/proj" "$W/s1/db"
cat >"$W/s1/t3-old" <<'STUB'
#!/usr/bin/env bash
echo "Unrecognized flag: --unsettled in command t3 thread list"
exit 1
STUB
chmod +x "$W/s1/t3-old"
python3 -I - "$W/s1/db/statev2.sqlite" "$W/s1/proj" <<'PY' || fail "step 1 fixture failed"
import json, sqlite3, sys
c = sqlite3.connect(sys.argv[1])
c.executescript("""
CREATE TABLE projection_projects (project_id TEXT, workspace_root TEXT, deleted_at TEXT);
CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, project_id TEXT, title TEXT, created_at TEXT, updated_at TEXT, archived_at TEXT, deleted_at TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_runs (run_id TEXT, thread_id TEXT, ordinal INTEGER, status TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT, thread_id TEXT, provider_session_id TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_provider_sessions (provider_session_id TEXT, status TEXT);
CREATE TABLE orchestration_v2_projection_turn_items (turn_item_id TEXT, thread_id TEXT, run_id TEXT, type TEXT, status TEXT, payload_json TEXT);
""")
when = "2026-12-12T00:00:00.000Z"
c.execute("INSERT INTO projection_projects VALUES ('p', ?, NULL)", (sys.argv[2],))
rows = [
    ("bg-live", "Live session", None, "running", [{"taskId": "live-1", "kind": "command"}]),
    ("bg-dead", "Dead session", None, "stopped", [{"taskId": "stale-1", "kind": "command"}]),
    ("set-at", "Settled by settledAt", when, None, None),
]
for tid, title, settled_at, sess_status, tasks in rows:
    payload = {
        "settledOverride": None,
        "settledAt": settled_at,
        "modelSelection": {"instanceId": "i", "model": "m"},
        "pullRequests": [],
        "activeProviderThreadId": None,
        "lineage": {"parentThreadId": None, "relationshipToParent": None},
    }
    c.execute(
        "INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?,?,?,?,?)",
        (tid, "p", title, when, when, None, None, json.dumps(payload)),
    )
    c.execute(
        "INSERT INTO orchestration_v2_projection_runs VALUES (?,?,?,?,?)",
        ("run-" + tid + "-0", tid, 0, "completed", json.dumps({"startedAt": when})),
    )
    if tasks:
        sid = "ps-" + tid
        c.execute("INSERT INTO orchestration_v2_projection_provider_sessions VALUES (?,?)", (sid, sess_status))
        c.execute(
            "INSERT INTO orchestration_v2_projection_provider_threads VALUES (?,?,?,?)",
            ("pt-" + tid, tid, sid, json.dumps({"pendingBackgroundTasks": tasks})),
        )
c.commit()
PY
s1_out="$(T3_SEND_BIN="$W/s1/t3-old" T3_SEND_PROJECT="$W/s1/proj" T3_USERDATA="$W/s1/db" bash scripts/t3/thread-list.sh --census 2>&1)"
s1_rc=$?
[ "$s1_rc" -eq 0 ] || fail "thread-list --census exited $s1_rc"
s1_live="$(printf '%s\n' "$s1_out" | jq -r '.threads[] | select(.threadId == "bg-live") | .backgroundTasks')"
s1_dead="$(printf '%s\n' "$s1_out" | jq -r '.threads[] | select(.threadId == "bg-dead") | .backgroundTasks')"
s1_set="$(printf '%s\n' "$s1_out" | jq -r '[.threads[] | select(.threadId == "set-at")] | length')"
echo "1. thread-list.sh --census: live-session bg=$s1_live, stopped-session bg=$s1_dead, settledAt listed=$s1_set"
[ "$s1_live" = "1" ] || fail "live provider session background task not counted (got $s1_live)"
[ "$s1_dead" = "0" ] || fail "stopped provider session background task still counted (got $s1_dead)"
[ "$s1_set" = "0" ] || fail "settledAt thread still listed as unsettled (got $s1_set)"

mkdir -p "$W/s3/bucket"
cat >"$W/s3/jira" <<'STUB'
#!/bin/sh
case "$1" in
  comment) printf '%s\n' "$3" >> "$0.c.$2" ;;
  comments) cat "$0.c.$2" 2>/dev/null; exit 0 ;;
esac
STUB
chmod +x "$W/s3/jira"
T0=1794873600
W2=$((T0 + 8 * 86400))
AFTER_1H=$((W2 + 3600))
AFTER_7D=$((W2 + 7 * 86400))
OWE_NOW_EPOCH="$T0" OWE_JIRA_CLI="$W/s3/jira" bash scripts/handover/chief-kit/owe.sh add \
    --bucket "$W/s3/bucket" --chief c --kind step --key ACME-100 \
    --text "run it on a fresh test VM" \
    --metadata '{"actor":"proof","action":"next-step","due":"2026-11-30","source_pr":9001}' >/dev/null || fail "owe.sh add failed"
printf '[]' | python3 -I scripts/handover/chief-kit/owed-events.py --bucket "$W/s3/bucket" --now "$T0" >/dev/null || fail "owed-events tick 1 failed"
s3_nid="$(OWE_NOW_EPOCH="$T0" OWE_JIRA_CLI="$W/s3/jira" bash scripts/handover/chief-kit/owe.sh list --all --json --bucket "$W/s3/bucket" | jq -r '.[] | select(.event == "proof-staged" and (.closed | not)) | .id' | head -n 1)"
[ -n "$s3_nid" ] || fail "initial proof-staged notice not created"
printf '[]' | python3 -I scripts/handover/chief-kit/owed-events.py --bucket "$W/s3/bucket" --now "$W2" >/dev/null || fail "owed-events tick 2 failed"
OWE_NOW_EPOCH="$W2" OWE_JIRA_CLI="$W/s3/jira" bash scripts/handover/chief-kit/owe.sh close --bucket "$W/s3/bucket" --id "$s3_nid" --key seen >/dev/null || fail "owe.sh close failed"
printf '[]' | python3 -I scripts/handover/chief-kit/owed-events.py --bucket "$W/s3/bucket" --now "$AFTER_1H" >/dev/null || fail "owed-events tick 3 failed"
s3_soon="$(OWE_NOW_EPOCH="$AFTER_1H" OWE_JIRA_CLI="$W/s3/jira" bash scripts/handover/chief-kit/owe.sh list --all --json --bucket "$W/s3/bucket" | jq '[.[] | select(.event == "proof-staged" and (.closed | not))] | length')"
printf '[]' | python3 -I scripts/handover/chief-kit/owed-events.py --bucket "$W/s3/bucket" --now "$AFTER_7D" >/dev/null || fail "owed-events tick 4 failed"
s3_week="$(OWE_NOW_EPOCH="$AFTER_7D" OWE_JIRA_CLI="$W/s3/jira" bash scripts/handover/chief-kit/owe.sh list --all --json --bucket "$W/s3/bucket" | jq '[.[] | select(.event == "proof-staged" and (.closed | not))] | length')"
echo "2. owed-events.py: open staged notices after 1h=$s3_soon, after 7d=$s3_week"
[ "$s3_soon" = "0" ] || fail "staged proof notice returned within 7 days of ack (open=$s3_soon)"
[ "$s3_week" = "1" ] || fail "staged proof notice did not return after 7 days (open=$s3_week)"

echo "EVIDENCE-CLAIM holds"
