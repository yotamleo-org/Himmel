#!/usr/bin/env python3
# semantic-merge.py -- the stdlib half of semantic-update.sh: owns <out>/semantic-manifest.json and merges a scratch semantic extraction into the live <out>/graph.json; never imports the `graphify` package.
# Subcommands: plan, seed, merge, unrestore, restore, prune, untracked, status, unstick, held. The AST pass owns `_origin: ast` items; this step only `_origin: semantic` ones.
# A file that fails repeatedly is backed off in the manifest "stuck" record until its content changes; a shrink refusal is never retried a third time, the second extraction of unchanged content is accepted.
import argparse
import fnmatch
import hashlib
import json
import os
import re
import subprocess
import sys
import time
import unicodedata

MANIFEST = "semantic-manifest.json"
RUNS = "semantic-runs.jsonl"
PRICE_IN, PRICE_OUT = 3.0, 15.0
MAX_ATTEMPTS = 3
GRAPHIFY_SKIP_DIRS = {
    "venv", ".venv", "node_modules", "__pycache__", ".git", "dist", "build", "target",
    "site-packages", "lib64", ".pytest_cache", ".mypy_cache", ".ruff_cache", ".tox", ".nox", ".eggs",
    "graphify-out", "lcov-report", "visual-tests", "visual-test", "__snapshots__", "storybook-static",
    "dist-protected", ".next", ".nuxt", ".turbo", ".angular", ".idea", ".cache", ".parcel-cache",
    ".svelte-kit", ".terraform", ".serverless", ".graphify", ".obsidian", ".smart-env", ".worktrees",
}
SEMANTIC_SKIP_DIRS = GRAPHIFY_SKIP_DIRS | {"fixtures"}
EXPORT_DIRS = ["60-Maps/graph/"]
NON_CONTENT_DIRS = {"templates", "_Templates", "ISSUE_TEMPLATE", "fixtures", "testdata", "evals"}
_VENDORED = {}


def noncontent(root, rel):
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


class NotSendable(Exception):
    pass


def present(path):
    try:
        os.lstat(path)
    except (FileNotFoundError, NotADirectoryError):
        return False
    except OSError as exc:
        raise NotSendable("a folder can't be looked through") from exc
    return True


def folded(path):
    return unicodedata.normalize("NFC", path.replace(os.sep, "/")).casefold()


def first_line(path):
    if not os.path.isfile(path):
        raise NotSendable("a corpus marker can't be read")
    try:
        with open(path, encoding="utf-8", errors="surrogateescape") as f:
            return f.readline().strip().casefold()
    except OSError as exc:
        raise NotSendable("a corpus marker can't be read") from exc


def real_paths(path):
    drive, rest = os.path.splitdrive(path)
    found = [drive + "/"]
    for part in filter(None, rest.split("/")):
        step = []
        for base in found:
            names = [part]
            if not os.path.lexists(os.path.join(base, part)):
                try:
                    names = [n for n in os.listdir(base) if folded(n) == folded(part)] or [part]
                except (FileNotFoundError, NotADirectoryError):
                    pass
                except OSError as exc:
                    raise NotSendable("a listed folder can't be looked up") from exc
            step += [os.path.realpath(os.path.join(base, n)) for n in names]
        found = step
    return found


def listed_folders():
    sys.dont_write_bytecode = True
    sys.path.insert(0, os.path.join(os.path.dirname(os.path.realpath(__file__)), "..", "guardrails"))
    try:
        from phi_list_paths import phi_list_paths
    except ImportError as exc:
        raise NotSendable("scripts/guardrails/phi_list_paths.py is missing") from exc
    folders = set()
    for name in ("phi-roots", "egress-denylist"):
        rc, paths, _ = phi_list_paths(name)
        if rc == 2:
            raise NotSendable("a folder list can't be looked up")
        for path in paths:
            if not os.path.isfile(path):
                raise NotSendable("a folder list can't be read")
            try:
                with open(path, encoding="utf-8", errors="surrogateescape") as f:
                    lines = f.read().split("\n")
            except OSError as exc:
                raise NotSendable("a folder list can't be read") from exc
            for number, line in enumerate(lines, 1):
                line = line.strip().replace("\\", "/")
                if not line or line.startswith("#"):
                    continue
                if not re.match(r"/|[A-Za-z]:/", line):
                    raise NotSendable("line %d of %s is not a full path (a right line begins with / or with a drive such as C:/)" % (number, path))
                folders.add(folded(line).rstrip("/"))
                if os.path.isabs(line):
                    folders.update(folded(p).rstrip("/") for p in real_paths(line))
    return folders


CORPUS_CLASSES = ("salus", "luna-personal", "luna-clippings", "handover-state", "himmel-code")


def corpus_class(path):
    word = first_line(path)
    if word not in CORPUS_CLASSES:
        raise NotSendable("a corpus marker does not name a known corpus")
    return word


class Fenced:
    def __init__(self):
        self.listed = listed_folders()
        self.marked = {}

    def by_list(self, path):
        path = folded(path)
        return any(path == d or path.startswith(d + "/") for d in self.listed)

    def by_marker(self, folder):
        if folder not in self.marked:
            up = os.path.dirname(folder)
            corpus = os.path.join(folder, ".graphify-corpus")
            self.marked[folder] = (
                any(present(os.path.join(folder, m)) for m in (".salus", ".salus-profile"))
                or (present(corpus) and corpus_class(corpus) == "salus")
                or (up != folder and self.by_marker(up)))
        return self.marked[folder]

    def holds(self, path, folder):
        real = os.path.realpath(path)
        return (self.by_list(path) or self.by_list(real)
                or self.by_marker(folder) or self.by_marker(os.path.realpath(folder))
                or self.by_marker(os.path.dirname(real)))


def leave_out(root, rels, sends, local=False):
    root = os.path.abspath(root)
    try:
        fence = Fenced()
        if fence.holds(root, root):
            if local:
                return list(rels)
            raise NotSendable("the corpus is a folder that is not sent to a model")
        kept = [rel for rel in rels
                if not fence.holds(os.path.join(root, rel), os.path.dirname(os.path.join(root, rel)))]
    except NotSendable:
        if sends:
            raise
        return list(rels)
    if len(kept) < len(rels):
        print("semantic-merge: left out %d file(s) in folders that are not sent to a model" % (len(rels) - len(kept)), file=sys.stderr)
    return kept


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
    for line in graphifyignore_lines(root):
        if not line.endswith("/") or any(c in line for c in "*?["):
            continue
        line = line.strip("/")
        if line and ".." not in line.split("/"):
            dirs.append(line + "/")
    return dirs


def graphifyignore_lines(root):
    path = os.path.join(root, ".graphifyignore")
    if not os.path.exists(path):
        return []
    with open(path, encoding="utf-8") as f:
        lines = [line.strip() for line in f]
    if any(line.startswith("!") for line in lines):
        return []
    return [line for line in lines if line and not line.startswith("#")]


def ignored_file_patterns(root):
    return [line.strip("/").split("/") for line in graphifyignore_lines(root) if "/" in line and not line.endswith("/")]


def ignored_file(rel, patterns):
    parts = rel.split("/")
    return any(len(parts) == len(pat) and all(map(fnmatch.fnmatchcase, parts, pat)) for pat in patterns)


def moved_stub(full):
    try:
        with open(full, encoding="utf-8", errors="replace") as f:
            return f.read(256).lstrip().startswith("# Moved:")
    except OSError:
        return False


def not_walked(exc):
    raise NotSendable("a folder can't be looked through") from exc


def corpus_files(root, out_name, sends=False, local=False):
    try:
        done = subprocess.run(
            ["git", "-C", root, "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", "*.md"],
            capture_output=True, check=True, env=dict(os.environ, LC_ALL="C"))
        if sends and b"could not open directory" in done.stderr:
            raise NotSendable("a folder can't be looked through")
        files = [p for p in done.stdout.decode("utf-8").split("\0") if p]
    except (subprocess.CalledProcessError, FileNotFoundError):
        files = []
        for dp, dns, fns in os.walk(root, onerror=not_walked if sends else None):
            dns[:] = [d for d in dns if d not in (".git", out_name, "graphify-out")]
            for fn in fns:
                if fn.endswith(".md"):
                    files.append(os.path.relpath(os.path.join(dp, fn), root))
    skip = ignored_dirs(root) + [out_name + "/", "graphify-out/"] + EXPORT_DIRS
    patterns = ignored_file_patterns(root)
    keep, wanted = [], []
    for rel in files:
        rel = rel.replace(os.sep, "/")
        if ignored_file(rel, patterns):
            continue
        if any(rel.startswith(d) for d in skip) or SEMANTIC_SKIP_DIRS & set(rel.split("/")[:-1]) or noncontent(root, rel):
            continue
        wanted.append(rel)
    for rel in leave_out(root, wanted, sends, local):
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


def unstamped(a, sends=False, local=False):
    m = load_manifest(a.out)
    old, stuck = m.get("files", {}), m.get("stuck", {})
    now = {rel: sha256(os.path.join(a.root, rel)) for rel in corpus_files(a.root, os.path.basename(a.out), sends, local)}
    changed = [rel for rel in sorted(now) if old.get(rel) != now[rel]]
    return now, changed, [rel for rel in changed if backed_off(stuck.get(rel), now[rel])]


def cmd_plan(a):
    local = a.backend == "ollama" and os.environ.get("GRAPHIFY_SALUS_LOCAL_OK") == "1"
    now, changed, skipped = unstamped(a, sends=not a.listing, local=local)
    changed = [rel for rel in changed if rel not in skipped]
    m = load_manifest(a.out)
    deleted = sorted(rel for rel in set(m.get("files", {})) | set(m.get("stuck", {})) if rel not in now)
    batch = changed[:a.max_files]
    plan = {"changed_total": len(changed), "batch": batch, "deleted": deleted,
            "backlog": len(changed) - len(batch), "backed_off": skipped}
    write_json_atomic(a.plan, plan)
    print("plan: changed=%d batch=%d deleted=%d backlog=%d backed_off=%d"
          % (len(changed), len(batch), len(deleted), plan["backlog"], len(skipped)))


def cmd_noncontent_filter(a):
    data = sys.stdin.buffer.read().split(b"\0")
    rels = {p: os.fsdecode(p)[2:] if p.startswith(b"./") else os.fsdecode(p) for p in data if p}
    kept = set(leave_out(a.root, [rel for rel in rels.values() if not noncontent(a.root, rel)], sends=True))
    sys.stdout.buffer.write(b"".join(p + b"\0" for p, rel in rels.items() if rel in kept))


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
    try:
        raw = subprocess.run(["git", "-C", root, "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
                             capture_output=True, check=True).stdout.decode("utf-8")
    except (subprocess.CalledProcessError, FileNotFoundError):
        return None
    return {p for p in raw.split("\0") if p and os.path.lexists(os.path.join(root, p))}


def src_key(item, root):
    s = norm_src(item.get("source_file"), root)
    if not isinstance(s, str):
        return None
    while s.startswith("./"):
        s = s[2:]
    return s


def is_file_path(s):
    return bool(s) and not s.startswith(("/", "../", "@")) and ":" not in s.split("/")[0] and os.path.splitext(s)[1] != ""


def gone_sources(root, *graphs):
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
    try:
        g = load_json(a.graph)
    except (SystemExit, ValueError):
        return
    for f in sorted(gone_sources(a.root, g)):
        print(f)


def has_independent_evidence(n):
    return any(n.get(k) not in (None, "", [], {}) for k in ("rationale", "source_url", "author", "contributor"))


def twin_key(n):
    return (str(n.get("source_file") or ""), str(n.get("label") or "").strip())


def ghost_twins(nodes):
    canonical = {}
    for n in sorted(nodes, key=lambda x: str(x.get("id"))):
        key = twin_key(n)
        if n.get("_origin") == "semantic" and n.get("source_location") and key[0] and key[1]:
            canonical.setdefault(key, n.get("id"))
    return {n.get("id"): canonical[twin_key(n)] for n in nodes
            if n.get("_origin") == "semantic" and not n.get("source_location")
            and twin_key(n) in canonical and not has_independent_evidence(n)}


def fold_ghosts(g, ekey):
    twins = ghost_twins(g["nodes"])
    if not twins:
        return 0
    g["nodes"] = [n for n in g["nodes"] if n.get("id") not in twins]
    edges, seen = [], set()
    for e in g[ekey]:
        was_loop = e.get("source") == e.get("target")
        e["source"] = twins.get(e.get("source"), e.get("source"))
        e["target"] = twins.get(e.get("target"), e.get("target"))
        if (e["source"] == e["target"] and not was_loop) or edge_key(e) in seen:
            continue
        seen.add(edge_key(e))
        edges.append(e)
    g[ekey] = edges
    hyper = []
    for h in g.get("hyperedges") or []:
        h["nodes"] = list(dict.fromkeys(twins.get(m, m) for m in h.get("nodes", [])))
        if len(h["nodes"]) >= 2:
            hyper.append(h)
    g["hyperedges"] = hyper
    return len(twins)


def cmd_unrestore(a):
    """Set aside the semantic nodes restore put back, which it stamps `_restored`.

    Left in, graphify drops them again and its shrink guard refuses an incremental run.
    """
    graph_path = os.path.join(a.out, "graph.json")
    g = load_json(graph_path)
    ekey = "edges" if "edges" in g and "links" not in g else "links"
    gone = {n.get("id") for n in g.get("nodes", [])
            if n.get("_origin") == "semantic" and n.get("_restored")}
    g["nodes"] = [n for n in g["nodes"] if n.get("id") not in gone]
    g[ekey] = [e for e in g.get(ekey, [])
               if e.get("source") not in gone and e.get("target") not in gone]
    if g.get("hyperedges"):
        g["hyperedges"] = [h for h in g["hyperedges"]
                           if not (h.get("_origin") == "semantic" and set(h.get("nodes", [])) & gone)]
    folded = fold_ghosts(g, ekey)
    if not (gone or folded):
        return
    write_json_atomic(graph_path, g)
    if gone:
        print("semantic-merge: set aside %d restored semantic node(s) for the rebuild" % len(gone), file=sys.stderr)
    if folded:
        print("semantic-merge: folded %d unlocated duplicate semantic node(s) into their located twins" % folded, file=sys.stderr)


def cmd_restore(a):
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
    new_nodes = [n for n in new_nodes if n.get("source_file") in batch]
    new_edges = [e for e in new_edges if e.get("source_file") in batch]
    new_hyper = [h for h in new_hyper if h.get("source_file") in batch]
    if a.scratch in json.dumps(new_nodes + new_edges + new_hyper, ensure_ascii=False):
        die("REFUSING merge: the scratch path %s leaks into the extraction" % a.scratch, 2)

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
    hyper = []
    for h in g["hyperedges"] + new_hyper:
        h["nodes"] = [m for m in h.get("nodes", []) if m in live_ids]
        if len(h["nodes"]) >= 2:
            hyper.append(h)
    g["hyperedges"] = hyper
    folded = fold_ghosts(g, ekey)
    if folded:
        print("semantic-merge: folded %d unlocated duplicate semantic node(s) into their located twins" % folded, file=sys.stderr)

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
    if a.replay_body_matches is not None:
        run["replay_body_matches"] = a.replay_body_matches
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
    p.add_argument("--backend", default="")
    p.add_argument("--listing", action="store_true")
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
    m.add_argument("--replay-body-matches", type=int, default=None)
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
    try:
        run(a)
    except NotSendable as exc:
        die("refused: %s; nothing was sent" % exc, 2)


def run(a):
    {"plan": cmd_plan, "seed": cmd_seed, "merge": cmd_merge, "failrow": cmd_failrow, "restore": cmd_restore,
     "unrestore": cmd_unrestore,
     "prune": cmd_prune, "untracked": cmd_untracked, "status": cmd_status, "unstick": cmd_unstick, "held": cmd_held,
     "noncontent-filter": cmd_noncontent_filter}[a.cmd](a)


if __name__ == "__main__":
    main()
