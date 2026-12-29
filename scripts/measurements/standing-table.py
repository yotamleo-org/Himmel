#!/usr/bin/env python3
"""standing-table.py — the standing per-suite CI record. See scripts/ci/README.md.

  standing-table.py collect  --state DIR --since D --until D --repo-dir R (--repo OWNER/NAME | --fixture DIR)
                             [--call-cap N] [--allow-gap]
                             (exit 4: the state is written, some runs are not read yet)
  standing-table.py table    --state DIR [--repo-dir R] [--ledger FILE] [--out FILE]
  standing-table.py regret   --cuts FILE (--fixes FILE | --repo OWNER/NAME) [--repo-dir R] [--bug-keys FILE]
  standing-table.py local-reds [--ledger FILE] [--days N] [--now ISO] [--repo-dir R]
"""
import argparse
import collections
import datetime as dt
import fcntl
import json
import os
import re
import subprocess
import sys
import time

FAILING = ("failure", "timed_out")
UNRESOLVED = ("no-next-push", "compare-failed")
LOOKBACK_DAYS = 21
FIX_LIMIT = 1000
SUITE_FAMILIES = ("shell-unit-shard", "node-suites", "bun-suites", "lanes-and-trust-suites",
                  "hook-lib-suites", "observability-and-himmelctl-suites", "other-js-suites",
                  "guardrail-matrices", "claude-startup")
JSPAT = re.compile(r"\.(test|spec)\.(ts|tsx|mts|mjs|js|jsx|cjs)$")
PYPAT = re.compile(r"(^|/)(test_[^/]*\.py|test-[^/]*\.py|[^/]*_test\.py)$")
SHPAT = re.compile(r"(^|/)test-[^/]*\.sh$")
SKIP_DIRS = ("/node_modules/", "/vendor/", "/fixtures/")
RETRY_WAIT = float(os.environ.get("STANDING_TABLE_RETRY_WAIT", "5"))
CALL_TIMEOUT = float(os.environ.get("STANDING_TABLE_CALL_TIMEOUT", "120"))
READ_SECONDS = 45 * 60


class Unread(Exception):
    """A GitHub read that did not come through tonight; a later collect reads what it belongs to."""


def ptime(s):
    return dt.datetime.fromisoformat(s.replace("Z", "+00:00"))


def die(msg, code=2):
    print("standing-table: " + msg, file=sys.stderr)
    sys.exit(code)


class GhSource:
    """Read-only `gh api` reader."""

    def __init__(self, repo, call_cap):
        self.repo, self.cap, self.calls = repo, call_cap, 0
        self.limit = call_cap
        self.began, self.share = time.monotonic(), 1
        self._memo, self._dead = {}, {}

    def _get(self, endpoint, raw=False):
        if endpoint in self._memo:
            return self._memo[endpoint]
        if endpoint in self._dead:
            raise Unread(self._dead[endpoint])
        for wait in (RETRY_WAIT, RETRY_WAIT * 4, None):
            if self.calls >= self.limit:
                raise Unread("call cap %d reached" % self.cap)
            if time.monotonic() - self.began >= READ_SECONDS * self.share:
                raise Unread("the time to read is used up")
            self.calls += 1
            try:
                p = subprocess.run(["gh", "api", "--allow-escape-sequences", endpoint], capture_output=True, text=True,
                                   timeout=CALL_TIMEOUT)
            except subprocess.TimeoutExpired:
                p = subprocess.CompletedProcess([], 1, "", "no answer in %g seconds" % CALL_TIMEOUT)
            if p.returncode == 0:
                res = p.stdout if raw else json.loads(p.stdout)
                break
            m = re.search(r"HTTP (\d{3})", p.stderr + p.stdout)
            code = int(m.group(1)) if m else 0
            if code in (404, 410, 422):
                res = None
                break
            said = "gh api failed (%s): %s" % (endpoint, (p.stderr or p.stdout)[:160].replace("\n", " "))
            if code in (403, 429) and "rate limit" in (p.stderr + p.stdout).lower():
                self.cap = self.limit = self.calls
                raise Unread(said)
            if code and not 500 <= code < 600:
                die(said, 3)
            if wait is None:
                self._dead[endpoint] = said
                raise Unread(said)
            time.sleep(wait)
        self._memo[endpoint] = res
        return res

    @staticmethod
    def _slim(r):
        prs = r.get("pull_requests") or []
        return dict(id=r["id"], attempt=r.get("run_attempt", 1), branch=r.get("head_branch"), sha=r["head_sha"],
                    pr=prs[0]["number"] if prs else None, status=r["status"], conclusion=r["conclusion"],
                    created=r["created_at"], updated=r["updated_at"], event=r["event"])

    def _paged(self, base, key, per=100, limit=10):
        out, page = [], 1
        while page <= limit:
            r = self._get(base + "&page=%d" % page)
            items = (r or {}).get(key) or []
            out += items
            if len(items) < per:
                break
            page += 1
        return out

    def list_runs(self, event, lo, hi):
        base = "repos/%s/actions/workflows/ci.yml/runs?per_page=100&event=%s&created=%s..%s" % (self.repo, event, lo, hi)
        first = self._get(base + "&page=1")
        if not first or "workflow_runs" not in first:
            die("run list unavailable for %s %s..%s; nothing was written" % (event, lo, hi), 3)
        total = first.get("total_count", 0)
        if total > 1000:
            a, b = ptime(lo), ptime(hi)
            mid = a + (b - a) / 2
            f = "%Y-%m-%dT%H:%M:%SZ"
            return (self.list_runs(event, lo, mid.strftime(f))
                    + self.list_runs(event, (mid + dt.timedelta(seconds=1)).strftime(f), hi))
        runs = self._paged(base, "workflow_runs", limit=10) if total > 100 else first["workflow_runs"]
        return [self._slim(r) for r in runs]

    def jobs(self, run_id):
        base = "repos/%s/actions/runs/%d/jobs?per_page=50&filter=all" % (self.repo, run_id)
        if self._get(base + "&page=1") is None:
            die("job list unavailable for run %d; nothing was written" % run_id, 3)
        js = self._paged(base, "jobs", per=50, limit=10)
        return [dict(id=x["id"], name=x["name"], conclusion=x["conclusion"], attempt=x.get("run_attempt", 1),
                     url=x.get("html_url", "")) for x in js]

    def log(self, job_id):
        return self._get("repos/%s/actions/jobs/%d/logs" % (self.repo, job_id), raw=True)

    def compare(self, a, b):
        files, page = set(), 1
        while page <= 10:
            c = self._get("repos/%s/compare/%s...%s?per_page=100&page=%d" % (self.repo, a, b, page))
            if not isinstance(c, dict) or "files" not in c:
                return None
            for x in c["files"]:
                files.add(x["filename"])
                if x.get("previous_filename"):
                    files.add(x["previous_filename"])
            if len(c["files"]) < 100:
                break
            page += 1
        return files

    def pr_info(self, n):
        p = self._get("repos/%s/pulls/%d" % (self.repo, n))
        merged = "?" if not p else ("yes" if p.get("merged") else "no")
        files, page = set(), 1
        while page <= 30:
            f = self._get("repos/%s/pulls/%d/files?per_page=100&page=%d" % (self.repo, n, page))
            if not isinstance(f, list):
                return merged, None
            for x in f:
                files.add(x["filename"])
                if x.get("previous_filename"):
                    files.add(x["previous_filename"])
            if len(f) < 100:
                break
            page += 1
        return merged, files

    def branch_pr(self, branch):
        owner = self.repo.split("/")[0]
        x = self._get("repos/%s/pulls?head=%s:%s&state=all&per_page=5" % (self.repo, owner, branch))
        return max(p["number"] for p in x) if isinstance(x, list) and x else None


class FixtureSource:
    """The same reads from DIR/history.json, so a test needs no network."""

    cap = limit = calls = 0

    def __init__(self, path):
        with open(os.path.join(path, "history.json")) as f:
            self.h = json.load(f)

    def list_runs(self, event, lo, hi):
        a, b = ptime(lo), ptime(hi)
        return [r for r in self.h["runs"].get(event, []) if a <= ptime(r["created"]) <= b]

    def jobs(self, run_id):
        return self.h["jobs"].get(str(run_id), [])

    def log(self, job_id):
        return self.h["logs"].get(str(job_id))

    def compare(self, a, b):
        v = self.h["compare"].get("%s...%s" % (a, b))
        return None if v is None else set(v)

    def pr_info(self, n):
        v = self.h["prs"].get(str(n))
        return ("?", None) if v is None else (v["merged"], set(v["files"]))

    def branch_pr(self, branch):
        return self.h.get("branch_pr", {}).get(branch)


TS = re.compile(r"^\d{4}-\d\d-\d\dT[\d:.]+Z ")
ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")
CASE = re.compile(r"^\s*(not ok|FAIL|\[FAIL\])")
FILEPAT = re.compile(r"((?:[\w@.\-]+/)*[\w@.\-]+\.(?:test|spec)\.(?:ts|tsx|js|jsx|mjs|cjs|mts)"
                     r"|(?:[\w.\-]+/)*(?:test[_-][\w.\-]+\.py|[\w.\-]+_test\.py))")
FAILHINT = re.compile(r"FAIL|\(fail\)|✗|✖|✕|×|not ok|test at |❯ ")


def clean(txt):
    return [ANSI.sub("", TS.sub("", l, 1)).rstrip("\r") for l in txt.splitlines()]


def short(s):
    return re.sub(r"[\t\r\n]+", " ", s.strip())[:160]


def parse_log(lines):
    """Shell-runner log -> {suite: (kind, [cases])}, kind fail | cap | flake."""
    res = {}
    rank = {"fail": 3, "cap": 2, "flake": 1}

    def put(suite, kind, cases):
        if suite not in res or rank[kind] > rank[res[suite][0]]:
            res[suite] = (kind, cases)

    in_block = False
    for i, l in enumerate(lines):
        if l.startswith("Failed suites:"):
            in_block = True
            continue
        if in_block:
            m = re.match(r"^  (\S+) \((rc=\d+|CAP EXCEEDED)", l)
            if m:
                put(m.group(1), "cap" if m.group(2).startswith("CAP") else "fail", [])
                continue
            if l.startswith("Disposition"):
                in_block = False
        m = re.match(r"^\[FLAKE\] (\S+) \(first run", l)
        if m:
            cs = []
            for x in lines[i + 1:i + 12]:
                mm = re.match(r"^    first attempt: (.*)", x)
                if not mm:
                    break
                cs.append(short(mm.group(1)))
            put(m.group(1), "flake", cs[:3])
            continue
        m = re.match(r"^CAP-FAIL (\S+) ", l) or re.match(r"^\[CAP EXCEEDED\] (\S+) ", l)
        if m:
            put(m.group(1), "cap", [])
    for i, l in enumerate(lines):
        m = re.match(r"^\[FAIL\] (\S+) \(rc=", l) or re.match(r"^\[CAP EXCEEDED\] (\S+) ", l)
        if m and m.group(1) in res and not res[m.group(1)][1]:
            cs = []
            for x in lines[i + 1:i + 130]:
                if x.startswith("-----") and "last" not in x:
                    break
                if CASE.match(x):
                    cs.append(short(x))
                if len(cs) >= 3:
                    break
            res[m.group(1)] = (res[m.group(1)][0], cs)
    return res


def parse_other(lines):
    """vitest / bun / node logs -> ([test file tokens], [failing case lines])."""
    toks = collections.OrderedDict()
    cur, cases = None, []
    for l in lines:
        m = re.match(r"^\s*([\w@./\-]+\.(?:test|spec)\.\w+):\s*$", l)
        if m:
            cur = m.group(1)
        if l.lstrip().startswith("(fail)") and cur:
            toks[cur] = 1
        if FAILHINT.search(l):
            for t in FILEPAT.findall(l):
                toks[t] = 1
            if len(cases) < 3 and (CASE.match(l) or l.lstrip().startswith(("(fail)", "✗", "✖", "✕"))):
                cases.append(short(l))
    return list(toks), cases


def family(name):
    f = re.sub(r"\s*\(.*\)\s*$", "", name).strip()
    if name == "bun-suites (ubuntu-latest)":
        return "bun-suites-rollup"
    if name.startswith(("github.event_name", "needs.")):
        return "unevaluated"
    return f


class Universe:
    def __init__(self, tests):
        self.tests = set(tests)
        self.by_base = collections.defaultdict(list)
        for p in sorted(self.tests):
            self.by_base[os.path.basename(p)].append(p)

    def is_test_file(self, p):
        if p in self.tests:
            return True
        parts = p.split("/")
        if any(x in ("fixtures", "__fixtures__", "testdata") for x in parts[:-1]):
            return True
        return parts[-1].startswith("testlib-")

    def resolve(self, tok, jobname):
        tok = re.sub(r"^file://", "", tok)
        tok = re.sub(r"^.*?/work/[^/]+/[^/]+/", "", tok).lstrip("./")
        cands = [p for p in self.by_base.get(os.path.basename(tok), [])
                 if p == tok or p.endswith("/" + tok) or tok.endswith("/" + p)]
        if len(cands) > 1:
            words = [w for w in re.findall(r"[\w.-]+", jobname)[1:] if len(w) > 2]
            c2 = [p for p in cands if any(w in p for w in words)]
            if c2:
                cands = c2
        return tok if not cands else cands[0]


def test_universe(repo_dir):
    """Tracked test files: shell test-*.sh, JS/TS *.test.*, python test files."""
    if not repo_dir:
        return Universe([])
    p = subprocess.run(["git", "-C", repo_dir, "ls-files"], capture_output=True, text=True)
    if p.returncode != 0:
        die("git ls-files failed in %s: %s" % (repo_dir, p.stderr.strip()[:160]))
    out = p.stdout.splitlines()
    tests = []
    for p in out:
        if any(x in "/" + p for x in SKIP_DIRS):
            continue
        if SHPAT.search(p) or JSPAT.search(p) or PYPAT.search(p):
            tests.append(p)
    return Universe(tests)


Occ = collections.namedtuple("Occ", "where pr sha run_id attempt family jobname suite kind cases url created")


def occurrences(src, run, where, uni):
    out = []
    for job in src.jobs(run["id"]) or []:
        if job["conclusion"] not in FAILING:
            continue
        fam = family(job["name"])
        if fam not in SUITE_FAMILIES:
            continue
        if fam == "shell-unit-shard" and "ubuntu" not in job["name"]:
            continue
        base = dict(where=where, pr=run["pr"], sha=run["sha"], run_id=run["id"], attempt=job["attempt"], family=fam,
                    jobname=job["name"], url=job["url"], created=run["created"])
        txt = src.log(job["id"])
        if txt is None:
            out.append(Occ(suite="?", kind="infra", cases=["log missing"], **base))
            continue
        lines = clean(txt)
        res = parse_log(lines)
        real = {s: v for s, v in res.items() if v[0] in ("fail", "cap")}
        if fam != "shell-unit-shard" and not real:
            toks, cases = parse_other(lines)
            for t in toks:
                real[uni.resolve(t, job["name"])] = ("fail", cases)
            if not toks:
                real["?"] = res["?"] = ("fail", cases)
        for s, (kind, cases) in res.items():
            out.append(Occ(suite=s, kind=kind, cases=cases, **base))
        for s, (kind, cases) in real.items():
            if s not in res:
                out.append(Occ(suite=s, kind=kind, cases=cases, **base))
        if not real and fam == "shell-unit-shard":
            out.append(Occ(suite="?", kind="infra", cases=[], **base))
    return out


def build_events(src, since, until, uni, seen, redo):
    """-> (events, run_ids processed, unread, stats). seen: ids already processed; redo: ids to process again."""
    lo, hi = since + "T00:00:00Z", until + "T23:59:59Z"
    pr_runs, main_runs = {}, {}
    d, end = dt.date.fromisoformat(since), dt.date.fromisoformat(until)
    try:
        while d <= end:
            a = lo if d.isoformat() == since else d.isoformat() + "T00:00:00Z"
            for r in src.list_runs("pull_request", a, d.isoformat() + "T23:59:59Z"):
                pr_runs[r["id"]] = r
            d += dt.timedelta(days=1)
        for ev in ("schedule", "workflow_dispatch", "push"):
            for r in src.list_runs(ev, lo, hi):
                if r["branch"] == "main":
                    main_runs[r["id"]] = r
    except Unread as e:
        die("the run list did not come through; nothing was written: %s" % e, 3)

    latest = {}
    for r in pr_runs.values():
        latest[r["branch"]] = max(latest.get(r["branch"], ""), r["created"])

    def wanted(r):
        if r["status"] != "completed":
            return False
        if "%d.%d" % (r["id"], r["attempt"]) in seen and (
                r["id"] not in redo or r["created"] >= latest.get(r["branch"], "")):
            return False
        return r["conclusion"] not in ("success", "skipped") or r["attempt"] > 1

    heads_todo = collections.OrderedDict()
    for where, runs in (("pr", pr_runs), ("main", main_runs)):
        for r in sorted((r for r in runs.values() if wanted(r)), key=lambda r: r["created"]):
            heads_todo.setdefault((where, r["sha"] if where == "pr" else r["id"]), []).append(r)

    def never_read_then_oldest(item):
        runs = item[1]
        return (all("%d.%d" % (r["id"], r["attempt"]) in seen for r in runs), runs[0]["created"])

    occs, todo_pr, todo_main, unread, why = [], [], [], [], []
    src.limit, src.share = src.calls + (src.cap - src.calls) * 2 // 3, 2 / 3
    for (where, _), runs in sorted(heads_todo.items(), key=never_read_then_oldest):
        try:
            got = []
            for r in runs:
                got += occurrences(src, r, where, uni)
                if where == "pr":
                    src.jobs(r["id"])
                    if got and not any(x["pr"] for x in pr_runs.values() if x["branch"] == r["branch"]):
                        src.branch_pr(r["branch"])
        except Unread as e:
            unread += runs
            why.append(str(e))
            continue
        occs += got
        (todo_pr if where == "pr" else todo_main).extend(runs)
    src.limit, src.share = src.cap, 1

    branch_pr = collections.defaultdict(set)
    for r in pr_runs.values():
        if r["pr"]:
            branch_pr[r["branch"]].add(r["pr"])
    for br in sorted({pr_runs[o.run_id]["branch"] for o in occs if o.where == "pr" and not pr_runs[o.run_id]["pr"]}):
        if not branch_pr.get(br):
            n = src.branch_pr(br)
            if n:
                branch_pr[br].add(n)
    for r in pr_runs.values():
        if not r["pr"] and branch_pr.get(r["branch"]):
            r["pr"] = max(branch_pr[r["branch"]])
    occs = [o._replace(pr=pr_runs[o.run_id]["pr"]) if o.where == "pr" else o for o in occs]

    success_idx = collections.defaultdict(list)
    for r in pr_runs.values():
        if r["status"] == "completed" and r["conclusion"] == "success":
            success_idx[r["sha"]].append((r["id"], 10 ** 6, None))
    for r in todo_pr:
        for j in src.jobs(r["id"]) or []:
            if j["conclusion"] == "success":
                success_idx[r["sha"]].append((r["id"], j["attempt"], j["name"]))

    def reran(o):
        for rid, att, name in success_idx.get(o.sha, []):
            if name is not None and name != o.jobname:
                continue
            if name is None and rid == o.run_id:
                run = pr_runs.get(rid)
                if run and o.attempt < run["attempt"]:
                    return True
                continue
            if rid > o.run_id or (rid == o.run_id and att > o.attempt):
                return True
        return False

    heads = collections.defaultdict(dict)
    for r in pr_runs.values():
        key = r["pr"] if r["pr"] else "branch:" + str(r["branch"])
        c = heads[key].get(r["sha"])
        if c is None or r["created"] < c:
            heads[key][r["sha"]] = r["created"]

    def next_head(key, sha):
        order = [h for h, _ in sorted(heads[key].items(), key=lambda kv: kv[1])]
        if sha not in order:
            return None
        i = order.index(sha)
        return order[i + 1] if i + 1 < len(order) else None

    groups = collections.OrderedDict()
    for o in occs:
        k = ("main", o.run_id, o.suite, o.jobname if o.suite == "?" else "") if o.where == "main" else \
            ("pr", o.pr, o.sha, o.suite, o.jobname if o.suite == "?" else "")
        groups.setdefault(k, []).append(o)

    events = []
    for os_ in groups.values():
        first = sorted(os_, key=lambda o: (o.run_id, o.attempt))[0]
        kinds = {o.kind for o in os_}
        ev = dict(where=first.where, pr=first.pr if first.pr else "?", head_sha=first.sha, run_id=first.run_id,
                  job_family=first.family, job_name="; ".join(sorted({o.jobname for o in os_})), suite=first.suite,
                  outcome="", next_sha="", own_nontest_files_changed="", own_test_files_changed="", pr_merged="?",
                  created_at=first.created, cases=" | ".join(next((o.cases for o in os_ if o.cases), [])),
                  job_url=first.url)
        if first.where == "main":
            ev["outcome"] = "flake" if kinds == {"flake"} else ("infra" if kinds == {"infra"} else "main-red-sweep")
        else:
            real = [o for o in os_ if o.kind in ("fail", "infra")]
            if not real:
                ev["outcome"] = "flake"
            elif all(reran(o) for o in real):
                ev["outcome"] = "rerun"
            elif kinds == {"infra"}:
                ev["outcome"] = "infra"
        events.append(ev)

    for ev in events:
        if ev["outcome"]:
            continue
        pr = ev["pr"]
        key = pr if pr != "?" else "branch:" + str(pr_runs[ev["run_id"]]["branch"])
        final = None
        try:
            if pr != "?":
                ev["pr_merged"], final = src.pr_info(pr)
            nxt = next_head(key, ev["head_sha"])
            if nxt is None:
                ev["outcome"] = "no-next-push"
                continue
            ev["next_sha"] = nxt
            changed = src.compare(ev["head_sha"], nxt)
        except Unread as e:
            why.append(str(e))
            unread.append(pr_runs[ev["run_id"]])
            changed = None
        if changed is None:
            ev["outcome"] = "compare-failed"
            continue
        if pr != "?" and final is None:
            ev["outcome"] = "compare-failed"
            continue
        own = changed & final if final is not None else changed
        nt = sorted(f for f in own if not uni.is_test_file(f))
        te = sorted(f for f in own if uni.is_test_file(f))
        ev["own_nontest_files_changed"], ev["own_test_files_changed"] = len(nt), len(te)
        ev["outcome"] = "catch-candidate" if nt else ("test-only" if te else "main-red")
    missed = {"%d.%d" % (r["id"], r["attempt"]): r["created"][:10] for r in unread}
    done = {"%d.%d" % (r["id"], r["attempt"]) for r in todo_pr + todo_main} - set(missed)
    stats = dict(pr_runs=len(pr_runs), main_runs=len(main_runs), why=why[0] if why else "left from an earlier night")
    return events, done, missed, stats


def event_key(ev):
    if ev["where"] == "main":
        return "main|%s|%s|%s" % (ev["run_id"], ev["suite"], ev["job_name"] if ev["suite"] == "?" else "")
    return "pr|%s|%s|%s|%s" % (ev["pr"], ev["head_sha"], ev["suite"], ev["job_name"] if ev["suite"] == "?" else "")


def merge_events(old, new):
    """A re-collect may replace an event, but never turns a resolved outcome back into an unresolved one."""
    by = {event_key(e): e for e in old}
    for e in new:
        k = event_key(e)
        prev = by.get(k)
        if prev and e["outcome"] in UNRESOLVED and prev["outcome"] not in UNRESOLVED:
            continue
        by[k] = e
    return sorted(by.values(), key=lambda e: (e["created_at"], event_key(e)))


def read_state(state):
    ev, meta = [], {"since": None, "until": None, "seen": {}}
    p = os.path.join(state, "events.jsonl")
    if os.path.exists(p):
        with open(p) as f:
            ev = [json.loads(l) for l in f if l.strip()]
    m = os.path.join(state, "meta.json")
    if os.path.exists(m):
        with open(m) as f:
            meta = json.load(f)
    return ev, meta


def write_state(state, events, meta):
    os.makedirs(state, exist_ok=True)
    for name, body in (("events.jsonl", "".join(json.dumps(e, sort_keys=True) + "\n" for e in events)),
                       ("meta.json", json.dumps(meta, sort_keys=True, indent=1) + "\n")):
        tmp = os.path.join(state, name + ".tmp")
        with open(tmp, "w") as f:
            f.write(body)
        os.replace(tmp, os.path.join(state, name))


def lock_state(state):
    os.makedirs(state, exist_ok=True)
    f = open(os.path.join(state, ".collect.lock"), "w")
    try:
        fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        die("%s is locked by another collect; nothing was written" % state, 3)
    return f


def cmd_collect(a):
    lock = lock_state(a.state)
    old, meta = read_state(a.state)
    if meta["until"] and not a.allow_gap:
        one = dt.timedelta(days=1)
        if dt.date.fromisoformat(a.since) > dt.date.fromisoformat(meta["until"]) + one \
                or dt.date.fromisoformat(a.until) < dt.date.fromisoformat(meta["since"]) - one:
            die("gap: state covers %s..%s and the request is %s..%s; the days between would never be recorded (--allow-gap to accept)"
                % (meta["since"], meta["until"], a.since, a.until))
    if not a.repo_dir:
        die("collect needs --repo-dir: the tracked test files tell a test change from a product change")
    if a.since > a.until:
        die("--since is after --until")
    if a.fixture:
        src = FixtureSource(a.fixture)
    else:
        if not a.repo:
            die("--repo OWNER/NAME or --fixture DIR is required")
        src = GhSource(a.repo, a.call_cap)
    uni = test_universe(a.repo_dir)
    owed = meta.get("unread", {})
    seen = set(meta["seen"]) - set(owed)
    redo = {e["run_id"] for e in old if e["outcome"] in UNRESOLVED}
    open_days = [e["created_at"][:10] for e in old if e["outcome"] in UNRESOLVED]
    floor = (dt.date.fromisoformat(a.until) - dt.timedelta(days=LOOKBACK_DAYS)).isoformat()
    since = min([a.since] + [d for d in open_days if d >= floor] + list(owed.values()))
    new, done, missed, stats = build_events(src, since, a.until, uni, seen, redo)
    merged = merge_events(old, new)
    meta["since"] = min(x for x in (meta["since"], a.since) if x)
    meta["until"] = max(x for x in (meta["until"], a.until) if x)
    for rid in done:
        meta["seen"][rid] = a.until
    cutoff = (dt.date.fromisoformat(a.until) - dt.timedelta(days=90)).isoformat()
    meta["seen"] = {k: v for k, v in meta["seen"].items() if v >= cutoff}
    read_ids = {k.split(".")[0] for k in done}
    unread = {k: v for k, v in dict(owed, **missed).items() if k.split(".")[0] not in read_ids}
    meta["unread"] = unread
    write_state(a.state, merged, meta)
    print("collect: %s..%s pr_runs=%d main_runs=%d runs_read=%d events_new=%d events_total=%d window=%s..%s"
          % (a.since, a.until, stats["pr_runs"], stats["main_runs"], len(done), len(new), len(merged),
             meta["since"], meta["until"]))
    if unread:
        print("standing-table: INCOMPLETE: %d runs are not read yet; the state is saved and the next collect reads them (%s)"
              % (len(unread), stats["why"]), file=sys.stderr)
        return 4
    return 0


def read_tsv_map(path, col=1, num=False):
    out = {}
    if path and os.path.exists(path):
        for l in open(path):
            if l.startswith("#") or not l.strip():
                continue
            f = l.rstrip("\n").split("\t")
            if len(f) > col and (not num or f[col].strip().isdigit()):
                out[f[0]] = int(f[col]) if num else f[col]
    return out


def local_ledger_path(a):
    if a.ledger and not os.path.exists(a.ledger):
        die("--ledger %s does not exist" % a.ledger)
    return a.ledger or os.environ.get("HIMMEL_SUITE_LEDGER") or os.path.join(os.path.expanduser("~"), ".himmel/state/suite-runs.jsonl")


def read_ledger(path):
    rows = []
    if os.path.exists(path):
        for l in open(path, errors="replace"):
            try:
                r = json.loads(l)
            except ValueError:
                continue
            if isinstance(r, dict) and r.get("suite") and isinstance(r.get("rc"), int) and r.get("ts"):
                rows.append(r)
    rows.sort(key=lambda r: r["ts"])
    return rows


COLS = ["suite", "lang", "in_tree", "tier", "seconds", "fail_events", "catch_candidates", "test_only", "rerun", "flake",
        "main_red", "no_next_push", "main_sweep_red", "last_fail", "local_red_runs", "always_green"]
OUTCOME_COL = {"catch-candidate": "catch_candidates", "test-only": "test_only", "rerun": "rerun", "flake": "flake",
               "main-red": "main_red", "no-next-push": "no_next_push", "main-red-sweep": "main_sweep_red"}


def build_table(events, tests, tiers, durs, local_red):
    agg = collections.defaultdict(collections.Counter)
    last = {}
    for e in events:
        s = e["suite"]
        if s == "?":
            continue
        agg[s]["fail_events"] += 1
        if e["outcome"] in OUTCOME_COL:
            agg[s][OUTCOME_COL[e["outcome"]]] += 1
        last[s] = max(last.get(s, ""), e["created_at"][:10])
    rows = []
    for s in sorted(set(tests) | set(agg)):
        a = agg.get(s, collections.Counter())
        lang = "sh" if s.endswith(".sh") else "py" if s.endswith(".py") else "js"
        r = dict(suite=s, lang=lang, in_tree="yes" if s in tests else "no",
                 tier=tiers.get(s, "unlisted") if lang == "sh" else "n/a", seconds=durs.get(s, ""),
                 fail_events=a["fail_events"], last_fail=last.get(s, ""), local_red_runs=local_red.get(s, 0))
        for c in OUTCOME_COL.values():
            r[c] = a[c]
        r["always_green"] = "yes" if s in tests and a["catch_candidates"] == 0 else "no"
        rows.append(r)
    return rows


def cmd_table(a):
    events, meta = read_state(a.state)
    if not meta["since"]:
        die("no recorded window in %s; run collect first" % a.state)
    tests = test_universe(a.repo_dir).tests
    tiers = read_tsv_map(os.path.join(a.repo_dir, "scripts/ci/suite-tiers.tsv")) if a.repo_dir else {}
    durs = read_tsv_map(os.path.join(a.repo_dir, "scripts/ci/suite-durations.tsv"), 1, True) if a.repo_dir else {}
    local_red = collections.Counter(r["suite"] for r in read_ledger(local_ledger_path(a))
                                    if r["rc"] != 0 and r["ts"][:10] >= meta["since"])
    rows = build_table(events, tests, tiers, durs, local_red)
    days = (dt.date.fromisoformat(meta["until"]) - dt.date.fromisoformat(meta["since"])).days + 1
    lines = ["# recorded window %s..%s (%d days); always_green = in the tree and no catch candidate inside it"
             % (meta["since"], meta["until"], days), "\t".join(COLS)]
    unread = meta.get("unread")
    if unread:
        lines[0] += "; INCOMPLETE: %d runs of ci.yml (%s..%s) are not read, so always_green is not proven" % (
            len(unread), min(unread.values()), max(unread.values()))
    lines += ["\t".join(str(r[c]) for c in COLS) for r in rows]
    body = "\n".join(lines) + "\n"
    if a.out:
        with open(a.out, "w") as f:
            f.write(body)
    else:
        sys.stdout.write(body)
    return 0


def named_files(text, tracked):
    """Product files a text names: by full path, or by a unique basename as a whole word."""
    prod = [p for p in tracked if not SHPAT.search(p) and not JSPAT.search(p) and not PYPAT.search(p)
            and not any(x in "/" + p for x in SKIP_DIRS)]
    base = collections.Counter(os.path.basename(p) for p in prod)
    hit = set()
    for p in prod:
        b = os.path.basename(p)
        if p in text or (base[b] == 1 and len(b) >= 5 and "." in b and re.search(r"(?<![\w.-])" + re.escape(b) + r"(?![\w-])", text)):
            hit.add(p)
    return sorted(hit)


def is_fix(pr, bug_keys):
    t = pr.get("title", "")
    if re.match(r"^fix(\(|:|!)", t):
        return True
    return any(re.search(r"(?<![\w-])" + re.escape(k) + r"(?![\w-])", t) for k in bug_keys)


def regrets(cuts, fixes, bug_keys):
    """cuts: [dict(batch, suite, cut_commit, cut_date, product_files[])]; fixes: [dict(pr, title, merged_at, files)]."""
    out = []
    for c in cuts:
        pf = set(c["product_files"])
        for f in fixes:
            if not is_fix(f, bug_keys) or not f.get("merged_at") or f["merged_at"] <= c["cut_date"]:
                continue
            ov = sorted(pf & set(f.get("files", [])))
            if ov:
                out.append(dict(batch=c["batch"], suite=c["suite"], fix_pr=f["pr"], title=f["title"],
                                merged_at=f["merged_at"], overlap=",".join(ov)))
    return out


def read_cuts(path, repo_dir):
    cuts = []
    for l in open(path):
        if l.startswith("#") or not l.strip():
            continue
        f = l.rstrip("\n").split("\t")
        if len(f) < 4:
            die("cuts file: a row needs batch, suite, cut_commit, cut_date: " + l.strip())
        if "PENDING" in f[2:4]:
            die("cuts file: a row still holds PENDING; fill the cut commit and date after the merge: " + l.strip())
        pf = [x for x in (f[4].split(",") if len(f) > 4 else []) if x]
        if not pf:
            if not repo_dir:
                die("cut %s names no product files and no --repo-dir is given to read the suite at %s^" % (f[1], f[2]))
            show = subprocess.run(["git", "-C", repo_dir, "show", "%s^:%s" % (f[2], f[1])], capture_output=True, text=True)
            tree = subprocess.run(["git", "-C", repo_dir, "ls-tree", "-r", "--name-only", f[2] + "^"],
                                  capture_output=True, text=True).stdout.splitlines()
            if show.returncode != 0:
                die("cut %s: cannot read %s at %s^ in %s; give the product files in column 5" % (f[1], f[1], f[2], repo_dir))
            pf = named_files(show.stdout, tree)
        cuts.append(dict(batch=f[0], suite=f[1], cut_commit=f[2], cut_date=f[3], product_files=pf))
    return cuts


def read_fixes(a, since):
    if a.fixes:
        return [json.loads(l) for l in open(a.fixes) if l.strip()]
    p = subprocess.run(["gh", "pr", "list", "--repo", a.repo, "--state", "merged", "--search", "merged:>=" + since[:10],
                        "--json", "number,title,mergedAt,files", "--limit", str(FIX_LIMIT)], capture_output=True, text=True)
    if p.returncode != 0:
        die("gh pr list failed: " + p.stderr[:160], 3)
    prs = json.loads(p.stdout)
    if len(prs) >= FIX_LIMIT:
        die("%d merged PRs since %s reach the list limit; pass the fix PRs with --fixes FILE" % (len(prs), since[:10]), 3)
    return [dict(pr=x["number"], title=x["title"], merged_at=x["mergedAt"], files=[f["path"] for f in x["files"]])
            for x in prs]


def cmd_regret(a):
    if not a.fixes and not a.repo:
        die("--fixes FILE or --repo OWNER/NAME is required")
    cuts = read_cuts(a.cuts, a.repo_dir)
    bug_keys = [l.strip() for l in open(a.bug_keys) if l.strip()] if a.bug_keys else []
    fixes = read_fixes(a, min([c["cut_date"] for c in cuts] or ["1970-01-01"]))
    rows = regrets(cuts, fixes, bug_keys)
    print("\t".join(["batch", "suite", "fix_pr", "title", "merged_at", "overlap", "reader_class"]))
    for r in rows:
        print("\t".join([r["batch"], r["suite"], str(r["fix_pr"]), re.sub(r"[\t\r\n]+", " ", r["title"]),
                         r["merged_at"], r["overlap"], "unread"]))
    for b in sorted({c["batch"] for c in cuts}):
        n = sum(1 for c in cuts if c["batch"] == b)
        hits = [r for r in rows if r["batch"] == b]
        print("# batch %s: %d cuts, %d with a later fix PR, %d candidate rows; a reader classes each (regret = the cut test would have caught it)"
              % (b, n, len({r["suite"] for r in hits}), len(hits)))
    return 0


def resolve_branch(head, repo_dir, memo):
    if head in memo:
        return memo[head]
    br = "?"
    if head and repo_dir:
        p = subprocess.run(["git", "-C", repo_dir, "for-each-ref", "--contains", head, "--format=%(refname:short)",
                            "refs/heads"], capture_output=True, text=True)
        names = [n for n in p.stdout.split() if n]
        pick = [n for n in names if n not in ("main", "master")] or names
        if pick:
            br = pick[0] if len(pick) == 1 else pick[0] + "+%d" % (len(pick) - 1)
    memo[head] = br
    return br


def local_reds(rows, now, days, repo_dir):
    """Red rows of the last `days` days, each with the next green run of the same suite."""
    cutoff = (now - dt.timedelta(days=days)).strftime("%Y-%m-%dT%H:%M:%SZ")
    memo, out = {}, []
    for i, r in enumerate(rows):
        if r["rc"] == 0 or r["ts"] < cutoff:
            continue
        nxt = next((x for x in rows[i + 1:] if x["suite"] == r["suite"] and x["rc"] == 0), None)
        head = r.get("head", "")
        out.append(dict(ts=r["ts"], suite=r["suite"], rc=r["rc"], head=head,
                        branch=r.get("branch") or resolve_branch(head, repo_dir, memo),
                        next_green=nxt["ts"] if nxt else "-", status="green-after" if nxt else "still-red"))
    return out


def cmd_local_reds(a):
    now = ptime(a.now) if a.now else dt.datetime.now(dt.timezone.utc)
    out = local_reds(read_ledger(local_ledger_path(a)), now, a.days, a.repo_dir)
    print("\t".join(["ts", "suite", "rc", "head", "branch", "next_green", "status"]))
    for r in out:
        print("\t".join(str(r[c]) for c in ("ts", "suite", "rc", "head", "branch", "next_green", "status")))
    print("# %d red local runs in %d days, %d followed by a green run of the same suite (evidence of a fix before push, not proof; the ledger holds runs through quiet-run.sh and run-shell-tests.sh only)"
          % (len(out), a.days, sum(1 for r in out if r["status"] == "green-after")))
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(prog="standing-table.py", description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("collect")
    c.add_argument("--state", required=True)
    c.add_argument("--since", required=True)
    c.add_argument("--until", required=True)
    c.add_argument("--repo")
    c.add_argument("--repo-dir")
    c.add_argument("--fixture")
    c.add_argument("--call-cap", type=int, default=900)
    c.add_argument("--allow-gap", action="store_true")
    c.set_defaults(fn=cmd_collect)
    t = sub.add_parser("table")
    t.add_argument("--state", required=True)
    t.add_argument("--repo-dir")
    t.add_argument("--ledger")
    t.add_argument("--out")
    t.set_defaults(fn=cmd_table)
    g = sub.add_parser("regret")
    g.add_argument("--cuts", required=True)
    g.add_argument("--fixes")
    g.add_argument("--repo")
    g.add_argument("--repo-dir")
    g.add_argument("--bug-keys")
    g.set_defaults(fn=cmd_regret)
    l = sub.add_parser("local-reds")
    l.add_argument("--ledger")
    l.add_argument("--days", type=int, default=14)
    l.add_argument("--now")
    l.add_argument("--repo-dir")
    l.set_defaults(fn=cmd_local_reds)
    a = ap.parse_args(argv)
    for k in ("since", "until"):
        if getattr(a, k, None) and not re.fullmatch(r"\d{4}-\d\d-\d\d", getattr(a, k)):
            die("--%s needs YYYY-MM-DD" % k)
    try:
        return a.fn(a)
    except (OSError, ValueError) as e:
        die("cannot read an input: %s" % e)


if __name__ == "__main__":
    sys.exit(main())
