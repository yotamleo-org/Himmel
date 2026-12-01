"""Probe: live mode never reports partial or unread data as measured.

Usage: python3 -I live_probe.py <path to ship-loop-measure.py> <work dir>
Live.gh is replaced by an in-process fake. Prints one "M<n>-OK" or "M<n>-BAD ..." line per row.
"""
import importlib.util
import json
import os
import sys

spec = importlib.util.spec_from_file_location("slm", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
work = sys.argv[2]

ROWS = [{"name": "shell-unit-shard (1)", "conclusion": "failure", "databaseId": 5,
         "startedAt": "2026-11-26T00:00:00Z", "completedAt": "2026-11-26T00:10:00Z"}]


def fake(fn):
    live = mod.Live("owner/repo", 30, os.path.join(work, "missing", "cache"))
    live.gh = lambda *a: fn(a)
    return live


def refuse(a):
    raise SystemExit("gh failed")


def exits(fn):
    try:
        fn()
    except SystemExit:
        return True
    return False


def row(name, fn):
    try:
        got = fn()
        print("%s-OK" % name if got is True else "%s-BAD %r" % (name, got))
    except BaseException as e:
        print("%s-BAD %s: %s" % (name, type(e).__name__, e))


def m27():
    live = fake(lambda a: json.dumps({"jobs": ROWS}))
    times = live.job_times({"databaseId": 78, "conclusion": "success"})
    got = mod.heavy_minutes([{"runs": [{"jobs": None, "times": times}]}])
    return got == (1, 10.0, 0.0) or got


def m28():
    results = [{"pr": {"headRefName": "b"}, "runs": [{"sha": "s", "red": True, "suites": None}]}]
    got = mod.catch_rate([{"branch": "b", "head": "s", "local_pass": ["x"]}], results)
    return got == (0, 0, 1) or got


def m29():
    got = fake(refuse).failed_suites({"databaseId": 1}, ROWS, {1})
    return got is None or got


def m30():
    def gh(a):
        names = ["pr.py", "main.py"] if "compare/judged..." in a[1] else ["pr.py"]
        return json.dumps({"files": [{"filename": n} for n in names]})
    got = fake(gh).compare({"baseRefOid": "base", "headRefOid": "head"}, "judged")
    return [f["filename"] for f in got] == ["pr.py"] or got


def m31():
    files = [{"filename": "f%d" % n} for n in range(300)]
    got = fake(lambda a: json.dumps({"files": files})).compare({"baseRefOid": "base", "headRefOid": "head"}, "base")
    return got is None or len(got)


def m32():
    live = fake(refuse)
    live.root = os.path.join(work, "not-a-repo")
    return exits(lambda: list(live.ledger()))


def m33():
    page = {"data": {"search": {"issueCount": 1001, "nodes": [], "pageInfo": {"hasNextPage": False}}}}
    live = fake(lambda a: json.dumps(page))
    day = mod.parse_ts("2026-11-26")
    return exits(lambda: live.prs(day, day))


for n, f in (("M27", m27), ("M28", m28), ("M29", m29), ("M30", m30), ("M31", m31), ("M32", m32), ("M33", m33)):
    row(n, f)
