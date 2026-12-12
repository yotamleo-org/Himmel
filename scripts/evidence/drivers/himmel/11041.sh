#!/usr/bin/env bash
# evidence: on a T3 CLI without the census flags, thread-slots.sh counts the running threads from statev2.sqlite read-only, and leaves the database unchanged.
# not-shown: the live T3 database and host, a fixture database with the tables the reader names stands in
# not-shown: a CLI that has the flags, a missing, symlinked or incompatible database, and macOS
set -u

. scripts/lib/prim.sh || { echo "EVIDENCE-CLAIM fails: no prim.sh"; exit 1; }
W="$(tmpdir)" || { echo "EVIDENCE-CLAIM fails: no scratch dir"; exit 1; }
trap 'rm -rf "$W"' EXIT
H="$W/himmel"; B="$W/state/himmel"; U="$W/userdata"
mkdir -p "$W/home" "$H" "$B" "$U"
cp -R scripts "$H/"
git -C "$H" init -q

printf '#!/bin/sh\necho "Unrecognized flag: --unsettled in command t3 thread list"\nexit 1\n' >"$W/t3"
chmod +x "$W/t3"

python3 -I - "$U/statev2.sqlite" "$H" <<'PY' || { echo "EVIDENCE-CLAIM fails: no fixture database"; exit 1; }
import json, os, sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.executescript("""
CREATE TABLE projection_projects (project_id TEXT, workspace_root TEXT, deleted_at TEXT);
CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, project_id TEXT, title TEXT, created_at TEXT,
    updated_at TEXT, payload_json TEXT, deleted_at TEXT, archived_at TEXT);
CREATE TABLE orchestration_v2_projection_runs (thread_id TEXT, run_id TEXT, ordinal INTEGER, status TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_provider_threads (thread_id TEXT, provider_thread_id TEXT, payload_json TEXT);
CREATE TABLE orchestration_v2_projection_turn_items (thread_id TEXT, turn_item_id TEXT, run_id TEXT, type TEXT,
    status TEXT, payload_json TEXT);
""")
con.execute("INSERT INTO projection_projects VALUES ('p', ?, NULL)", (os.path.realpath(sys.argv[2]),))
at = "2026-01-01T00:00:00Z"
for tid, title, payload, status in (
        ("th-bound", "DEMO-1 build", {}, "running"),
        ("th-child", "delegated, never bound", {"lineage": {"relationshipToParent": "subagent"}}, "running"),
        ("th-done", "DEMO-2 build", {"settledOverride": "settled"}, "completed")):
    con.execute("INSERT INTO orchestration_v2_projection_threads VALUES (?, 'p', ?, ?, ?, ?, NULL, NULL)",
                (tid, title, at, at, json.dumps(payload)))
    con.execute("INSERT INTO orchestration_v2_projection_runs VALUES (?, ?, 1, ?, '{}')", (tid, "run-" + tid, status))
con.commit()
con.close()
PY

: >"$B/DEMO-1-a.md"
printf '{"schema":1,"workers":[{"doc":"%s","label":"DEMO-1-a","lane":"t3","t3_thread":"th-bound"}]}\n' "$B/DEMO-1-a.md" >"$B/one.fleet.json"
before="$(cksum <"$U/statev2.sqlite")"

echo "The T3 CLI rejects the census flags. The database holds two running threads and one settled thread."
echo "thread-slots.sh prints:"
proj=JIRA_PROJECT_
pk="${proj}KEY=DEMO"
out="$(env -i PATH="$PATH" HOME="$W/home" TMPDIR="$W" "$pk" T3_SEND_BIN="$W/t3" T3_USERDATA="$U" \
    bash "$H/scripts/t3/thread-slots.sh" --bucket "$B" 2>&1 </dev/null)"
rc=$?
printf '%s\n' "$out" | awk -F'\t' 'NF >= 4 { print "   " $1 " " $4 } NF < 4 { print "   " substr($0, 1, 150) }'
echo "   exit $rc"
rows="$(printf '%s\n' "$out" | awk -F'\t' 'NF >= 4 { print $1 " " $4 }' | sort)"
want="$(printf '%s\n' "occupied th-bound" "unbound th-child" | sort)"

if [ "$rc" != 0 ] || [ "$rows" != "$want" ] || [ "$(printf '%s\n' "$out" | tail -n 1)" != "slots t3=2 pending=0 ciwait=0 held=0 idle=0" ]; then
    echo "EVIDENCE-CLAIM fails: want one slot row per running thread, counted from the database"
    exit 1
fi
if [ "$(cksum <"$U/statev2.sqlite")" != "$before" ]; then
    echo "EVIDENCE-CLAIM fails: the database changed"
    exit 1
fi
echo "the database is unchanged"
echo "EVIDENCE-CLAIM holds"
