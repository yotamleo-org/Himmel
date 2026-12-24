#!/usr/bin/env bash
# evidence: After a usage limit stopped a chief long ago and helpers under it and under a running chief just now, limit-stopped.sh names whom to write to, names a chief whose waiting message T3 holds back, never tells to write to a closed helper or to a thread that T3 starts by itself, and drops the chief once it runs again.
# verify: feature
# mutate: scripts/t3/limit-stopped.sh::todo.extend([thread["parent"]]
set -uo pipefail
# not-shown: A real account switch and the messages a chief sends (https://github.com/pingdotgg/t3code is not run).

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo "fixture setup failed: $1" >&2; exit 2; }

base="$(mktemp -d "$HOME/ev11157.XXXXXX")" || setup_error tmpdir # prim-ok: the sandbox provides a private disk-backed HOME
trap 'rm -rf -- "$base"' EXIT
cat > "$base/build.py" <<'PY'
import json
import sqlite3
import sys
from datetime import datetime, timedelta, timezone

NAME = "orchestration_v2_projection_"
db = sqlite3.connect(sys.argv[1])
if sys.argv[2] == "build":
    db.executescript(f"""
CREATE TABLE {NAME}threads (thread_id TEXT, archived_at TEXT, deleted_at TEXT, payload_json TEXT);
CREATE TABLE {NAME}runs (run_id TEXT, thread_id TEXT, ordinal INTEGER, status TEXT, provider TEXT, provider_thread_id TEXT, requested_at TEXT, completed_at TEXT, payload_json TEXT);
CREATE TABLE {NAME}turn_items (thread_id TEXT, run_id TEXT, type TEXT, status TEXT, updated_at TEXT, payload_json TEXT);
CREATE TABLE {NAME}provider_threads (provider_thread_id TEXT, provider TEXT, driver TEXT);
""")
    for tid, parent, runs, closed, hours in (("chief-a", None, ["failed"], False, 30), ("helper-a", "chief-a", ["failed"], False, 1),
                                             ("chief-b", None, ["running"], False, 1), ("helper-b", "chief-b", ["failed"], False, 1),
                                             ("closed-b", "chief-b", ["failed"], True, 1), ("queued", None, ["failed", "queued"], False, 1),
                                             ("held", None, ["failed", "held"], False, 3), ("steered", None, ["failed", "unstarted"], False, 2),
                                             ("went-on", None, ["failed", "completed"], False, 1)):
        at = (datetime.now(timezone.utc) - timedelta(hours=hours)).strftime("%Y-%m-%dT%H:%M:%S.000Z")
        db.execute(f"INSERT INTO {NAME}threads VALUES (?,NULL,NULL,?)",
                   (tid, json.dumps({"lineage": {"parentThreadId": parent}, "settledOverride": "settled" if closed else None})))
        for n, status in enumerate(runs, 1):
            db.execute(f"INSERT INTO {NAME}runs VALUES (?,?,?,?,'claudeAgent',NULL,?,?,?)",
                       (f"{tid}-{n}", tid, n, {"held": "queued", "unstarted": "cancelled"}.get(status, status), at, at,
                        json.dumps({"startedAt": at if status in ("failed", "running", "completed") else None, "queueHeld": status == "held"})))
            if status == "failed":
                db.execute(f"INSERT INTO {NAME}turn_items VALUES (?,?,'error','failed',?,?)",
                           (tid, f"{tid}-{n}", at, json.dumps({"failure": {"class": "usage_limit"}})))
else:
    db.execute(f"INSERT INTO {NAME}runs SELECT 'chief-a-2', thread_id, 2, 'running', provider, NULL, requested_at, NULL, payload_json FROM {NAME}runs WHERE run_id = 'chief-a-1'")
db.commit()
PY
python3 -I "$base/build.py" "$base/state.sqlite" build || setup_error database

list() { env T3_CTX_DB="$base/state.sqlite" bash scripts/t3/limit-stopped.sh 2>/dev/null | cut -f1-2 | tr '\t' ' ' | sed 's/ newest_run=.*//'; }
first="$(list)"; first_rc=$?
printf 'after the stop:\n%s\n' "$first"
[ "$first" = "$(printf 'direct chief-a\ndirect held\ndirect steered\nparent helper-b\nlater helper-a\nclosed closed-b\npending queued\nstopped=6 check=0 pending=1')" ] || fail "the stopped threads are not all named with whom to write to"
python3 -I "$base/build.py" "$base/state.sqlite" wake || setup_error wake
second="$(list)"; second_rc=$?
printf 'after the chief runs again:\n%s\n' "$second"
[ "$second" = "$(printf 'direct held\ndirect steered\nparent helper-a\nparent helper-b\nclosed closed-b\npending queued\nstopped=5 check=0 pending=1')" ] || fail "the list does not follow the chief that runs again"
[ "$first_rc$second_rc" = 00 ] || fail "the list ended with an error"
echo "EVIDENCE-CLAIM holds"
