#!/usr/bin/env bash
# Promise: a thread that the usage limit stopped is listed with its restart, and a finished, settled or running thread is not.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
LIST="$HERE/limit-stopped.sh"
command -v python3 >/dev/null 2>&1 || { echo "skip - test-limit-stopped.sh: needs python3"; exit 0; }
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh"
T="$(tmpdir)" || { echo "FAIL: tmpdir failed" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT
fails=0
check() {
    if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: want [$2] got [$3]"; fails=$((fails+1)); fi
}

cat > "$T/fixture.py" <<'PY'
import json
import sqlite3
from datetime import datetime, timedelta, timezone

T, R, I, P = ("orchestration_v2_projection_" + x for x in ("threads", "runs", "turn_items", "provider_threads"))
TABLES = {
    T: "thread_id TEXT PRIMARY KEY, title TEXT, archived_at TEXT, deleted_at TEXT, payload_json TEXT",
    R: "run_id TEXT PRIMARY KEY, thread_id TEXT, ordinal INTEGER, provider TEXT NOT NULL, provider_thread_id TEXT, "
       "status TEXT, requested_at TEXT NOT NULL, completed_at TEXT, provider_instance_id TEXT, payload_json TEXT NOT NULL",
    I: "turn_item_id INTEGER PRIMARY KEY, thread_id TEXT, run_id TEXT, type TEXT, status TEXT, updated_at TEXT, payload_json TEXT",
    P: "provider_thread_id TEXT PRIMARY KEY, provider TEXT, driver TEXT, provider_instance_id TEXT",
}
NOW = datetime.now(timezone.utc)


def stamp(hours):
    return (NOW - timedelta(hours=hours)).strftime("%Y-%m-%dT%H:%M:%S.000Z")


def create(path, without=None):
    db = sqlite3.connect(path)
    db.execute("PRAGMA journal_mode = WAL")
    for name, columns in TABLES.items():
        if name != without:
            db.execute(f"CREATE TABLE {name} ({columns})")
    return db


def run(db, tid, n, status, ago=1, driver="claudeAgent", instance="claudeAgent_SECRET-LABEL", provider=None, cls="usage_limit", ended=True, asked=None):
    rid = f"{tid}-r{n}"
    payload = {"startedAt": None if status in ("queued", "held", "unstarted") else stamp(ago), **({"queueHeld": True} if status == "held" else {})}
    status = {"held": "queued", "unstarted": "cancelled"}.get(status, status)
    db.execute(f"INSERT INTO {R} VALUES (?,?,?,?,?,?,?,?,?,?)",
               (rid, tid, n, provider or driver or "x", f"p-{tid}", status, stamp(asked or ago), None if status in ("queued", "running") or not ended else stamp(ago), instance, json.dumps(payload)))
    if driver:
        db.execute(f"INSERT OR IGNORE INTO {P} VALUES (?,?,?,?)", (f"p-{tid}", driver, driver, instance))
    if status == "failed" and cls:
        body = "not json" if cls == "damaged" else json.dumps({"failure": {"class": cls, "message": "SECRET-TEXT"}})
        db.execute(f"INSERT INTO {I} VALUES (NULL,?,?,'error','failed',?,?)", (tid, rid, stamp(ago), body))


def thread(db, tid, runs, parent=None, closed=None, gone=None, **more):
    body = {"lineage": {"parentThreadId": parent}, "settledAt": stamp(0) if closed == "time" else None,
            "settledOverride": "settled" if closed == "override" else None}
    db.execute(f"INSERT INTO {T} VALUES (?,?,?,?,?)",
               (tid, "SECRET-TITLE", "x" if gone == "archived" else None, "x" if gone == "deleted" else None, json.dumps(body)))
    for n, status in enumerate(runs, 1):
        run(db, tid, n, status, **more)
PY
cat > "$T/build.py" <<'PY'
import sys

sys.path.insert(0, sys.argv[1])
from fixture import create, run, thread

db = create(sys.argv[1] + "/state.sqlite")
thread(db, "released", [])
for number, end, hours in ((1, "failed", 8), (2, "failed", 1.6), (3, "completed", 3)):
    run(db, "released", number, end, ago=hours)
for tid, first, last, hours in (("left-running", "running", "failed", 6.4), ("left-waiting", "waiting", "failed", 6.3),
                                ("left-completed", "completed", "failed", 6.2), ("went-on-after-left", "failed", "completed", 6.1)):
    thread(db, tid, [])
    run(db, tid, 1, first, ago=9, ended=False)
    run(db, tid, 2, last, ago=hours)
thread(db, "asked-early", ["failed"], ago=2)
run(db, "asked-early", 2, "running", ago=1, asked=3)
thread(db, "waited-long", ["failed"], ago=1.9, asked=40, ended=False)
thread(db, "chief", ["completed", "failed"], ago=5)
thread(db, "sub", ["failed"], parent="chief", ago=4)
thread(db, "helper", ["failed"], parent="sub", ago=3)
thread(db, "live", ["running"], ago=0)
thread(db, "live-helper", ["failed"], parent="live", ago=2)
thread(db, "done", ["completed"], closed="time")
thread(db, "orphan", ["failed"], parent="done", ago=1)
thread(db, "old-chief", ["failed"], ago=30)
thread(db, "young-helper", ["failed"], parent="old-chief", ago=2)
thread(db, "closed-time", ["failed"], parent="live", closed="time", ago=6)
thread(db, "closed-by-hand", ["failed"], parent="live", closed="override", ago=5)
thread(db, "closed-below-stopped", ["failed"], parent="sub", closed="override", ago=4)
thread(db, "old-lead", ["failed"], ago=29)
thread(db, "closed-below-old", ["failed"], parent="old-lead", closed="override", ago=2)
thread(db, "closed-alone", ["failed"], closed="override", ago=3)
thread(db, "queued", ["failed", "queued"], ago=6)
thread(db, "held-chief", ["failed", "held"], ago=7)
thread(db, "held-helper", ["failed"], parent="held-chief", ago=2.5)
thread(db, "steered", ["failed", "unstarted"], ago=6.5)
thread(db, "live-steered", ["running", "unstarted"], ago=0)
thread(db, "steered-helper", ["failed"], parent="live-steered", ago=1.5)
thread(db, "went-on", ["failed", "completed"])
thread(db, "running-again", ["failed", "running"])
thread(db, "stopped-by-hand", ["failed", "cancelled"])
thread(db, "helper-of-stopped", ["failed"], parent="stopped-by-hand", ago=9)
thread(db, "other-error", ["failed"], cls="provider_error", ago=8)
thread(db, "helper-of-error", ["failed"], parent="other-error", ago=2)
thread(db, "codex-lead", ["failed"], driver="codex", ago=3.5)
thread(db, "helper-of-codex", ["failed"], parent="codex-lead", ago=1.5)
thread(db, "loop-a", ["failed"], parent="loop-b", ago=1.2)
thread(db, "loop-b", ["failed"], parent="loop-a", ago=1.1)
thread(db, "renamed-class", ["failed"], cls="limit_v2", ago=7)
thread(db, "damaged-error", ["failed"], cls="damaged", ago=6)
thread(db, "no-error-item", ["failed"], cls=None, ago=5)
thread(db, "own-name", ["failed"], instance="own", ago=0.5)
thread(db, "no-instance", ["failed"], instance=None, ago=0.4)
thread(db, "no-driver", ["failed"], driver=None, ago=4)
thread(db, "only-run-provider", ["failed"], driver=None, provider="claudeAgent", ago=0.3)
thread(db, "codex-misnamed", ["failed"], driver="codex", instance="claudeAgent_looks-like")
thread(db, "gemini", ["failed"], driver="antigravity", instance="antigravity_worker")
thread(db, "old", ["failed"], ago=31)
thread(db, "was-archived", ["failed"], gone="archived")
thread(db, "was-deleted", ["failed"], gone="deleted")
db.commit()
PY
python3 -I "$T/build.py" "$T" || { echo "FAIL: fixture" >&2; exit 1; }
of() { awk -F'\t' -v w="$1" '$1 == w {printf "%s ", $2}' "$2"; }
data() { python3 -I -c 'import hashlib, sqlite3, sys; print(hashlib.sha256("\n".join(sqlite3.connect(sys.argv[1]).iterdump()).encode()).hexdigest())' "$1"; }
before="$(data "$T/state.sqlite")"

T3_CTX_DB="$T/state.sqlite" bash "$LIST" >"$T/out" 2>"$T/err"; rc=$?
check "the list exits 0" 0 "$rc"
check "direct: stopped threads without a parent that can act, also old ones, one with a held message and one with a steered message" \
    "old-chief old-lead held-chief steered left-running left-waiting left-completed chief waited-long released orphan own-name no-instance only-run-provider " "$(of direct "$T/out")"
check "parent: a helper of a running parent, also of one with a steered message" "live-helper steered-helper " "$(of parent "$T/out")"
check "later: every helper below a stopped parent" "sub helper held-helper young-helper " "$(of later "$T/out")"
check "closed: a closed helper is never one to send to, whoever closed it" \
    "closed-time closed-by-hand closed-below-stopped closed-alone closed-below-old " "$(of closed "$T/out")"
check "check: unclear failures, providers and parents are shown" \
    "helper-of-stopped other-error renamed-class damaged-error no-error-item no-driver codex-lead helper-of-error helper-of-codex loop-a loop-b " "$(of check "$T/out")"
check "pending: only a queued run that T3 starts by itself" "queued " "$(of pending "$T/out")"
check "the latest run is the one that ended last, not the one with the highest number" "r2" "$(awk -F'\t' '$2 == "released" {print $4}' "$T/out")"
check "an older run without an end time hides no later stop and shows no thread that went on" "left-running r2|left-waiting r2|left-completed r2|" \
    "$(awk -F'\t' '$2 ~ /left|asked-early/ {printf "%s %s|", $2, $4}' "$T/out")"
check "a run without an end time counts from its start, not from when it was asked for" 1 "$(grep -c "$(printf 'direct\twaited-long\t')" "$T/out")"
check "a row names the parent and the failed run" "direct chief - r2|" "$(grep "$(printf 'direct\tchief\t')" "$T/out" | cut -f1-4 | tr '\t\n' ' |')"
check "the last line counts them" "stopped=25 check=11 pending=1" "$(tail -n 1 "$T/out" | cut -d' ' -f1-3)"
check "the last line names the newest run" 1 "$(tail -n 1 "$T/out" | grep -cE ' newest_run=20[0-9-]+T[0-9:.]+Z$')"
check "every row has five plain fields" 37 "$(awk -F'\t' 'NF == 5 && $4 ~ /^r[0-9]+$/ && $5 ~ /^20[0-9-]+T[0-9:.]+Z$/' "$T/out" | wc -l | tr -d ' ')"
check "no title, text or instance label on either stream" 0 "$(cat "$T/out" "$T/err" | grep -c SECRET)"
check "a wider window shows the older stop" 1 "$(T3_CTX_DB="$T/state.sqlite" bash "$LIST" --hours 48 | grep -c "$(printf 'direct\told\t')")"
check "the data is unchanged" "$before" "$(data "$T/state.sqlite")"

cat > "$T/more.py" <<'PY'
import sys

sys.path.insert(0, sys.argv[1])
import sqlite3

from fixture import run

db = sqlite3.connect(sys.argv[1] + "/state.sqlite")
db.execute("DELETE FROM orchestration_v2_projection_runs WHERE run_id = 'chief-r3'")
run(db, "chief", 3, sys.argv[2], ago=0)
db.commit()
PY
pass() { python3 -I "$T/more.py" "$T" "$1" && T3_CTX_DB="$T/state.sqlite" bash "$LIST" | awk -F'\t' '$2 == "chief" || $2 == "sub" {printf "%s %s|", $1, $2}'; }
check "a message that T3 holds back does not hide the chief" "direct chief|later sub|" "$(pass held)"
check "second pass, the retry still queued: no second send" "later sub|pending chief|" "$(pass queued)"
check "second pass, the retry runs: the chief is gone, its helper turns to parent" "parent sub|" "$(pass running)"

cat > "$T/writer.py" <<'PY'
import os
import subprocess
import sys

sys.path.insert(0, sys.argv[1])
from fixture import create, thread

path = sys.argv[1] + "/busy.sqlite"
db = create(path)
for n in range(4000):
    thread(db, f"stopped-thread-number-{n}", ["failed"])
db.commit()
thread(db, "not-committed", ["failed"])
reader = subprocess.Popen(["bash", sys.argv[2]], env={**os.environ, "T3_CTX_DB": path}, stdout=subprocess.PIPE)
first = reader.stdout.read(1)
db.commit()
busy = db.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchone()[0]
blocked = reader.poll() is None
reader.kill()
reader.wait()
print("read" if first else "empty", "blocked" if blocked else "ended", f"busy={busy}")
PY
check "a stuck output holds no lock: a writer commits and checkpoints" "read blocked busy=0" "$(python3 -I "$T/writer.py" "$T" "$LIST")"

cat > "$T/partial.py" <<'PY'
import sys

sys.path.insert(0, sys.argv[1])
from fixture import I, P, R, T, create

for name in (T, R, I, P):
    create(f"{sys.argv[1]}/SECRET-{name.rsplit('projection_')[1]}.sqlite", without=name).commit()
db = create(sys.argv[1] + "/SECRET-column.sqlite")
db.execute(f"ALTER TABLE {R} RENAME COLUMN status TO state")
db.commit()
db = create(sys.argv[1] + "/SECRET-run_payload.sqlite")
db.execute(f"ALTER TABLE {R} RENAME COLUMN payload_json TO payload")
db.commit()
create(sys.argv[1] + "/empty.sqlite").commit()
PY
python3 -I "$T/partial.py" "$T" || { echo "FAIL: partial fixture" >&2; exit 1; }
echo "not a database" > "$T/SECRET-damaged.sqlite"
for bad in none threads runs turn_items provider_threads column run_payload damaged; do
    T3_CTX_DB="$T/SECRET-$bad.sqlite" bash "$LIST" >"$T/out" 2>"$T/err"; rc=$?
    check "database [$bad]: exit 3, no count, a reason without the path" "3 0 1 0" \
        "$rc $(wc -c < "$T/out" | tr -d ' ') $(grep -c '^limit-stopped: ' "$T/err") $(grep -c SECRET "$T/err")"
done
check "a T3 home without runs says so" "stopped=0 check=0 pending=0 newest_run=-" "$(T3_CTX_DB="$T/empty.sqlite" bash "$LIST")"
for bad in "--hours" "--hours 0" "--hours x" "--wake"; do
    # shellcheck disable=SC2086
    T3_CTX_DB="$T/state.sqlite" bash "$LIST" $bad >"$T/out" 2>"$T/err"; rc=$?
    check "wrong arguments [$bad]: exit 2" 2 "$rc"
done

[ "$fails" -eq 0 ] || { echo "test-limit-stopped: $fails failed"; exit 1; }
echo "test-limit-stopped: all passed"
