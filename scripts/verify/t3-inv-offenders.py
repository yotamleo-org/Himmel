"""t3-inv-offenders.py BASE ALLOW ALLOW_DIRS [ALLOW_PKGS]: read invdiff.py output on stdin, print the paths ALLOW
does not cover and the packages that differ. ALLOW_DIRS covers a path only when it is a directory in every inventory it
appears in. A user's crontab that is there but empty holds no job, so it is not an offender. ALLOW_PKGS covers an added or changed package by name, never a removed one. A line this reader cannot
parse exits 4, so a path is never dropped because of its spelling."""
import ast, re, sys
base, allow, allow_dirs = sys.argv[1:4]
allow_pkgs = sys.argv[4] if len(sys.argv) > 4 else ""
def die(msg):
    sys.stderr.write("inv-offenders: %s\n" % msg[:300])
    sys.exit(4)
try:
    allow_re, dirs_re = re.compile(allow or "(?!)"), re.compile(allow_dirs or "(?!)")
    pkgs_re = re.compile(allow_pkgs or "(?!)")
except re.error as e:
    die("invalid allowlist regex: %s" % e)
def meta(label, name):
    d = {}
    try:
        with open("%s/inv-%s/%s" % (base, label, name), errors="replace", newline="\n") as fh:
            for ln in fh:
                f = ln.rstrip("\n").split("\t")
                if len(f) >= 4:
                    d[f[3]] = (f[0], f[1], f[4] if len(f) > 4 else "")
    except OSError as e:
        die("cannot read %s %s: %s" % (label, name, e))
    return d
def empty_crontab(path):
    if not re.fullmatch(r"/var/spool/cron/(crontabs/)?[^/\n]+", path):
        return False
    with open("%s/inv-uninstalled/sys.meta" % base, errors="replace", newline="\n") as fh:
        rows = [ln.rstrip("\n").split("\t") for ln in fh]
    return [r[2] for r in rows if len(r) >= 4 and r[0] == "f" and r[3] == path] == ["0"]
def kind(d, p, default=""):
    return d[p][0] if p in d else default
def describe(t):
    return "%s %s" % (t[0], t[1]) + (" -> %s" % t[2] if t[2] else "")
home_a, home_b = meta("vanilla", "home.meta"), meta("uninstalled", "home.meta")
tmp_a, tmp_b = meta("vanilla", "tmp.meta"), meta("uninstalled", "tmp.meta")
out = []
def allowed(rx, path):
    return not path.endswith("\n") and rx.search(path) is not None
def emit(path, kinds):
    if not (allowed(allow_re, path) or (allowed(dirs_re, path) and kinds and all(k == "d" for k in kinds))):
        out.append(path)
def lists(line, head, names):
    m = re.match(r"== %s: %s$" % (re.escape(head), " ".join(r"%s=(\[.*\])" % re.escape(n) for n in names)), line)
    try:
        vals = [ast.literal_eval(g) for g in m.groups()]
    except (AttributeError, ValueError, SyntaxError):
        die("unparseable line: " + line)
    if not all(isinstance(v, list) and all(isinstance(x, str) for x in v) for v in vals):
        die("unexpected list content: " + line)
    return vals
PKG_ROWS = (("added", r"([^ ]+) [^ ]*"), ("removed", r"([^ ]+) [^ ]*"), ("changed", r"([^ ]+) [^ ]* => [^ ]*"))
def packages(line):
    if line.startswith("== packages: no package section"):
        die(line[3:])
    for (word, form), rows in zip(PKG_ROWS, lists(line, "packages", [w for w, _ in PKG_ROWS])):
        for row in rows:
            m = re.fullmatch(form, row)
            if not m:
                die("unparseable package row: " + line)
            if word == "removed" or not pkgs_re.search(m.group(1)):
                out.append("package %s: %s" % (word, row))
SECS = (("== ADDED", "added"), ("== REMOVED", "removed"), ("== CONTENT-CHANGED", "content"), ("== META-CHANGED", "meta"))
LISTS = {"== /etc:": ("/etc", ("added", "removed", "changed")), "== sys.meta:": ("sys.meta", ("added", "removed", "meta-changed")),
         "== tmp.meta:": ("tmp.meta", ("added", "removed", "meta-changed"))}
sec = ""
for line in sys.stdin.buffer.read().decode("utf-8", "replace").split("\n"):
    if line == "" or (sec == "" and line.startswith("###")):
        continue
    if line.startswith("== "):
        sec = next((s for h, s in SECS if line.startswith(h)), "")
        if sec:
            continue
        if line.startswith("== packages:"):
            packages(line)
            continue
        head = next((k for k in LISTS if line.startswith(k)), None)
        if head is None:
            die("unknown section: " + line)
        name, vals = LISTS[head][0], lists(line, *LISTS[head])
        if name == "/etc":
            added, removed, changed = vals
            added, changed = ([p for p in v if not allowed(allow_re, p)] for v in (added, changed))
            if added or removed or changed:
                out.append("== /etc: added=%r removed=%r changed=%r" % (added, removed, changed))
            continue
        if name != "tmp.meta":
            added = [p for p in vals[0] if not empty_crontab(p)]
            if added or vals[1] or vals[2]:
                out.append("== sys.meta: added=%r removed=%r meta-changed=%r" % (added, vals[1], vals[2]))
            continue
        for p in vals[0]:
            emit(p, [kind(tmp_b, p)])
        for p in vals[1]:
            emit(p, [kind(tmp_a, p)])
        for p in vals[2]:
            emit(p, [kind(tmp_a, p), kind(tmp_b, p)])
    elif sec in ("added", "removed"):
        m = re.match(r" *\d+ +\d+  (.+)$", line)
        if not m:
            die("unparseable row: " + line)
        emit(m.group(1), [kind(home_b if sec == "added" else home_a, m.group(1))])
    elif sec == "content" and line.startswith("   "):
        emit(line[3:], [kind(home_b, line[3:], "f")])
    elif sec == "meta" and line.startswith("   "):
        rest = line[3:]
        found = [p for p in (rest[:m.start()] for m in re.finditer(": ", rest)) if p in home_a and p in home_b
                 and rest == "%s: %s => %s" % (p, describe(home_a[p]), describe(home_b[p]))]
        if len(found) != 1:
            die("meta-changed row matches %d paths: %s" % (len(found), line))
        emit(found[0], [kind(home_a, found[0]), kind(home_b, found[0])])
    else:
        die("unparseable row: " + line)
for p in out:
    print(p)
