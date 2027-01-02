#!/usr/bin/env python3
"""read-result.py: writes down what the reviewers said about a version, from their own words in T3 Code's record. It writes nothing to GitHub.

Usage: read-result.py <pr> reader|judge|guard <thread>   the last answer of that thread
       read-result.py <pr> reader|judge|guard accepted   a point that the registered chief accepted in the chief's own thread
       read-result.py <pr> join <old version>            carry the answers over a pure join with main
Page: docs/internals/read-and-judged.md
"""
import json
import os
import re
import sqlite3
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
TRUST = "scripts/ci/ci-trust-paths.txt"
RECORD = Path.home() / ".himmel/state/reviews"
SAYS = {"reader": "reader", "judge": "judge", "guard": "guard reader"}


def refuse(why):
    sys.exit(f"read-result: {why}, nothing was written down")


def call(*args, ok=(0,), text=None):
    done = subprocess.run(args, cwd=ROOT, input=text, capture_output=True, text=True, errors="replace", timeout=120, check=False)
    if done.returncode not in ok:
        refuse(f"{' '.join(args[:3])} failed: {done.stderr.strip()[-200:]}")
    return done.stdout.strip()


def api(path, *more):
    return call("gh", "api", f"repos/{{owner}}/{{repo}}/{path}", *more)


def git(*args, **kw):
    return call("git", *args, **kw)


def record(thread):
    """The model of a thread and all its finished answers, the oldest first."""
    home = Path(os.environ.get("T3CODE_HOME") or Path.home() / ".t3")
    db = sqlite3.connect(f"file:{home}/userdata/statev2.sqlite?mode=ro", uri=True, timeout=20)
    row = db.execute("SELECT json_extract(payload_json, '$.modelSelection.model') FROM orchestration_v2_projection_threads WHERE thread_id = ?", (thread,)).fetchone()
    if not row:
        refuse(f"T3 Code has no thread {thread}")
    said = db.execute("SELECT json_extract(payload_json, '$.text') FROM orchestration_v2_projection_messages"
                      " WHERE thread_id = ? AND role = 'assistant' AND streaming = 0 ORDER BY created_at", (thread,)).fetchall()
    return row[0], [s[0] or "" for s in said]


def plain(model):
    return re.sub(r"[^a-z0-9]", "", model.lower())


def size(version):
    done = subprocess.run(["gh", "api", f"repos/{{owner}}/{{repo}}/compare/main...{version}", "--jq", "[.files[].changes]|add // 0"],
                          cwd=ROOT, capture_output=True, text=True, timeout=120, check=False)
    return done.stdout.strip() if done.returncode == 0 else "?"


def mark(version, name, who, text):
    RECORD.mkdir(parents=True, exist_ok=True)
    with open(RECORD / version, "a", encoding="utf-8") as f:
        f.write(f"{name}\t{who}\t{text}\n")
    print(f"{version[:12]} {name}, {who}: {text}")


def marks(version):
    """The newest line of each reviewer in the record of a version."""
    path = RECORD / version
    rows = [r.split("\t", 2) for r in path.read_text(encoding="utf-8").splitlines()] if path.is_file() else []
    return {name: (who, text) for name, who, text in rows}


def changed(version):
    """The changed paths of exactly this commit against main, old names too. GitHub names 300 files at most."""
    return api(f"compare/main...{version}", "--jq", ".files[]|.filename,(.previous_filename//empty)").splitlines()


def protected(version):
    """The first changed path that main's own list protects."""
    rules = [r for r in api(f"contents/{TRUST}?ref=main", "-H", "Accept: application/vnd.github.raw").splitlines() if r.strip() and not r.startswith("#")]
    files = changed(version)
    if not rules or not files:
        refuse("the protected paths or the changed files could not be read")
    if len(files) >= 300:
        return "a change of 300 files or more"
    return call("grep", "-m", "1", "-E", "\n".join(rules), ok=(0, 1), text="\n".join(files) + "\n")


def conclude(version):
    have = marks(version)
    need = ["reader", "judge"]
    path = protected(version)
    if path:
        need.append("guard")
    missing = [SAYS[n] for n in need if SAYS[n] not in have]
    if missing:
        print(f"not yet read and judged: {' and '.join(missing)} missing" + (f" ({path} is protected)" if "guard reader" in missing else ""))
    else:
        print("read and judged: " + ", ".join(SAYS[n] for n in need))


def verdicts(text):
    """The lines at the very end of an answer that say what it came to. One that is quoted further up does not count."""
    lines = text.strip().splitlines()
    first = len(lines)
    while first and re.fullmatch(r"[0-9a-f]{40} (reader|judge|guard reader): (none|[0-9]+ findings?)", lines[first - 1]):
        first -= 1
    return "\n".join(lines[first:])


def answer(pr, version, role, thread):
    says = SAYS[role]
    model, said = record(thread)
    if not re.fullmatch(r"\S+", model or "") or not said:
        refuse("the thread has no model name of one word, or no answer")
    line = re.compile(rf"^([0-9a-f]{{40}}) {says}: (none|[0-9]+ findings?)$", re.MULTILINE)
    last = line.findall(verdicts(said[-1]))
    if not last:
        refuse(f"the last answer does not end with the line '<full version> {says}: none'")
    if last[-1] != (version, "none"):
        refuse(f"the last answer says '{last[-1][0]} {says}: {last[-1][1]}', GitHub's version is {version}")
    wrote = api(f"pulls/{pr}/commits", "--paginate", "--jq", ".[].commit.message")
    builders = {plain(m) for m in re.findall(r"^Co-Authored-By:\s*([^<\n]+)", wrote, re.MULTILINE | re.IGNORECASE)}
    if any(plain(model) in b for b in builders):
        refuse(f"{model} wrote a part of this change")
    rounds = list(dict.fromkeys(v for text in said for v, _ in line.findall(text)))
    mark(version, says, model, f"none; lines {size(rounds[0])} at first reading, {size(version)} now; round {len(rounds)}")


def accepted(version, role):
    says = SAYS[role]
    target = json.loads((Path.home() / ".himmel/state/cp/chief-target.json").read_text(encoding="utf-8"))
    repo = call("gh", "repo", "view", "--json", "nameWithOwner", "--jq", ".nameWithOwner").lower()
    chiefs = [c["threadId"] for c in target["chiefs"].values()
              if c.get("state") == "active" and c.get("mode") == "t3" and c.get("primary") is True and c.get("nwo", "").lower() == repo]
    if len(chiefs) != 1:
        refuse("there is not exactly one registered chief")
    points = re.findall(rf"^{version} {says} accepted: ([\w./-]+:[0-9]+)$", "\n".join(record(chiefs[0])[1]), re.MULTILINE)
    if not points:
        refuse(f"the chief's thread has no line '{version} {says} accepted: <file>:<line>'")
    if points[-1].rsplit(":", 1)[0] not in changed(version):
        refuse("the accepted place is in no file of this change")
    mark(version, says, "the chief", f"accepted at {points[-1]}")


def join(pr, version, old):
    git("fetch", "-q", "origin", "+refs/heads/main:refs/remotes/origin/main", f"refs/pull/{pr}/head")
    if old == version or old not in git("rev-list", "--first-parent", version).splitlines():
        refuse(f"{old} is no earlier version of this change")
    for step in git("rev-list", "--first-parent", f"{old}..{version}").splitlines():
        parents = git("show", "-s", "--format=%P", step).split()
        if len(parents) != 2 or git("rev-list", "-n", "1", parents[1], "^origin/main"):
            refuse(f"{step} is no join with main")
        if git("merge-tree", "--write-tree", "--no-messages", *parents, ok=(0, 1)).splitlines()[0] != git("rev-parse", f"{step}^{{tree}}"):
            refuse(f"the join {step} was changed by hand")
    sums = {git("patch-id", "--stable", text=git("diff", f"origin/main...{v}") + "\n").split(" ")[0] for v in (old, version)}
    if len(sums) != 1:
        refuse("the change is not the same after the join")
    have = marks(old)
    if not have:
        refuse(f"{old} has no answer in the record")
    for name, (who, text) in have.items():
        mark(version, name, who, text if text.startswith("joined ") else f"joined from {old[:12]}; {text}")


def main(args):
    if len(args) != 3 or not re.fullmatch(r"[1-9][0-9]*", args[0]) or args[1] not in (*SAYS, "join"):
        sys.exit(__doc__)
    os.umask(0o077)
    pr, what, which = args
    now = json.loads(call("gh", "pr", "view", pr, "--json", "state,headRefOid,baseRefName"))
    if now["state"] != "OPEN":
        refuse(f"#{pr} is {now['state'].lower()}")
    if now["baseRefName"] != "main":
        refuse(f"#{pr} does not go to main")
    version = now["headRefOid"]
    if what == "join":
        if not re.fullmatch(r"[0-9a-f]{40}", which):
            refuse("join needs the full old version")
        join(pr, version, which)
    elif which == "accepted":
        accepted(version, what)
    else:
        answer(pr, version, what, which)
    conclude(version)


if __name__ == "__main__":
    main(sys.argv[1:])
