#!/usr/bin/env bash
# Promise: contentless pilot compatibility fails closed on missing postings or text coverage.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
W="$(mktemp -d -t pilot-contentless.XXXXXX)" || exit 1
trap 'chmod -R u+w "$W"; rm -rf "$W"' EXIT
if [ "$#" -gt 1 ] || { [ "$#" -eq 1 ] && [ "$1" != --require-vec0 ]; }; then
  printf 'usage: %s [--require-vec0]\n' "$0" >&2
  exit 1
fi
VEC0="${PILOT_VEC0:-}"
if [ -z "$VEC0" ]; then
  VEC0="$(python3 -I -c 'import sqlite_vec; print(sqlite_vec.loadable_path())' 2>/dev/null)" || VEC0=""
fi
if [ -z "$VEC0" ]; then
  QMD="${PILOT_QMD:-$(command -v qmd || true)}"
  QPKG="$(python3 -I "$HERE/pins.py" qmd-root "$QMD" --need-vec0 2>/dev/null)" || QPKG=""
  [ -z "$QPKG" ] || VEC0="$QPKG/node_modules/sqlite-vec-linux-x64/vec0.so"
fi
if [ -z "$VEC0" ] && [ "${1:-}" = --require-vec0 ]; then
  printf 'FAIL - real sqlite-vec extension required (PILOT_VEC0 or sqlite_vec)\n' >&2
  exit 1
fi
mkdir "$W/pure" "$W/real" || exit 1
python3 -I "$HERE/fixtures/gen-v2-v3-fixtures.py" "$W/pure" || exit 1
(cd "$W/pure" && sha256sum -c v2.sqlite.sha256 v3.sqlite.sha256) || exit 1
if [ -n "$VEC0" ]; then
  python3 -I "$HERE/fixtures/gen-v2-v3-fixtures.py" "$W/real" "$VEC0" || exit 1
  (cd "$W/real" && sha256sum -c v2.sqlite.sha256 v3.sqlite.sha256) || exit 1
fi
python3 -I - "$HERE" "$W" "$VEC0" <<'PY'
import importlib.util
import json
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
from unittest.mock import patch

here, root = map(Path, sys.argv[1:3])
w = root / "pure"
vec0 = sys.argv[3]
fails = 0


def check(name, ok):
    global fails
    print(("ok - " if ok else "FAIL - ") + name)
    fails += not ok


def run(script, *args):
    return subprocess.run([sys.executable, "-I", str(here / script), *map(str, args)],
                          capture_output=True, text=True)


def copy(version, name, sql=""):
    db = w / (name + ".sqlite")
    shutil.copyfile(w / f"v{version}.sqlite", db)
    if sql:
        with sqlite3.connect(db) as c:
            c.executescript(sql)
    return db


def prune(db, extension=None):
    args = ["--vec0", extension] if extension else []
    return run("prune-index.py", db, *args, "--export", f"notes={w / 'export.json'}")


orphan_postings = """INSERT INTO documents_fts(rowid,filepath,title,body)
    VALUES (99,'orphan','orphan','orphan'), (4,'stale','stale','stale')"""
for version in (2, 3):
    db = copy(version, f"prune{version}", orphan_postings)
    result = prune(db)
    check(f"v{version} prune succeeds", result.returncode == 0)
    check(f"v{version} removes both stale FTS rows",
          result.returncode == 0 and json.loads(result.stdout)["documents_fts_orphans"] == 2)
    with sqlite3.connect(db) as c:
        check(f"v{version} kept active and inactive rows, no orphan postings",
              c.execute("SELECT id FROM documents ORDER BY id").fetchall() == [(1,), (4,)]
              and c.execute("SELECT rowid FROM documents_fts").fetchall() == [(1,)]
              and c.execute("SELECT id FROM documents_fts_docsize").fetchall() == [(1,)])
        check(f"v{version} shared content and vector survive, orphan removed",
              c.execute("SELECT count(*) FROM content").fetchone() == (1,)
              and c.execute("SELECT rowid FROM vectors_by_collection").fetchall() == [(1,)])
        c.execute("INSERT INTO documents_fts(documents_fts) VALUES('integrity-check')")
        check(f"v{version} SQLite integrity", c.execute("PRAGMA integrity_check").fetchone() == ("ok",))
        if version == 3:
            check("v3 normalized CJK postings survive",
                  c.execute("SELECT rowid FROM documents_fts WHERE documents_fts MATCH '中'").fetchall() == [(1,)])
wrong = copy(3, "wrong-vector", "DROP TABLE vectors_by_collection; CREATE TABLE vectors_by_collection(x)")
check("prune refuses unrecognized vector layout without extension", prune(wrong).returncode == 3)
check("prune refuses missing extension path", prune(copy(3, "bad-extension"), str(root / "no-vec0.so")).returncode == 3)
missing = copy(3, "missing-posting", "DELETE FROM documents_fts WHERE rowid=1")
check("v3 prune refuses missing active posting", prune(missing).returncode == 3)

spec = importlib.util.spec_from_file_location("pins", here / "pins.py")
pins = importlib.util.module_from_spec(spec)
spec.loader.exec_module(pins)
cfg = {"collections": {"notes": {"path": "/fixture"}},
       "models": {"embed": "local", "generate": "local", "rerank": "local"}}
for version in (2, 3):
    db = copy(version, f"master{version}")
    seal = w / f"v{version}.seal"
    # QMD process boundary only; finalize still hashes and seals the real database.
    with patch.object(pins, "qmd_paths", return_value=("fixture", "fixture")), \
         patch.object(pins, "load_config", return_value=("fixture-config", cfg, "fixture-sha")), \
         patch.object(pins, "open_once"):
        try:
            out = pins.finalize(str(db), "fixture", str(w), {}, str(seal))
        except (pins.Refuse, sqlite3.Error) as e:
            check(f"v{version} seal succeeds: {type(e).__name__}", False)
            out = {"digest_schema": None}
    check(f"v{version} correct seal schema", out["digest_schema"] == f"qmd-corpus-digest/{version - 1}")
    dest = w / f"disposable{version}.sqlite"
    check(f"v{version} disposable copy verifies",
          run("pins.py", "disposable", db, dest, "--seal", seal).returncode == 0)
    check(f"v{version} own seal verifies",
          run("pins.py", "verify", db, "--seal", seal).returncode == 0)
    if version == 3:
        for name, sql in [("posting", "DELETE FROM documents_fts WHERE rowid=1"),
                          ("canonical", "UPDATE content SET doc='changed'"),
                          ("unknown", "CREATE TABLE unknown_table(x)"),
                          ("staging", "INSERT INTO fts_write_input VALUES ('x','x','x','x','x','x','x')")]:
            bad = copy(3, name, sql)
            check(f"v3 {name} mutation refuses seal", run("pins.py", "verify", bad, "--seal", seal).returncode == 3)
            if name in ("unknown", "staging"):
                check(f"v3 {name} refuses digest", run("pins.py", "digest", bad).returncode == 3)
for version in (2, 3):
    original_seal = w / f"v{version}.seal"
    if not original_seal.exists():
        check(f"v{version} wrong seal schema refuses despite matching digest", False)
        continue
    forged = json.loads(original_seal.read_text())
    forged["digest_schema"] = f"qmd-corpus-digest/{4-version}"
    wrong_seal = w / f"wrong-v{version}.seal"
    wrong_seal.write_text(json.dumps(forged))
    check(f"v{version} wrong seal schema refuses despite matching digest",
          run("pins.py", "verify", w / f"master{version}.sqlite", "--seal", wrong_seal).returncode == 3)
    forged["digest_schema"] = []
    wrong_seal.write_text(json.dumps(forged))
    check(f"v{version} malformed seal schema refuses",
          run("pins.py", "verify", w / f"master{version}.sqlite", "--seal", wrong_seal).returncode == 3)

# check-schema inspects a pinned install's declared tables, without an external QMD checkout.
qroot = w / "qmd"
(qroot / "bin").mkdir(parents=True)
(qroot / "dist").mkdir()
(qroot / "bin/qmd").touch()
(qroot / "dist/collections.js").touch()
ddl = qroot / "dist/store.js"
ddl.write_text("CREATE TABLE IF NOT EXISTS fts_write_input (path TEXT)")
check("check-schema recognizes staging", run("pins.py", "qmd-root", qroot / "bin/qmd", "--check-schema").returncode == 0)
ddl.write_text("CREATE TABLE unknown_table (x)")
check("check-schema refuses unknown", run("pins.py", "qmd-root", qroot / "bin/qmd", "--check-schema").returncode == 3)

needle = "private-fixture-needle"
bank = w / "bank.jsonl"
bank.write_text(json.dumps({"id": needle, "question": "An entirely synthetic private question?"}) + "\n")
for version in (2, 3):
    check(f"v{version} clean leak scan", run("leak-scan.py", "--bank", bank, "--index", w / f"v{version}.sqlite").returncode == 0)
for name, sql in [
    ("active-path", f"UPDATE documents SET active=0,path='{needle}' WHERE id=1"),
    ("inactive-title", f"UPDATE documents SET title='{needle}' WHERE id=3"),
    ("body", f"UPDATE content SET doc='{needle}' WHERE hash=(SELECT hash FROM documents WHERE id=1)"),
    ("orphan-body", f"UPDATE content SET doc='{needle}' WHERE doc='orphan body'"),
    ("empty-docs", "DELETE FROM documents"),
    ("empty-content", "DELETE FROM content"),
    ("missing-docs", "DROP TABLE documents"),
    ("missing-content", "DROP TABLE content"),
    ("wrong-layout", "ALTER TABLE content RENAME COLUMN doc TO other"),
    ("nontext-body", "UPDATE content SET doc=zeroblob(5)"),
    ("missing-staging", "DROP TABLE fts_write_input"),
    ("missing-docsize", "DROP TABLE documents_fts_docsize"),
    ("unexpected-text-shadow", "CREATE TABLE documents_fts_content(x)"),
    ("orphan-posting", "INSERT INTO documents_fts(rowid,filepath,title,body) VALUES (99,'x','x','x')"),
    ("dangling-hash", "UPDATE documents SET hash='missing' WHERE id=3"),
    ("staged", "INSERT INTO fts_write_input VALUES ('x','x','x','x','x','x','x')"),
]:
    db = copy(3, "leak-" + name, sql)
    result = run("leak-scan.py", "--bank", bank, "--index", db)
    check(f"v3 leak scan refuses {name}", result.returncode == 3 and needle not in result.stdout + result.stderr)
db = copy(2, "shadow-leak", f"INSERT INTO documents_fts(rowid,filepath,title,body) VALUES(100,'a','b','{needle}')")
result = run("leak-scan.py", "--bank", bank, "--index", db)
check("v2 text shadow leak", result.returncode == 3 and needle not in result.stdout + result.stderr)
if vec0:
    w = root / "real"
    real_passes = 0

    def real_check(name, ok):
        global real_passes
        check(name, ok)
        real_passes += bool(ok)

    for version in (2, 3):
        db = copy(version, f"real-prune{version}", orphan_postings)
        real_check(f"v{version} real vec0 requires extension", prune(db).returncode == 3)
        real_check(f"v{version} real vec0 prune", prune(db, vec0).returncode == 0)
        with sqlite3.connect(db) as c:
            c.enable_load_extension(True)
            c.load_extension(vec0)
            real_check(f"v{version} real vec0 shared vector and normalized posting survive",
                       c.execute("SELECT rowid FROM vectors_by_collection").fetchall() == [(1,)]
                       and c.execute("SELECT rowid FROM documents_fts").fetchall() == [(1,)]
                       and c.execute("PRAGMA integrity_check").fetchone() == ("ok",))
        result = run("pins.py", "digest", db)
        real_check(f"v{version} real vec0 digest succeeds", result.returncode == 0)
        with sqlite3.connect(db) as c:
            c.execute("UPDATE vectors_by_collection_vector_chunks00 SET vectors=zeroblob(length(vectors))")
        changed = run("pins.py", "digest", db)
        real_check(f"v{version} real vec0 chunk mutation changes digest",
                   changed.returncode == 0 and result.returncode == 0 and changed.stdout != result.stdout)
    print(f"real vec0 assertions passed: {real_passes}/10")
else:
    print("Pure SQLite FTS5 assertions executed; real vec0 tier requires --require-vec0 on station.")
sys.exit(int(bool(fails)))
PY
