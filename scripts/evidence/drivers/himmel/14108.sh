#!/usr/bin/env bash
# verify: fix
# evidence: T3 thread-list ignores stopped-session background tasks, lost-runs marks usage-limit failures, owed-events suppresses acked staged notices for 7 days, station-checks keeps empty-zone fields aligned, and pipeline-cadence omits daily from its weekly health prompt.
# mutate: scripts/handover/chief-kit/owed-events.py::and now - closed_epoch.get(r['id'], r.get('epoch', 0)) < 7 * 86400
# not-shown: the live T3 Code server, GitHub, Google Cloud, Jira and crontab (replaced by scratch databases and stand-ins), and any host other than Linux
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
for req in \
    scripts/t3/thread-list.sh \
    scripts/t3/lost-runs.sh \
    scripts/handover/chief-kit/owed-events.py \
    scripts/state/station-checks.sh \
    scripts/luna/pipeline-cadence.sh; do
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

mkdir -p "$W/s2/proj" "$W/s2/home" "$W/s2/state"
python3 -I - "$W/s2/state.sqlite" "$W/s2/proj" <<'PY' || fail "step 2 fixture failed"
import json, sqlite3, sys
P = "orchestration_v2_projection_"
CASE = "CASE WHEN json_valid(payload_json) THEN json_extract(payload_json, '$.%s') END"
c = sqlite3.connect(sys.argv[1])
c.executescript(f"""
CREATE TABLE projection_projects (project_id TEXT PRIMARY KEY, title TEXT NOT NULL, workspace_root TEXT NOT NULL, deleted_at TEXT);
CREATE TABLE {P}threads (thread_id TEXT PRIMARY KEY, project_id TEXT NOT NULL, title TEXT NOT NULL, updated_at TEXT NOT NULL,
  archived_at TEXT, deleted_at TEXT, payload_json TEXT NOT NULL);
CREATE INDEX {P}threads_project_settled_idx ON {P}threads(project_id, deleted_at, archived_at, thread_id,
  {CASE % 'lineage.relationshipToParent'}, {CASE % 'lineage.rootThreadId'}, {CASE % 'lineage.sideChat'},
  {CASE % 'delegatedFrom.environmentId'}, {CASE % 'delegatedFrom.threadId'}, {CASE % 'settledOverride'}, {CASE % 'settledAt'});
CREATE TABLE {P}runs (run_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, ordinal INTEGER NOT NULL, provider TEXT NOT NULL,
  provider_thread_id TEXT, status TEXT NOT NULL, requested_at TEXT NOT NULL, completed_at TEXT, payload_json TEXT NOT NULL);
CREATE TABLE {P}provider_sessions (provider_session_id TEXT PRIMARY KEY, thread_id TEXT, status TEXT NOT NULL);
CREATE TABLE {P}provider_threads (provider_thread_id TEXT PRIMARY KEY, thread_id TEXT, provider TEXT NOT NULL, driver TEXT,
  provider_session_id TEXT, payload_json TEXT NOT NULL);
CREATE TABLE {P}runtime_requests (runtime_request_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, kind TEXT NOT NULL,
  status TEXT NOT NULL, created_at TEXT NOT NULL);
CREATE TABLE {P}turn_items (turn_item_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, run_id TEXT, ordinal INTEGER NOT NULL,
  type TEXT NOT NULL, status TEXT NOT NULL, updated_at TEXT NOT NULL, payload_json TEXT NOT NULL);
CREATE TABLE {P}subagents (subagent_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, child_thread_id TEXT, origin TEXT NOT NULL,
  status TEXT NOT NULL, started_at TEXT, completed_at TEXT, updated_at TEXT NOT NULL, completion_delivery_state TEXT);
CREATE UNIQUE INDEX {P}runs_thread_ordinal_idx ON {P}runs(thread_id, ordinal);
CREATE INDEX {P}provider_threads_thread_idx ON {P}provider_threads(thread_id);
CREATE INDEX {P}runtime_requests_thread_status_idx ON {P}runtime_requests(thread_id, status);
CREATE INDEX {P}turn_items_thread_type_idx ON {P}turn_items(thread_id, type, status);
CREATE INDEX {P}subagents_thread_idx ON {P}subagents(thread_id, started_at, subagent_id);
CREATE INDEX {P}subagents_child_thread_idx ON {P}subagents(child_thread_id);
CREATE TABLE orchestration_v2_effect_outbox (effect_id TEXT PRIMARY KEY, status TEXT NOT NULL);
""")
when = "2026-12-12T00:00:00.000Z"
c.execute("INSERT INTO projection_projects VALUES ('p', 'demo', ?, NULL)", (sys.argv[2],))
c.execute(
    f"INSERT INTO {P}threads VALUES (?,?,?,?,?,?,?)",
    ("codex-limit", "p", "Codex thread", when, None, None, json.dumps({
        "settledOverride": None, "settledAt": None, "snoozedUntil": None, "pullRequests": [],
        "activeProviderThreadId": "list-codex-limit",
        "lineage": {"parentThreadId": None, "relationshipToParent": None},
    })),
)
c.execute(
    f"INSERT INTO {P}runs VALUES (?,?,?,?,?,?,?,?,?)",
    ("run-codex-limit-1", "codex-limit", 1, "codex", "list-codex-limit", "failed", when, when, json.dumps({"startedAt": when, "queueHeld": False})),
)
c.execute(f"INSERT INTO {P}provider_sessions VALUES (?,?,?)", ("session-codex-limit", "codex-limit", "ready"))
c.execute(
    f"INSERT INTO {P}provider_threads VALUES (?,?,?,?,?,?)",
    ("list-codex-limit", "codex-limit", "codex", "codex", "session-codex-limit", json.dumps({"pendingBackgroundTasks": []})),
)
c.execute(
    f"INSERT INTO {P}turn_items VALUES (?,?,?,?,?,?,?,?)",
    ("item1", "codex-limit", "run-codex-limit-1", 1, "error", "failed", when, json.dumps({
        "failure": {"class": "usage_limit", "code": None, "message": "limit reached"},
    })),
)
c.commit()
PY
s2_out="$(HOME="$W/s2/home" XDG_STATE_HOME="$W/s2/state" T3_SEND_DB="$W/s2/state.sqlite" T3_SEND_PROJECT="$W/s2/proj" bash scripts/t3/lost-runs.sh 2>&1)"
s2_rc=$?
[ "$s2_rc" -eq 0 ] || fail "lost-runs.sh exited $s2_rc"
s2_row="$(printf '%s\n' "$s2_out" | awk -F '\t' '$3 == "codex-limit" { print $1 ":" $2; exit }')"
echo "2. lost-runs.sh: codex usage_limit thread -> ${s2_row:-none}"
[ "$s2_row" = "failed:usage-limit" ] || fail "usage_limit thread classified as ${s2_row:-none}, expected failed:usage-limit"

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
echo "3. owed-events.py: open staged notices after 1h=$s3_soon, after 7d=$s3_week"
[ "$s3_soon" = "0" ] || fail "staged proof notice returned within 7 days of ack (open=$s3_soon)"
[ "$s3_week" = "1" ] || fail "staged proof notice did not return after 7 days (open=$s3_week)"

mkdir -p "$W/s4/stub" "$W/s4/home" "$W/s4/state"
: >"$W/s4/sent"
cat >"$W/s4/stub/alert-lib.sh" <<EOF
chief_first_alert() {
    printf '%s\t%s\t%s\n' "\$1" "\$2" "\$3" >>"$W/s4/sent"
    echo chief
}
EOF
cat >"$W/s4/stub/gh" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
cat >"$W/s4/stub/postmortem" <<'EOF'
#!/usr/bin/env bash
echo 'nothing new'
EOF
cat >"$W/s4/stub/stall" <<'EOF'
#!/usr/bin/env bash
echo 'STALL-SUMMARY stuck=0 queue=0'
EOF
cat >"$W/s4/stub/vmlease" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
cat >"$W/s4/stub/gcloud" <<EOF
#!/usr/bin/env bash
case "\$*" in
    *--project=p2*) echo '[]' ;;
    *) cat "$W/s4/machines" ;;
esac
EOF
chmod +x "$W/s4/stub"/*
printf '[{"name":"w-empty-zone","zone":"","lastStartTimestamp":"2026-01-01T00:00:00Z","labels":{"team":"ops"}}]\n' >"$W/s4/machines"
HOME="$W/s4/home" \
STATION_CHECK_STATE_DIR="$W/s4/state" \
STATION_CHECK_GH="$W/s4/stub/gh" \
STATION_CHECK_POSTMORTEM="$W/s4/stub/postmortem" \
STATION_CHECK_STALL="$W/s4/stub/stall" \
STATION_CHECK_VMLEASE="$W/s4/stub/vmlease" \
GCLOUD="$W/s4/stub/gcloud" \
STATION_CHECK_ALERT_LIB="$W/s4/stub/alert-lib.sh" \
GCP_WORKER_PROJECT="p1" \
GCP_RUNNERS_PROJECT="p2" \
GCP_RUNNERS_SA="ci@demo.invalid" \
bash scripts/state/station-checks.sh run --repo "$W/s4" >/dev/null 2>&1
s4_rc=$?
[ "$s4_rc" -eq 0 ] || fail "station-checks.sh exited $s4_rc"
s4_msg="$(tail -n 1 "$W/s4/sent" 2>/dev/null | cut -f3)"
echo "4. station-checks.sh: $s4_msg"
printf '%s\n' "$s4_msg" | grep -qF "Google machine w-empty-zone (an unusual zone) has been running for" || fail "empty zone shifted start time or zone field"
printf '%s\n' "$s4_msg" | grep -qF "(team=ops)" || fail "empty zone shifted labels field"

mkdir -p "$W/s5/home" "$W/s5/vault" "$W/s5/runners" "$W/s5/bin" "$W/s5/scratch"
cat >"$W/s5/crontab-fake.sh" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  -l) echo "no crontab for fakeuser" >&2; exit 1 ;;
  *) exit 0 ;;
esac
EOF
cat >"$W/s5/bin/claude" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$W/s5/crontab-fake.sh" "$W/s5/bin/claude"
s5_out="$(env -u USERPROFILE \
  OSTYPE=linux-gnu \
  HOME="$W/s5/home" \
  TMPDIR="$W/s5/scratch" \
  HIMMEL_TMP="$W/s5/scratch" \
  LUNA_VAULT_PATH="$W/s5/vault" \
  PIPELINE_CRONTAB="$W/s5/crontab-fake.sh" \
  PIPELINE_BAT_DIR="$W/s5/runners" \
  HIMMEL_PROVENANCE_DIR="$W/s5/provenance" \
  HIMMEL_FLOW_RUNS_LEDGER="$W/s5/flow-runs.jsonl" \
  WORKSPACE_TRUST_CONFIG="$W/s5/claude-trust.json" \
  PATH="$W/s5/bin:$PATH" \
  bash scripts/luna/pipeline-cadence.sh arm \
    --vault "$W/s5/vault" \
    --harvest-model sonnet \
    --synth-model sonnet \
    --health-model haiku \
    --dry-run 2>&1)"
s5_rc=$?
[ "$s5_rc" -eq 0 ] || fail "pipeline-cadence arm --dry-run exited $s5_rc"
s5_plain="${s5_out//\\/}"
s5_health="$(printf '%s\n' "$s5_plain" | grep -F 'obsidian-triage:vault-lint' | grep -F 'pipeline cadence run' | head -n 1 || true)"
s5_health_daily="$(printf '%s\n' "$s5_health" | grep -cF 'scheduled daily pipeline cadence' || true)"
s5_synth_daily="$(printf '%s\n' "$s5_plain" | grep -F '/synthesize-clips' | grep -cF 'scheduled daily pipeline cadence' || true)"
echo "5. pipeline-cadence.sh: the word daily is in the health prompt $s5_health_daily times, in the synth prompt $s5_synth_daily time."
[ -n "$s5_health" ] || fail "health prompt missing from dry-run output"
[ "$s5_health_daily" = "0" ] || fail "weekly health prompt still says daily"
[ "$s5_synth_daily" = "1" ] || fail "daily synth prompt lost daily wording"

echo "EVIDENCE-CLAIM holds"
