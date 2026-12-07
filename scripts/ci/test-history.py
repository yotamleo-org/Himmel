#!/usr/bin/env python3
"""test-history.py - the standing per-suite CI test history (batch 2 of decision 1957).

Moved out of the one-off always-green.py of the low-value-tests design and made incremental: every
completed UTC day is read once, its red events are kept in a store, and the table is
rebuilt from the store, so history no longer ages out with the 14-day CI log window.

  test-history.py update    --store DIR [--since D] [--until D] [--today D] [--code DIR]
                            [--bundle DIR] [--cache DIR] [--call-cap N] [--plan-only]
  test-history.py table     --store DIR [--code DIR] [--out DIR]
  test-history.py regret    --cuts FILE [--code DIR] [--ref REF] [--bug-tickets FILE]
                            [--verdicts FILE] [--out DIR]
  test-history.py local-red record --store DIR --head SHA --from FILE [--branch NAME]
  test-history.py local-red sweep  --store DIR [--dir DIR]

update   Reads the CI runs of each missing completed day (default: the last 14), the logs
         of failed suite jobs, and sorts each red event by what happened next (the
         12-06 method, spec section 3). An event with no later push yet stays pending
         and is re-sorted by every later update. Live mode calls read-only `gh api`;
         --bundle DIR reads a recorded bundle and calls nothing.
table    Rebuilds suites.tsv (one row per suite), always-green.tsv and window.json from
         the store, the code checkout (tiers, seconds, trust list, git history) and the
         local-red log.
regret   Lists every later fix on --ref that touches a product file a cut was about
         (spec section 8, "regrets"), and with --verdicts counts regrets per batch;
         more than 2 in one batch exits 3 (the next batch stops until the operator rules).
local-red  Records suites that were red on a worker's machine before push. It reads the
         pre-push record the fast-local step already writes
         (<git-common-dir>/fast-local/<head>.tsv); it changes no hook and no gate.

The store is a plain directory (default $HIMMEL_TEST_HISTORY_DIR, else
~/.himmel/state/test-history): runs/<day>.json (a day is done once written),
events.jsonl, local-red.jsonl, out/. Persisting it between nightly runs is the
caller's job (a station cron or a state-repo checkout).

Exit codes: 0 ok; 2 usage or unreadable input; 3 regret stop (a batch over 2 regrets).
Python standard library only. Run it with python3 -I.
"""
import argparse
import collections
import datetime as dt
import hashlib
import json
import os
import re
import socket
import subprocess
import sys
import time

REPO = "yotamleo-org/Himmel"
FAILING = ("failure", "timed_out")
SUITE_FAMILIES = ("shell-unit-shard", "node-suites", "bun-suites", "lanes-and-trust-suites", "guardrail-matrices", "claude-startup")
LOCAL_RED = ("fail", "flaky", "timeout")
LOGGED_LOCAL = LOCAL_RED + ("pre-existing-base-fail",)
STOP_AFTER = 2
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


class Usage(Exception):
    pass


def log(*a):
    print(time.strftime("%H:%M:%S"), *a, file=sys.stderr, flush=True)


def pdate(s):
    try:
        return dt.date.fromisoformat(s)
    except (TypeError, ValueError):
        raise Usage("not a YYYY-MM-DD date: %r" % (s,))


def ptime(s):
    return dt.datetime.fromisoformat(s.replace("Z", "+00:00"))


def write_atomic(path, text):
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    tmp = "%s.tmp.%d" % (path, os.getpid())
    with open(tmp, "w") as f:
        f.write(text)
    os.replace(tmp, path)


def write_tsv(path, cols, rows):
    out = ["\t".join(cols)]
    for r in rows:
        out.append("\t".join(re.sub(r"[\t\r\n]+", " ", str(r.get(c, ""))) for c in cols))
    write_atomic(path, "\n".join(out) + "\n")


def read_tsv(path):
    """-> (header or None, rows as lists); '#' lines and blanks skipped."""
    rows = []
    with open(path, errors="replace") as f:
        for l in f:
            l = l.rstrip("\n")
            if l.strip() and not l.startswith("#"):
                rows.append(l.split("\t"))
    return rows


def git(code, *args):
    p = subprocess.run(["git", "-C", code] + list(args), capture_output=True, text=True, errors="replace")
    return p.returncode, p.stdout


class BundleSource:
    """A recorded CI bundle: th-runs.json, th-jobs.json, th-logs/<job id>.txt, th-prs.json, th-compare.json, th-branches.json."""

    calls = 0

    def __init__(self, d):
        def load(name, default):
            p = os.path.join(d, name)
            if not os.path.isfile(p):
                return default
            with open(p) as f:
                return json.load(f)

        self.d = d
        self._runs = load("th-runs.json", {"pr": [], "main": []})
        self._jobs = load("th-jobs.json", {})
        self._prs = load("th-prs.json", {})
        self._cmp = load("th-compare.json", {})
        self._br = load("th-branches.json", {})

    def runs(self, kind, day):
        return [r for r in self._runs.get(kind, []) if r["created"][:10] == day]

    def jobs(self, rid):
        return self._jobs.get(str(rid))

    def log(self, jid):
        p = os.path.join(self.d, "th-logs", "%d.txt" % jid)
        return open(p, errors="replace").read() if os.path.isfile(p) else None

    def pr(self, n):
        x = self._prs.get(str(n))
        return (("yes" if x.get("merged") else "no"), set(x["files"])) if x else ("?", None)

    def compare(self, a, b):
        x = self._cmp.get("%s...%s" % (a, b))
        return set(x) if x is not None else None

    def pr_for_branch(self, br):
        return self._br.get(br)


class GhSource:
    """Live read-only `gh api`, optionally cached on disk by endpoint."""

    def __init__(self, cache, call_cap):
        self.cache = cache
        self.call_cap = call_cap
        self.calls = 0
        self.remaining = None
        self.reset = 0
        self.since_check = 999
        if cache:
            os.makedirs(cache, exist_ok=True)

    def _rate(self):
        p = subprocess.run(["gh", "api", "rate_limit", "--jq", ".resources.core"], capture_output=True, text=True)
        try:
            j = json.loads(p.stdout)
            self.remaining, self.reset = j["remaining"], j["reset"]
        except Exception:
            self.remaining, self.reset = 5000, 0
        self.since_check = 0

    def _guard(self):
        if self.remaining is None or self.since_check >= 40:
            self._rate()
        while self.remaining < 1200:
            wait = max(30, self.reset - time.time() + 5)
            log("rate low (%s); sleeping %ds" % (self.remaining, wait))
            time.sleep(wait)
            self._rate()

    def get(self, endpoint, raw=False):
        path = None
        if self.cache:
            path = os.path.join(self.cache, hashlib.sha1(endpoint.encode()).hexdigest() + (".txt" if raw else ".json"))
            if os.path.exists(path):
                txt = open(path, errors="replace").read()
                return txt if raw else json.loads(txt)
        if self.calls >= self.call_cap:
            raise Usage("call cap %d reached; use a shorter window" % self.call_cap)
        for attempt in range(5):
            self._guard()
            p = subprocess.run(["gh", "api", "--allow-escape-sequences", endpoint], capture_output=True, text=True)
            self.remaining -= 1
            self.since_check += 1
            self.calls += 1
            if p.returncode == 0:
                if path:
                    open(path, "w").write(p.stdout)
                return p.stdout if raw else json.loads(p.stdout)
            err = p.stderr + p.stdout
            m = re.search(r"HTTP (\d{3})", err)
            code = int(m.group(1)) if m else 0
            if code in (404, 410, 422):
                return None
            log("gh error %s on %s: %s" % (code, endpoint, err[:120].replace("\n", " ")))
            time.sleep(20 * (attempt + 1) if code in (403, 429) else 8)
        return None

    @staticmethod
    def _slim(r):
        prs = r.get("pull_requests") or []
        return dict(id=r["id"], attempt=r.get("run_attempt", 1), branch=r.get("head_branch"), sha=r["head_sha"],
                    pr=prs[0]["number"] if prs else None, status=r["status"], conclusion=r["conclusion"],
                    created=r["created_at"], updated=r["updated_at"], event=r["event"])

    def _list(self, event, lo, hi, depth=0):
        base = "repos/%s/actions/workflows/ci.yml/runs?per_page=100&event=%s&created=%s..%s" % (REPO, event, lo, hi)
        first = self.get(base + "&page=1")
        if not first or "workflow_runs" not in first:
            return []
        total = first.get("total_count", 0)
        if total > 1000 and depth < 6:
            a, b = ptime(lo), ptime(hi)
            mid = a + (b - a) / 2
            f = "%Y-%m-%dT%H:%M:%SZ"
            return self._list(event, lo, mid.strftime(f), depth + 1) + self._list(event, (mid + dt.timedelta(seconds=1)).strftime(f), hi, depth + 1)
        runs = list(first["workflow_runs"])
        page = 2
        while len(runs) < total and page <= 10:
            r = self.get(base + "&page=%d" % page)
            if not r or not r.get("workflow_runs"):
                break
            runs += r["workflow_runs"]
            page += 1
        return runs

    def runs(self, kind, day):
        lo, hi = day + "T00:00:00Z", day + "T23:59:59Z"
        if kind == "pr":
            return [self._slim(r) for r in self._list("pull_request", lo, hi)]
        out = []
        for ev in ("schedule", "workflow_dispatch", "push"):
            out += [self._slim(r) for r in self._list(ev, lo, hi) if r.get("head_branch") == "main"]
        return out

    def jobs(self, rid):
        base = "repos/%s/actions/runs/%d/jobs?per_page=100&filter=all" % (REPO, rid)
        j = self.get(base + "&page=1")
        if not j or "jobs" not in j:
            return None
        jobs = list(j["jobs"])
        page = 2
        while len(jobs) < j.get("total_count", 0) and page <= 5:
            x = self.get(base + "&page=%d" % page)
            if not x or not x.get("jobs"):
                break
            jobs += x["jobs"]
            page += 1
        return [dict(id=x["id"], name=x["name"], conclusion=x["conclusion"], attempt=x.get("run_attempt", 1),
                     url=x.get("html_url", ""), run_id=rid) for x in jobs]

    def log(self, jid):
        return self.get("repos/%s/actions/jobs/%d/logs" % (REPO, jid), raw=True)

    def pr(self, n):
        p = self.get("repos/%s/pulls/%d" % (REPO, n))
        merged = "yes" if p and p.get("merged") else ("no" if p else "?")
        files, page = set(), 1
        while True:
            f = self.get("repos/%s/pulls/%d/files?per_page=100&page=%d" % (REPO, n, page))
            if not isinstance(f, list):
                return merged, None
            for x in f:
                files.add(x["filename"])
                if x.get("previous_filename"):
                    files.add(x["previous_filename"])
            if len(f) < 100 or page >= 30:
                return merged, files
            page += 1

    def compare(self, a, b):
        files, page = set(), 1
        while True:
            c = self.get("repos/%s/compare/%s...%s?per_page=100&page=%d" % (REPO, a, b, page))
            if not isinstance(c, dict) or "files" not in c:
                return None
            for x in c["files"]:
                files.add(x["filename"])
                if x.get("previous_filename"):
                    files.add(x["previous_filename"])
            if len(c["files"]) < 100 or page >= 10:
                return files
            page += 1

    def pr_for_branch(self, br):
        x = self.get("repos/%s/pulls?head=%s:%s&state=all&per_page=5" % (REPO, REPO.split("/")[0], br))
        return max(p["number"] for p in x) if isinstance(x, list) and x else None


TS = re.compile(r"^\d{4}-\d\d-\d\dT[\d:.]+Z ")
ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")
CASE = re.compile(r"^\s*(not ok|FAIL|\[FAIL\])")
FILEPAT = re.compile(r"((?:[\w@.\-]+/)*[\w@.\-]+\.(?:test|spec)\.(?:ts|tsx|js|jsx|mjs|cjs|mts)|(?:[\w.\-]+/)*(?:test[_-][\w.\-]+\.py|[\w.\-]+_test\.py))")
FAILHINT = re.compile(r"FAIL|\(fail\)|✗|✖|✕|×|not ok|test at |❯ ")


def clean(txt):
    return [ANSI.sub("", TS.sub("", l, 1)).rstrip("\r") for l in txt.splitlines()]


def short(s):
    return re.sub(r"[\t\r\n]+", " ", s.strip())[:160]


def parse_log(lines):
    """Shell shard log -> {suite: (kind fail|cap|flake, [cases])}."""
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
    """JS/TS/Python job log -> ([test file tokens], [first failing case lines])."""
    toks = collections.OrderedDict()
    cur = None
    cases = []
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
    if name == "bun-suites (ubuntu-latest)":
        return "bun-suites-rollup"
    if name.startswith(("github.event_name", "needs.")):
        return "unevaluated"
    return re.sub(r"\s*\(.*\)\s*$", "", name).strip()


JSPAT = re.compile(r"\.test\.(ts|mjs|js|cjs)$")
PYPAT = re.compile(r"(^|/)(test_[^/]*\.py|test-[^/]*\.py|[^/]*_test\.py)$")
SHPAT = re.compile(r"(^|/)test-[^/]*\.sh$")


def is_test_file(p):
    parts = p.split("/")
    if any(x in ("fixtures", "__fixtures__", "testdata") for x in parts[:-1]):
        return True
    return bool(SHPAT.search(p) or JSPAT.search(p) or PYPAT.search(p) or parts[-1].startswith("testlib-"))


def universe_of(code):
    """Tracked test files of the code checkout: path -> sh|js|py."""
    rc, out = git(code, "ls-files")
    uni = {}
    for p in out.splitlines():
        if any(x in p for x in ("/node_modules/", "/vendor/", "/fixtures/")) or p.startswith(("node_modules/", "vendor/", "fixtures/")):
            continue
        if SHPAT.search(p):
            uni[p] = "sh"
        elif JSPAT.search(p):
            uni[p] = "js"
        elif PYPAT.search(p):
            uni[p] = "py"
    return uni


def resolve(tok, jobname, by_base):
    tok = re.sub(r"^file://", "", tok)
    tok = re.sub(r"^.*?/work/Himmel/Himmel/", "", tok)
    tok = tok.lstrip("./")
    cands = [p for p in by_base.get(os.path.basename(tok), []) if p == tok or p.endswith("/" + tok) or tok.endswith("/" + p)]
    if len(cands) > 1:
        words = [w for w in re.findall(r"[\w.-]+", jobname)[1:] if len(w) > 2]
        c2 = [p for p in cands if any(w in p for w in words)]
        if c2:
            cands = c2
    return cands[0] if cands else tok


class Store:
    def __init__(self, d):
        self.d = d
        self.events_path = os.path.join(d, "events.jsonl")
        self.local_path = os.path.join(d, "local-red.jsonl")

    def done_days(self):
        p = os.path.join(self.d, "runs")
        return sorted(f[:-5] for f in os.listdir(p) if re.match(r"^\d{4}-\d\d-\d\d\.json$", f)) if os.path.isdir(p) else []

    def load_runs(self):
        runs = {}
        for day in self.done_days():
            for r in json.load(open(os.path.join(self.d, "runs", day + ".json"))):
                runs[r["id"]] = r
        return runs

    def save_day(self, day, runs):
        write_atomic(os.path.join(self.d, "runs", day + ".json"), json.dumps(sorted(runs, key=lambda r: r["id"]), sort_keys=True, separators=(",", ":")))

    def load_events(self):
        ev = {}
        if os.path.isfile(self.events_path):
            for l in open(self.events_path):
                if l.strip():
                    e = json.loads(l)
                    ev[e["key"]] = e
        return ev

    def save_events(self, events):
        write_atomic(self.events_path, "".join(json.dumps(events[k], sort_keys=True, separators=(",", ":")) + "\n" for k in sorted(events)))

    def load_local(self):
        out = []
        if os.path.isfile(self.local_path):
            for l in open(self.local_path):
                if l.strip():
                    out.append(json.loads(l))
        return out


def store_dir(a):
    d = a.store or os.environ.get("HIMMEL_TEST_HISTORY_DIR") or os.path.join(os.path.expanduser("~"), ".himmel", "state", "test-history")
    return Store(d)


Occ = collections.namedtuple("Occ", "where pr sha run_id attempt family jobname suite kind cases url created")
PENDING = ("", "no-next-push", "compare-failed")


class Updater:
    def __init__(self, src, store, code):
        self.src, self.store, self.code = src, store, code
        self.uni = universe_of(code)
        self.by_base = collections.defaultdict(list)
        for p in self.uni:
            self.by_base[os.path.basename(p)].append(p)
        self.runs = store.load_runs()
        self.events = store.load_events()
        self.jobs = {}
        self.pr_cache = {}
        self.cmp_cache = {}
        self.gaps = []

    def recover_prs(self):
        branch_pr = collections.defaultdict(set)
        for r in self.runs.values():
            if r["pr"]:
                branch_pr[r["branch"]].add(r["pr"])
        for br in sorted({r["branch"] for r in self.runs.values() if r["event"] == "pull_request" and not r["pr"]}):
            if not branch_pr.get(br):
                n = self.src.pr_for_branch(br)
                if n:
                    branch_pr[br].add(n)
        for r in self.runs.values():
            if r["event"] == "pull_request" and not r["pr"] and branch_pr.get(r["branch"]):
                r["pr"] = max(branch_pr[r["branch"]])

    def heads(self):
        h = collections.defaultdict(dict)
        for r in self.runs.values():
            key = r["pr"] if r["pr"] else "branch:" + str(r["branch"])
            c = h[key].get(r["sha"])
            if c is None or r["created"] < c:
                h[key][r["sha"]] = r["created"]
        return h

    def success_index(self):
        idx = collections.defaultdict(list)
        for r in self.runs.values():
            if r["status"] == "completed" and r["conclusion"] == "success":
                idx[r["sha"]].append((r["id"], 10 ** 6, None))
        for rid, js in self.jobs.items():
            run = self.runs.get(rid)
            if run is None or not js:
                continue
            for j in js:
                if j["conclusion"] == "success":
                    idx[run["sha"]].append((rid, j["attempt"], j["name"]))
        return idx

    def occurrences(self, run, where):
        occs = []
        js = self.src.jobs(run["id"])
        self.jobs[run["id"]] = js
        if js is None:
            self.gaps.append("jobs missing for run %d" % run["id"])
            return occs
        for job in js:
            if job["conclusion"] not in FAILING:
                continue
            fam = family(job["name"])
            if fam not in SUITE_FAMILIES:
                continue
            if fam == "shell-unit-shard" and "ubuntu" not in job["name"]:
                continue
            base = dict(where=where, pr=run["pr"], sha=run["sha"], run_id=run["id"], attempt=job["attempt"], family=fam,
                        jobname=job["name"], url=job["url"], created=run["created"])
            txt = self.src.log(job["id"])
            if txt is None:
                occs.append(Occ(suite="?", kind="infra", cases=["log missing"], **base))
                continue
            lines = clean(txt)
            res = parse_log(lines)
            real = {s: v for s, v in res.items() if v[0] in ("fail", "cap")}
            if fam != "shell-unit-shard" and not real:
                toks, cases = parse_other(lines)
                for t in toks:
                    real[resolve(t, job["name"], self.by_base)] = ("fail", cases)
                if not toks:
                    real["?"] = ("fail", cases)
                    res["?"] = real["?"]
            for s, (kind, cases) in res.items():
                occs.append(Occ(suite=s, kind=kind, cases=cases, **base))
            for s, (kind, cases) in real.items():
                if s not in res:
                    occs.append(Occ(suite=s, kind=kind, cases=cases, **base))
            if not real and fam == "shell-unit-shard":
                occs.append(Occ(suite="?", kind="infra", cases=[], **base))
        return occs

    def reran(self, o, idx):
        for rid, att, name in idx.get(o.sha, []):
            if name is not None and name != o.jobname:
                continue
            if name is None and rid == o.run_id:
                run = self.runs.get(rid)
                if run and o.attempt < run["attempt"]:
                    return True
                continue
            if rid > o.run_id or (rid == o.run_id and att > o.attempt):
                return True
        return False

    def new_events(self, occs):
        idx = self.success_index()
        groups = collections.OrderedDict()
        for o in occs:
            k = ("main", o.run_id, o.suite, o.jobname if o.suite == "?" else "") if o.where == "main" else \
                ("pr", o.pr, o.sha, o.suite, o.jobname if o.suite == "?" else "")
            groups.setdefault(k, []).append(o)
        out = []
        for k, os_ in groups.items():
            first = sorted(os_, key=lambda o: (o.run_id, o.attempt))[0]
            kinds = {o.kind for o in os_}
            ev = dict(key="|".join(str(x) for x in k), where=first.where, pr=first.pr if first.pr else "?", head_sha=first.sha,
                      run_id=first.run_id, job_family=first.family, job_name="; ".join(sorted({o.jobname for o in os_})),
                      suite=first.suite, outcome="", next_sha="", own_nontest_files_changed="", own_test_files_changed="",
                      pr_merged="?", created_at=first.created, cases=next((o.cases for o in os_ if o.cases), []), job_url=first.url)
            if first.where == "main":
                ev["outcome"] = "flake" if kinds == {"flake"} else ("infra" if kinds == {"infra"} else "main-red-sweep")
            else:
                real = [o for o in os_ if o.kind in ("fail", "infra")]
                if not real:
                    ev["outcome"] = "flake"
                elif all(self.reran(o, idx) for o in real):
                    ev["outcome"] = "rerun"
                elif kinds == {"infra"}:
                    ev["outcome"] = "infra"
            out.append(ev)
        return out

    def get_pr(self, n):
        if n not in self.pr_cache:
            self.pr_cache[n] = self.src.pr(n)
        return self.pr_cache[n]

    def get_cmp(self, a, b):
        if (a, b) not in self.cmp_cache:
            self.cmp_cache[(a, b)] = self.src.compare(a, b)
        return self.cmp_cache[(a, b)]

    def resolve_pending(self):
        """Rule 4: what changed in the next push of the PR, for every event still unsorted."""
        heads = self.heads()
        n = 0
        for ev in self.events.values():
            if ev["where"] != "pr" or ev["outcome"] not in PENDING:
                continue
            pr = ev["pr"]
            key = pr if pr != "?" else "branch:" + str(self.runs.get(ev["run_id"], {}).get("branch"))
            order = [h for h, _ in sorted(heads.get(key, {}).items(), key=lambda kv: kv[1])]
            nxt = order[order.index(ev["head_sha"]) + 1] if ev["head_sha"] in order and order.index(ev["head_sha"]) + 1 < len(order) else None
            final = None
            if pr != "?":
                ev["pr_merged"], final = self.get_pr(pr)
            if nxt is None:
                ev["outcome"] = "no-next-push"
                continue
            ev["next_sha"] = nxt
            changed = self.get_cmp(ev["head_sha"], nxt)
            if changed is None:
                ev["outcome"] = "compare-failed"
                continue
            own = changed & final if final is not None else changed
            nt = [f for f in own if not is_test_file(f)]
            te = [f for f in own if is_test_file(f)]
            ev["own_nontest_files_changed"], ev["own_test_files_changed"] = len(nt), len(te)
            ev["outcome"] = "catch-candidate" if nt else ("test-only" if te else "main-red")
            n += 1
        return n


def cmd_update(a):
    store = store_dir(a)
    today = pdate(a.today) if a.today else dt.datetime.now(dt.timezone.utc).date()
    until = min(pdate(a.until) if a.until else today, today - dt.timedelta(days=1))
    since = pdate(a.since) if a.since else until - dt.timedelta(days=13)
    done = set(store.done_days())
    todo = []
    d = since
    while d <= until:
        if d.isoformat() not in done:
            todo.append(d.isoformat())
        d += dt.timedelta(days=1)
    src = BundleSource(a.bundle) if a.bundle else GhSource(a.cache, a.call_cap)
    code = os.path.abspath(a.code or ROOT)
    up = Updater(src, store, code)
    log("days to fetch:", len(todo), todo[:1], todo[-1:])
    day_runs = {}
    for day in todo:
        runs = src.runs("pr", day) + src.runs("main", day)
        day_runs[day] = runs
        for r in runs:
            up.runs[r["id"]] = r
    if a.plan_only:
        print("days_to_fetch=%d runs_listed=%d api_calls=%d" % (len(todo), sum(len(v) for v in day_runs.values()), src.calls))
        return 0
    up.recover_prs()
    for day in todo:
        occs, skipped = [], 0
        for r in day_runs[day]:
            if r["status"] != "completed":
                skipped += 1
                continue
            where = "pr" if r["event"] == "pull_request" else "main"
            if r["conclusion"] not in ("success", "skipped") or (r["conclusion"] == "success" and r["attempt"] > 1):
                occs += up.occurrences(up.runs[r["id"]], where)
        if skipped:
            up.gaps.append("%s: %d runs not completed at the end of the day were skipped" % (day, skipped))
        for ev in up.new_events(occs):
            up.events.setdefault(ev["key"], ev)
        up.resolve_pending()
        store.save_events(up.events)
        store.save_day(day, [up.runs[r["id"]] for r in day_runs[day]])
    up.resolve_pending()
    store.save_events(up.events)
    for g in up.gaps:
        log("gap:", g)
    print("days_fetched=%d events=%d api_calls=%d" % (len(todo), len(up.events), src.calls))
    build_table(store, code, a.out or os.path.join(store.d, "out"))
    return 0


COLS = ["suite", "lang", "in_tree", "tier", "tier_reason", "seconds", "trust_path", "added", "commits", "fix_commits", "lines",
        "days_covered", "fail_events", "catch_candidates", "test_only", "rerun", "flake", "main_red", "no_next_push",
        "pending", "main_sweep_red", "last_fail", "local_red", "local_red_heads", "local_red_last"]


def read_table(code, rel):
    p = os.path.join(code, rel)
    rows = {}
    if os.path.isfile(p):
        for f in read_tsv(p):
            if len(f) >= 2:
                rows[f[0]] = f
    return rows


def build_table(store, code, out):
    events = store.load_events()
    local = store.load_local()
    days = store.done_days()
    uni = universe_of(code)
    tiers = {k: (v[1], v[2] if len(v) > 2 else "") for k, v in read_table(code, "scripts/ci/suite-tiers.tsv").items()}
    durs = {k: int(v[1]) for k, v in read_table(code, "scripts/ci/suite-durations.tsv").items() if v[1].strip().isdigit()}
    trust = []
    tp = os.path.join(code, "scripts/ci/ci-trust-paths.txt")
    if os.path.isfile(tp):
        for l in open(tp):
            l = l.strip()
            if l and not l.startswith("#"):
                try:
                    trust.append(re.compile(l))
                except re.error:
                    pass
    rc, tracked_out = git(code, "ls-files")
    tracked = tracked_out.splitlines()
    dir_index = collections.defaultdict(list)
    for f in tracked:
        dir_index[os.path.dirname(f)].append(f)

    def trust_match(p):
        return any(rx.search(p) for rx in trust)

    def trust_of(p):
        if trust_match(p):
            return "path"
        d, b = os.path.split(p)
        name = None
        for rx in (r"^test[-_](.+?)(\.[^.]+)?$", r"^(.+?)\.test\.\w+$", r"^(.+?)_test\.py$"):
            m = re.match(rx, b)
            if m:
                name = m.group(1)
                break
        if not name:
            return "no"
        for n in range(len(name), 0, -1):
            pre = name[:n]
            hit = sorted(f for f in dir_index.get(d, []) if not is_test_file(f) and (os.path.basename(f) == pre or os.path.basename(f).startswith(pre + ".")))
            if hit:
                for f in hit:
                    if trust_match(f):
                        return "sibling:" + f
                return "no"
        return "no"

    rc, gl = git(code, "log", "--no-renames", "--name-status", "--format=%x01%H%x09%ad%x09%s", "--date=short")
    added, commits, fixes = {}, collections.Counter(), collections.Counter()
    for chunk in gl.split("\x01")[1:]:
        ls = chunk.split("\n")
        date, subj = (ls[0].split("\t", 2) + ["", ""])[1:3]
        for l in ls[1:]:
            if not l.strip():
                continue
            parts = l.split("\t")
            commits[parts[-1]] += 1
            if subj.startswith("fix"):
                fixes[parts[-1]] += 1
            if parts[0].startswith("A"):
                added[parts[-1]] = date

    agg = collections.defaultdict(collections.Counter)
    last_fail = {}
    keymap = {"catch-candidate": "catch_candidates", "test-only": "test_only", "rerun": "rerun", "flake": "flake",
              "main-red": "main_red", "no-next-push": "no_next_push", "main-red-sweep": "main_sweep_red"}
    for ev in events.values():
        s = ev["suite"]
        if s == "?":
            continue
        agg[s]["fail_events"] += 1
        k = keymap.get(ev["outcome"])
        if k:
            agg[s][k] += 1
        if ev["outcome"] in PENDING:
            agg[s]["pending"] += 1
        last_fail[s] = max(last_fail.get(s, ""), ev["created_at"][:10])
    lr_n = collections.Counter()
    lr_heads = collections.defaultdict(set)
    lr_last = {}
    for e in local:
        if e["outcome"] in LOCAL_RED:
            lr_n[e["suite"]] += 1
            lr_heads[e["suite"]].add(e["head"])
            lr_last[e["suite"]] = max(lr_last.get(e["suite"], ""), e["ts"][:10])

    names = sorted(set(uni) | set(agg) | set(lr_n))
    rows = []
    for s in names:
        intree = s in uni
        lang = uni.get(s) or ("sh" if s.endswith(".sh") else "py" if s.endswith(".py") else "js")
        t, tr = tiers.get(s, ("unlisted", "")) if lang == "sh" else ("n/a", "")
        lines = ""
        fp = os.path.join(code, s)
        if intree and os.path.isfile(fp):
            lines = len(open(fp, errors="replace").read().splitlines())
        a = agg.get(s, collections.Counter())
        rows.append(dict(suite=s, lang=lang, in_tree="yes" if intree else "no", tier=t, tier_reason=tr, seconds=durs.get(s, ""),
                         trust_path=trust_of(s) if intree else "?", added=added.get(s, ""), commits=commits.get(s, 0),
                         fix_commits=fixes.get(s, 0), lines=lines, days_covered=len(days), fail_events=a["fail_events"],
                         catch_candidates=a["catch_candidates"], test_only=a["test_only"], rerun=a["rerun"], flake=a["flake"],
                         main_red=a["main_red"], no_next_push=a["no_next_push"], pending=a["pending"],
                         main_sweep_red=a["main_sweep_red"], last_fail=last_fail.get(s, ""), local_red=lr_n.get(s, 0),
                         local_red_heads=len(lr_heads.get(s, ())), local_red_last=lr_last.get(s, "")))
    write_tsv(os.path.join(out, "suites.tsv"), COLS, rows)
    green = sorted([r for r in rows if r["catch_candidates"] == 0 and r["in_tree"] == "yes"],
                   key=lambda r: (-(r["seconds"] if r["seconds"] != "" else -1), r["suite"]))
    write_tsv(os.path.join(out, "always-green.tsv"), COLS, green)
    win = dict(first_day=days[0] if days else "", last_day=days[-1] if days else "", days_covered=len(days), events=len(events),
               events_by_outcome=dict(sorted(collections.Counter(e["outcome"] for e in events.values()).items())),
               suites_in_tree=len(uni), always_green=len(green), local_red_records=len(local))
    write_atomic(os.path.join(out, "window.json"), json.dumps(win, indent=1, sort_keys=True) + "\n")
    return win


def cmd_table(a):
    store = store_dir(a)
    build_table(store, os.path.abspath(a.code or ROOT), a.out or os.path.join(store.d, "out"))
    print("table written to %s" % (a.out or os.path.join(store.d, "out")))
    return 0


FIX_TITLE = re.compile(r"^fix(\([^)]*\))?!?:")
PR_NUM = re.compile(r"\(#(\d+)\)\s*$")
TOKEN = re.compile(r"[A-Za-z0-9_./~$-]+")


def names_in(text, tracked, by_base):
    """Product (non-test) tracked files a piece of text names, by path or by unique file name."""
    hits = set()
    for tok in TOKEN.findall(text):
        t = tok.lstrip("./")
        cand = None
        parts = t.split("/")
        for i in range(len(parts)):
            p = "/".join(parts[i:])
            if p in tracked:
                cand = p
                break
        if cand is None and "." in os.path.basename(t):
            same = by_base.get(os.path.basename(t), [])
            if len(same) == 1:
                cand = same[0]
        if cand and not is_test_file(cand):
            hits.add(cand)
    return hits


def cmd_regret(a):
    code = os.path.abspath(a.code or ROOT)
    out = a.out or os.path.join(os.getcwd(), "regret")
    if not os.path.isfile(a.cuts):
        raise Usage("cannot read the cuts file: %s" % a.cuts)
    cuts = []
    for f in read_tsv(a.cuts):
        if f[0] == "batch":
            continue
        f = (f + [""] * 7)[:7]
        cuts.append(dict(zip(("batch", "cut_date", "suite", "kind", "label", "products", "cut_commit"), f)))
    bugs = set()
    if a.bug_tickets:
        if not os.path.isfile(a.bug_tickets):
            raise Usage("cannot read the bug tickets file: %s" % a.bug_tickets)
        bugs = {l.strip() for l in open(a.bug_tickets) if l.strip() and not l.startswith("#")}
    rc, out_ls = git(code, "ls-files")
    tracked = set(out_ls.splitlines())
    by_base = collections.defaultdict(list)
    for p in tracked:
        by_base[os.path.basename(p)].append(p)
    rc, ref_sha = git(code, "rev-parse", "--verify", "--quiet", a.ref + "^{commit}")
    if rc != 0:
        raise Usage("--ref does not resolve to a commit: %s" % a.ref)
    rc, gl = git(code, "log", "--first-parent", "--no-renames", "--name-only", "--format=%x01%H%x09%cs%x09%s", a.ref)
    history = []
    for chunk in gl.split("\x01")[1:]:
        ls = chunk.split("\n")
        sha, date, subj = (ls[0].split("\t", 2) + ["", ""])[:3]
        history.append((sha, date, subj, {l for l in ls[1:] if l.strip()}))
    order = {h[0]: i for i, h in enumerate(history)}

    cand_rows, no_products = [], []
    for c in cuts:
        products = {p for p in re.split(r"[\s,]+", c["products"]) if p}
        text = ""
        if c["cut_commit"]:
            rc, text = git(code, "show", "%s^:%s" % (c["cut_commit"], c["suite"]))
            if rc != 0:
                text = ""
        if not products and text:
            if c["kind"] == "row" and c["label"]:
                rows = "\n".join(l for l in text.splitlines() if c["label"] in l)
                products = names_in(rows, tracked, by_base)
            if not products:
                products = names_in(text, tracked, by_base)
        if not products:
            no_products.append(c)
            continue
        cut_idx = None
        if c["cut_commit"]:
            rc, full = git(code, "rev-parse", "--verify", "--quiet", c["cut_commit"] + "^{commit}")
            cut_idx = order.get(full.strip())
        for sha, date, subj, files in history:
            later = (order[sha] < cut_idx) if cut_idx is not None else (date > c["cut_date"])
            if not later:
                continue
            ticket = next((t for t in re.findall(r"[A-Z][A-Z0-9]+-\d+", subj) if t in bugs), "")
            how = "fix-title" if FIX_TITLE.match(subj) else ("bug-ticket" if ticket else "")
            if not how:
                continue
            m = PR_NUM.search(subj)
            for p in sorted(products & files):
                cand_rows.append(dict(batch=c["batch"], suite=c["suite"], kind=c["kind"], label=c["label"], product_file=p,
                                      fix_commit=sha, fix_pr=m.group(1) if m else "", fix_date=date, subject=subj, matched_by=how))
    ccols = ["batch", "suite", "kind", "label", "product_file", "fix_commit", "fix_pr", "fix_date", "subject", "matched_by"]
    write_tsv(os.path.join(out, "regret-candidates.tsv"), ccols, cand_rows)
    write_tsv(os.path.join(out, "no-products.tsv"), ["batch", "suite", "kind", "label", "cut_date"], no_products)

    verdicts = {}
    if a.verdicts:
        if not os.path.isfile(a.verdicts):
            raise Usage("cannot read the verdicts file: %s" % a.verdicts)
        for f in read_tsv(a.verdicts):
            if len(f) < 3 or f[0] == "batch":
                continue
            if f[2] not in ("yes", "no"):
                raise Usage("verdict must be yes or no: %r" % f[2])
            full = [r["fix_commit"] for r in cand_rows if r["batch"] == f[0] and r["fix_commit"].startswith(f[1]) and len(f[1]) >= 7]
            if not full:
                raise Usage("verdict names no candidate fix of batch %s: %s" % (f[0], f[1]))
            for sha in set(full):
                verdicts[(f[0], sha)] = f[2]
    batches = sorted({c["batch"] for c in cuts})
    count_rows, stops = [], []
    for b in batches:
        fixes = {r["fix_commit"] for r in cand_rows if r["batch"] == b}
        read = {s for s in fixes if (b, s) in verdicts}
        regrets = {s for s in read if verdicts[(b, s)] == "yes"}
        stop = len(regrets) > STOP_AFTER
        if stop:
            stops.append(b)
        count_rows.append(dict(batch=b, cuts=sum(1 for c in cuts if c["batch"] == b), no_product_cuts=sum(1 for c in no_products if c["batch"] == b),
                               candidates=len(fixes), read=len(read), regrets=len(regrets), unread=len(fixes) - len(read), stop="yes" if stop else "no"))
    write_tsv(os.path.join(out, "regret-counts.tsv"), ["batch", "cuts", "no_product_cuts", "candidates", "read", "regrets", "unread", "stop"], count_rows)
    print("cuts=%d candidates=%d no_product_cuts=%d" % (len(cuts), len(cand_rows), len(no_products)))
    for b in stops:
        print("STOP: batch %s has more than %d regrets; the next batch waits for the operator's ruling" % (b, STOP_AFTER), file=sys.stderr)
    return 3 if stops else 0


SUITE_ROW = re.compile(r"(^|/)test-[^/]+\.sh$")
HEX = re.compile(r"^[0-9a-f]{40}$|^[0-9a-f]{64}$")


def record_local(store, head, branch, path):
    """Append the red rows of one fast-local record; dedupe on (head, suite, outcome)."""
    if not HEX.match(head):
        raise Usage("--head must be a full lowercase hex commit id")
    seen = {(e["head"], e["suite"], e["outcome"]) for e in store.load_local()}
    new, bad, host = [], 0, socket.gethostname() or "unknown"
    now = dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    for l in open(path, errors="replace"):
        l = l.rstrip("\n")
        if not l.strip() or l.startswith("#"):
            continue
        f = l.split("\t")
        if not SUITE_ROW.search(f[0]):
            continue
        if len(f) < 3:
            bad += 1
            continue
        suite, outcome, detail = f[0], f[1], f[2]
        if outcome not in LOGGED_LOCAL or (head, suite, outcome) in seen:
            continue
        seen.add((head, suite, outcome))
        new.append(dict(v=1, ts=now, host=host, head=head, branch=branch or "", suite=suite, outcome=outcome, detail=short(detail)))
    if new:
        os.makedirs(store.d, exist_ok=True)
        with open(store.local_path, "a") as f:
            for e in new:
                f.write(json.dumps(e, sort_keys=True, separators=(",", ":")) + "\n")
    return len(new), bad


def cmd_local_red(a):
    store = store_dir(a)
    if a.action == "record":
        if not a.head or not a.src:
            raise Usage("local-red record needs --head and --from")
        if not os.path.isfile(a.src) or os.path.islink(a.src):
            raise Usage("--from is not a readable regular file: %s" % a.src)
        n, bad = record_local(store, a.head, a.branch, a.src)
        print("logged=%d malformed=%d" % (n, bad))
        return 0
    d = a.dir
    if not d:
        rc, out = git(os.getcwd(), "rev-parse", "--git-common-dir")
        d = os.path.join(os.path.abspath(out.strip()), "fast-local") if rc == 0 and out.strip() else ""
    total = bad_total = files = 0
    if d and os.path.isdir(d):
        for name in sorted(os.listdir(d)):
            p = os.path.join(d, name)
            m = re.match(r"^([0-9a-f]{40}|[0-9a-f]{64})\.tsv$", name)
            if not m or os.path.islink(p) or not os.path.isfile(p):
                continue
            n, bad = record_local(store, m.group(1), "", p)
            total += n
            bad_total += bad
            files += 1
    print("files=%d logged=%d malformed=%d" % (files, total, bad_total))
    return 0


class _Parser(argparse.ArgumentParser):
    def error(self, message):
        raise Usage(message)


def parser():
    ap = _Parser(prog="test-history.py", description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", parser_class=_Parser)
    u = sub.add_parser("update")
    u.add_argument("--store")
    u.add_argument("--since")
    u.add_argument("--until")
    u.add_argument("--today", help="UTC date treated as today (default: the clock); a day is done only after it ends")
    u.add_argument("--code")
    u.add_argument("--bundle")
    u.add_argument("--cache")
    u.add_argument("--out")
    u.add_argument("--call-cap", type=int, default=3000)
    u.add_argument("--plan-only", action="store_true")
    t = sub.add_parser("table")
    t.add_argument("--store")
    t.add_argument("--code")
    t.add_argument("--out")
    r = sub.add_parser("regret")
    r.add_argument("--cuts", required=True)
    r.add_argument("--code")
    r.add_argument("--ref", default="HEAD")
    r.add_argument("--bug-tickets")
    r.add_argument("--verdicts")
    r.add_argument("--out")
    lr = sub.add_parser("local-red")
    lr.add_argument("action", choices=("record", "sweep"))
    lr.add_argument("--store")
    lr.add_argument("--head")
    lr.add_argument("--branch", default="")
    lr.add_argument("--from", dest="src")
    lr.add_argument("--dir")
    return ap


def main(argv):
    try:
        a = parser().parse_args(argv)
        if not a.cmd:
            raise Usage("a command is required: update, table, regret, local-red")
        if a.cmd in ("update", "table", "local-red") and not (a.store or os.environ.get("HIMMEL_TEST_HISTORY_DIR")):
            raise Usage("--store is required (or set HIMMEL_TEST_HISTORY_DIR)")
        return {"update": cmd_update, "table": cmd_table, "regret": cmd_regret, "local-red": cmd_local_red}[a.cmd](a)
    except Usage as e:
        print("test-history.py: %s" % e, file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
