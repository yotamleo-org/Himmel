#!/usr/bin/env python3
"""own-review.py: a review by the user's own reviewer file. Page: docs/guide/lead-and-worker.md

Usage: own-review.py check <file> [<model>]                            the model that file would run on
       own-review.py start <branch> <full commit> <request file> <model that wrote it>   prepares a review, prints number, model, other|same family, task file
       own-review.py answer <number> <thread>                          reads the answer from T3 Code's record and notes a "none"
       own-review.py drop <number>                                     gives up a review that got no answer, and removes its folder
       own-review.py models                                            order (read from stdin), measured models, those T3 Code offers, one JSON line

Only the text and the model of the file are used. It is never changed or copied.
Exit: 0 the reviewer answered none, and it is noted; 1 findings; 2 no review, the reason is printed; 3 unreadable, ask once more;
      4 the reviewer is still working, or a review of this branch is open.
"""
import json
import os
import re
import secrets
import shutil
import sqlite3
import subprocess
import sys
from datetime import datetime, timedelta
from pathlib import Path

for name in ("GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY",
             "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_PREFIX", "GIT_IMPLICIT_WORK_TREE", "GIT_GRAFT_FILE",
             "GIT_REPLACE_REF_BASE", "GIT_SHALLOW_FILE", "GIT_CONFIG", "GIT_CONFIG_PARAMETERS", "GIT_CONFIG_COUNT"):
    os.environ.pop(name, None)

HERE = Path(__file__).resolve().parent
T3 = Path(os.environ.get("T3CODE_HOME") or Path.home() / ".t3")
MODEL = re.compile(r"[A-Za-z0-9][A-Za-z0-9._/:-]*-[A-Za-z0-9._/:-]*")
FINDING = re.compile(r"(?:[-*]\s+|\d+[.)]\s+)?`?[^\s:`][^:`]*:\d+(?:-\d+)?`?:\s*\S.*")


def stop(why, code=2):
    print(f"own-review: {why}", file=sys.stderr)
    sys.exit(code)


def git(*args, ok=(0,), cwd=None):
    done = subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=True, errors="replace", check=False)
    if done.returncode not in ok:
        stop(f"git {args[0]} failed: {done.stderr.strip()[-200:]}")
    return done.stdout.strip()


def common():
    return Path(git("rev-parse", "--path-format=absolute", "--git-common-dir"))


def config(key):
    return git("config", "--local", "--get", key, ok=(0, 1))


def find(name):
    return (common().parent / Path(name).expanduser()).resolve()


def read_file(path, chosen):
    """The text and the exact model of a reviewer file."""
    try:
        text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as e:
        stop(f"the reviewer file {path} cannot be read ({type(e).__name__}), so there is no review")
    if path.suffix == ".toml":
        try:
            import tomllib
        except ImportError:
            stop("a Codex agent file needs Python 3.11 or newer")
        try:
            data = tomllib.loads(text)
        except tomllib.TOMLDecodeError as e:
            stop(f"{path} is no readable agent file: {e}")
        named, text = data.get("model"), data.get("developer_instructions")
    elif path.suffix == ".md":
        head = re.match(r"---\n(.*?)\n---\n", text, re.S)
        line = re.search(r"^model:\s*[\"']?([^\s\"'#]+)", head[1], re.M) if head else None
        named, text = line and line[1], text[head.end():] if head else text
    else:
        stop("a reviewer is an agent file of Claude Code (.md), one of Codex (.toml) or a skill (SKILL.md)")
    if not isinstance(text, str) or not text.strip():
        stop(f"{path} holds no instructions for a reviewer")
    model = chosen or named
    if not isinstance(model, str) or not MODEL.fullmatch(model):
        stop(f"{path} names {'only ' + str(model) if model else 'no model'}: choose an exact model for it")
    return text.strip(), model


def main_branch():
    for ref in ("refs/remotes/origin/HEAD", "refs/heads/main", "refs/heads/master", "refs/remotes/origin/main", "refs/remotes/origin/master"):
        if git("rev-parse", "--verify", "-q", ref, ok=(0, 1)):
            return ref
    stop("no main branch was found to compare with")


def family_of(model):
    """The family as the merge check sees it, empty when it knows none."""
    return subprocess.run(["node", str(HERE.parent / "lib/model-family.cjs"), "family", model], capture_output=True, text=True, check=False).stdout.strip()


def clear(room):
    git("worktree", "remove", "--force", str(room / "tree"), ok=(0, 128))
    shutil.rmtree(room)


def room_of(number):
    room = common() / "himmel-review" / number
    if not re.fullmatch(r"[0-9a-f]{8}", number) or not (room / "state.json").is_file():
        stop(f"there is no open review {number}")
    return room


def drop(number):
    clear(room_of(number))


def start(branch, commit, request, writer):
    name = config("himmel.reviewerFile")
    if not name:
        stop("no reviewer of your own is set")
    if git("rev-parse", "--verify", "-q", f"refs/heads/{branch}", ok=(0, 1)) != commit:
        stop(f"{commit} is not the last full commit of the branch {branch}")
    if not MODEL.fullmatch(writer):
        stop(f"{writer} is no exact model name of the one who wrote the change")
    path = find(name)
    text, model = read_file(path, config("himmel.reviewerModel"))
    known = family_of(model)
    family = "same" if (known or model.split("-")[0]) == (family_of(writer) or writer.split("-")[0]) else "other"
    rule = subprocess.run(["bash", str(HERE / "code-review.sh"), "setting"], capture_output=True, text=True, check=False)
    if rule.returncode:
        stop(rule.stderr.strip())
    if (family == "same" or not known) and rule.stdout.strip() == "cross-family-only":
        stop(f"{model} is {'of the same family as ' + writer if known else 'of no family Himmel knows'}, and himmel.codeReview is cross-family-only, so its review would not count")
    base = git("merge-base", main_branch(), commit)
    changed = [(common().parent / p).resolve() for p in git("diff", "--name-only", "--no-renames", "-z", base, commit).split("\0") if p]
    if path in changed:
        stop("this change edits the reviewer's own file, so that reviewer cannot review it. Take the next model of Himmel's list")
    asked = Path(request).read_text(encoding="utf-8").strip()
    for old in (common() / "himmel-review").glob("*/state.json"):
        other = json.loads(old.read_text())["branch"]
        if other == branch:
            stop(f"review {old.parent.name} of this branch has no answer yet. Read its answer, or give it up: own-review.py drop {old.parent.name}", 4)
        if not git("rev-parse", "--verify", "-q", f"refs/heads/{other}", ok=(0, 1)):
            clear(old.parent)
    number = secrets.token_hex(4)
    room = common() / "himmel-review" / number
    room.mkdir(parents=True)
    git("worktree", "add", "-q", "--detach", str(room / "tree"), commit)
    (room / "state.json").write_text(json.dumps({"branch": branch, "commit": commit, "model": model, "writer": writer, "role": config("himmel.reviewerFor") or "reader"}))
    (room / "task.md").write_text(f"""{text}

---
The change to review: commit {commit} of the branch {branch}, in the folder {room / 'tree'}. It is shown by `git diff {base} {commit}`.

The request it was made for:

{asked}

You only read: change no file, commit nothing, send nothing, start no other agent.
Answer with one line for each finding, the worst first: `<file>:<line>: <what goes wrong, and when>`. If you find nothing, answer `none`.
Write nothing else, except this last line: {commit}
""", encoding="utf-8")
    print(f"{number} {model} {family} family {room / 'task.md'}")


def answer_of(thread, task):
    store = T3 / "userdata/statev2.sqlite"
    if not store.is_file():
        stop("T3 Code's record is not on this computer, so the answer cannot be read")
    db = sqlite3.connect(f"{store.as_uri()}?mode=ro", uri=True, timeout=20)
    run = db.execute("SELECT r.run_id, r.completed_at, json_extract(r.payload_json, '$.modelSelection.model') FROM orchestration_v2_projection_runs r"
                     " JOIN orchestration_v2_projection_messages m ON m.thread_id = r.thread_id AND m.run_id = r.run_id"
                     " WHERE r.thread_id = ? AND m.role = 'user' AND instr(json_extract(m.payload_json, '$.text'), ?)"
                     " ORDER BY r.ordinal DESC LIMIT 1", (thread, task)).fetchone()
    said = run and db.execute("SELECT json_extract(payload_json, '$.text') FROM orchestration_v2_projection_messages WHERE thread_id = ? AND run_id = ?"
                              " AND role = 'assistant' AND streaming = 0 ORDER BY created_at DESC LIMIT 1", (thread, run[0])).fetchone()
    db.close()
    if not run:
        stop(f"T3 Code has no thread {thread} that was given this review")
    if not run[1]:
        stop("the reviewer is still working, ask again when it has answered", 4)
    return run[2], run[0], (said and said[0]) or ""


def findings(text, commit):
    """The findings, an empty list for none, or None when the answer does not keep to the form."""
    lines = [x.strip() for x in text.splitlines() if x.strip()]
    if len(lines) < 2 or lines[-1].strip("`") != commit:
        return None
    if [x.strip("`.").lower() for x in lines[:-1]] == ["none"]:
        return []
    return lines[:-1] if all(FINDING.fullmatch(x) for x in lines[:-1]) else None


def answer(number, thread):
    room = room_of(number)
    state = json.loads((room / "state.json").read_text())
    tree, commit = room / "tree", state["commit"]
    model, run, text = answer_of(thread, f"himmel-review/{number}/task.md")
    if model != state["model"]:
        stop(f"that thread runs on {model}, not on {state['model']}")
    if run == state.get("run"):
        stop("there is no new answer yet to the sentence that asks for it once more", 4)
    touched = not tree.is_dir() or git("rev-parse", "HEAD", cwd=tree) != commit or git("status", "--porcelain", "--ignored", cwd=tree)
    found = None if touched else findings(text, commit)
    if not touched and found is None and "run" not in state:
        (room / "state.json").write_text(json.dumps(dict(state, run=run)))
        stop(f"the answer cannot be read. Send the same agent this sentence: Your answer could not be read. Read {room / 'task.md'} once more and answer exactly in the form at its end.", 3)
    clear(room)
    if touched:
        stop("the reviewer changed the commit or the files of its folder, so this is no review")
    if found is None:
        stop("the answer could not be read twice, so this is no review")
    if found:
        print("\n".join(found))
        sys.exit(1)
    subprocess.run(["bash", str(HERE / "record-review.sh"), state["role"], state["branch"], commit, model, state["writer"]], check=True)


def models():
    with open(HERE / "measured-models.tsv", encoding="utf-8") as f:
        measured = [x.split("\t")[0] for x in f if x.strip() and not x.startswith("#")]
    entries = []
    for path in (T3 / "caches").glob("*.json"):
        try:
            d = json.loads(path.read_text(encoding="utf-8"))
            if d["enabled"] and d["installed"] and d["status"] == "ready" and d["models"]:
                entries.append((datetime.fromisoformat(d["checkedAt"].replace("Z", "+00:00")), d["driver"] != d["instanceId"], d))
        except (OSError, ValueError, KeyError, TypeError, AttributeError):
            continue
    newest = max((e[0] for e in entries), default=None)
    offered, seen = [], set()
    for _, _, d in sorted((e for e in entries if e[0] >= newest - timedelta(days=7)), key=lambda e: (e[2]["driver"], e[1], e[2]["instanceId"])):
        fresh = [m for m in d["models"] if (d["driver"], m.get("slug")) not in seen]
        seen.update((d["driver"], m.get("slug")) for m in fresh)
        if fresh:
            offered.append({"entry": d["instanceId"], "name": d.get("displayName"), "driver": d["driver"],
                            "models": [{k: m.get(k) for k in ("slug", "name", "isDefault", "isCustom")} for m in fresh]})
    here = {m["slug"] for d in offered for m in d["models"]}
    order = {}
    for line in sys.stdin:
        family, *rest = line.split() or [""]
        if len(rest) > 1:
            own = rest[0] == "own"
            model = rest[own]
            order.setdefault(family, []).append({"model": model, "own": own, "family": rest[own + 1], "here": model in here if offered else None})
    print(json.dumps({"order": order, "measured": measured, "offered": offered}))


def check(name, model=""):
    print(read_file(find(name), model)[1])


if __name__ == "__main__":
    use = {"check": (check, (1, 2)), "start": (start, (4,)), "answer": (answer, (2,)), "drop": (drop, (1,)), "models": (models, (0,))}
    run, count = use.get(sys.argv[1] if len(sys.argv) > 1 else "", (None, ()))
    if not run or len(sys.argv) - 2 not in count:
        stop(__doc__)
    run(*sys.argv[2:])
