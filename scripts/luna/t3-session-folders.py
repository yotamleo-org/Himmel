import hashlib
import sqlite3
import sys
from pathlib import Path


def main():
    database, profile_hash, session_id = sys.argv[1:]
    try:
        with sqlite3.connect(Path(database).resolve().as_uri() + "?mode=ro", uri=True) as db:
            rows = db.execute("""
                SELECT DISTINCT p.provider_instance_id,
                       json_extract(t.payload_json, '$.worktreePath'), pr.workspace_root
                FROM orchestration_v2_projection_provider_threads p
                JOIN orchestration_v2_projection_threads t ON t.thread_id = p.thread_id
                JOIN projection_projects pr ON pr.project_id = t.project_id
                WHERE p.driver = 'antigravity'
                  AND json_extract(p.payload_json, '$.nativeThreadRef.nativeId') = ?
            """, (session_id,)).fetchall()
    except (OSError, sqlite3.Error):
        return 1
    matches = [(worktree, root) for profile, worktree, root in rows
               if isinstance(profile, str) and hashlib.sha256(profile.encode()).hexdigest() == profile_hash]
    if len(matches) != 1:
        return 1
    worktree, root = matches[0]
    folders = [root] if worktree is None else [worktree, root]
    if any(not isinstance(p, str) or not p or any(c in p for c in "\x00\r\n") for p in folders):
        return 1
    print("\n".join(dict.fromkeys(folders)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
