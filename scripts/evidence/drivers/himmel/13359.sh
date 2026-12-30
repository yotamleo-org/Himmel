#!/usr/bin/env bash
# evidence: the load row writer lists a T3 chief and sub-chief with real thread titles, writes each a row once it is archived, and gives a builder none
# verify: fix
# mutate: scripts/handover/chief-kit/chief-load-row.sh::or (tid in delegators and T3_CHIEF_WORD.search(title))
# not-shown: the live T3 database (https://github.com/pingdotgg/t3code); this one is made up with the columns the writer reads
set -u

repo="${EVIDENCE_REPO:-$PWD}"
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

tmp="$(mktemp -d "${TMPDIR:?}/ev13359.XXXXXX")" || fail "mktemp failed" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/home" "$tmp/cp" "$tmp/bucket" "$tmp/cfg/projects"
db="$tmp/statev2.sqlite"

threads() {
    python3 -I - "$db" "$1" <<'PY'
import datetime, json, sqlite3, sys
db = sqlite3.connect(sys.argv[1])
if sys.argv[2] == "archive":
    db.execute("UPDATE orchestration_v2_projection_threads SET archived_at=updated_at")
else:
    db.executescript("""
CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, project_id TEXT NOT NULL, title TEXT NOT NULL,
  created_at TEXT NOT NULL, updated_at TEXT NOT NULL, archived_at TEXT, deleted_at TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_runs (run_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL);
CREATE TABLE orchestration_v2_projection_messages (message_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, role TEXT NOT NULL);
""")
    now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
    for tid, title, parent in (("chief", "Epoch 16 chief priorities", None),
                               ("sub", "E16 T1 Sub-Chief: ship line", "chief"),
                               ("builder", "builder: test-chief-wait-stream", "sub")):
        payload = {"providerInstanceId": "claudeAgent",
                   "lineage": {"parentThreadId": parent, "relationshipToParent": "subagent" if parent else None}}
        db.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?,?,NULL,NULL,?)",
                   (tid, "p", title, now, now, json.dumps(payload)))
db.commit()
PY
}
write() {
    HOME="$tmp/home" CP_STATE_DIR="$tmp/cp" CLAUDE_CONFIG_DIR="$tmp/cfg" \
        bash "$repo/scripts/handover/chief-kit/chief-load-row.sh" --bucket "$tmp/bucket" --live-checkpoint --t3-db "$db" >/dev/null 2>&1
}

threads create || fail "the made-up database was not written"
write || fail "the checkpoint did not finish"
listed="$(jq -r '[.sessions[].id] | sort | join(" ")' "$tmp/bucket/chief-load-live.json")"
echo "listed while live: $listed"
threads archive || fail "the made-up database was not changed"
write || fail "the checkpoint after archiving did not finish"
rows="$(jq -r '.shift | split("@")[0]' "$tmp/bucket"/*.jsonl 2>/dev/null | sort | paste -sd ' ')"
echo "rows once archived: $rows"

[ "$listed" = "chief sub" ] || fail "the live list is not the chief and the sub-chief"
[ "$rows" = "t3:chief t3:sub" ] || fail "the rows are not one for the chief and one for the sub-chief"

echo "EVIDENCE-CLAIM holds"
