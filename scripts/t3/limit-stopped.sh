#!/usr/bin/env bash
set -uo pipefail
usage() {
    cat <<'EOF'
Usage: limit-stopped.sh [--hours <n>]
Lists the Claude threads of T3 Code whose latest run failed in the last <n> hours (default 24), and what to do with each.
The failed parent of such a thread is listed too. One that is not a Claude thread is a check row, or pending.
One tab row per thread, then a line of counts:
  <what> <threadId> <parentThreadId|-> r<failed run> <stoppedAt>
  stopped=<direct, parent, later and closed> check=<n> pending=<n> newest_run=<time|->
what:
  direct   stopped by a usage limit: send to this thread. It has no parent, or its parent is closed
  parent   stopped by a usage limit: send to its parent, which decides about its helper
  later    stopped by a usage limit, and its parent is stopped too: the parent handles it once it runs
  closed   stopped by a usage limit and closed, by T3 or by a person: do not send to it, its parent decides
  check    do not send, read the thread: another failure, a failure without a known class, a provider that
           cannot be told, or a parent that somebody stopped or that is itself a check row
  pending  T3 starts a queued run by itself: do not send. A queued run that T3 holds back does not count
A run that was cancelled before it started does not count as the latest run. The latest run
is the one that ended last, because T3 can start held messages out of order.
A stopped parent is listed even when its own stop is older than <n> hours.
Prints ids and times only. Changes no data in the T3 database, sends nothing, starts nothing. Reads one T3 home.
Exit: 0 list printed, also when empty; 2 usage, or python3 is missing; 3 the database is missing, incomplete or cannot be read.
Environment: T3_CTX_DB (database file), T3CODE_HOME.
EOF
}
hours=24
case "$#:${1:-}" in
    0:) ;;
    1:--help) usage; exit 0 ;;
    2:--hours) hours="$2" ;;
    *) usage >&2; exit 2 ;;
esac
case "$hours" in ''|0*|*[!0-9]*|?????*) usage >&2; exit 2 ;; esac
command -v python3 >/dev/null 2>&1 || { echo "limit-stopped: python3 is required" >&2; exit 2; }
exec python3 -I - "$hours" "${T3_CTX_DB:-${T3CODE_HOME:-$HOME/.t3}/userdata/statev2.sqlite}" <<'PY'
import json
import os
import re
import sqlite3
import sys
from datetime import datetime, timedelta, timezone
from urllib.parse import quote

THREADS = "orchestration_v2_projection_threads"
RUNS = "orchestration_v2_projection_runs"
ITEMS = "orchestration_v2_projection_turn_items"
PROVIDERS = "orchestration_v2_projection_provider_threads"
NEEDED = {
    THREADS: {"thread_id", "archived_at", "deleted_at", "payload_json"},
    RUNS: {"run_id", "thread_id", "ordinal", "status", "provider", "provider_thread_id", "requested_at", "completed_at",
           "payload_json"},
    ITEMS: {"thread_id", "run_id", "type", "status", "payload_json"},
    PROVIDERS: {"provider_thread_id", "provider", "driver"},
}
WHATS = ("direct", "parent", "later", "closed", "check", "pending")
FAILED = ("error", "failed")
STOPPED_BY_HAND = ("cancelled", "interrupted")
OTHER_DRIVERS = ("acpRegistry", "antigravity", "codex", "cursor", "fx", "grok", "kiro", "muse", "opencode", "pi")
FIELD = re.compile(r"[!-~]{1,400}")


class Unreadable(Exception):
    pass


def check_schema(db):
    for table, needed in NEEDED.items():
        missing = needed - {row[1] for row in db.execute(f"PRAGMA table_info({table})")}
        if missing:
            raise Unreadable(f"{table} lacks {', '.join(sorted(missing))}")


class Threads:
    def __init__(self, db):
        self.db = db
        self.seen = {}

    def ids(self):
        return [row[0] for row in self.db.execute(
            f"SELECT thread_id FROM {THREADS} WHERE deleted_at IS NULL AND archived_at IS NULL")]

    def get(self, thread_id):
        if thread_id not in self.seen:
            self.seen[thread_id] = self.load(thread_id)
        return self.seen[thread_id]

    def load(self, thread_id):
        row = self.db.execute(f"SELECT payload_json FROM {THREADS} WHERE thread_id = ? AND deleted_at IS NULL "
                              "AND archived_at IS NULL", (thread_id,)).fetchone()
        if row is None:
            return None
        run = self.db.execute(
            "SELECT r.run_id, r.ordinal, r.status, r.requested_at, "
            "COALESCE(r.completed_at, json_extract(r.payload_json, '$.startedAt'), r.requested_at), "
            f"COALESCE(p.driver, p.provider, r.provider) FROM {RUNS} r "
            f"LEFT JOIN {PROVIDERS} p ON p.provider_thread_id = r.provider_thread_id "
            "WHERE r.thread_id = ? AND r.status <> 'queued' "
            "AND NOT (r.status = 'cancelled' AND json_extract(r.payload_json, '$.startedAt') IS NULL) "
            "ORDER BY COALESCE(r.completed_at, json_extract(r.payload_json, '$.startedAt'), r.requested_at) DESC, r.ordinal DESC LIMIT 1", (thread_id,)).fetchone()
        if run is None:
            return None
        body = json.loads(row[0])
        override = body.get("settledOverride")
        return {
            "parent": (body.get("lineage") or {}).get("parentThreadId"),
            "closed": override == "settled" or (override is None and bool(body.get("settledAt"))),
            "run": run[0], "ordinal": run[1], "status": run[2], "requested": run[3], "at": run[4], "driver": run[5],
        }

    def queued(self, thread_id):
        return self.db.execute(f"SELECT 1 FROM {RUNS} WHERE thread_id = ? AND status = 'queued' "
                               "AND json_extract(payload_json, '$.queueHeld') IS NOT 1 LIMIT 1",
                               (thread_id,)).fetchone() is not None

    def hit_limit(self, thread_id, run_id):
        return self.db.execute(
            f"SELECT 1 FROM {ITEMS} WHERE thread_id = ? AND run_id = ? AND type = 'error' AND status = 'failed' "
            "AND CASE WHEN json_valid(payload_json) THEN json_extract(payload_json, '$.failure.class') = 'usage_limit' "
            "ELSE 0 END LIMIT 1", (thread_id, run_id)).fetchone() is not None


def what_of(threads, thread_id, below=()):
    thread = threads.get(thread_id)
    if threads.queued(thread_id):
        return "pending"
    if thread["driver"] != "claudeAgent" or not threads.hit_limit(thread_id, thread["run"]):
        return "check"
    if thread["closed"]:
        return "closed"
    parent = threads.get(thread["parent"]) if thread["parent"] else None
    if parent is None or parent["closed"]:
        return "direct"
    if parent["status"] in FAILED:
        loop = thread["parent"] in (thread_id, *below)
        return "check" if loop or what_of(threads, thread["parent"], (thread_id, *below)) == "check" else "later"
    return "check" if parent["status"] in STOPPED_BY_HAND else "parent"


def read(db, since):
    check_schema(db)
    threads = Threads(db)
    newest, todo = "-", []
    for thread_id in threads.ids():
        thread = threads.get(thread_id)
        if thread is None:
            continue
        newest = thread["requested"] if newest == "-" else max(newest, thread["requested"])
        if thread["status"] in FAILED and thread["at"] >= since and thread["driver"] not in OTHER_DRIVERS:
            todo.append(thread_id)
    rows = {}
    while todo:
        thread_id = todo.pop()
        if thread_id in rows:
            continue
        thread, what = threads.get(thread_id), what_of(threads, thread_id)
        rows[thread_id] = (WHATS.index(what), thread["at"], thread_id, thread["parent"] or "-", f"r{thread['ordinal']}")
        parent = threads.get(thread["parent"]) if thread["parent"] else None
        todo.extend([thread["parent"]] if parent and parent["status"] in FAILED and not parent["closed"] else [])
    if not all(FIELD.fullmatch(str(field)) for row in rows.values() for field in row):
        raise Unreadable("a thread row has an unexpected form")
    return sorted(rows.values()), newest


def stop(text):
    print(f"limit-stopped: {text}", file=sys.stderr)
    sys.exit(3)


hours, path = int(sys.argv[1]), sys.argv[2]
if not os.path.isfile(path):
    stop("no T3 database at the configured place")
since = (datetime.now(timezone.utc) - timedelta(hours=hours)).strftime("%Y-%m-%dT%H:%M:%S")
db = None
try:
    db = sqlite3.connect("file:" + quote(os.path.abspath(path)) + "?mode=ro", uri=True, timeout=5.0)
    db.execute("BEGIN")
    rows, newest = read(db, since)
except Unreadable as err:
    stop(str(err))
except (sqlite3.Error, ValueError, AttributeError, TypeError) as err:
    stop(f"cannot read the T3 database ({type(err).__name__})")
finally:
    if db is not None:
        db.close()
count = [0] * len(WHATS)
for what, at, thread_id, parent, run in rows:
    count[what] += 1
    print("\t".join((WHATS[what], thread_id, parent, run, at)))
print(f"stopped={sum(count[:4])} check={count[4]} pending={count[5]} newest_run={newest}")
PY
