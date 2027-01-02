#!/usr/bin/env python3
"""review-record.py: what readers, judges and guard readers found, and what came of each finding.

Usage: review-record.py update [--since <day>]   read the review threads of T3 Code that changed since the last run (or that day)
       review-record.py show [--since <day>]     counts per role and model, no finding text
       review-record.py sample <number> --model <name>   that many decided findings of that model as JSON, not yet graded
       review-record.py grade <file>             take in the sample after a model of another family added "right": true or false

Nobody writes anything for it. It reads the last answer of each look, and Git for what came of a finding: the place
it names is compared between the commit that was read and the next one that was read: by the same reviewer, otherwise
by another one of the same builder on the same branch.
  repaired      the place was changed, or its file is gone, and nobody who read the newer commit says the same of it
  not repaired  a newer commit was read and the place is as it was, or the same is said of it again
  no place      a list line that does not begin with a file and line: a finding or only a note, so it is counted apart
  unknown       no newer commit was read, or a commit is not here; never a guess
Repaired means that the builder changed the place, not that the finding was right: `sample` and `grade` check that.
The record (~/.himmel/state/review-record.jsonl) holds private text and stays on this computer.
Page: docs/internals/read-and-judged.md
"""
import argparse
import collections
import difflib
import functools
import json
import math
import os
import random
import re
import socket
import sqlite3
import subprocess
import sys
import tempfile
from datetime import date, timedelta
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
RECORD = Path.home() / ".himmel/state/review-record.jsonl"
START = "2026-12-30"
NEAR = 3
TITLE = re.compile(r"\b(guard.?reader|reader|judge)\b", re.I)
PLACE = re.compile(r"(?<![\w/])\[?`?([\w.@+-]+(?:/[\w.@+-]+)*\.[\w-]+|[\w.@+-]+(?:/[\w.@+-]+)+):(\d+)")
NONE = re.compile(r"^\W*(?:[0-9a-f]{40} )?(?:\W*(?:guard.?reader|reader|judge)\W*)*none\b(?! of\b)", re.I)
HASH = re.compile(r"\b[0-9a-f]{7,40}\b")
CLOSING = re.compile(r"^\W*[0-9a-f]{40}\W+(?:guard.?reader|reader|judge)\W+(none|\d+)\b", re.I)
ITEM = re.compile(r"^\s*(?:[-*]|\d+[.)])\s")


def git(*args):
    done = subprocess.run(["git", "-C", str(ROOT), *args], capture_output=True, text=True, errors="replace", timeout=60, check=False)
    return done.stdout if done.returncode == 0 else None


class Commits:
    """Which of the hashes in a text is the commit that was read."""

    def __init__(self):
        self.known = {}
        self.parents = {}

    def load(self, words):
        ask = sorted(set(words) - self.known.keys())
        if not ask:
            return
        out = subprocess.run(["git", "-C", str(ROOT), "cat-file", "--batch-check=%(objectname) %(objecttype)"],
                             input="".join(w + "\n" for w in ask), capture_output=True, text=True, timeout=120, check=True).stdout.splitlines()
        if len(out) != len(ask):
            raise ValueError(f"git cat-file answered {len(out)} of {len(ask)} names")
        for number, line in enumerate(out):
            name, _, kind = line.partition(" ")
            self.known[ask[number]] = name if kind == "commit" else None

    def connect(self, names):
        """Learn the parents of all commits since START that these names reach."""
        out = subprocess.run(["git", "-C", str(ROOT), "rev-list", "--parents", f"--since={START}", "--stdin"],
                             input="".join(n + "\n" for n in sorted(names)), capture_output=True, text=True, timeout=120, check=True).stdout
        self.parents = {line.split()[0]: line.split()[1:] for line in out.splitlines()}

    def follows(self, old, new):
        seen, open_ = {new}, [new]
        while open_:
            for p in self.parents.get(open_.pop(), ()):
                if p == old:
                    return True
                if p not in seen:
                    seen.add(p)
                    open_.append(p)
        return False

    def read(self, *texts):
        for text in texts:
            full = [self.known.get(w) for w in HASH.findall(text)]
            full = [f for f in full if f]
            if full:
                return full[-1]
        return None


def findings(text):
    """None when the answer cannot be read, otherwise its findings. Lines that start `left over:` are none, and the
    closing line `<commit> reader: none` or `: 2 findings` says how many of the lines above it are findings."""
    found, empty, said = [], False, []
    for line in text.splitlines():
        bare = re.sub(r"^[\s*`>-]+", "", line)
        if re.match(r"(?:\d+[.)]\s*)?[*`]*left.?over", bare, re.I):
            continue
        closing = CLOSING.match(line)
        if closing:
            said.append(int(closing[1]) if closing[1].isdigit() else 0)
            continue
        if NONE.match(line):
            empty = True
            continue
        place = PLACE.search(line)
        if place and len(re.findall(r"[a-z]{2,}", line[:place.start()])) < 2:
            found.append({"file": place[1], "line": int(place[2]), "text": line.strip()})
        elif ITEM.match(line):
            found.append({"file": None, "line": None, "text": line.strip()})
    if said:
        found.sort(key=lambda f: not f["file"])
        return found[:sum(said)] if found or not sum(said) else None
    if empty and not any(f["file"] for f in found):
        return []
    return found or None


def threads(db, since):
    checkout = Path((git("rev-parse", "--path-format=absolute", "--git-common-dir") or "").strip()).parent
    rows = db.execute("SELECT thread_id, title, json_extract(payload_json, '$.modelSelection.model'),"
                      " json_extract(payload_json, '$.lineage.parentThreadId') FROM orchestration_v2_projection_threads"
                      " WHERE created_at >= ? AND updated_at >= ? AND json_extract(payload_json, '$.lineage.relationshipToParent') = 'subagent'"
                      " AND project_id IN (SELECT project_id FROM projection_projects WHERE workspace_root = ?)", (START, since, str(checkout)))
    for thread, title, model, parent in rows.fetchall():
        role = TITLE.search(title or "")
        if role:
            word = role[1].lower()
            yield thread, "guard reader" if word.startswith("guard") else word, model, parent


def looks(db, since):
    for thread, role, model, parent in threads(db, since):
        asked, answer, runs = "", {}, []
        for run, who, at, text in db.execute(
                "SELECT run_id, role, created_at, json_extract(payload_json, '$.text') FROM orchestration_v2_projection_messages"
                " WHERE thread_id = ? AND streaming = 0 ORDER BY created_at", (thread,)):
            if who == "user":
                asked = text or ""
            elif who == "assistant":
                if run not in answer:
                    runs.append(run)
                    answer[run] = {"asked": asked}
                answer[run].update(ts=at, text=text or "")
        for number, run in enumerate(runs, 1):
            yield {"v": 1, "host": socket.gethostname(), "source": "t3-code", "kind": "review-look", "thread": thread, "run": run, "builder": parent, "role": role, "model": model, "look": number, **answer[run]}


def read_next(r, rows, commits):
    """The next commit that was read after this look, rows of one builder in order of time."""
    later = [o for o in rows if o["ts"] > r["ts"] and o["commit"] and o["commit"] != r["commit"]]
    for o in later:
        if o["thread"] == r["thread"]:
            return o["commit"]
    return next((o["commit"] for o in later if commits.follows(r["commit"], o["commit"])), None)


class Files:
    """Files as they were in a commit, all through one git process."""

    def __init__(self):
        self.ask = subprocess.Popen(["git", "-C", str(ROOT), "cat-file", "--batch"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        self.names = functools.lru_cache(maxsize=64)(self.names)

    def names(self, commit):
        return (git("ls-tree", "-r", "--name-only", commit) or "").splitlines()

    def lines(self, commit, path):
        self.ask.stdin.write(f"{commit}:{path}\n".encode())
        self.ask.stdin.flush()
        head = self.ask.stdout.readline().split()
        if len(head) != 3 or not head[2].isdigit():
            return None
        text = self.ask.stdout.read(int(head[2]) + 1)[:-1]
        return text.splitlines() if head[1] == b"blob" else None

    def close(self):
        self.ask.stdin.close()
        self.ask.wait()


def changed(old, new):
    """The changed places as first and last line of the old file."""
    top = 0
    while top < min(len(old), len(new)) and old[top] == new[top]:
        top += 1
    end = 0
    while end < min(len(old), len(new)) - top and old[-1 - end] == new[-1 - end]:
        end += 1
    parts = difflib.SequenceMatcher(None, old[top:len(old) - end], new[top:len(new) - end], autojunk=False)
    for kind, first, last, _, _ in parts.get_opcodes():
        if kind != "equal":
            yield top + min(first + 1, last), top + last


def same(a, b):
    """The same finding at the same place: a repair often brings a new one there, so half of the words must come back, those
    of the file's name not counted."""
    if a["file"] != b["file"] or abs(a["line"] - b["line"]) > NEAR:
        return False
    one, two = (set(re.findall(r"[a-z_]{4,}", re.sub(r"\S*(?:/|:\d)\S*", "", f["text"].lower()))) for f in (a, b))
    return 2 * len(one & two) >= min(len(one), len(two))


def came_of(finding, old, new, files, again):
    """`again`: the findings of everybody who read the new commit."""
    path = finding["file"]
    if not path:
        return "no place"
    if not old or not new or ".." in path.split("/"):
        return "unknown"
    if any(same(a, finding) for a in again if a["file"]):
        return "not repaired"
    if "/" not in path:
        fits = [n for n in files.names(old) if n == path or n.endswith("/" + path)]
        if len(fits) != 1:
            return "unknown"
        path = fits[0]
    before = files.lines(old, path)
    if before is None:
        return "unknown"
    near = any(first - NEAR <= finding["line"] <= last + NEAR for first, last in changed(before, files.lines(new, path) or []))
    return "repaired" if near else "not repaired"


def update(since):
    store = Path(os.environ.get("T3CODE_HOME") or Path.home() / ".t3") / "userdata/statev2.sqlite"
    if not store.is_file():
        print("no T3 Code record on this computer, nothing to read")
        return
    kept = {(r["thread"], r["run"]): r for r in load()}
    if not since:
        last = max((r["ts"] for r in kept.values()), default=START)[:10]
        since = str(date.fromisoformat(last) - timedelta(days=2))
    db = sqlite3.connect(f"file:{store}?mode=ro", uri=True, timeout=20)
    rows = list(looks(db, since))
    db.close()
    commits = Commits()
    commits.load(w for r in rows for t in (r["text"], r["asked"]) for w in HASH.findall(t))
    fresh = 0
    for r in rows:
        r["commit"] = commits.read(r["text"], r.pop("asked"))
        was = kept.get((r["thread"], r["run"]))
        if was and (was["ts"], was["commit"]) == (r["ts"], r["commit"]):
            continue
        found = findings(r.pop("text"))
        r["answer"] = "unreadable" if found is None else "findings" if found else "none"
        r["findings"] = found or []
        kept[r["thread"], r["run"]] = r
        fresh += 1
    builders = {r["builder"]: [] for r in rows}
    for r in sorted(kept.values(), key=lambda r: r["ts"]):
        if r["builder"] in builders:
            builders[r["builder"]].append(r)
    commits.connect({r["commit"] for mine in builders.values() for r in mine if r["commit"]})
    files = Files()
    for mine in builders.values():
        for r in mine:
            if all(f.get("came_of", "unknown") != "unknown" for f in r["findings"]):
                continue
            after = read_next(r, mine, commits) if r["commit"] else None
            if "next" in r and r["next"] == after:
                continue
            r["next"] = after
            again = [f for o in mine if after and o["commit"] == after for f in o["findings"]]
            for f in r["findings"]:
                f["came_of"] = came_of(f, r["commit"], after, files, again)
    files.close()
    save(kept.values())
    print(f"{len(rows)} looks read, {fresh} of them new or changed, {len(kept)} on record")


def load():
    return [json.loads(x) for x in RECORD.read_text(encoding="utf-8").splitlines()] if RECORD.is_file() else []


def save(rows):
    RECORD.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", dir=RECORD.parent, delete=False) as f:
        f.writelines(json.dumps(r, sort_keys=True) + "\n" for r in sorted(rows, key=lambda r: (r["ts"], r["run"])))
    os.replace(f.name, RECORD)


def share(k, n):
    if not n:
        return "no number yet"
    z, p = 1.96, k / n
    mid, half, d = p + z * z / (2 * n), z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n)), 1 + z * z / n
    return f"{100 * p:.0f} % ({k} of {n}; {100 * (mid - half) / d:.0f} to {100 * (mid + half) / d:.0f})"


def show(since):
    groups = collections.defaultdict(collections.Counter)
    for r in load():
        if r["ts"] >= since:
            c = groups[r["role"], r["model"] or "unknown"]
            c["looks"] += 1
            c[r["answer"]] += 1
            for f in r["findings"]:
                c["all"] += f["came_of"] != "no place"
                c[f["came_of"]] += 1
                if "right" in f:
                    c["graded"] += 1
                    c["right"] += f["right"]
                    c["agree"] += f["right"] == (f["came_of"] == "repaired")
    print("| Role | Model | Looks | Answered none | Unreadable | Findings with a place | Repaired, of those that can be followed | Not repaired | Unknown | List lines without a place, often only notes | Right, of the graded sample | Repaired if right and not if wrong, of the sample |")
    print("|" + "---|" * 12)
    for (role, model), c in sorted(groups.items(), key=lambda g: (g[0][0], -g[1]["looks"])):
        print(f"| {role} | {model} | {c['looks']} | {c['none']} | {c['unreadable']} | {c['all']} |"
              f" {share(c['repaired'], c['repaired'] + c['not repaired'])} | {c['not repaired']} | {c['unknown']} | {c['no place']} |"
              f" {share(c['right'], c['graded'])} | {share(c['agree'], c['graded'])} |")


def sample(number, model):
    rows = [{"id": [r["thread"], r["run"], n], "commit": r["commit"], **f} for r in load() if r["model"] == model
            for n, f in enumerate(r["findings"]) if f["came_of"].endswith("repaired") and "right" not in f]
    random.Random(0).shuffle(rows)
    print(json.dumps(rows[:number], indent=1))


def grade(path):
    rows = load()
    looks_ = {(r["thread"], r["run"]): r for r in rows}
    graded = json.loads(Path(path).read_text(encoding="utf-8"))
    for g in graded:
        thread, run, n = g["id"]
        f = looks_[thread, run]["findings"][n]
        if f["text"] != g["text"] or not isinstance(g["right"], bool):
            sys.exit(f"nothing taken in: {g['id']} is another finding now, or its \"right\" is not true or false")
        f["right"] = g["right"]
    save(rows)
    print(f"{len(graded)} grades taken in")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("what", choices=("update", "show", "sample", "grade"))
    ap.add_argument("of", nargs="?", help="a number for sample, a file for grade")
    ap.add_argument("--since")
    ap.add_argument("--model")
    a = ap.parse_args()
    os.umask(0o077)
    if a.what in ("sample", "grade") and not a.of or a.what == "sample" and not a.model:
        ap.error(f"{a.what} needs more, see --help")
    if a.what == "sample":
        sample(int(a.of), a.model)
    elif a.what == "grade":
        grade(a.of)
    else:
        {"update": update, "show": show}[a.what](a.since or "")


if __name__ == "__main__":
    sys.exit(main())
