#!/usr/bin/env python3
"""Generate and byte-verify disposable v2/v3 fixtures against the B/C DDL contract."""
import hashlib
import json
from pathlib import Path
import sqlite3
import sys
import tempfile


def sha(data):
    return hashlib.sha256(data).hexdigest()


def generate(db, version, vec0):
    c = sqlite3.connect(db)
    if vec0:
        c.enable_load_extension(True)
        c.load_extension(vec0)
        vector_ddl = """CREATE VIRTUAL TABLE vectors_by_collection USING vec0(
            collection_id INTEGER PARTITION KEY, embedding float[2] distance_metric=cosine)"""
    else:
        vector_ddl = "CREATE TABLE vectors_by_collection(rowid INTEGER PRIMARY KEY)"
    c.executescript(f"""
        PRAGMA user_version={version};
        CREATE TABLE content(hash TEXT PRIMARY KEY, doc TEXT NOT NULL, created_at TEXT NOT NULL);
        CREATE TABLE documents(id INTEGER PRIMARY KEY AUTOINCREMENT, collection TEXT NOT NULL,
            path TEXT NOT NULL, title TEXT NOT NULL, hash TEXT NOT NULL, created_at TEXT NOT NULL,
            modified_at TEXT NOT NULL, active INTEGER NOT NULL DEFAULT 1,
            FOREIGN KEY(hash) REFERENCES content(hash) ON DELETE CASCADE, UNIQUE(collection,path));
        CREATE TABLE document_metadata(document_id INTEGER PRIMARY KEY);
        CREATE TABLE document_metadata_values(document_id INTEGER);
        CREATE TABLE file_sync_state(collection TEXT, relative_path TEXT, PRIMARY KEY(collection,relative_path));
        CREATE TABLE content_vectors(hash TEXT, seq INTEGER, PRIMARY KEY(hash,seq));
        CREATE TABLE vector_rows(id INTEGER PRIMARY KEY, hash TEXT, seq INTEGER, collection_id INTEGER,
            UNIQUE(hash,seq,collection_id));
        CREATE TABLE vector_collection_ids(id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE);
        {vector_ddl};
        CREATE TABLE llm_cache(hash TEXT PRIMARY KEY, result TEXT, created_at TEXT);
        CREATE TABLE store_config(key TEXT PRIMARY KEY, value TEXT);
        INSERT INTO store_config VALUES ('config_hash','fixture-config');
        CREATE TABLE store_collections(name TEXT PRIMARY KEY, path TEXT, context TEXT);
        INSERT INTO store_collections VALUES ('notes','/fixture',NULL);
        CREATE VIRTUAL TABLE documents_fts USING fts5(filepath,title,body,
            {"content='', contentless_delete=1," if version == 3 else ""} tokenize='porter unicode61');
        CREATE TRIGGER documents_ad AFTER DELETE ON documents BEGIN
            DELETE FROM documents_fts WHERE rowid=old.id;
        END;
    """)
    if version == 3:
        c.executescript("""
            CREATE TABLE fts_write_input(collection TEXT, path TEXT, hash TEXT, title TEXT,
                filepath_fts TEXT, title_fts TEXT, body_fts TEXT, PRIMARY KEY(collection,path));
            CREATE TRIGGER documents_ai AFTER INSERT ON documents WHEN new.active=1 BEGIN
                SELECT CASE WHEN NOT EXISTS(SELECT 1 FROM fts_write_input WHERE
                    collection=new.collection AND path=new.path AND hash=new.hash AND title=new.title)
                    THEN RAISE(ABORT,'missing staged input') END;
                INSERT INTO documents_fts(rowid,filepath,title,body)
                    SELECT new.id,filepath_fts,title_fts,body_fts FROM fts_write_input
                    WHERE collection=new.collection AND path=new.path;
                DELETE FROM fts_write_input WHERE collection=new.collection AND path=new.path;
            END;
            CREATE TRIGGER documents_au AFTER UPDATE OF id,collection,path,hash,title,active ON documents BEGIN
                DELETE FROM documents_fts WHERE rowid=old.id;
                SELECT CASE WHEN new.active=1 AND NOT EXISTS(SELECT 1 FROM fts_write_input WHERE
                    collection=new.collection AND path=new.path AND hash=new.hash AND title=new.title)
                    THEN RAISE(ABORT,'missing staged input') END;
                INSERT INTO documents_fts(rowid,filepath,title,body)
                    SELECT new.id,filepath_fts,title_fts,body_fts FROM fts_write_input
                    WHERE collection=new.collection AND path=new.path AND new.active=1;
                DELETE FROM fts_write_input WHERE collection=new.collection AND path=new.path;
            END;
        """)
    else:
        c.executescript("""
            CREATE TRIGGER documents_ai AFTER INSERT ON documents WHEN new.active=1 BEGIN
                INSERT INTO documents_fts(rowid,filepath,title,body)
                    SELECT new.id,new.collection||'/'||new.path,new.title,doc FROM content WHERE hash=new.hash;
            END;
            CREATE TRIGGER documents_au AFTER UPDATE ON documents BEGIN
                DELETE FROM documents_fts WHERE rowid=old.id AND new.active=0;
                INSERT OR REPLACE INTO documents_fts(rowid,filepath,title,body)
                    SELECT new.id,new.collection||'/'||new.path,new.title,doc FROM content
                    WHERE hash=new.hash AND new.active=1;
            END;
        """)
    body = "Shared 中文 note"
    shared = sha(body.encode())
    orphan = sha(b"orphan body")
    c.executemany("INSERT INTO content VALUES (?,?,'2026-01-01')", [(shared, body), (orphan, "orphan body")])
    for i, path, title, active in [(1, "中文.md", "中文", 1), (2, "drop.md", "Drop", 1),
                                   (3, "inactive.md", "Inactive", 0), (4, "keep-inactive.md", "Inactive", 0)]:
        if version == 3 and active:
            c.execute("INSERT INTO fts_write_input VALUES ('notes',?,?,?,?,?,?)",
                      (path, shared, title, "notes/" + path.replace("中文", "中 文"),
                       title.replace("中文", "中 文"), "Shared 中 文 note"))
        c.execute("INSERT INTO documents VALUES (?,'notes',?,?,?,'2026-01-01','2026-01-01',?)",
                  (i, path, title, shared, active))
        c.execute("INSERT INTO file_sync_state VALUES ('notes',?)", (path,))
        c.execute("INSERT INTO document_metadata VALUES (?)", (i,))
        c.execute("INSERT INTO document_metadata_values VALUES (?)", (i,))
    c.execute("INSERT INTO documents_fts(rowid,filepath,title,body) VALUES (99,'orphan','orphan','orphan')")
    c.execute("INSERT INTO documents_fts(rowid,filepath,title,body) VALUES (4,'stale','stale','stale')")
    c.execute("INSERT INTO vector_collection_ids VALUES (1,'notes')")
    for i, h in enumerate((shared, orphan), 1):
        c.execute("INSERT INTO content_vectors VALUES (?,0)", (h,))
        c.execute("INSERT INTO vector_rows VALUES (?,?,0,1)", (i, h))
        if vec0:
            c.execute("INSERT INTO vectors_by_collection(rowid,collection_id,embedding) VALUES (?,1,'[1,0]')", (i,))
        else:
            c.execute("INSERT INTO vectors_by_collection(rowid) VALUES (?)", (i,))
    c.commit()
    c.close()
    return {"files": {path: {"sha256": shared} for path in ("中文.md", "keep-inactive.md")}}


def main():
    dest = Path(sys.argv[1])
    vec0 = sys.argv[2] if len(sys.argv) > 2 else None
    if sqlite3.sqlite_version_info < (3, 43, 0):
        raise RuntimeError("SQLite >= 3.43 required")
    with tempfile.TemporaryDirectory(dir=dest) as scratch:
        for version in (2, 3):
            name = f"v{version}.sqlite"
            db = dest / name
            if db.exists():
                raise FileExistsError(db)
            manifest = generate(db, version, vec0)
            generate(Path(scratch) / name, version, vec0)
            checksum = sha(db.read_bytes())
            if checksum != sha((Path(scratch) / name).read_bytes()):
                raise RuntimeError(f"{name}: non-deterministic fixture")
            (dest / (name + ".sha256")).write_text(f"{checksum}  {name}\n")
        (dest / "export.json").write_text(json.dumps(manifest))


if __name__ == "__main__":
    main()
