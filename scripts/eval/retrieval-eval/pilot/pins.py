#!/usr/bin/env python3
"""pins.py -- the RAG pilot's consistent snapshot, master finalization/seal and corpus digest.

  pins.py snapshot SRC DEST         SQLite backup API copy of a live (WAL) index, never a byte copy
  pins.py digest DB                 the schema-versioned canonical logical corpus digest
  pins.py finalize DB --qmd Q --config-dir D [--expect-collection name=path]... --seal OUT
                                    open DB once with the pinned qmd and the locked eval config
                                    (network namespace, explicit --index eval, INDEX_PATH), check
                                    the synced config hash and scope, clear llm_cache, checkpoint,
                                    validate, then seal (read-only file + seal JSON)
  pins.py verify DB --seal SEAL     the digest still equals the seal
  pins.py disposable MASTER DEST --seal SEAL
                                    a fresh writable copy (reflink, else backup API) whose digest
                                    equals the seal; never a query target on the master itself
  pins.py h0 --graph G --h0 SHA     the frozen graph must be built at H0

Exit 0 ok, 2 usage, 3 refusal (with a one-line reason on stderr).
"""
import argparse, hashlib, json, os, re, shlex, shutil, sqlite3, subprocess, sys, tempfile, time

DIGEST_SCHEMA = "qmd-corpus-digest/1"
CONTENTLESS_DIGEST_SCHEMA = "qmd-corpus-digest/2"
CACHE_TABLES = {"llm_cache"}
CORPUS_TABLES = {
    "content", "content_vectors", "documents", "document_metadata", "document_metadata_values",
    "store_collections", "store_config", "file_sync_state", "sqlite_sequence",
    "vector_rows", "vector_collection_ids",
    "documents_fts_config", "documents_fts_content", "documents_fts_data", "documents_fts_docsize", "documents_fts_idx",
    "vectors_by_collection_chunks", "vectors_by_collection_info", "vectors_by_collection_rowids",
    "processor_specs", "processor_modes", "processor_sources", "processor_outputs",
}
CONTENTLESS_TABLES = (CORPUS_TABLES - {"documents_fts_content"}) | {"fts_write_input"}
CONTENTLESS_SHADOWS = {"documents_fts_" + suffix for suffix in ("config", "data", "docsize", "idx")}
VIRTUAL_TABLES = {"documents_fts", "vectors_by_collection"}
VEC_CHUNK_RE = re.compile(r"^vectors_by_collection_vector_chunks\d\d$")
CONFIG_TOP = {"collections", "global_context", "models"}
CONFIG_MODELS = {"embed", "generate", "rerank", "openai_base_url"}
CONFIG_COLLECTION = {"path", "pattern", "ignore", "context", "includeByDefault"}
CRED_RE = re.compile(r"(api_?key|token|secret|password|bearer)", re.I)


class Refuse(Exception):
    pass


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()


def canon(v):
    if isinstance(v, bytes):
        return "b:" + v.hex()
    if isinstance(v, float):
        return "f:" + repr(v)
    if isinstance(v, int):
        return "i:%d" % v
    if v is None:
        return "n:"
    return "s:" + v


def connect_ro(path):
    return sqlite3.connect("file:%s?mode=ro" % path, uri=True)


def digest_and_schema(path):
    """Canonical logical digest: schema SQL, user_version and every corpus table's rows."""
    if not os.path.isfile(path):
        raise Refuse("no such index: %s" % path)
    c = connect_ro(path)
    try:
        objs = c.execute("SELECT type, name, tbl_name, sql FROM sqlite_master").fetchall()
        version = c.execute("PRAGMA user_version").fetchone()[0]
        if version > 3:
            raise Refuse("unsupported user_version %d" % version)
        schema = CONTENTLESS_DIGEST_SCHEMA if version == 3 else DIGEST_SCHEMA
        corpus = CONTENTLESS_TABLES if version == 3 else CORPUS_TABLES
        if version == 3:
            all_tables = {name for typ, name, _, _ in objs if typ == "table"}
            fts_sql = next((sql for typ, name, _, sql in objs if typ == "table" and name == "documents_fts"), "")
            shadows = {name for name in all_tables if name.startswith("documents_fts_")}
            if (shadows != CONTENTLESS_SHADOWS
                    or not re.search(r"\bcontent\s*=\s*''", fts_sql, re.I)
                    or not re.search(r"\bcontentless_delete\s*=\s*1\b", fts_sql, re.I)
                    or "fts_write_input" not in all_tables):
                raise Refuse("unexpected v3 contentless FTS schema")
            if c.execute("SELECT 1 FROM fts_write_input LIMIT 1").fetchone():
                raise Refuse("committed FTS staging rows")
        tables = set()
        for typ, name, _tbl, _sql in objs:
            if typ != "table":
                continue
            if name in CACHE_TABLES or name in corpus or name in VIRTUAL_TABLES or VEC_CHUNK_RE.match(name):
                tables.add(name)
            elif name in {"sqlite_stat1", "sqlite_stat2", "sqlite_stat3", "sqlite_stat4"} or (version < 3 and name.startswith("sqlite_stat")):
                continue
            else:
                raise Refuse("unrecognized schema: table %s is not in %s" % (name, schema))
        h = hashlib.sha256()
        h.update((schema + "\n").encode())
        h.update(("user_version=%d\n" % version).encode())
        for typ, name, tbl, sql in sorted(objs, key=lambda o: (o[0], o[1])):
            if sql is None:
                continue
            h.update(("schema %s %s %s %s\n" % (typ, name, tbl, " ".join(sql.split()))).encode())
        for name in sorted(tables):
            if name in CACHE_TABLES or name in VIRTUAL_TABLES:
                continue
            cur = c.execute('SELECT * FROM "%s"' % name)
            cols = [d[0] for d in cur.description]
            rows = sorted("\x1f".join(canon(v) for v in r) for r in cur)
            th = hashlib.sha256()
            for r in rows:
                th.update(r.encode("utf-8", "surrogatepass") + b"\x1e")
            h.update(("table %s %s %d %s\n" % (name, ",".join(cols), len(rows), th.hexdigest())).encode())
        return h.hexdigest(), schema
    finally:
        c.close()


def digest(path):
    return digest_and_schema(path)[0]


def snapshot(src, dest):
    if os.path.exists(dest):
        raise Refuse("snapshot target exists: %s" % dest)
    s = sqlite3.connect("file:%s?mode=ro" % src, uri=True)
    d = sqlite3.connect(dest)
    try:
        s.backup(d)
        ok = d.execute("PRAGMA integrity_check").fetchone()[0]
        if ok != "ok":
            raise Refuse("snapshot integrity_check: %s" % ok)
    finally:
        d.close()
        s.close()
    os.chmod(dest, 0o600)


def qmd_exe(qmd):
    """The real qmd executable. A himmel wrapper (FORK_BIN=...) is followed to the fork's bin/qmd."""
    real = os.path.realpath(qmd)
    try:
        with open(real, "r", errors="replace") as f:
            head = f.read(4096).splitlines()
    except OSError:
        head = []
    if len(head) > 1 and head[1].startswith("# himmel-qmd-wrapper:"):
        m = re.search(r"^FORK_BIN=(.+)$", "\n".join(head), re.M)
        if m:
            try:
                words = shlex.split(m.group(1))
            except ValueError:
                words = []
            if len(words) == 1:
                real = os.path.realpath(words[0])
    return real


def qmd_root(qmd, need_vec0=False, check_schema=False):
    real = qmd_exe(qmd)
    if not os.path.isfile(real):
        raise Refuse("pinned qmd executable %s does not exist" % real)
    root = os.path.normpath(os.path.join(os.path.dirname(real), ".."))
    if not os.path.isfile(os.path.join(root, "dist", "collections.js")):
        raise Refuse("pinned qmd has no dist/collections.js under %s" % root)
    if need_vec0 and not os.path.isfile(os.path.join(root, "node_modules", "sqlite-vec-linux-x64", "vec0.so")):
        raise Refuse("pinned qmd has no sqlite-vec-linux-x64/vec0.so under %s" % root)
    if check_schema:
        known = CORPUS_TABLES | CONTENTLESS_TABLES | CACHE_TABLES | VIRTUAL_TABLES
        unknown = set()
        for dp, _, fs in os.walk(os.path.join(root, "dist")):
            for fn in fs:
                if fn.endswith(".js"):
                    with open(os.path.join(dp, fn), "r", errors="replace") as f:
                        unknown |= set(re.findall(r"CREATE (?:VIRTUAL )?TABLE\s+(?:IF NOT EXISTS\s+)?[\"'`]?(\w+)[\"'`]?\s*(?:\(|USING\b)", f.read(), re.I)) - known
        if unknown:
            raise Refuse("pinned qmd creates table %s unknown to %s or %s (the install's schema is newer than the digest schema)"
                         % (", ".join(sorted(unknown)), DIGEST_SCHEMA, CONTENTLESS_DIGEST_SCHEMA))
    return root


def qmd_paths(qmd):
    root = qmd_root(qmd)
    return qmd_exe(qmd), os.path.join(root, "dist")


LOADER_JS = r"""
import { createHash } from "node:crypto";
const c = await import(process.argv[1] + "/collections.js");
c.setConfigIndexName(process.argv[2]); c.setConfigSource();
const cfg = c.loadConfig();
process.stdout.write(JSON.stringify({ hash: createHash("sha256").update(JSON.stringify(cfg)).digest("hex"), config: cfg }));
"""


def load_config(dist, config_dir, index="eval"):
    """The pinned qmd loader's view of the config and sha256(JSON.stringify(loadConfig()))."""
    path = os.path.join(config_dir, index + ".yml")
    if not os.path.isfile(path) or os.path.islink(path):
        raise Refuse("eval config is not a regular file: %s" % path)
    env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": tempfile.gettempdir(), "QMD_CONFIG_DIR": config_dir}
    p = subprocess.run(["node", "--input-type=module", "-e", LOADER_JS, dist, index], env=env, capture_output=True, text=True)
    if p.returncode != 0:
        raise Refuse("pinned qmd config loader failed: %s" % p.stderr.strip()[-300:])
    out = json.loads(p.stdout)
    return out["hash"], out["config"], sha256_file(path)


def check_config_schema(cfg):
    """Credential-free allowlisted schema: no key field even when empty, no unknown field."""
    def walk(v, where):
        if isinstance(v, dict):
            for k, x in v.items():
                if CRED_RE.search(str(k)):
                    raise Refuse("credential field %s.%s in the eval config" % (where, k))
                walk(x, "%s.%s" % (where, k))
        elif isinstance(v, list):
            for x in v:
                walk(x, where)
    walk(cfg, "config")
    extra = set(cfg) - CONFIG_TOP
    if extra:
        raise Refuse("unknown config field(s): %s" % sorted(extra))
    models = cfg.get("models") or {}
    if set(models) - CONFIG_MODELS:
        raise Refuse("unknown models field(s): %s" % sorted(set(models) - CONFIG_MODELS))
    for role in ("embed", "generate", "rerank"):
        if not models.get(role):
            raise Refuse("models.%s is missing: qmd would fall back to a default model" % role)
    for name, coll in (cfg.get("collections") or {}).items():
        if set(coll or {}) - CONFIG_COLLECTION:
            raise Refuse("unknown field(s) in collection %s" % name)


def open_once(qmd, db, config_dir, index="eval"):
    """One unbilled, network-disabled open of the copy with the pinned qmd (migrations + syncConfigToDb)."""
    if not shutil.which("bwrap"):
        raise Refuse("bwrap is required for the network-disabled finalize open")
    with tempfile.TemporaryDirectory() as tmp:
        env = {"HOME": tmp, "PATH": "/usr/bin:/bin:" + os.path.dirname(qmd), "QMD_CONFIG_DIR": config_dir,
               "INDEX_PATH": db, "XDG_CACHE_HOME": os.path.join(tmp, "cache")}
        p = subprocess.run(["bwrap", "--bind", "/", "/", "--dev", "/dev", "--proc", "/proc", "--unshare-net",
                            "--die-with-parent", "--chdir", tmp, qmd, "--index", index, "status"],
                           env=env, capture_output=True, text=True, timeout=600)
        if p.returncode != 0:
            raise Refuse("pinned qmd open failed rc=%d: %s" % (p.returncode, p.stderr.strip()[-300:]))


def finalize(db, qmd, config_dir, expect, seal_path):
    qmd, dist = qmd_paths(qmd)
    cfg_hash, cfg, cfg_bytes = load_config(dist, config_dir)
    check_config_schema(cfg)
    open_once(qmd, db, config_dir)
    c = sqlite3.connect(db)
    try:
        row = c.execute("SELECT value FROM store_config WHERE key='config_hash'").fetchone()
        if not row or row[0] != cfg_hash:
            raise Refuse("store_config.config_hash %s != loader hash %s: the config did not sync" % (row and row[0], cfg_hash))
        got = {n: (p, ctx) for n, p, ctx in c.execute("SELECT name, path, context FROM store_collections")}
        want = {n: (v.get("path"), json.dumps(v["context"], separators=(",", ":"), ensure_ascii=False) if v.get("context") else None)
                for n, v in cfg["collections"].items()}
        if got != want:
            raise Refuse("store_collections %s != config %s" % (got, want))
        for name, path in expect.items():
            if got.get(name, (None,))[0] != path:
                raise Refuse("collection %s path %s != expected %s" % (name, got.get(name, (None,))[0], path))
        gc = c.execute("SELECT value FROM store_config WHERE key='global_context'").fetchone()
        if (gc[0] if gc else None) != cfg.get("global_context"):
            raise Refuse("global_context did not sync")
        c.execute("DELETE FROM llm_cache")
        c.commit()
        c.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        c.execute("PRAGMA journal_mode=DELETE")
        ok = c.execute("PRAGMA integrity_check").fetchone()[0]
        if ok != "ok":
            raise Refuse("integrity_check: %s" % ok)
        user_version = c.execute("PRAGMA user_version").fetchone()[0]
    finally:
        c.close()
    d, schema = digest_and_schema(db)
    os.chmod(db, 0o444)
    seal = {"digest_schema": schema, "digest": d, "config_hash": cfg_hash, "config_sha256": cfg_bytes,
            "user_version": user_version, "collections": sorted(want), "file_sha256": sha256_file(db),
            "qmd": qmd, "sealed_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}
    with open(seal_path, "w") as f:
        json.dump(seal, f, indent=1, sort_keys=True)
    os.chmod(seal_path, 0o600)
    return seal


def load_seal(path):
    with open(path) as f:
        s = json.load(f)
    if s.get("digest_schema") not in (DIGEST_SCHEMA, CONTENTLESS_DIGEST_SCHEMA):
        raise Refuse("unsupported seal digest schema")
    return s


def verify(db, seal_path):
    s = load_seal(seal_path)
    d, schema = digest_and_schema(db)
    if s["digest_schema"] != schema:
        raise Refuse("seal digest schema does not match index schema")
    if d != s["digest"]:
        raise Refuse("corpus digest %s != sealed %s" % (d, s["digest"]))
    return d


def disposable(master, dest, seal_path):
    t0 = time.monotonic()
    verify(master, seal_path)
    if os.path.exists(dest):
        raise Refuse("disposable target exists: %s" % dest)
    method = "reflink"
    if subprocess.run(["cp", "--reflink=always", master, dest], capture_output=True).returncode != 0:
        method = "backup"
        if os.path.exists(dest):
            os.unlink(dest)
        snapshot(master, dest)
    os.chmod(dest, 0o600)
    verify(dest, seal_path)
    return {"dest": dest, "method": method, "setup_ms": int((time.monotonic() - t0) * 1000)}


def h0(graph, want):
    with open(graph) as f:
        built = json.load(f).get("built_at_commit")
    if not built or not want or not (built.startswith(want) or want.startswith(built)):
        raise Refuse("graph built at %s, not H0 %s" % (built, want))
    return built


def main(argv):
    p = argparse.ArgumentParser(prog="pins.py")
    sub = p.add_subparsers(dest="cmd", required=True)
    a = sub.add_parser("snapshot"); a.add_argument("src"); a.add_argument("dest")
    a = sub.add_parser("digest"); a.add_argument("db")
    a = sub.add_parser("finalize"); a.add_argument("db"); a.add_argument("--qmd", required=True)
    a.add_argument("--config-dir", required=True); a.add_argument("--expect-collection", action="append", default=[])
    a.add_argument("--seal", required=True)
    a = sub.add_parser("verify"); a.add_argument("db"); a.add_argument("--seal", required=True)
    a = sub.add_parser("disposable"); a.add_argument("master"); a.add_argument("dest"); a.add_argument("--seal", required=True)
    a = sub.add_parser("qmd-root"); a.add_argument("qmd"); a.add_argument("--need-vec0", action="store_true"); a.add_argument("--check-schema", action="store_true")
    a = sub.add_parser("h0"); a.add_argument("--graph", required=True); a.add_argument("--h0", required=True)
    args = p.parse_args(argv)
    try:
        if args.cmd == "snapshot":
            snapshot(args.src, args.dest)
        elif args.cmd == "digest":
            print(digest(args.db))
        elif args.cmd == "finalize":
            expect = dict(e.split("=", 1) for e in args.expect_collection)
            print(json.dumps(finalize(args.db, args.qmd, os.path.abspath(args.config_dir), expect, args.seal), sort_keys=True))
        elif args.cmd == "verify":
            print(verify(args.db, args.seal))
        elif args.cmd == "disposable":
            print(json.dumps(disposable(args.master, args.dest, args.seal)))
        elif args.cmd == "qmd-root":
            print(qmd_root(args.qmd, args.need_vec0, args.check_schema))
        elif args.cmd == "h0":
            print(h0(args.graph, args.h0))
    except Refuse as e:
        print("pins: refused: %s" % e, file=sys.stderr)
        return 3
    except (sqlite3.Error, OSError, ValueError, subprocess.SubprocessError) as e:
        print("pins: refused: %s: %s" % (type(e).__name__, e), file=sys.stderr)
        return 3
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
