"""Read Hermes session metadata and, after scope approval, one final reply."""

import json
import os
import re
import shutil
import sqlite3
import stat
import sys
from contextlib import closing
from datetime import datetime, timezone
from pathlib import Path


FIELDS = "id, cwd, profile_name, started_at, ended_at, git_repo_root"


def identity(info):
    return (info.st_dev, info.st_ino, info.st_nlink, info.st_size,
            info.st_mtime_ns, info.st_ctime_ns)


def directory_fd(path):
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    if not path.is_absolute() or ".." in path.parts:
        raise ValueError("invalid store path")
    fd = os.open(path.anchor, flags)
    try:
        for component in path.parts[1:]:
            next_fd = os.open(component, flags, dir_fd=fd)
            os.close(fd)
            fd = next_fd
        return fd
    except OSError:
        os.close(fd)
        raise


def snapshot(home, destination, expected):
    if (os.open not in os.supports_dir_fd or os.stat not in os.supports_dir_fd
            or os.stat not in os.supports_follow_symlinks
            or not hasattr(os, "O_NOFOLLOW") or not hasattr(os, "O_DIRECTORY")):
        print("backfill: Hermes snapshots require POSIX directory-relative, no-follow opens",
              file=sys.stderr)
        return 2
    fd = directory_fd(home)
    files = {}
    try:
        directory = os.fstat(fd)
        if f"{directory.st_dev}:{directory.st_ino}" != expected:
            return 2
        for name in ("state.db", "state.db-wal", "state.db-journal"):
            try:
                file_fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
            except FileNotFoundError:
                if name == "state.db":
                    raise
                continue
            files[name] = file_fd
        if "state.db-journal" in files:
            return 2
        before = {}
        for name, file_fd in files.items():
            info = os.fstat(file_fd)
            if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
                return 2
            before[name] = identity(info)
        for name, file_fd in files.items():
            with os.fdopen(os.dup(file_fd), "rb") as source, (destination / name).open("xb") as target:
                shutil.copyfileobj(source, target)
        for name in ("state.db", "state.db-wal", "state.db-journal"):
            try:
                current = identity(os.stat(name, dir_fd=fd, follow_symlinks=False))
            except FileNotFoundError:
                current = None
            if current != before.get(name):
                return 2
        return 0
    finally:
        for file_fd in files.values():
            os.close(file_fd)
        os.close(fd)


def connect(path):
    db = sqlite3.connect(path.as_uri() + "?mode=ro", uri=True, timeout=1)
    db.execute("PRAGMA trusted_schema = OFF")
    return db


def timestamp(seconds):
    return datetime.fromtimestamp(seconds, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def main(mode, filename, argument, parent_id=None):
    if mode == "snapshot":
        return snapshot(Path(filename), Path(argument), parent_id)
    with closing(connect(Path(filename))) as db:
        db.execute("BEGIN")
        if mode == "list":
            if argument:
                rows = db.execute(f"SELECT {FIELDS} FROM sessions WHERE id = ?", (argument,))
            else:
                rows = db.execute(f"SELECT {FIELDS} FROM sessions WHERE ended_at IS NOT NULL ORDER BY id")
            for row in rows:
                try:
                    print(json.dumps(row, allow_nan=False))
                except (TypeError, ValueError):
                    print("null")
            return 0

        approved = tuple(json.loads(argument))
        row = db.execute(f"SELECT {FIELDS} FROM sessions WHERE id = ?", (approved[0],)).fetchone()
        if row != approved:
            return 2
        session_id, _, _, started, ended, _ = row
        if not re.fullmatch(r"[a-zA-Z0-9_:.\-]+", session_id):
            return 2
        replies = db.execute(
            """SELECT content, timestamp FROM messages
                WHERE session_id = ? AND role = 'assistant' AND active = 1
                  AND typeof(content) = 'text'
                  AND (tool_calls IS NULL OR tool_calls IN ('', '[]'))
                ORDER BY id DESC""",
            (session_id,),
        )
        reply = next((candidate for candidate in replies if candidate[0].strip()), None)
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
