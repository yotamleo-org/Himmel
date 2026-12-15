"""inv-offenders.py BASE ALLOW ALLOW_DIRS - read invdiff.py output on stdin, print the paths that are not allowed.

A path is allowed when ALLOW matches it, or when ALLOW_DIRS matches it and the path is a directory in every
inventory it appears in. Any line this reader cannot parse exits 4 with a message on stderr, so a path is never
dropped because of its spelling.
"""
import ast
import re
import sys

base, allow, allow_dirs = sys.argv[1], sys.argv[2], sys.argv[3]


def fail(msg):
    sys.stderr.write("inv-offenders: " + msg + "\n")
    sys.exit(4)


try:
    allow_re = re.compile(allow) if allow else None
    dirs_re = re.compile(allow_dirs) if allow_dirs else None
except re.error as e:
    fail("invalid allowlist regex: %s" % e)


def meta(label, name):
    d = {}
    try:
        with open("%s/inv-%s/%s" % (base, label, name), errors="replace") as fh:
            for line in fh:
                f = line.rstrip("\n").split("\t")
                if len(f) >= 4:
                    d[f[3]] = (f[0], f[1], f[4] if len(f) > 4 else "")
    except OSError as e:
        fail("cannot read %s inventory %s: %s" % (label, name, e))
    return d


def kind(d, p, default=""):
    return d[p][0] if p in d else default


def describe(t):
    return "%s %s" % (t[0], t[1]) + (" -> %s" % t[2] if t[2] else "")


home_a, home_b = meta("vanilla", "home.meta"), meta("uninstalled", "home.meta")
tmp_a, tmp_b = meta("vanilla", "tmp.meta"), meta("uninstalled", "tmp.meta")
out = []


def emit(path, kinds):
    if allow_re and allow_re.search(path):
        return
    if dirs_re and dirs_re.search(path) and kinds and all(k == "d" for k in kinds):
        return
    out.append(path)


def lists(line, head, names):
    m = re.match(r"^== %s: %s$" % (re.escape(head), " ".join(r"%s=(\[.*\])" % re.escape(n) for n in names)), line)
    if not m:
        fail("unparseable line: " + line[:200])
    vals = []
    for g in m.groups():
        try:
            v = ast.literal_eval(g)
        except (ValueError, SyntaxError):
            fail("unparseable list in line: " + line[:200])
        if not isinstance(v, list) or not all(isinstance(x, str) for x in v):
            fail("unexpected list content in line: " + line[:200])
        vals.append(v)
    return vals


sec = ""
for line in sys.stdin.read().split("\n"):
    if line.endswith("\r"):
        line = line[:-1]
    if line == "" or (sec == "" and line.startswith("###")):
        continue
    if line.startswith("== "):
        if line.startswith("== ADDED"):
            sec = "added"
        elif line.startswith("== REMOVED"):
            sec = "removed"
        elif line.startswith("== CONTENT-CHANGED"):
            sec = "content"
        elif line.startswith("== META-CHANGED"):
            sec = "meta"
        elif line.startswith("== /etc:"):
            sec = ""
            if any(lists(line, "/etc", ("added", "removed", "changed"))):
                out.append(line)
        elif line.startswith("== sys.meta:"):
            sec = ""
            if any(lists(line, "sys.meta", ("added", "removed", "meta-changed"))):
                out.append(line)
        elif line.startswith("== tmp.meta:"):
            sec = ""
            added, removed, changed = lists(line, "tmp.meta", ("added", "removed", "meta-changed"))
            for p in added:
                emit(p, [kind(tmp_b, p)])
            for p in removed:
                emit(p, [kind(tmp_a, p)])
            for p in changed:
                emit(p, [kind(tmp_a, p), kind(tmp_b, p)])
        else:
            fail("unknown section: " + line[:200])
        continue
    if sec in ("added", "removed"):
        m = re.match(r"^ *\d+ +\d+  (.+)$", line)
        if not m:
            fail("unparseable row: " + line[:200])
        p = m.group(1)
        emit(p, [kind(home_b if sec == "added" else home_a, p)])
    elif sec == "content":
        if not line.startswith("   "):
            fail("unparseable row: " + line[:200])
        emit(line[3:], [kind(home_b, line[3:], "f")])
    elif sec == "meta":
        if not line.startswith("   "):
            fail("unparseable row: " + line[:200])
        rest = line[3:]
        found = []
        for m in re.finditer(": ", rest):
            p = rest[: m.start()]
            if p in home_a and p in home_b and rest == "%s: %s => %s" % (p, describe(home_a[p]), describe(home_b[p])):
                found.append(p)
        if len(found) != 1:
            fail("meta-changed row matches %d recorded paths: %s" % (len(found), line[:200]))
        emit(found[0], [kind(home_a, found[0]), kind(home_b, found[0])])
    else:
        fail("row outside a section: " + line[:200])

for p in out:
    print(p)
