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


def m34():
    runs = [{"databaseId": n} for n in range(1000)]
    live = fake(lambda a: json.dumps(runs))
    pr = {"createdAt": "2026-11-26T00:00:00Z", "mergedAt": "2026-11-26T01:00:00Z"}
    return exits(lambda: live.runs([pr]))


def m35():
    def pr(commits, threads):
        return {"commits": {"totalCount": commits, "nodes": [{}] * 100},
                "reviewThreads": {"totalCount": threads, "nodes": [{}] * 100}}
    got = (mod.truncated(pr(101, 100)), mod.truncated(pr(100, 101)), mod.truncated(pr(100, 100)))
    return got == (True, True, False) or got


def m36():
    cache = os.path.join(work, "attempts")
    os.makedirs(cache, exist_ok=True)
    with open(os.path.join(cache, "79.json"), "w") as f:
        json.dump([{"name": "first-attempt"}], f)
    live = fake(lambda a: json.dumps({"jobs": ROWS}))
    live.cache = cache
    got = live.job_times({"databaseId": 79, "conclusion": "success", "attempt": 2})
    return got == ROWS or got


def m37():
    rows = [{"name": "shell-unit-shard (2)", "conclusion": "failure"}]
    got = fake(refuse).failed_suites({"databaseId": 1}, rows, {1})
    return got is None or got


def m38():
    class Src(object):
        def jobs(self, run):
            return None, None

        def job_times(self, run):
            return [{"name": "fail-fast (1)", "conclusion": "failure"}]

    pr = {"number": 1, "createdAt": "2026-11-26T00:00:00Z", "mergedAt": "2026-11-26T01:00:00Z",
          "commits": {"totalCount": 0, "nodes": []}}
    run = {"databaseId": 1, "headSha": "s", "conclusion": "failure",
           "createdAt": "2026-11-26T00:10:00Z", "updatedAt": "2026-11-26T00:20:00Z"}
    got = mod.analyse(pr, [run], Src(), {}, {}, {}, set())["red"]
    return got == 0 or got


def m39():
    seen = []

    def gh(a):
        seen.append(a)
        return json.dumps({"jobs": ROWS})
    fake(gh).job_times({"databaseId": 80, "conclusion": "success", "attempt": 2})
    return ("--attempt", "2") in zip(seen[0], seen[0][1:]) or seen[0]


row("M39", m39)

for n, f in (("M27", m27), ("M28", m28), ("M29", m29), ("M30", m30), ("M31", m31), ("M32", m32), ("M33", m33),
             ("M34", m34), ("M35", m35), ("M36", m36), ("M37", m37), ("M38", m38)):
    row(n, f)
