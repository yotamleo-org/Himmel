"""Read Hermes session metadata and, after scope approval, one final reply."""

import json
import re
import sqlite3
import stat
import sys
from contextlib import closing
from datetime import datetime, timezone
from pathlib import Path


FIELDS = "id, cwd, profile_name, started_at, ended_at, git_repo_root"


def connect(path):
    if path.resolve(strict=True) != path:
        raise ValueError("aliased store")
    for suffix in ("", "-wal", "-shm", "-journal"):
        candidate = path.with_name(path.name + suffix)
        try:
            info = candidate.lstat()
        except FileNotFoundError:
            if not suffix:
                raise
            continue
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
            raise ValueError("unsafe store file")
    db = sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=1)
    db.execute("PRAGMA trusted_schema = OFF")
    return db


def timestamp(seconds):
    return datetime.fromtimestamp(seconds, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def main(mode, filename, argument):
    with closing(connect(Path(filename))) as db:
        db.execute("BEGIN")
        if mode == "list":
            if argument:
                rows = db.execute(f"SELECT {FIELDS} FROM sessions WHERE id = ?", (argument,))
            else:
                rows = db.execute(f"SELECT {FIELDS} FROM sessions WHERE ended_at IS NOT NULL ORDER BY id")
            for row in rows:
                print(json.dumps(row, allow_nan=False))
            return 0

        approved = tuple(json.loads(argument))
        row = db.execute(f"SELECT {FIELDS} FROM sessions WHERE id = ?", (approved[0],)).fetchone()
        if row != approved:
            return 2
        session_id, _, _, started, ended, _ = row
        if not re.fullmatch(r"[a-zA-Z0-9_:.\-]+", session_id):
            return 2
        reply = db.execute(
            """SELECT content, timestamp FROM messages
                WHERE session_id = ? AND role = 'assistant' AND active = 1
                  AND typeof(content) = 'text' AND trim(content) <> ''
                  AND (tool_calls IS NULL OR tool_calls IN ('', '[]'))
                ORDER BY id DESC LIMIT 1""",
            (session_id,),
        ).fetchone()
        print(json.dumps({"timestamp": timestamp(started)}))
        if reply:
            content, replied = reply
            print(json.dumps({"role": "assistant", "content": content,
                              "timestamp": timestamp(max(replied, ended or replied))}))
        return 0


if __name__ == "__main__":
    try:
        sys.exit(main(*sys.argv[1:]))
    except (OSError, sqlite3.Error, TypeError, ValueError, OverflowError):
        sys.exit(2)
