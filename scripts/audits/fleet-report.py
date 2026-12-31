from collections import Counter
from contextlib import closing
from datetime import datetime, timezone
import glob
import hashlib
import json
import os
from pathlib import Path
import re
import sqlite3
import subprocess as sp
import sys
import time

ROOT = Path(__file__).resolve().parents[2]
HOME = Path.home() / ".himmel"
STORE = HOME / "state/fleet-report"
DAY = 86400
INVALID = (ValueError, KeyError, TypeError, AttributeError, OverflowError)


def check_load():
    if os.getloadavg()[0] > (os.cpu_count() or 1) * .75:
        raise BlockingIOError


def date(seconds):
    return datetime.fromtimestamp(seconds, timezone.utc).date().isoformat()


def digest(text):
    return hashlib.sha256(text.encode()).digest()


def role(content, title=""):
    if isinstance(content, list):
        content = "\n".join(part.get("text", "") for part in content if isinstance(part, dict))
    route = re.search(r"(?im)^\s*ROUTE:[ \t]*([\w-]+)", (content or "")[:4096])
    label = route[1] if route else title
    if re.search(r"\b(chief|coordinator|coordination|coordinate|lead)\b", label, re.I):
        return "coordinate"
    if re.search(r"\b(reader|judge|review|reviewer|critic)\b", label, re.I):
        return "judge"
    if re.search(r"\b(build|builder|worker|implementation|implement|fix|docs)\b", label, re.I):
        return "build"
    return "other"


def tokens(*numbers):
    if any(type(n) is not int or n < 0 for n in numbers):
        raise ValueError
    return sum(numbers)


def ingest(db, path, start, yesterday, missing):
    with path.open("rb") as src, db:
        stat = os.fstat(src.fileno())
        key = digest(f"{path}:{stat.st_dev}:{stat.st_ino}")
        saved = db.execute("SELECT off,role,retry FROM files WHERE id=?", (key,)).fetchone()
        offset, group, retry = saved if saved and saved[0] <= stat.st_size else (0, "", None)
        if offset == stat.st_size:
            return
        invalid = False
        src.seek(offset)
        while offset < stat.st_size:
            check_load()
            line = src.readline(32 * 1024 * 1024)
            if not line.endswith(b"\n"):
                if retry is not None:
                    return
                retry = start
                break
            if retry is not None:
                start = min(start, retry)
                db.execute("INSERT OR IGNORE INTO pending VALUES(?)", (retry,))
                retry = None
            offset = src.tell()
            try:
                record = json.loads(line)
                msg = record.get("message") or {}
                if record.get("type") == "user" and not group:
                    group = role(msg.get("content"))
                if record.get("type") != "assistant" or msg.get("model") == "<synthetic>":
                    continue
                stamp = datetime.fromisoformat(record["timestamp"].replace("Z", "+00:00")).timestamp()
                if stamp < start:
                    continue
                usage = msg["usage"]
                total = tokens(usage["input_tokens"], usage["output_tokens"], usage.get("cache_read_input_tokens", 0),
                               usage.get("cache_creation_input_tokens", 0))
                call = msg.get("id") or record.get("requestId")
                if not call:
                    raise ValueError
                db.execute("""INSERT INTO calls VALUES(?,?,?,?,?,?)
                    ON CONFLICT(id) DO UPDATE SET tokens=max(tokens, excluded.tokens),
                      day=CASE WHEN excluded.copy < copy THEN excluded.day ELSE day END,
                      role=CASE WHEN excluded.copy < copy THEN excluded.role ELSE role END,
                      session=CASE WHEN excluded.copy < copy THEN excluded.session ELSE session END,
                      copy=min(copy, excluded.copy)""",
                    (digest(call), date(stamp), digest(record.get("sessionId") or path.stem),
                     group or "other", total, bool(record.get("forkedFrom"))))
            except INVALID:
                invalid = True
                missing.add("recording data")
        if not invalid:
            db.execute("INSERT OR REPLACE INTO files VALUES(?,?,?,?,?)", (key, offset, group, retry, yesterday))


def recordings(db, sources, start, yesterday, missing):
    for source in sources:
        roots = glob.glob(os.path.expanduser(source))
        if not roots:
            missing.add("recordings")
        for root in roots:
            for folder, _, names in os.walk(root, onerror=lambda _: missing.add("recordings")):
                check_load()
                for name in names:
                    if not name.endswith(".jsonl"):
                        continue
                    path = Path(folder, name)
                    try:
                        if not path.is_symlink() and path.is_file() and path.stat().st_mtime >= start:
                            ingest(db, path, start, yesterday, missing)
                    except BlockingIOError:
                        raise
                    except OSError:
                        missing.add("recordings")


def t3(day, totals, sessions, required, missing):
    home = Path(os.environ.get("T3CODE_HOME", Path.home() / ".t3"))
    path = Path(os.environ.get("T3_USERDATA", home / "userdata")) / "statev2.sqlite"
    with closing(sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True)) as db:
        project = db.execute("SELECT project_id FROM projection_projects WHERE workspace_root=? AND deleted_at IS NULL",
                             (str(ROOT),)).fetchone()
        if not project:
            missing.add("T3 project")
            return
        turns = db.execute("""SELECT h.thread_id, h.title, p.driver,
              json_extract(p.payload_json,'$.nativeThreadRef.nativeId'), json_extract(t.payload_json,'$.turnTokenUsage')
            FROM orchestration_v2_projection_provider_turns t
            JOIN orchestration_v2_projection_threads h ON h.thread_id=t.thread_id
            LEFT JOIN orchestration_v2_projection_provider_threads p ON p.provider_thread_id=t.provider_thread_id
            WHERE h.project_id=? AND date(t.completed_at)=?""", (project[0], day))
        groups = {}
        for thread, title, driver, native, raw in turns:
            check_load()
            if thread not in groups:
                first = db.execute("""SELECT substr(json_extract(payload_json,'$.text'),1,4096)
                    FROM orchestration_v2_projection_messages WHERE thread_id=? AND role='user'
                    ORDER BY created_at, message_id LIMIT 1""", (thread,)).fetchone()
                groups[thread] = role(first and first[0], title or "")
            usage = json.loads(raw or "{}")
            if driver == "claudeAgent":
                if native:
                    sessions[digest(native)] = groups[thread]
                if usage.get("outputTokens"):
                    required.add(digest(native) if native else None)
            elif not driver or usage.get("usageStatus") in ("partial", "unavailable"):
                missing.add("T3 usage")
            else:
                extra = usage.get("otherUsage") or {}
                try:
                    totals[groups[thread]] += tokens(usage["inputTokens"], usage["outputTokens"],
                                                     extra.get("inputTokens", 0), extra.get("outputTokens", 0))
                except INVALID:
                    missing.add("T3 usage")


def report(db, start, missing):
    day = date(start)
    if db.execute("SELECT 1 FROM files WHERE ? BETWEEN retry AND through LIMIT 1", (start,)).fetchone():
        missing.add("unfinished line")
    totals = Counter(build=0, coordinate=0, judge=0, other=0)
    sessions, required = {}, set()
    try:
        t3(day, totals, sessions, required, missing)
    except BlockingIOError:
        raise
    except (OSError, sqlite3.Error) + INVALID:
        missing.add("T3")
    calls = 0
    for session, group, n, amount in db.execute(
            "SELECT session,role,count(*),sum(tokens) FROM calls WHERE day=? GROUP BY session,role", (day,)):
        required.discard(session)
        calls += n
        if group == "other":
            group = sessions.get(session, group)
        totals[group] += amount
    if required:
        missing.add("Claude recording")
    if not sum(totals.values()):
        missing.add("usage")
    elif totals["other"] == sum(totals.values()):
        missing.add("roles")
    try:
        merges = int(sp.check_output(["git", "rev-list", "--count", "--first-parent", f"--since-as-filter=@{start}",
                                      f"--until=@{start + DAY - 1}", "origin/main"],
                                     cwd=ROOT, stderr=sp.DEVNULL, timeout=120))
    except (OSError, sp.SubprocessError, ValueError):
        merges = None
        missing.add("origin/main")
    return dict(day=day, merges=merges, calls=calls, tokens=totals, missing=sorted(missing),
                tokens_per_merge={k: v / merges for k, v in totals.items()} if merges and not missing else None,
                complete=not missing, count=0)


def collect(db, sources):
    db.executescript("""
        CREATE TABLE IF NOT EXISTS files(id BLOB PRIMARY KEY, off INTEGER, role TEXT, retry INTEGER, through INTEGER);
        CREATE TABLE IF NOT EXISTS calls(id BLOB PRIMARY KEY, day TEXT, session BLOB, role TEXT, tokens INTEGER, copy INTEGER);
        CREATE INDEX IF NOT EXISTS by_day ON calls(day);
        CREATE TABLE IF NOT EXISTS pending(day INTEGER PRIMARY KEY);
    """)
    today = int(time.time()) // DAY * DAY
    with db:
        db.execute("INSERT OR IGNORE INTO pending VALUES(?)", (today - DAY,))
    start = db.execute("SELECT min(day) FROM pending").fetchone()[0]
    check_load()
    missing = set()
    recordings(db, sources, start, today - DAY, missing)
    start = db.execute("SELECT min(day) FROM pending").fetchone()[0]
    for stamp in range(start, today, DAY):
        check_load()
        row = report(db, stamp, missing.copy())
        path = STORE / (row["day"] + ".json")
        tmp = path.with_suffix(".tmp")
        tmp.write_text(json.dumps(row, sort_keys=True) + "\n")
        tmp.replace(path)
    with db:
        db.execute("DELETE FROM pending")
        db.execute("INSERT INTO pending VALUES(?)", (today,))
    return row


def main():
    os.umask(0o077)
    config = HOME / "fleet-report.json"
    if not config.exists() and not STORE.exists():
        return dict(count=0, complete=True, setup=False)
    try:
        sources = json.loads(config.read_text())["sources"]
        if not isinstance(sources, list) or not sources:
            raise ValueError
        STORE.mkdir(parents=True, exist_ok=True)
        with closing(sqlite3.connect(STORE / "counts.sqlite")) as db:
            return collect(db, sources)
    except BlockingIOError:
        reason = "busy"
    except (OSError, sqlite3.Error) + INVALID:
        reason = "fleet-report.json or counts store"
    return dict(count=0, complete=False, missing=[reason])


if __name__ == "__main__":
    result = main()
    print(json.dumps(result, sort_keys=True))
    sys.exit(0 if result["complete"] else 2)
