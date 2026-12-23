"""Shared helpers for the prose-ablation tools.

A passage is a run of whole lines in one file. Marks name a passage by a short quote of its first
and last line, its line count and a hash of its text, never by line number, so an edit elsewhere in
the file moves a passage without losing it.
"""
import collections
import hashlib
import os
import subprocess

QUOTE_LEN = 60
Mark = collections.namedtuple("Mark", "file first last n nbytes sha hint")
GENERIC_NAMES = {"SKILL.md", "CLAUDE.md", "AGENTS.md", "GEMINI.md", "README.md", "index.md"}


def esc(s):
    return s.replace("\\", "\\\\").replace("\t", "\\t").replace("\n", "\\n")


def unesc(s):
    out, i = [], 0
    while i < len(s):
        if s[i] == "\\" and i + 1 < len(s):
            out.append({"t": "\t", "n": "\n", "\\": "\\"}.get(s[i + 1], "\\" + s[i + 1]))
            i += 2
        else:
            out.append(s[i])
            i += 1
    return "".join(out)


def quote(line, width=QUOTE_LEN):
    return line[:width].rstrip()


def split_text(text):
    """All lines of a file; the last item is "" when the file ends with a newline."""
    return text.split("\n")


def body_of(lines):
    return lines[:-1] if lines and lines[-1] == "" else lines


def read_text(path):
    with open(path, encoding="utf-8", errors="replace", newline="") as fh:
        return fh.read()


def passage_sha(lines):
    return hashlib.sha1("\n".join(x.rstrip() for x in lines).encode("utf-8", "replace")).hexdigest()[:12]


def passage_bytes(lines):
    return sum(len(x.encode("utf-8", "replace")) + 1 for x in lines)


def clipped_quote(line, avoid):
    q = quote(line)
    for pat in avoid:
        m = pat.search(q)
        if m:
            q = q[:m.start()].rstrip()
    return q


def make_mark(file, lines, hint="", avoid=()):
    return Mark(file, clipped_quote(lines[0], avoid), clipped_quote(lines[-1], avoid), len(lines), passage_bytes(lines), passage_sha(lines), hint)


def mark_row(m):
    return "\t".join([esc(m.file), esc(m.first), esc(m.last), str(m.n), str(m.nbytes), m.sha, esc(m.hint) or "-"])


def load_marks(path):
    out = collections.OrderedDict()
    with open(path, encoding="utf-8") as fh:
        for raw in fh:
            raw = raw.rstrip("\n")
            if not raw or raw.startswith("#"):
                continue
            c = raw.split("\t")
            if len(c) != 7:
                raise ValueError(f"{path}: want 7 columns, got {len(c)}: {raw[:80]}")
            m = Mark(unesc(c[0]), unesc(c[1]), unesc(c[2]), int(c[3]), int(c[4]), c[5], "" if c[6] == "-" else unesc(c[6]))
            out.setdefault(m.file, []).append(m)
    return out


def resolve(lines, marks):
    body = body_of(lines)
    used, found, dropped = set(), [], []
    for m in marks:
        for i, ln in enumerate(body):
            j = i + m.n - 1
            if i in used or not ln.startswith(m.first) or j >= len(body) or not body[j].startswith(m.last) or passage_sha(body[i:j + 1]) != m.sha:
                continue
            used.add(i)
            found.append((m, i + 1, j + 1))
            break
        else:
            dropped.append(m)
    found.sort(key=lambda t: t[1])
    return found, dropped


def read_manifest(path):
    out = []
    with open(path, encoding="utf-8") as fh:
        for raw in fh:
            raw = raw.rstrip("\n")
            if raw.strip() and not raw.startswith("#"):
                out.append(raw.split("\t")[0].strip())
    return out


def repo_files(repo):
    if os.path.exists(os.path.join(repo, ".git")):
        p = subprocess.run(["git", "-C", repo, "ls-files", "-z"], capture_output=True, check=True)
        return [x for x in p.stdout.decode("utf-8", "replace").split("\0") if x]
    out = []
    for d, dirs, names in os.walk(repo):
        dirs[:] = [x for x in dirs if x not in (".git", "node_modules")]
        out += [os.path.relpath(os.path.join(d, n), repo) for n in names]
    return sorted(out)


def git_show(repo, rev, path):
    p = subprocess.run(["git", "-C", repo, "show", f"{rev}:{path}"], capture_output=True)
    return p.stdout.decode("utf-8", "replace") if p.returncode == 0 else None
