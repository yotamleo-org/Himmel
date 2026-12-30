"""map-index.py -- answer `graphify explain` from a SQLite index beside graph.json.

build <graph.json> <graphify-bin>
    write graph-index.sqlite next to the graph (run with graphify's own python).
start <graph.json> <graphify-bin>
    run build in the background under graphify's own python.
explain <graph.json> <graphify-bin> <label> [--all]
    print what `graphify explain` prints, stdlib only; exit 3 is its
    "Ambiguous:" refusal. Exit 10: the index is missing or stale, or the name
    needs graphify's own ranking; run graphify.

The index holds what graphify's own functions returned at build time, so it
answers only where an exact key decides: a node id, one source file path, the
one node of that name, or a tie it can list. `path::symbol`, dotted names,
prefixes, substrings and ties involving constructors or several repositories
go to graphify.
"""
import os
import pathlib
import re
import shutil
import sqlite3
import subprocess
import sys
import time

SCHEMA = 2
NAME = "graph-index.sqlite"
FALLBACK = 10
AMBIGUOUS = 3
DDL = (
    "CREATE TABLE meta(k TEXT PRIMARY KEY, v TEXT);"
    "CREATE TABLE node(id TEXT PRIMARY KEY, label TEXT, source TEXT, loc TEXT, type TEXT,"
    " warning TEXT, community TEXT, rationale TEXT, degree INTEGER,"
    " norm TEXT, bare TEXT, tokens TEXT, idl TEXT, idn TEXT, src_tokens TEXT, kind TEXT, repo TEXT);"
    "CREATE TABLE conn(id TEXT, ord INTEGER, dir TEXT, other TEXT, rel TEXT, conf TEXT,"
    " file TEXT, at TEXT, PRIMARY KEY(id, ord)) WITHOUT ROWID;"
)


def _stamp(path):
    st = os.stat(path)
    return f"{st.st_size}:{st.st_mtime_ns}"


def _fold(text):
    import unicodedata
    if text.isascii():
        return text
    return "".join(c for c in unicodedata.normalize("NFKD", text) if not unicodedata.combining(c))


def _tokens(text):
    return " ".join(re.findall(r"[^\W_]+", _fold(text).lower()))


def build(graph, graphify_bin):
    import fcntl
    gp = pathlib.Path(graph).resolve()
    lock = open(gp.parent / f"{NAME}.lock", "w", encoding="utf-8")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return
    for left_by_a_failed_build in gp.parent.glob(f"{NAME}.*.tmp"):
        left_by_a_failed_build.unlink(missing_ok=True)

    from graphify.build import edge_datas, edge_lines
    from graphify.cli import _load_cli_graph
    from graphify.security import MAX_DETAIL_RATIONALE_CHARS, indent_continuation, sanitize_rationale
    from graphify.serve import _confidence_tag, _node_fields

    stamp = _stamp(gp)
    G = _load_cli_graph(gp)
    fields = _node_fields(G)
    degree = dict(G.degree())
    tmp = gp.parent / f"{NAME}.{os.getpid()}.tmp"
    db = sqlite3.connect(tmp)
    db.executescript(DDL)
    for nid, d in G.nodes(data=True):
        f = fields[nid]
        rat = sanitize_rationale(d.get("rationale"), single_line=False, max_chars=MAX_DETAIL_RATIONALE_CHARS)
        db.execute("INSERT INTO node VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)", (
            str(nid), str(d.get("label", nid)), str(d.get("source_file", "")),
            str(d.get("source_location", "")), str(d.get("file_type", "")),
            str(d.get("warning") or ""), str(d.get("community_name") or d.get("community", "")),
            indent_continuation(rat) if rat else "", degree[nid],
            f.norm_label, f.bare_label, f.label_tokens, f.nid_lower, f.nid_norm, f.source_tokens,
            str((d.get("metadata") or {}).get("kind") or ""), str(d.get("repo") or "")))
        conns = []
        for nb in G.successors(nid):
            for e in edge_datas(G, nid, nb):
                conns.append(("out" if e.get("_src", nid) == nid else "in", nb, e))
        for nb in G.predecessors(nid):
            for e in edge_datas(G, nb, nid):
                conns.append(("in" if e.get("_src", nb) == nb else "out", nb, e))
        conns.sort(key=lambda c: degree[c[1]], reverse=True)
        for i, (direction, nb, e) in enumerate(conns):
            lines = edge_lines(e)
            loc = ",".join(f"L{n}" for n in lines) if len(lines) > 1 else (e.get("source_location") or "")
            sfile = e.get("source_file") or ""
            db.execute("INSERT INTO conn VALUES(?,?,?,?,?,?,?,?)", (
                str(nid), i, direction, str(G.nodes[nb].get("label", nb)), str(e.get("relation", "")),
                _confidence_tag(e), sfile, f"{sfile}:{loc}" if loc else ""))
    for col in ("tokens", "norm", "bare", "idl", "idn", "src_tokens"):
        db.execute(f"CREATE INDEX node_{col} ON node({col})")
    db.executemany("INSERT INTO meta VALUES(?,?)", [
        ("schema", str(SCHEMA)), ("graph", stamp), ("graphify", _stamp(os.path.realpath(graphify_bin)))])
    db.commit()
    db.close()
    os.replace(tmp, gp.parent / NAME)


def _start_build(graph, graphify_bin):
    """Rebuild a stale index in the background, under graphify's own python."""
    with open(os.path.realpath(graphify_bin), "rb") as fh:
        first = fh.readline().decode("utf-8", "replace").strip()
    words = first[2:].split() if first.startswith("#!") else []
    if len(words) > 1 and os.path.basename(words[0]) == "env":
        words = [shutil.which(words[1]) or ""]
    interpreter = words[0] if words else ""
    if "python" not in os.path.basename(interpreter) or not os.path.isfile(interpreter):
        return
    subprocess.Popen([interpreter, "-I", os.path.abspath(__file__), "build", graph, graphify_bin],
                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                     start_new_session=True)


def _resolve(db, label):
    """(node id, None), (None, graphify's refusal), or None when only graphify can say."""
    if db.execute("SELECT 1 FROM node WHERE id=?", (label,)).fetchone():
        return label, None
    term, query = _tokens(label), _fold(label).lower().strip()
    if not term or "::" in label:
        return None
    dotted = re.match(r"^[A-Za-z_]\w*(\.\w+)*[.:]\w+(\(\))?$", label.strip())
    if dotted and not db.execute("SELECT 1 FROM node WHERE norm=?", (query,)).fetchone():
        return None
    cols = "SELECT id, source, loc, label, kind, repo, rowid AS seq FROM node WHERE "
    tier = db.execute(cols + "src_tokens=? ORDER BY rowid", (term,)).fetchall()
    by_path = bool(tier)
    if by_path:
        base = _fold(os.path.basename(label.rstrip("/"))).lower()
        files = [h for h in tier if h[2] == "L1"
                 and (_fold(h[3]).lower() == base or _fold(h[3]).lower().endswith("/" + base))]
        if len(files) == 1:
            tier = files + [h for h in tier if h[0] != files[0][0]]
        elif len({h[1] for h in tier}) == 1:
            return None
    else:
        tier = db.execute(
            " UNION ".join(cols + where for where in (
                "tokens=?1", "norm IN (?1,?2)", "bare IN (?1,?2)", "idl=?1", "idn=?2")) + " ORDER BY seq",
            (term, query)).fetchall()
        if len(tier) > 1:
            def bare(h):
                return h[3].strip().lstrip(".").removesuffix("()")
            wanted = label.strip().lstrip(".").removesuffix("()")
            same_case = [h for h in tier if bare(h) == wanted]
            if len(same_case) == 1 and all(bare(h).lower() == wanted.lower() for h in tier):
                tier = same_case
    if not tier or (len(tier) > 1 and any(h[4] == "constructor" or h[5] for h in tier)):
        return None
    rivals = {}
    for h in tier:
        rivals.setdefault(h[1], h)
    if len(rivals) > 1:
        rivals = list(rivals.values())
        listing = "\n".join(f"  {h[1] or h[0]}\n    id: {h[0]}" for h in rivals)
        return None, (f"Ambiguous: '{label}' matches {len(rivals)} nodes in different files.\n{listing}\n"
                      f"Retry with path::symbol using one of the paths above (e.g. <path>::{rivals[0][3] or label})"
                      " or the full node id.")
    if len(tier) > 1 and not by_path:
        where = f"in {tier[0][1]}" if tier[0][1] else "with no source file"
        listing = "\n".join(f"  {h[2] or h[3]}\n    id: {h[0]}" for h in tier)
        return None, (f"Ambiguous: '{label}' matches {len(tier)} nodes {where}.\n{listing}\n"
                      "Retry with the full node id.")
    return tier[0][0], None


def _touch_query_stamp(directory):
    try:
        os.makedirs(os.path.join(directory, "cache"), exist_ok=True)
        with open(os.path.join(directory, "cache", "last_query_stamp"), "w", encoding="utf-8") as fh:
            fh.write(str(time.time()))
    except OSError as exc:
        print(f"map-index: query stamp not written: {exc}", file=sys.stderr)


def explain(graph, graphify_bin, label, show_all):
    graph = os.path.realpath(graph)
    directory = os.path.dirname(graph)
    path = os.path.join(directory, NAME)
    if os.path.exists(os.path.join(directory, ".graphify_learning.json")):
        return FALLBACK
    db = sqlite3.connect(pathlib.Path(path).as_uri() + "?mode=ro", uri=True) if os.path.isfile(path) else None
    wanted = {"schema": str(SCHEMA), "graph": _stamp(graph), "graphify": _stamp(os.path.realpath(graphify_bin))}
    if db is None or dict(db.execute("SELECT k, v FROM meta")) != wanted:
        _start_build(graph, graphify_bin)
        return FALLBACK
    found = _resolve(db, label)
    if found is None:
        return FALLBACK
    nid, refusal = found
    if refusal:
        print(refusal)
        return AMBIGUOUS
    name, source, loc, ftype, warning, community, rationale, degree = db.execute(
        "SELECT label, source, loc, type, warning, community, rationale, degree FROM node WHERE id=?",
        (nid,)).fetchone()
    out = [f"Node: {name}", f"  ID:        {nid}", f"  Source:    {source} {loc}".rstrip(), f"  Type:      {ftype}"]
    if warning:
        out.append(f"  warning: {warning}")
    out.append(f"  Community: {community}")
    if rationale:
        out.append("  Rationale: " + rationale)
    out.append(f"  Degree:    {degree}")
    conns = db.execute("SELECT dir, other, rel, conf, file, at FROM conn WHERE id=? ORDER BY ord", (nid,)).fetchall()
    if conns:
        out.append(f"\nConnections ({len(conns)}):")
        shown = conns if show_all else conns[:20]
        for direction, other, rel, conf, _file, at in shown:
            arrow = "-->" if direction == "out" else "<--"
            out.append(f"  {arrow} {other} [{rel}] [{conf}]" + (f" {at}" if at else ""))
        rest = conns[len(shown):]
        if rest:
            out.append(f"  ... and {len(rest)} more (--all lists all {len(conns)})")
            by_file = {}
            for c in rest:
                key = (c[0], c[4] or "(unknown file)")
                by_file[key] = by_file.get(key, 0) + 1
            grouped = sorted(by_file.items(), key=lambda kv: (-kv[1], kv[0]))
            out.append("  Grouped by file:")
            for (direction, sfile), count in grouped[:20]:
                arrow = "-->" if direction == "out" else "<--"
                out.append(f"    {arrow} {sfile}: {count} {'connection' if count == 1 else 'connections'}")
            if len(grouped) > 20:
                out.append(f"    ... and {len(grouped) - 20} more files")
    print("\n".join(out))
    _touch_query_stamp(directory)
    return 0


def main(argv):
    if len(argv) == 3 and argv[0] == "build":
        build(argv[1], argv[2])
        return 0
    if len(argv) == 3 and argv[0] == "start":
        _start_build(argv[1], argv[2])
        return 0
    if len(argv) >= 4 and argv[0] == "explain":
        try:
            return explain(argv[1], argv[2], argv[3], "--all" in argv[4:])
        except (OSError, sqlite3.Error) as exc:
            print(f"map-index: {exc}; asking graphify", file=sys.stderr)
            return FALLBACK
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
