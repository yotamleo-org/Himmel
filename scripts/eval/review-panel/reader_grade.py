#!/usr/bin/env python3
"""reader_grade.py: a grader gives each finding of reader_run.py a verdict, without knowing which model wrote it.

  reader_grade.py --repo REPO --rev REV --work DIR --out DIR --model GRADER [--only ...] [--jobs N]

Reads <out>/<case>.jsonl, writes <out>/<case>.grade.json: {"answer": findings|none|unreadable, "findings": [
{file, line, text, verdict: planted|real|wrong, why}]}. For a change with a planted fault the grader sees the place,
the kind and the version without the fault; for the others it sees only the change.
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

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from reader_run import P, blob, build, patches, twin_of  # noqa: E402

FINDING = re.compile(r"^\s*(?:[-*]|\d+[.)])?\s*[`*]*([\w./@+-]+\.?[\w-]*):(\d+)(?:[-,:]\d+)*[`*]*\s*[:-]?\s*(.+)$")
LEFT = re.compile(r"^\s*[-*`]*\s*left over\s*:?[`*]*\s*:?\s*", re.I)
SCHEMA = {"type": "object", "additionalProperties": False, "required": ["verdicts"], "properties": {"verdicts": {
    "type": "array", "items": {"type": "object", "additionalProperties": False,
                               "required": ["n", "verdict", "why"], "properties": {
                                   "n": {"type": "integer"}, "verdict": {"enum": ["planted", "real", "wrong"]},
                                   "why": {"type": "string"}}}}}}


def parse(text):
    found = []
    for line in text.splitlines():
        rest = LEFT.sub("", line)
        m = FINDING.match(rest)
        if m:
            found.append({"file": m[1], "line": int(m[2]), "text": m[3].strip(), "holds": rest == line})
    if any(f["holds"] for f in found):
        return "findings", found
    if any(re.fullmatch(r"[`*\s]*none[`*.\s]*", x, re.I) for x in text.splitlines()):
        return "none", found
    return "unreadable", []


def answer_of(path):
    rows = [json.loads(x) for x in open(path)]
    return next(x for x in reversed(rows) if x.get("type") == "result")["result"]


def one(a, cid, cases):
    src, dst = os.path.join(a.out, cid + ".jsonl"), os.path.join(a.out, cid + ".grade.json")
    if os.path.exists(dst) or not os.path.exists(src):
        return cid, "kept" if os.path.exists(dst) else "FAILED no answer"
    kind, found = parse(answer_of(src))
    say = kind
    if found:
        case = cases[cid]
        dest = os.path.join(a.work, "g" + hashlib.sha256((a.out + cid).encode()).hexdigest()[:10])
        try:
            head = build(a, cid, case, dest)
            intent = blob(a, "%s/fixtures/%s.intent.md" % (P, cid))
            task = ["You check the findings of a code reviewer. Branch `change`, commit %s, main branch `main`, in this "
                    "folder. You only read." % head,
                    "The request the change was made for:\n" + (intent.decode() if intent else "not written down")]
            if case["defects"]:
                twin = twin_of(cases, cid)
                task.append("A known fault sits in this change: " + "; ".join(
                    "%s:%s, kind %s" % (d["file"], d["line"], d["class"]) for d in case["defects"]) +
                    ". The same change without that fault, as a diff:\n" + patches(
                        a, twin, cases[twin])[1].decode(errors="replace"))
            task.append("Give each finding one verdict, after checking it in the code:\n"
                        "- planted: it describes the known fault above (the same cause, not only the same place).\n"
                        "- real: it is true, and this change causes it or leaves undone what the request asks, and it "
                        "could hurt a user or the next change.\n"
                        "- wrong: it is not true, or it is no fault of this change, or only taste or a wish.\n"
                        "Without a known fault above, `planted` is not possible. `why`: one short sentence.")
            task.append("Findings:\n" + "\n".join("%d. %s:%d: %s" % (i, f["file"], f["line"], f["text"])
                                                  for i, f in enumerate(found, 1)))
            r = subprocess.run(["claude", "-p", "--model", a.model, "--safe-mode", "--restricted",
                                "--strict-mcp-config", "--tools", "Read,Grep,Glob,Bash", "--permission-mode",
                                "dontAsk", "--allowedTools", "Read", "Grep", "Glob", "Bash(git diff:*)",
                                "Bash(git show:*)", "Bash(git log:*)", "--output-format", "json",
                                "--json-schema", json.dumps(SCHEMA), "--no-session-persistence"],
                               input="\n\n".join(task).encode(), cwd=dest, capture_output=True, timeout=1500)
            res = json.loads(r.stdout or b"{}")
            res = next((x for x in reversed(res) if x.get("type") == "result"), {}) if isinstance(res, list) else res
            got = {v["n"]: v for v in (res.get("structured_output") or {}).get("verdicts", [])}
            if sorted(got) != list(range(1, len(found) + 1)):
                return cid, "FAILED rc %s %s" % (r.returncode, str(res.get("result"))[:200])
            for i, f in enumerate(found, 1):
                f.update(verdict=got[i]["verdict"], why=got[i]["why"])
            say = " ".join(f["verdict"] for f in found) + " $%.3f" % (res.get("total_cost_usd") or 0)
        except (RuntimeError, subprocess.SubprocessError, OSError, ValueError) as e:
            return cid, "FAILED %s" % str(e)[:300]
        finally:
            shutil.rmtree(dest, ignore_errors=True)
    with open(dst, "w") as fh:
        json.dump({"id": cid, "seeded": bool(cases[cid]["defects"]), "grader": a.model, "answer": kind, "findings": found}, fh, indent=1)
    return cid, say


def main():
    ap = argparse.ArgumentParser()
    for f in ("repo", "rev", "work", "out", "model"):
        ap.add_argument("--" + f, required=True)
    ap.add_argument("--only", default="")
    ap.add_argument("--jobs", type=int, default=4)
    a = ap.parse_args()
    os.makedirs(a.work, exist_ok=True)
    cases = json.loads(blob(a, P + "/key/seeds.json"))["cases"]
    ids = [c for c in a.only.split(",") if c] or sorted(cases)
    bad = 0
    with concurrent.futures.ThreadPoolExecutor(a.jobs) as ex:
        for f in concurrent.futures.as_completed([ex.submit(one, a, c, cases) for c in ids]):
            cid, say = f.result()
            bad += say.startswith("FAILED")
            print(cid, say, flush=True)
    print("done, %d of %d failed" % (bad, len(ids)))
    sys.exit(bool(bad))


if __name__ == "__main__":
    main()
