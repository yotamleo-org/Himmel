#!/usr/bin/env python3
# billed-opt-in: HIMMEL_BILLED_OK
"""reader_run.py: one model reads the review test set as today's reader does.

  reader_run.py --repo REPO --rev REV --work DIR --out DIR --model M [--only case-01,...] [--jobs N]

Each case becomes its own small git repository under a neutral name: the code before the change, then the change.
The model gets the reader text Himmel installs, the request, the branch and the commit, and may only read.
A case that already has an answer is skipped, so a stopped run goes on where it was.
Nothing is read when a planted fault is not in what the reader would get.
"""
import argparse
import concurrent.futures
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time

P = "scripts/eval/review-panel"
TICKET = [(re.compile(rb"(?<![A-Z0-9])(?:HIMMEL|LUNA|SALUS)-(\d+)"), rb"ACME-\1"),
          (re.compile(rb"(?<![A-Za-z0-9])himmel-(\d+)"), rb"acme-\1"),
          (re.compile(rb"(?<![A-Za-z0-9])Himmel-(\d+)"), rb"Acme-\1")]


def start(asked):
    """Nothing runs without the opt-in, and git works on the folder it is given, not on one the caller's git has set."""
    if asked != "1":
        sys.exit("this starts a model for each of up to 96 changes; set HIMMEL_BILLED_OK=1 to go on")
    for name in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_OBJECT_DIRECTORY", "GIT_PREFIX"):
        os.environ.pop(name, None)


def git(cwd, *a, data=None):
    r = subprocess.run(["git", "-C", cwd, "-c", "core.hooksPath=/dev/null", "-c", "user.name=reader-eval", "-c", "user.email=reader-eval@example.invalid",
                        "-c", "commit.gpgsign=false", *a], input=data, capture_output=True)
    if r.returncode:
        raise RuntimeError("git %s: %s" % (a[0], r.stderr.decode(errors="replace")[:400]))
    return r.stdout


def blob(a, path):
    r = subprocess.run(["git", "-C", a.repo, "show", "%s:%s" % (a.rev, path)], capture_output=True)
    return r.stdout if r.returncode == 0 else None


def patches(a, cid, case):
    """What lies under the change, or None, and the change itself. The fault of a delta case sits in its second patch."""
    first = blob(a, "%s/fixtures/%s.patch" % (P, cid))
    if case.get("delta"):
        return first, blob(a, "%s/fixtures/%s.delta.patch" % (P, cid))
    return None, first


def twin_of(cases, cid):
    return next(k for k, v in cases.items() if v["pair"] == cases[cid]["pair"] and not v["defects"])


def not_shown(a, cases):
    """The cases whose planted fault the reader would not see: the change is the same as its twin's without the fault,
    or leaves out the file the fault is in."""
    bad = []
    for cid, case in cases.items():
        if not case["defects"]:
            continue
        twin, change = twin_of(cases, cid), patches(a, cid, case)[1]
        if change == patches(a, twin, cases[twin])[1] or any(
                b"+++ b/%s\n" % d["file"].encode() not in change for d in case["defects"]):
            bad.append(cid)
    return bad


def inside(dest, path):
    """The place of a file of the change in dest; a path or a link that leads out of dest is refused."""
    p = os.path.realpath(os.path.join(dest, path))
    if not p.startswith(os.path.realpath(dest) + os.sep):
        raise RuntimeError("%s lies outside the folder of the change" % path)
    return p


def reading(dest):
    """What the model may do: read files in its folder, and these exact git commands. An open `git diff` could also read
    and write files elsewhere."""
    may = ["git diff main...change", "git diff --stat main...change", "git log --oneline"]
    for f in git(dest, "diff", "--name-only", "main...change").decode().splitlines():
        may += ["git diff main...change -- " + f, "git show main:" + f]
    return may, ["--safe-mode", "--restricted", "--strict-mcp-config", "--tools", "Read,Grep,Glob,Bash",
                 "--permission-mode", "dontAsk", "--allowedTools", "Read", "Grep", "Glob",
                 *("Bash(%s)" % c for c in may), "--no-session-persistence"]


def before_of(patch, dest):
    """A made-up case has no base commit: a file it changes is written from the old side of its diff, lines that the
    diff leaves out as empty lines."""
    for part in re.split(r"(?m)^(?=diff --git )", patch):
        m = re.search(r"(?m)^--- a/(\S+)$", part)
        if not m:
            continue
        lines = []
        for h in re.finditer(r"(?m)^@@ -(\d+)(?:,(\d+))? .*\n((?:[ +\-\\].*\n?|\n)*)", part):
            lines += [""] * (int(h[1]) - 1 - len(lines))
            lines += [x[1:] for x in h[3].splitlines() if x[:1] in ("", " ", "-")][:int(h[2] or 1)]
        p = inside(dest, m[1])
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "w") as fh:
            fh.write("\n".join(lines) + "\n")


def build(a, cid, case, dest):
    under, patch = patches(a, cid, case)
    os.makedirs(dest)
    git(dest, "init", "-q", "-b", "main")
    if case.get("base"):
        tar = subprocess.Popen(["git", "-C", a.repo, "archive", case["base"], "--", ".", ":(exclude)" + P],
                               stdout=subprocess.PIPE)
        subprocess.run(["tar", "-x", "-C", dest], stdin=tar.stdout, check=True)
        if tar.wait():
            raise RuntimeError("archive of %s failed" % case["base"])
        for f in re.findall(rb"^diff --git a/([^ ]+) b/", patch, re.M):
            p = inside(dest, f.decode())
            if os.path.isfile(p):
                data = open(p, "rb").read()
                for rx, new in TICKET:
                    data = rx.sub(new, data)
                with open(p, "wb") as fh:
                    fh.write(data)
    else:
        before_of((under or patch).decode(), dest)
    if under:
        git(dest, "apply", "-", data=under)
    git(dest, "add", "-A")
    git(dest, "commit", "-q", "--allow-empty", "-m", "base")
    git(dest, "checkout", "-q", "-b", "change")
    git(dest, "apply", "--index", "-", data=patch)
    git(dest, "commit", "-q", "-m", "the change")
    return git(dest, "rev-parse", "HEAD").decode().strip()


def one(a, cid, case, skill):
    out = os.path.join(a.out, cid + ".jsonl")
    if os.path.exists(out):
        return cid, "kept"
    top = tempfile.mkdtemp(dir=a.work)
    dest = os.path.join(top, "repo")
    try:
        head = build(a, cid, case, dest)
        intent = blob(a, "%s/fixtures/%s.intent.md" % (P, cid))
        request = intent.decode() if intent else "No request was written down for this change."
        may, flags = reading(dest)
        prompt = ("%s\n\n---\nThe change to read: branch `change`, commit %s. Main branch: `main`. Work only in this "
                  "folder. Of git, only these exact commands work here:\n%s\n\nThe request it was made for:\n\n%s\n" % (
                      skill, head, "\n".join(may), request))
        t0 = time.time()
        r = subprocess.run(["claude", "-p", "--model", a.model, *flags, "--output-format", "stream-json", "--verbose"],
                           input=prompt.encode(), cwd=dest, capture_output=True, timeout=1500)
        secs = round(time.time() - t0, 1)
        rows = [json.loads(x) for x in r.stdout.splitlines() if x.startswith(b"{")]
        res = next((x for x in reversed(rows) if x.get("type") == "result"), None)
        clean = git(dest, "status", "--porcelain") == b"" and git(dest, "rev-parse", "HEAD").decode().strip() == head
        if r.returncode or not res or res.get("is_error"):
            return cid, "FAILED rc %s %s" % (r.returncode, ((res or {}).get("result") or r.stderr.decode(errors="replace"))[:200])
        with open(out + ".part", "w") as fh:
            fh.write(json.dumps({"type": "case", "id": cid, "model": a.model, "secs": secs, "untouched": clean}) + "\n")
            for x in rows:
                fh.write(json.dumps(x) + "\n")
        os.replace(out + ".part", out)
        return cid, "%ss $%.3f %r" % (secs, res.get("total_cost_usd") or 0, (res.get("result") or "")[-120:])
    except (RuntimeError, subprocess.SubprocessError, OSError) as e:
        return cid, "FAILED %s" % str(e)[:300]
    finally:
        shutil.rmtree(top, ignore_errors=True)


def main():
    ap = argparse.ArgumentParser()
    for f in ("repo", "rev", "work", "out", "model"):
        ap.add_argument("--" + f, required=True)
    ap.add_argument("--only", default="")
    ap.add_argument("--text", help="another instruction for the reader, to try it")
    ap.add_argument("--jobs", type=int, default=4)
    a = ap.parse_args()
    start(os.environ.get("HIMMEL_BILLED_OK"))
    for d in (a.work, a.out):
        os.makedirs(d, exist_ok=True)
    cases = json.loads(blob(a, P + "/key/seeds.json"))["cases"]
    hidden = not_shown(a, cases)
    if hidden:
        sys.exit("reader_run.py: the planted fault of %s is not in what the reader gets; nothing was read" % ", ".join(hidden))
    skill = open(a.text).read().strip() if a.text else blob(
        a, "templates/project-skills/chief/roles/reader.md").decode().split("-->", 1)[1].strip()
    ids = [c for c in a.only.split(",") if c] or sorted(cases, key=lambda c: hashlib.sha256(c.encode()).hexdigest())
    with concurrent.futures.ThreadPoolExecutor(a.jobs) as ex:
        bad = 0
        for f in concurrent.futures.as_completed([ex.submit(one, a, c, cases[c], skill) for c in ids]):
            cid, say = f.result()
            bad += say.startswith("FAILED")
            print(cid, say, flush=True)
    print("done, %d of %d failed" % (bad, len(ids)))
    sys.exit(bool(bad))


if __name__ == "__main__":
    main()
