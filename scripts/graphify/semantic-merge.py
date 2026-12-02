#!/usr/bin/env python3
# semantic-merge.py -- the stdlib half of semantic-update.sh.
# Owns the content-hash manifest (<out>/semantic-manifest.json) and the merge of
# a scratch semantic extraction into the live <out>/graph.json. Never imports
# the `graphify` package (not importable from system python3; see
# harden-graph.py's header).
#
#   plan  --root R --out O --max-files N --plan P   diff corpus vs manifest
#   seed  --root R --out O                          stamp current hashes only
#   merge --out O --scratch S --plan P --runtime-s T --tokens-in I --tokens-out J
#   unrestore --out O              before an AST rebuild: set aside the nodes stamped `_restored`
#                                  and the semantic reference stubs, with their edges; restore puts them back
#   restore --out O --before B [--root R] [--rebuilt]  put back the semantic items an AST rebuild
#                                  (ast-update.sh) dropped from B's snapshot, stamping each node
#                                  `_restored`; with --root, not those of files R no longer tracks,
#                                  and drop those too; --rebuilt (graph.json is graphify's output)
#                                  first clears that stamp from the nodes already there
#   prune --root R --out O         drop the nodes, edges and hyperedge members of files R no longer tracks
#   untracked --root R --graph G   list G's source files R no longer tracks, one per line
#   status --root R --out O        backed-off, unstamped and oldest-unstamped counts
#   unstick --out O                drop every backed-off "stuck" record so the next plan retries it
#   held --out O                   list "<file> new N vs old M" for each file the shrink guard refused in
#                                  both of the last two merge runs and that is still stuck on it
#
# A batch file that fails or is shrink-refused gets a manifest "stuck" record
# {hash, attempts, reason, since}; a shrink refusal also carries new_nodes and
# old_nodes. After MAX_ATTEMPTS failures on the same content a file is backed off:
# plan skips it until its content changes, so it is not re-billed. A shrink
# refusal is never retried a third time: the second extraction of unchanged
# content is accepted (see the shrink guard in cmd_merge).
#
# Ownership rule for the merge: the AST pass (`graphify update`, hourly) owns
# every `_origin: ast` node/edge; this step owns only `_origin: semantic` ones.
# For each re-extracted or deleted file it drops that file's semantic nodes,
# edges and hyperedges, then adds the scratch extraction's semantic items.
# Clustering is left to the next AST pass, which reclusters the whole graph
# and keeps semantic nodes.
import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
import time

MANIFEST = "semantic-manifest.json"
RUNS = "semantic-runs.jsonl"
# Sonnet list price per 1M tokens (in, out): the GRAPHIFY_CLAUDE_CLI_MODEL pin.
# A cost EQUIVALENT only -- claude-cli bills the subscription bank, not dollars.
PRICE_IN, PRICE_OUT = 3.0, 15.0
MAX_ATTEMPTS = 3
# Directory names graphify's detect never scans: a .md under one is never
# extracted, so listing it would fail it on every run.
GRAPHIFY_SKIP_DIRS = {
    "venv", ".venv", "node_modules", "__pycache__", ".git", "dist", "build", "target",
    "site-packages", "lib64", ".pytest_cache", ".mypy_cache", ".ruff_cache", ".tox", ".nox", ".eggs",
    "graphify-out", "lcov-report", "visual-tests", "visual-test", "__snapshots__", "storybook-static",
    "dist-protected", ".next", ".nuxt", ".turbo", ".angular", ".idea", ".cache", ".parcel-cache",
    ".svelte-kit", ".terraform", ".serverless", ".graphify", ".obsidian", ".smart-env", ".worktrees",
}
# Test fixtures are data for a suite, not knowledge; a large mirror of them crowds every chunk.
SEMANTIC_SKIP_DIRS = GRAPHIFY_SKIP_DIRS | {"fixtures"}
# graphify's own exported notes (<vault>/60-Maps/graph/): extracting them mints Skills1.md-style duplicate families on every run.
EXPORT_DIRS = ["60-Maps/graph/"]
# Templates, test data, eval graders and vendored plugin docs never yield content nodes: the model omits
# them, so each failed on every run. ONE rule for the semantic corpus walk, `noncontent-filter` (the
# refresh-graph-map.sh copy) and check-graph-freshness.sh's non-content class.
NON_CONTENT_DIRS = {"templates", "_Templates", "ISSUE_TEMPLATE", "fixtures", "testdata", "evals"}
_VENDORED = {}


def noncontent(root, rel):
    # rel is corpus-relative with "/" separators. Non-content when a directory component is a
    # NON_CONTENT_DIRS name or ends in -fixtures, or a directory above the file holds VENDORED.md.
    parts = rel.split("/")[:-1]
    if any(d in NON_CONTENT_DIRS or d.endswith("-fixtures") for d in parts):
        return True
    for i in range(1, len(parts) + 1):
        key = os.path.join(root, *parts[:i])
        if key not in _VENDORED:
            _VENDORED[key] = os.path.isfile(os.path.join(key, "VENDORED.md"))
        if _VENDORED[key]:
            return True
    return False


def die(msg, rc=1):
    print("semantic-merge: " + msg, file=sys.stderr)
    sys.exit(rc)


def load_json(path, default=None):
    if not os.path.exists(path):
        if default is not None:
            return default
        die("missing " + path)
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def write_json_atomic(path, data):
    tmp = "%s.tmp.%d" % (path, os.getpid())
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False)
    os.replace(tmp, path)


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def ignored_dirs(root):
    # Same file + dialect as refresh-graph-map.sh: one
    # corpus-relative directory per line, `#` comments, no `..` components.
    path = os.path.join(root, ".graphify-corpus-ignore")
    dirs = []
    if os.path.exists(path):
        with open(path, encoding="utf-8") as f:
            for line in f:
                line = line.strip().strip("/")
                if not line or line.startswith("#"):
                    continue
                if ".." in line.split("/") or line.startswith("/"):
                    print("semantic-merge: ignoring unsafe .graphify-corpus-ignore entry '%s'" % line, file=sys.stderr)
                    continue
                dirs.append(line + "/")
    # graphify itself drops what .graphifyignore lists, so a .md under one of its
    # plain directory entries would be planned on every run and never extracted.
    path = os.path.join(root, ".graphifyignore")
    if os.path.exists(path):
        with open(path, encoding="utf-8") as f:
            lines = [line.strip() for line in f]
        if not any(line.startswith("!") for line in lines):
            for line in lines:
                if not line.endswith("/") or line.startswith("#") or any(c in line for c in "*?["):
                    continue
                line = line.strip("/")
                if line and ".." not in line.split("/"):
                    dirs.append(line + "/")
    return dirs


def moved_stub(full):
    # A pointer page ("# Moved: ..." + a link) holds no facts: the model omits it, so it
    # backed off, kept its old nodes and read as stuck on every run.
    try:
        with open(full, encoding="utf-8", errors="replace") as f:
            return f.read(256).lstrip().startswith("# Moved:")
    except OSError:
        return False


def corpus_files(root, out_name):
    # git ls-files when the root is a work tree: honours .gitignore and skips
    # nested worktrees (.claude/worktrees/) a bare walk would graph N times.
    try:
        raw = subprocess.run(
            ["git", "-C", root, "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", "*.md"],
            capture_output=True, check=True).stdout.decode("utf-8")
        files = [p for p in raw.split("\0") if p]
    except (subprocess.CalledProcessError, FileNotFoundError):
        files = []
        for dp, dns, fns in os.walk(root):
            dns[:] = [d for d in dns if d not in (".git", out_name, "graphify-out")]
            for fn in fns:
                if fn.endswith(".md"):
                    files.append(os.path.relpath(os.path.join(dp, fn), root))
    skip = ignored_dirs(root) + [out_name + "/", "graphify-out/"] + EXPORT_DIRS
    keep = []
    for rel in files:
        rel = rel.replace(os.sep, "/")
        if any(rel.startswith(d) for d in skip) or SEMANTIC_SKIP_DIRS & set(rel.split("/")[:-1]) or noncontent(root, rel):
            continue
        full = os.path.join(root, rel)
        if os.path.isfile(full) and not os.path.islink(full) and not moved_stub(full):
            keep.append(rel)
    return sorted(set(keep))


def load_manifest(out):
    return load_json(os.path.join(out, MANIFEST), {"version": 1, "files": {}})


def manifest_files(out):
    return load_manifest(out).get("files", {})


def backed_off(rec, digest):
    return bool(rec) and rec.get("hash") == digest and rec.get("attempts", 0) >= MAX_ATTEMPTS


def unstamped(a):
    # (corpus hashes, unstamped files, backed-off files) against the manifest.
    m = load_manifest(a.out)
    old, stuck = m.get("files", {}), m.get("stuck", {})
    now = {rel: sha256(os.path.join(a.root, rel)) for rel in corpus_files(a.root, os.path.basename(a.out))}
    changed = [rel for rel in sorted(now) if old.get(rel) != now[rel]]
    return now, changed, [rel for rel in changed if backed_off(stuck.get(rel), now[rel])]


def cmd_plan(a):
    now, changed, skipped = unstamped(a)
    changed = [rel for rel in changed if rel not in skipped]
    # A stuck record for a file that was never stamped has no manifest entry: it goes with the file.
    m = load_manifest(a.out)
    deleted = sorted(rel for rel in set(m.get("files", {})) | set(m.get("stuck", {})) if rel not in now)
    batch = changed[:a.max_files]
    plan = {"changed_total": len(changed), "batch": batch, "deleted": deleted,
            "backlog": len(changed) - len(batch), "backed_off": skipped}
    write_json_atomic(a.plan, plan)
    print("plan: changed=%d batch=%d deleted=%d backlog=%d backed_off=%d"
          % (len(changed), len(batch), len(deleted), plan["backlog"], len(skipped)))


def cmd_noncontent_filter(a):
    # NUL-separated paths in ("./x/y.md", as find prints them), the content ones out, for refresh-graph-map.sh.
    data = sys.stdin.buffer.read().split(b"\0")
    out = sys.stdout.buffer
    for p in data:
        if p and not noncontent(a.root, os.fsdecode(p)[2:] if p.startswith(b"./") else os.fsdecode(p)):
            out.write(p + b"\0")


def cmd_status(a):
    _, changed, skipped = unstamped(a)
    now = time.time()
    oldest = max((now - os.path.getmtime(os.path.join(a.root, rel)) for rel in changed), default=0)
    print("backed_off=%d unstamped=%d oldest_unstamped=%dd" % (len(skipped), len(changed), oldest // 86400))


def cmd_unstick(a):
    m = load_manifest(a.out)
    stuck = m.get("stuck", {})
    gone = sorted(rel for rel, rec in stuck.items() if rec.get("attempts", 0) >= MAX_ATTEMPTS)
    for rel in gone:
        del stuck[rel]
    if gone:
        write_json_atomic(os.path.join(a.out, MANIFEST), m)
    print("unstick: cleared %d backed-off record%s%s" % (len(gone), "" if len(gone) == 1 else "s", ": " + ", ".join(gone) if gone else ""))


def cmd_seed(a):
    files = {rel: sha256(os.path.join(a.root, rel)) for rel in corpus_files(a.root, os.path.basename(a.out))}
    write_json_atomic(os.path.join(a.out, MANIFEST), {"version": 1, "files": files})
    print("seed: stamped %d files as the semantic baseline" % len(files))


def norm_src(src, scratch):
    if not isinstance(src, str):
        return src
    s = src.replace(os.sep, "/")
    prefix = scratch.replace(os.sep, "/").rstrip("/") + "/"
    return s[len(prefix):] if s.startswith(prefix) else s


SHRINK_RATIO = 0.5


def count_semantic(nodes, rel):
    return sum(1 for n in nodes if n.get("_origin", "semantic") == "semantic" and n.get("source_file") == rel)


def norm_text(s):
    return re.sub(r"[^0-9a-z]+", " ", str(s or "").lower()).strip()


def node_text(n):
    return norm_text(" ".join(str(n.get(k) or "") for k in ("label", "norm_label", "rationale")))


def covered(old, new_for_file):
    lab = norm_text(old.get("label")) or norm_text(old.get("norm_label")) or norm_text(old.get("id"))
    if not lab:
        return True
    loc = old.get("source_location")
    for n in new_for_file:
        if " %s " % lab in " %s " % node_text(n):
            return True
        if loc and loc == n.get("source_location"):
            return True
    return False


def shrinks(old_nodes, new_nodes, rel):
    old = count_semantic(old_nodes, rel)
    if old < 2 or count_semantic(new_nodes, rel) >= old * SHRINK_RATIO:
        return False
    new_for_file = [n for n in new_nodes if n.get("_origin", "semantic") == "semantic" and n.get("source_file") == rel]
    return any(not covered(n, new_for_file) for n in old_nodes
               if n.get("_origin", "semantic") == "semantic" and n.get("source_file") == rel)


def evict_cache(dirs, rels, scratch):
    # graphify caches one entry per source file: drop the entries that hold only
    # these files, so their retry is a fresh extraction, not a cached replay.
    for d in dirs:
        for dp, _, fns in os.walk(d):
            for fn in fns:
                p = os.path.join(dp, fn)
                try:
                    with open(p, encoding="utf-8") as f:
                        entry = json.load(f)
                except (OSError, ValueError):
                    continue
                if not isinstance(entry, dict):
                    continue
                srcs = {norm_src(i.get("source_file"), scratch) for b in ("nodes", "edges", "hyperedges")
                        for i in entry.get(b) or [] if isinstance(i, dict) and i.get("source_file")}
                if len(srcs) == 1 and srcs <= rels:
                    os.remove(p)
                    print("semantic-merge: evicted cache entry %s for %s" % (p, srcs.pop()), file=sys.stderr)


def edge_key(e):
    return (e.get("source"), e.get("target"), e.get("relation"), e.get("source_file"))


def tracked_paths(root):
    # Every file git knows in the work tree (tracked, or untracked and not ignored); None when the
    # root is no git work tree, where tracked and deleted files cannot be told apart.
    try:
        raw = subprocess.run(["git", "-C", root, "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
                             capture_output=True, check=True).stdout.decode("utf-8")
    except (subprocess.CalledProcessError, FileNotFoundError):
        return None
    # --cached lists a file removed from the work tree until its deletion is staged
    return {p for p in raw.split("\0") if p and os.path.lexists(os.path.join(root, p))}


def src_key(item, root):
    # The corpus-relative path of an item's source_file, or None for a source that is not a path.
    s = norm_src(item.get("source_file"), root)
    if not isinstance(s, str):
        return None
    while s.startswith("./"):
        s = s[2:]
    return s


def is_file_path(s):
    return bool(s) and not s.startswith(("/", "../", "@")) and ":" not in s.split("/")[0] and os.path.splitext(s)[1] != ""


def gone_sources(root, *graphs):
    # The source files the graphs hold nodes of that the corpus at `root` no longer tracks.
    tracked = tracked_paths(root)
    gone = set()
    if tracked is None:
        return gone
    for g in graphs:
        for n in g.get("nodes", []):
            k = src_key(n, root)
            if is_file_path(k) and n.get("type") != "module" and k not in tracked:
                gone.add(k)
    return gone


def prune_graph(g, gone, root):
    # Remove the nodes of the `gone` sources, the edges that touch them or sit on them, and their
    # hyperedge members (a hyperedge left with under two members goes). Returns per-file node counts,
    # the edges removed and the hyperedges removed.
    counts, edges_removed, hyper_removed = {}, 0, 0
    if not gone:
        return counts, edges_removed, hyper_removed
    ekey = "edges" if "edges" in g and "links" not in g else "links"
    dead_ids, keep = set(), []
    for n in g.get("nodes", []):
        k = src_key(n, root)
        if k in gone and n.get("type") != "module":
            dead_ids.add(n.get("id"))
            counts[k] = counts.get(k, 0) + 1
        else:
            keep.append(n)
    g["nodes"] = keep
    edges = [e for e in g.get(ekey) or [] if src_key(e, root) not in gone
             and e.get("source") not in dead_ids and e.get("target") not in dead_ids]
    edges_removed = len(g.get(ekey) or []) - len(edges)
    g[ekey] = edges
    hyper = []
    for h in g.get("hyperedges") or []:
        h["nodes"] = [m for m in h.get("nodes", []) if m not in dead_ids]
        if src_key(h, root) not in gone and len(h["nodes"]) >= 2:
            hyper.append(h)
    hyper_removed = len(g.get("hyperedges") or []) - len(hyper)
    g["hyperedges"] = hyper
    return counts, edges_removed, hyper_removed


def report_pruned(verb, counts, edges, hyper):
    print("semantic-merge: %s %d node(s), %d edge(s), %d hyperedge(s) of %d source file(s) the corpus no longer tracks"
          % (verb, sum(counts.values()), edges, hyper, len(counts)), file=sys.stderr)
    for f in sorted(counts):
        print("semantic-merge:   %s: %d node(s)" % (f, counts[f]), file=sys.stderr)


def cmd_prune(a):
    graph_path = os.path.join(a.out, "graph.json")
    g = load_json(graph_path)
    counts, edges, hyper = prune_graph(g, gone_sources(a.root, g), a.root)
    if not (counts or edges or hyper):
        return
    write_json_atomic(graph_path, g)
    report_pruned("pruned", counts, edges, hyper)


def cmd_untracked(a):
    # The shrink guard reads this: the graph's source files the corpus no longer tracks, one per line.
    try:
        g = load_json(a.graph)
    except (SystemExit, ValueError):
        return
    for f in sorted(gone_sources(a.root, g)):
        print(f)


def cmd_unrestore(a):
    """Set aside the semantic nodes restore put back, which it stamps `_restored`, and the
    semantic reference stubs (`metadata.graphify_reference_stub`).

    Left in, graphify drops a restored node again and its shrink guard refuses an incremental
    run; a stub whose id the AST pass also mints loses its metadata to the AST twin and its
    provenance guard refuses the write. restore puts back each one the rebuild did not mint.
    """
    graph_path = os.path.join(a.out, "graph.json")
    g = load_json(graph_path)
    ekey = "edges" if "edges" in g and "links" not in g else "links"
    semantic = [n for n in g.get("nodes", []) if n.get("_origin") == "semantic"]
    restored = {n.get("id") for n in semantic if n.get("_restored")}
    stubs = {n.get("id") for n in semantic
             if isinstance(n.get("metadata"), dict) and n["metadata"].get("graphify_reference_stub")} - restored
    gone = restored | stubs
    if not gone:
        return
    g["nodes"] = [n for n in g["nodes"] if n.get("id") not in gone]
    g[ekey] = [e for e in g.get(ekey, [])
               if e.get("source") not in gone and e.get("target") not in gone]
    if g.get("hyperedges"):
        g["hyperedges"] = [h for h in g["hyperedges"]
                           if not (h.get("_origin") == "semantic" and set(h.get("nodes", [])) & gone)]
    write_json_atomic(graph_path, g)
    print("semantic-merge: set aside %d restored semantic node(s) and %d reference stub(s) for the rebuild"
          % (len(restored), len(stubs)), file=sys.stderr)


def cmd_restore(a):
    # After an AST rebuild (`graphify update`, which re-extracts code files and
    # replaces their nodes): put back every semantic node, edge and hyperedge the
    # rebuilt graph lost. The AST pass owns `_origin: ast`; semantic items are
    # never its to drop. With --root, the source files the corpus no longer
    # tracks (deleted, or renamed away) are not put back, and their nodes already
    # in the rebuilt graph go too.
    before = load_json(a.before)
    graph_path = os.path.join(a.out, "graph.json")
    g = load_json(graph_path)
    ekey = "edges" if "edges" in g and "links" not in g else "links"
    old_ekey = "edges" if "edges" in before and "links" not in before else "links"
    g.setdefault(ekey, [])
    gone = gone_sources(a.root, before, g) if a.root else set()
    declined = {}
    cleared = sum(n.pop("_restored", None) is not None for n in g.get("nodes", [])) if a.rebuilt else 0
    live_ids = {n.get("id") for n in g.get("nodes", [])}
    restored_n = restored_e = restored_h = 0
    for n in before.get("nodes", []):
        if n.get("_origin") == "semantic" and n.get("id") not in live_ids:
            k = src_key(n, a.root) if a.root else None
            if k in gone:
                declined[k] = declined.get(k, 0) + 1
                continue
            g["nodes"].append(dict(n, _restored=True))
            live_ids.add(n.get("id"))
            restored_n += 1
    have = {edge_key(e) for e in g[ekey]}
    for e in before.get(old_ekey, []):
        if e.get("_origin") == "semantic" and edge_key(e) not in have \
                and e.get("source") in live_ids and e.get("target") in live_ids \
                and not (a.root and src_key(e, a.root) in gone):
            g[ekey].append(e)
            have.add(edge_key(e))
            restored_e += 1
    have_h = {h.get("id") for h in g.get("hyperedges") or []}
    for h in before.get("hyperedges") or []:
        if h.get("_origin") == "semantic" and h.get("id") not in have_h \
                and not (a.root and src_key(h, a.root) in gone):
            members = [m for m in h.get("nodes", []) if m in live_ids]
            if len(members) >= 2:
                g.setdefault("hyperedges", []).append(dict(h, nodes=members))
                restored_h += 1
    pruned, pruned_e, pruned_h = prune_graph(g, gone, a.root) if gone else ({}, 0, 0)
    for f, c in pruned.items():
        declined[f] = declined.get(f, 0) + c
    if not (restored_n or restored_e or restored_h or pruned or pruned_e or pruned_h or cleared):
        if declined:
            report_pruned("dropped", declined, 0, 0)
        return
    write_json_atomic(graph_path, g)
    run = {"ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "name": "ast-update",
           "ast_restored_nodes": restored_n, "ast_restored_edges": restored_e, "ast_restored_hyperedges": restored_h}
    if declined:
        run["ast_pruned_nodes"] = sum(declined.values())
    with open(os.path.join(a.out, RUNS), "a", encoding="utf-8") as f:
        f.write(json.dumps(run) + "\n")
    print("semantic-merge: restored %d semantic node(s), %d edge(s), %d hyperedge(s) the AST rebuild dropped"
          % (restored_n, restored_e, restored_h), file=sys.stderr)
    if declined:
        report_pruned("dropped", declined, pruned_e, pruned_h)


def cmd_merge(a):
    plan = load_json(a.plan)
    graph_path = os.path.join(a.out, "graph.json")
    g = load_json(graph_path)
    ekey = "links" if "links" in g else "edges"
    batch = set(plan["batch"])

    sg = {"nodes": [], ekey: [], "hyperedges": []}
    if batch:
        sg = load_json(os.path.join(a.scratch, "graphify-out", "graph.json"))
    s_edges = sg.get("links", sg.get("edges", []))

    def semantic(item):
        return item.get("_origin", "semantic") != "ast"

    new_nodes = [n for n in sg.get("nodes", []) if semantic(n)]
    new_edges = [e for e in s_edges if semantic(e)]
    new_hyper = [h for h in sg.get("hyperedges", []) or [] if semantic(h)]
    for item in new_nodes + new_edges + new_hyper:
        item["source_file"] = norm_src(item.get("source_file"), a.scratch)
        item["_origin"] = "semantic"
    # The scratch copy holds files the plan's batch dropped (SEMANTIC_SKIP_DIRS, e.g. fixtures/): an item
    # for one is never in `touched`, so it would enter unowned and re-append on every merge. Keep only
    # items whose normalized source is in the batch.
    new_nodes = [n for n in new_nodes if n.get("source_file") in batch]
    new_edges = [e for e in new_edges if e.get("source_file") in batch]
    new_hyper = [h for h in new_hyper if h.get("source_file") in batch]
    # A scratch path anywhere in what we are about to promote is a host-path
    # leak (same class refresh-graph-map.sh's promote scan refuses).
    if a.scratch in json.dumps(new_nodes + new_edges + new_hyper, ensure_ascii=False):
        die("REFUSING merge: the scratch path %s leaks into the extraction" % a.scratch, 2)

    # A batch file the extraction produced nothing for is a failed chunk (the
    # model omitted it): it keeps its old semantic items and stays unstamped,
    # so the next run retries it (up to MAX_ATTEMPTS, see the stuck record
    # below). Only produced and deleted files are replaced.
    #
    # Shrink guard: a produced file whose extraction holds under
    # SHRINK_RATIO of its old semantic nodes is refused like a failed chunk --
    # old items kept, file unstamped, retried next run. A model that returns a
    # thin subset must not silently erase real facts (pr-check doc 25 to 1).
    m = load_manifest(a.out)
    files, stuck = m.get("files", {}), m.get("stuck", {})

    def second_extraction(f):
        rec = stuck.get(f)
        return (bool(rec) and rec.get("hash") == sha256(os.path.join(a.scratch, f))
                and rec.get("reason", "").startswith("shrink guard") and rec.get("attempts", 0) >= 1)

    produced = {n.get("source_file") for n in new_nodes}
    shrunk = sorted(f for f in batch & produced if shrinks(g["nodes"], new_nodes, f))
    accepted = [f for f in shrunk if second_extraction(f)]
    refused = [f for f in shrunk if f not in accepted]
    for f in accepted:
        print("semantic-merge: shrink guard ACCEPTED %s on its second extraction of unchanged content (new %d vs old %d semantic nodes); no third paid call"
              % (f, count_semantic(new_nodes, f), count_semantic(g["nodes"], f)), file=sys.stderr)
    reasons = {}
    counts = {}
    for f in refused:
        counts[f] = (count_semantic(new_nodes, f), count_semantic(g["nodes"], f))
        reasons[f] = "shrink guard: new %d vs old %d semantic nodes" % counts[f]
        print("semantic-merge: shrink guard REFUSED %s: new extraction has %d semantic nodes, old has %d; keeping the old ones, file stays unstamped"
              % (f, count_semantic(new_nodes, f), count_semantic(g["nodes"], f)), file=sys.stderr)
    produced -= set(refused)
    new_nodes = [n for n in new_nodes if n.get("source_file") not in refused]
    new_edges = [e for e in new_edges if e.get("source_file") not in refused]
    new_hyper = [h for h in new_hyper if h.get("source_file") not in refused]
    failed = sorted(batch - produced - set(refused))
    for f in failed:
        reasons[f] = "not extracted: graphify skipped the file or the model omitted it"
    touched = (batch & produced) | set(plan["deleted"])

    def owned(item):
        return item.get("_origin") == "semantic" and item.get("source_file") in touched

    # Remove the owned items, add the new nodes, and only THEN prune edges
    # against the final node set: an untouched file's edge to a node the
    # re-extraction restores must survive.
    before_n, before_e = len(g["nodes"]), len(g[ekey])
    g["nodes"] = [n for n in g["nodes"] if not owned(n)]
    live_ids = {n["id"] for n in g["nodes"]}
    nodes_removed = before_n - len(g["nodes"])
    g["hyperedges"] = [h for h in g.get("hyperedges") or [] if not owned(h)]

    nodes_added = 0
    for n in new_nodes:
        if n["id"] not in live_ids:
            g["nodes"].append(n)
            live_ids.add(n["id"])
            nodes_added += 1
    g[ekey] = [e for e in g[ekey] if not owned(e) and e["source"] in live_ids and e["target"] in live_ids]
    edges_removed = before_e - len(g[ekey])
    edges_added = 0
    for e in new_edges:
        if e.get("source") in live_ids and e.get("target") in live_ids:
            g[ekey].append(e)
            edges_added += 1
    # Hyperedge members follow their nodes: prune removed ids, and drop a
    # hyperedge left with fewer than two members.
    hyper = []
    for h in g["hyperedges"] + new_hyper:
        h["nodes"] = [m for m in h.get("nodes", []) if m in live_ids]
        if len(h["nodes"]) >= 2:
            hyper.append(h)
    g["hyperedges"] = hyper

    # The manifest dict is computed (files hashed) first, so a hashing failure
    # leaves graph.json untouched. graph.json is then written BEFORE the
    # manifest: a file is stamped only once its graph content landed, and a
    # crash between the two leaves it unstamped, so the next run re-replaces it
    # by source_file (idempotent).
    ts = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    for rel in plan["deleted"]:
        files.pop(rel, None)
        stuck.pop(rel, None)
    newly_backed_off = []
    for rel in sorted(batch):
        digest = sha256(os.path.join(a.scratch, rel))
        if rel not in reasons:
            files[rel] = digest
            stuck.pop(rel, None)
            continue
        rec = stuck.get(rel)
        if not rec or rec.get("hash") != digest:
            rec = {"hash": digest, "attempts": 0, "since": ts}
        rec["attempts"] += 1
        rec["reason"] = reasons[rel]
        if rel in counts:
            rec["new_nodes"], rec["old_nodes"] = counts[rel]
        else:
            rec.pop("new_nodes", None)
            rec.pop("old_nodes", None)
        stuck[rel] = rec
        if rec["attempts"] == MAX_ATTEMPTS:
            newly_backed_off.append(rel)
            print("semantic-merge: BACKED OFF %s after %d attempts (%s); not retried until its content changes"
                  % (rel, MAX_ATTEMPTS, reasons[rel]), file=sys.stderr)
    write_json_atomic(graph_path, g)
    write_json_atomic(os.path.join(a.out, MANIFEST), {"version": 1, "files": files, "stuck": stuck})
    if reasons:
        evict_cache(a.evict_cache, set(reasons), a.scratch)

    backed_off_files = sorted(set(plan.get("backed_off", [])) | set(newly_backed_off))
    run = {
        "ts": ts,
        "name": a.name, "changed_total": plan["changed_total"], "batch": len(batch),
        "deleted": len(plan["deleted"]), "backlog": plan["backlog"], "failed": len(failed),
        "shrink_refused": len(refused), "failed_files": failed, "refused_files": refused,
        "shrink_accepted_files": accepted,
        "backed_off": len(backed_off_files), "backed_off_files": backed_off_files,
        "nodes_added": nodes_added, "nodes_removed": nodes_removed,
        "edges_added": edges_added, "edges_removed": edges_removed,
        "runtime_s": a.runtime_s, "tokens_in": a.tokens_in, "tokens_out": a.tokens_out,
        "cost_eq_usd": round(a.tokens_in / 1e6 * PRICE_IN + a.tokens_out / 1e6 * PRICE_OUT, 4),
        "backend": a.backend, "cost_usd": round(a.cost_usd, 6), "cap_usd": a.cap_usd,
    }
    if a.batch_id:
        run["batch_id"], run["batch_requests"] = a.batch_id, a.batch_requests
    if a.account:
        run["account"] = a.account
    with open(os.path.join(a.out, RUNS), "a", encoding="utf-8") as f:
        f.write(json.dumps(run) + "\n")
    print("merge: " + json.dumps(run))


def cmd_held(a):
    rows = []
    try:
        with open(os.path.join(a.out, RUNS), encoding="utf-8") as f:
            for line in f:
                try:
                    r = json.loads(line)
                except ValueError:
                    continue
                if isinstance(r, dict) and "batch" in r:
                    rows.append(r)
        stuck = load_json(os.path.join(a.out, MANIFEST), {"version": 1, "files": {}}).get("stuck", {})
    except (OSError, ValueError):
        return
    if len(rows) < 2:
        return
    held = set(rows[-1].get("refused_files") or []) & set(rows[-2].get("refused_files") or [])
    for rel in sorted(held):
        rec = stuck.get(rel)
        if not isinstance(rec, dict) or not str(rec.get("reason", "")).startswith("shrink guard"):
            continue
        new, old = rec.get("new_nodes"), rec.get("old_nodes")
        if not (isinstance(new, int) and isinstance(old, int)):
            mt = re.search(r"new (\d+) vs old (\d+)", rec["reason"])
            new, old = (int(mt.group(1)), int(mt.group(2))) if mt else (None, None)
        print(rel if new is None else "%s new %d vs old %d" % (rel, new, old))


def cmd_failrow(a):
    # An extraction that died after billing lane calls: the spend still gets a row, nothing else changes.
    run = {"ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "name": a.name, "extract_rc": a.rc,
           "backend": a.backend, "cost_usd": round(a.cost_usd, 6)}
    with open(os.path.join(a.out, RUNS), "a", encoding="utf-8") as f:
        f.write(json.dumps(run) + "\n")
    print("failrow: " + json.dumps(run))


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("plan")
    p.add_argument("--root", required=True)
    p.add_argument("--out", required=True)
    p.add_argument("--max-files", type=int, required=True)
    p.add_argument("--plan", required=True)
    s = sub.add_parser("seed")
    s.add_argument("--root", required=True)
    s.add_argument("--out", required=True)
    m = sub.add_parser("merge")
    m.add_argument("--name", required=True)
    m.add_argument("--out", required=True)
    m.add_argument("--scratch", required=True)
    m.add_argument("--plan", required=True)
    m.add_argument("--runtime-s", type=int, default=0)
    m.add_argument("--tokens-in", type=int, default=0)
    m.add_argument("--tokens-out", type=int, default=0)
    m.add_argument("--backend", default="")
    m.add_argument("--cost-usd", type=float, default=0.0)
    m.add_argument("--cap-usd", type=float, default=0.0)
    m.add_argument("--batch-id", default="")
    m.add_argument("--batch-requests", type=int, default=0)
    m.add_argument("--account", default="")
    m.add_argument("--evict-cache", action="append", default=[])
    f = sub.add_parser("failrow")
    f.add_argument("--name", required=True)
    f.add_argument("--out", required=True)
    f.add_argument("--backend", default="")
    f.add_argument("--cost-usd", type=float, default=0.0)
    f.add_argument("--rc", type=int, default=0)
    r = sub.add_parser("restore")
    r.add_argument("--out", required=True)
    r.add_argument("--before", required=True)
    r.add_argument("--root", default="")
    r.add_argument("--rebuilt", action="store_true")
    ur = sub.add_parser("unrestore")
    ur.add_argument("--out", required=True)
    pr = sub.add_parser("prune")
    pr.add_argument("--root", required=True)
    pr.add_argument("--out", required=True)
    un = sub.add_parser("untracked")
    un.add_argument("--root", required=True)
    un.add_argument("--graph", required=True)
    st = sub.add_parser("status")
    st.add_argument("--root", required=True)
    st.add_argument("--out", required=True)
    u = sub.add_parser("unstick")
    u.add_argument("--out", required=True)
    h = sub.add_parser("held")
    h.add_argument("--out", required=True)
    nf = sub.add_parser("noncontent-filter")
    nf.add_argument("--root", required=True)
    a = ap.parse_args()
    {"plan": cmd_plan, "seed": cmd_seed, "merge": cmd_merge, "failrow": cmd_failrow, "restore": cmd_restore,
     "unrestore": cmd_unrestore,
     "prune": cmd_prune, "untracked": cmd_untracked, "status": cmd_status, "unstick": cmd_unstick, "held": cmd_held,
     "noncontent-filter": cmd_noncontent_filter}[a.cmd](a)


if __name__ == "__main__":
    main()
