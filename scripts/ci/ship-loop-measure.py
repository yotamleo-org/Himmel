#!/usr/bin/env python3
"""ship-loop-measure.py — the ship-loop metric (slice S0 of the ship-loop gate graph).

Recomputes the population rows of the design's Baseline with its counting rules
(red from jobs, strict round trips), split at a regime cut, plus the D10 measures
and the next-push hold replay.

  ship-loop-measure.py --window <from>..<to> [--prs <ranges>] [--bundle <dir>]
                       [--tsv <file>] [--regime-cut <iso>]
  ship-loop-measure.py --next <n> --after <sha> [--bundle <dir>]

Live mode reads GitHub through read-only `gh` calls, the CR ledger, and the
bucket (verdicts/, handover docs) through handover_root. With --bundle it
reads only prs.json, runs.json, jobs/, verdicts/, docs/ and ledger.jsonl from
that directory, and calls nothing else.

Python standard library only. Output lines start with a tag (POP, FIG, PR, RUN,
D10, REPLAY, PRS:) and carry key=value tokens.
"""
import argparse
import glob
import json
import os
import random
import re
import statistics
import subprocess
import sys
import time
from collections import defaultdict
from datetime import datetime, timedelta, timezone

PR_5941_MERGE = "2026-11-25T05:25:55Z"
STATION_UTC_PLUS_1 = timezone(timedelta(hours=1))
HEAVY = {"leak-classes", "git-env-scrub", "lanes-and-trust-suites", "hook-lib-suites",
         "observability-and-himmelctl-suites", "bun-suites",
         "node-suites", "other-js-suites", "security-scan", "shell-unit-shard", "shell-unit"}
GATE_JOB = "heavy-gate"
HOLD_CAPS = (6, 12, 20, 60)
TRANSIENT_GH = re.compile(r"HTTP 5\d\d|stream error|unexpected EOF|connection reset|INTERNAL_ERROR|GOAWAY")
UTC = timezone.utc

TEST_BASENAME = (re.compile(r"^test-.*\.sh$"), re.compile(r"^.*\.test\..*$"))
FIXTURE_DATA_EXT = (".json", ".txt", ".tsv", ".md", ".yaml", ".yml")
TEST_LINES_UNCOUNTED_UP_TO = 400


def parse_ts(s):
    if not s:
        return None
    for fmt in ("%Y-%m-%dT%H:%M:%SZ", "%Y-%m-%dT%H:%MZ", "%Y-%m-%d", "%Y-%m-%dT%H:%M:%S%z"):
        try:
            return datetime.strptime(s, fmt).replace(tzinfo=UTC) if "%z" not in fmt \
                else datetime.strptime(s, fmt).astimezone(UTC)
        except ValueError:
            pass
    raise ValueError("unreadable timestamp: %r" % (s,))


def quant(xs, f):
    xs = sorted(xs)
    return xs[min(len(xs) - 1, int(f * len(xs)))]


def summ(xs):
    xs = [x for x in xs if x is not None]
    if not xs:
        return "n=0"
    return "n=%d median=%.2f p90=%.2f mean=%.2f" % (
        len(xs), statistics.median(xs), quant(xs, 0.9), statistics.mean(xs))


def summ_p75(xs):
    xs = [x for x in xs if x is not None]
    if not xs:
        return "n=0"
    return "n=%d median=%.2f p75=%.2f" % (len(xs), statistics.median(xs), quant(xs, 0.75))


def summ_ready(xs):
    return summ(xs) if [x for x in xs if x is not None] else "n=0: no READY bullets"


def pct(a, b):
    return "%.1f" % (100.0 * a / b) if b else "0.0"


def hrs(td):
    return round(td.total_seconds() / 3600.0, 2)


def parse_ranges(text):
    out = set()
    for part in (text or "").split(","):
        part = part.strip()
        if not part:
            continue
        a, _, b = part.partition("-")
        out.update(range(int(a), int(b or a) + 1))
    return out


def fmt_ranges(nums):
    nums, parts, i = sorted(nums), [], 0
    while i < len(nums):
        j = i
        while j + 1 < len(nums) and nums[j + 1] == nums[j] + 1:
            j += 1
        parts.append(str(nums[i]) if i == j else "%d-%d" % (nums[i], nums[j]))
        i = j + 1
    return ", ".join(parts)


class Bundle(object):

    def __init__(self, d):
        self.d = d

    def _json(self, *p):
        with open(os.path.join(self.d, *p)) as f:
            return json.load(f)

    def prs(self, lo, hi):
        return self._json("prs.json")

    def runs(self, prs):
        return self._json("runs.json")

    def jobs(self, run):
        p = os.path.join(self.d, "jobs", "%s.json" % run["databaseId"])
        if not os.path.exists(p):
            return None, []
        o = self._json("jobs", "%s.json" % run["databaseId"])
        if isinstance(o, list):
            return o, []
        return o.get("jobs"), o.get("failed_suites") or []

    def job_times(self, run):
        return self.jobs(run)[0]

    def verdict_texts(self):
        for f in sorted(glob.glob(os.path.join(self.d, "verdicts", "*", "*.md"))):
            with open(f, errors="replace") as h:
                yield os.path.basename(os.path.dirname(f)), os.path.basename(f), h.read(4000)

    def doc_lines(self):
        for f in sorted(glob.glob(os.path.join(self.d, "docs", "*.md"))):
            with open(f, errors="replace") as h:
                for line in h:
                    yield line

    def ledger(self):
        p = os.path.join(self.d, "ledger.jsonl")
        if os.path.exists(p):
            with open(p) as f:
                for line in f:
                    try:
                        yield json.loads(line)
                    except ValueError:
                        pass

    def compare(self, pr, frm):
        return (pr.get("compare") or {}).get(frm)

    def after_time(self, sha):
        for p in self._json("prs.json"):
            if (p.get("mergeCommit") or {}).get("oid", "").startswith(sha):
                return parse_ts(p["mergedAt"])
        raise SystemExit("--after: no PR in the bundle merged as %s" % sha)


class Live(object):

    def __init__(self, repo, suite_sample, cache=None):
        self.cache = cache
        self.repo = repo or self.gh("repo", "view", "--json", "nameWithOwner", "-q", ".nameWithOwner").strip()
        self.root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
        self._jobs = {}
        self.suite_sample = suite_sample
        self._sample = None

    def gh(self, *args):
        pause = float(os.environ.get("SLM_GH_RETRY_SLEEP", "5"))
        for attempt in range(4):
            r = subprocess.run(["gh"] + list(args), capture_output=True, text=True)
            if not r.returncode:
                return r.stdout
            if attempt == 3 or not TRANSIENT_GH.search(r.stderr):
                break
            time.sleep(pause * (attempt + 1))
        raise SystemExit("gh %s failed: %s" % (" ".join(args[:3]), r.stderr.strip()[:200]))

    PR_QUERY = """
query($q: String!, $after: String) {
  search(query: $q, type: ISSUE, first: 40, after: $after) {
    issueCount
    pageInfo { hasNextPage endCursor }
    nodes { ... on PullRequest {
      number title createdAt mergedAt headRefName headRefOid baseRefOid
      mergeCommit { oid }
      author { login }
      commits(last: 100) { totalCount nodes { commit { oid parents { totalCount } } } }
      reviewThreads(first: 100) { totalCount nodes { comments(first: 1) { nodes { author { login } createdAt } } } }
    } }
  }
}"""

    def prs(self, lo, hi):
        q = "repo:%s is:pr is:merged merged:%s..%s" % (self.repo, lo.strftime("%Y-%m-%d"), hi.strftime("%Y-%m-%d"))
        out, after = [], None
        for _ in range(25):
            args = ["api", "graphql", "-f", "query=" + self.PR_QUERY, "-f", "q=" + q]
            if after:
                args += ["-f", "after=" + after]
            d = json.loads(self.gh(*args))["data"]["search"]
            if d.get("issueCount", 0) > 1000:
                raise SystemExit("PR search matches %d, past GitHub's 1000 results: narrow the window" % d["issueCount"])
            out += [n for n in d["nodes"] if n]
            if not d["pageInfo"]["hasNextPage"]:
                return out
            after = d["pageInfo"]["endCursor"]
        raise SystemExit("PR search still has pages after 25 of 40: the result is incomplete")

    def runs(self, prs):
        if not prs:
            return []
        lo = min(parse_ts(p["createdAt"]) for p in prs) - timedelta(hours=3)
        hi = max(parse_ts(p["mergedAt"]) for p in prs) + timedelta(hours=1)
        out, t = [], lo
        while t < hi:
            u = min(t + timedelta(hours=12), hi)
            rng = "%s..%s" % (t.strftime("%Y-%m-%dT%H:%M:%SZ"), u.strftime("%Y-%m-%dT%H:%M:%SZ"))
            for workflow in ("ci.yml", "pr.yml"):
                got = json.loads(self.gh(
                    "run", "list", "--repo", self.repo, "--workflow", workflow, "--event", "pull_request",
                    "--created", rng, "--limit", "1000",
                    "--json", "databaseId,headBranch,headSha,status,conclusion,createdAt,startedAt,updatedAt,attempt"))
                if len(got) >= 1000:
                    raise SystemExit("run list %s returned its 1000 limit: the slice is truncated" % rng)
                out += got
            t = u
        seen, uniq = set(), []
        for r in out:
            if r["databaseId"] not in seen:
                seen.add(r["databaseId"])
                uniq.append(r)
        return uniq

    def _job_rows(self, rid, attempt):
        """One completed run's job rows, from the --cache dir when it has them. A rerun keeps its run id, so a
        later attempt has its own cache file."""
        name = "%s-a%d.json" % (rid, attempt) if attempt > 1 else "%s.json" % rid
        cp = os.path.join(self.cache, name) if self.cache else None
        if cp and os.path.exists(cp):
            with open(cp) as f:
                return json.load(f)
        rows = json.loads(self.gh("run", "view", str(rid), "--attempt", str(attempt), "--repo", self.repo,
                                  "--json", "jobs"))["jobs"]
        if cp:
            os.makedirs(self.cache, exist_ok=True)
            tmp = "%s.%d.tmp" % (cp, os.getpid())
            with open(tmp, "w") as f:
                json.dump(rows, f)
            os.replace(tmp, cp)
        return rows

    def job_times(self, run):
        rid = run["databaseId"]
        if rid not in self._jobs:
            self._jobs[rid] = self._job_rows(rid, run.get("attempt") or 1) if run.get("conclusion") else None
        return self._jobs[rid]

    def jobs(self, run):
        rows = self.job_times(run) if run.get("conclusion") == "cancelled" else None
        return rows, None

    def failed_suites(self, run, rows, red_ids):
        if self._sample is None:
            ids = sorted(red_ids)
            random.Random(11957).shuffle(ids)
            self._sample = set(ids[:self.suite_sample])
        if run["databaseId"] not in self._sample or rows is None:
            return None
        suites = set()
        for j in rows:
            if j.get("conclusion") == "failure" and j.get("name", "").startswith("shell-unit-shard"):
                if not j.get("databaseId"):
                    return None
                try:
                    log = self.gh("api", "--allow-escape-sequences",
                                  "repos/%s/actions/jobs/%s/logs" % (self.repo, j["databaseId"]))
                except SystemExit:
                    return None
                suites.update(re.findall(r"\[FAIL\] (\S+)", log))
        return sorted(suites)

    def _bucket(self):
        r = subprocess.run(["bash", "-c",
                            'source "$1/scripts/lib/handover-path.sh" && source "$1/scripts/lib/go-gate.sh" '
                            '&& printf "%s/%s" "$(go_resolve_root "$1")" "$(go_verdict_scope "$1")"',
                            "_", self.root], capture_output=True, text=True)
        if r.returncode or not r.stdout.strip() or r.stdout.endswith("/"):
            raise SystemExit("handover_root failed: %s" % r.stderr.strip()[:200])
        return r.stdout.strip()

    def verdict_texts(self):
        for f in sorted(glob.glob(os.path.join(self._bucket(), "verdicts", "*", "*.md"))):
            try:
                with open(f, errors="replace") as h:
                    yield os.path.basename(os.path.dirname(f)), os.path.basename(f), h.read(4000)
            except OSError:
                pass

    def doc_lines(self):
        b = self._bucket()
        for f in glob.glob(os.path.join(b, "*.md")) + glob.glob(os.path.join(b, "archive", "*", "*.md")):
            try:
                with open(f, errors="replace") as h:
                    for line in h:
                        yield line
            except OSError:
                pass

    def ledger(self):
        r = subprocess.run(["git", "-C", self.root, "rev-parse", "--path-format=absolute", "--git-common-dir"],
                           capture_output=True, text=True)
        common = r.stdout.strip()
        if r.returncode or not common:
            raise SystemExit("ledger: no git common dir: %s" % r.stderr.strip()[:200])
        p = os.path.join(common, "cr-critic-scores.jsonl")
        if os.path.exists(p):
            with open(p) as f:
                for line in f:
                    try:
                        yield json.loads(line)
                    except ValueError:
                        pass

    def _compare_files(self, pr, base):
        try:
            o = json.loads(self.gh("api", "repos/%s/compare/%s...%s" % (self.repo, base, pr["headRefOid"])))
        except SystemExit:
            return None
        files = o.get("files", [])
        return None if len(files) >= 300 else files

    def compare(self, pr, frm):
        own = self._compare_files(pr, pr.get("baseRefOid"))
        if frm == "base" or own is None:
            return own
        since = self._compare_files(pr, frm)
        if since is None:
            return None
        paths = {f.get("filename") for f in own}
        return [f for f in since if f.get("filename") in paths]

    def after_time(self, sha):
        c = json.loads(self.gh("api", "repos/%s/commits/%s" % (self.repo, sha)))
        return parse_ts(c["commit"]["committer"]["date"])


def pr_runs(pr, runs_by_branch):
    created, merged = parse_ts(pr["createdAt"]), parse_ts(pr["mergedAt"])
    out = []
    for r in runs_by_branch.get(pr["headRefName"], []):
        c = parse_ts(r["createdAt"])
        if created - timedelta(hours=2) <= c <= merged:
            out.append(r)
    return sorted(out, key=lambda r: r["createdAt"])


def run_end(r):
    return parse_ts(r["updatedAt"])


def run_wall_s(r):
    return (run_end(r) - parse_ts(r.get("startedAt") or r["createdAt"])).total_seconds()


def is_superseded(r, runs):
    if r.get("conclusion") != "cancelled":
        return False
    end, made = run_end(r), parse_ts(r["createdAt"])
    for o in runs:
        if o["databaseId"] == r["databaseId"]:
            continue
        c = parse_ts(o["createdAt"])
        if c >= made and c <= end + timedelta(seconds=90):
            return True
    return False


def is_red(r, jobs):
    if not jobs:
        return r.get("conclusion") == "failure"
    return any(j.get("conclusion") == "failure" and not j.get("name", "").startswith("fail-fast") for j in jobs)


def first_green_by_head(runs):
    g = {}
    for r in runs:
        if r.get("conclusion") == "success":
            t = run_end(r)
            if r["headSha"] not in g or t < g[r["headSha"]]:
                g[r["headSha"]] = t
    return g


READY_RE = re.compile(r"^- (\d\d):(\d\d)(?: \d\d:\d\d)? (?:LIVE — )?READY (\d+) ([0-9a-f]{40}) GREEN")
REQUEST_RE = re.compile(r"^- (\d\d):(\d\d)(?: \d\d:\d\d)? .*?JUDGE-REQUEST (\d+) ([0-9a-f]{40})")


def resolve_ready(hh, mm, anchor):
    a = anchor.astimezone(STATION_UTC_PLUS_1)
    for d in range(-1, 3):
        c = (a.replace(hour=hh, minute=mm, second=0, microsecond=0) + timedelta(days=d)).astimezone(UTC)
        if anchor - timedelta(minutes=10) <= c < anchor + timedelta(hours=36):
            return c
    return None


VERDICT_RE = re.compile(r"\*\*(GO|NO-GO)\*\* for head `([0-9a-f]{40})`")


def read_verdicts(src):
    by_pr = defaultdict(list)
    for qid, name, text in src.verdict_texts():
        m = VERDICT_RE.search(text)
        p = re.search(r"^pr: (\d+)$", text, re.M)
        w = re.search(r"^written-at: (\S+)$", text, re.M)
        if not (m and p and w) or re.search(r"^delta: no-op", text, re.M):
            continue
        if qid.startswith("go-pr-") or "auto-go" in name:
            continue
        try:
            at = parse_ts(w.group(1))
        except ValueError:
            continue
        cause = re.search(r"^nogo-cause: (\S+)$", text, re.M)
        pend = re.search(r"^pending-marker: (yes|no)$", text, re.M)
        by_pr[int(p.group(1))].append({"v": m.group(1), "head": m.group(2), "at": at,
                                       "cause": cause.group(1) if cause else None,
                                       "pending": pend.group(1) if pend else None})
    for n in by_pr:
        by_pr[n].sort(key=lambda v: v["at"])
    return by_pr


def read_docs(src):
    ready, requests = defaultdict(list), defaultdict(list)
    for line in src.doc_lines():
        m = READY_RE.match(line)
        if m:
            ready[int(m.group(3))].append((int(m.group(1)), int(m.group(2)), m.group(4)))
        m = REQUEST_RE.match(line)
        if m:
            requests[(int(m.group(3)), m.group(4))].append((int(m.group(1)), int(m.group(2))))
    return ready, requests


def nogo_heads(verdicts):
    out = {}
    for v in verdicts:
        if v["v"] == "NO-GO" and v["head"] not in out:
            out[v["head"]] = v
    return out


def later_run(nogo, runs):
    for r in runs:
        if r["headSha"] != nogo["head"] and parse_ts(r["createdAt"]) > nogo["at"]:
            return r
    return None


def adds_non_merge_commit(commits, frm, to):
    oids = [c["commit"]["oid"] for c in commits]
    if frm not in oids or to not in oids or oids.index(to) <= oids.index(frm):
        return False
    return any(c["commit"]["parents"]["totalCount"] <= 1 for c in commits[oids.index(frm) + 1:oids.index(to) + 1])


def judge_request_at(v, pr, requests):
    """When the judge for verdict v was dispatched: the latest JUDGE-REQUEST bullet for its head that is 0 to 6 h
    before the verdict, or None."""
    best = None
    for hh, mm in requests.get((pr, v["head"]), []):
        for d in (-1, 0):
            c = (v["at"].astimezone(STATION_UTC_PLUS_1).replace(hour=hh, minute=mm, second=0, microsecond=0)
                 + timedelta(days=d)).astimezone(UTC)
            if timedelta(0) <= v["at"] - c <= timedelta(hours=6) and (best is None or c > best):
                best = c
    return best


def judge_wait_min(v, pr, requests):
    best = judge_request_at(v, pr, requests)
    return (v["at"] - best).total_seconds() / 60.0 if best else None


def is_test_path(path):
    """Test path, from spec D4 "Test lines": a discovered suite (test-*.sh, *.test.*), or a data file
    (.json .txt .tsv .md .yaml .yml) under a fixtures/ directory. The future twin is
    scripts/handover/chief-kit/delta-class.sh (S2a); its row J4b asserts the two agree."""
    parts = path.split("/")
    if any(rx.match(parts[-1]) for rx in TEST_BASENAME):
        return True
    return "fixtures" in parts[:-1] and parts[-1].lower().endswith(FIXTURE_DATA_EXT)


def unread_nontest_lines(files):
    nontest = test = 0
    for f in files:
        n = int(f.get("additions", 0)) + int(f.get("deletions", 0))
        if is_test_path(f.get("filename", "")):
            test += n
        else:
            nontest += n
    return nontest + (test if test > TEST_LINES_UNCOUNTED_UP_TO else 0)


def truncated(pr):
    """The PR search returns at most 100 commits and 100 review threads."""
    return any((pr.get(k) or {}).get("totalCount", 0) > 100 for k in ("commits", "reviewThreads"))


def analyse(pr, runs, src, verdicts, ready, requests, red_ids):
    n = pr["number"]
    created, merged = parse_ts(pr["createdAt"]), parse_ts(pr["mergedAt"])
    info, heads = [], []
    for r in runs:
        rows, suites = src.jobs(r)
        times = src.job_times(r)
        info.append({"r": r, "id": r["databaseId"], "sha": r["headSha"], "jobs": rows, "suites": suites,
                     "times": times,
                     "sup": is_superseded(r, runs), "red": is_red(r, times), "wall": run_wall_s(r)})
        if r["headSha"] not in heads:
            heads.append(r["headSha"])
    for i in info:
        if i["red"]:
            red_ids.add(i["id"])
    green = first_green_by_head(runs)
    fg = min(green.values()) if green else None
    fr = None
    for hh, mm, head in ready.get(n, []):
        anchor = green.get(head) or fg
        if anchor:
            c = resolve_ready(hh, mm, anchor)
            if c and (fr is None or c < fr):
                fr = c
    vs = verdicts.get(n, [])
    ng = nogo_heads(vs)
    strict = loose = same = 0
    f_min, g_min = [], []
    for head, v in ng.items():
        later = later_run(v, runs)
        if later is None:
            same += 1
            continue
        loose += 1
        if adds_non_merge_commit(pr["commits"]["nodes"], head, later["headSha"]):
            strict += 1
        f_min.append((parse_ts(later["createdAt"]) - v["at"]).total_seconds() / 60.0)
        nxt = [run_end(r) for r in runs if r.get("conclusion") == "success" and r["headSha"] != head
               and parse_ts(r["createdAt"]) > v["at"]]
        if nxt:
            g_min.append((min(nxt) - v["at"]).total_seconds() / 60.0)
    pushed = {c["commit"]["oid"] for c in pr["commits"]["nodes"]} | set(heads) | {pr.get("headRefOid")}
    threads = sum(1 for t in pr.get("reviewThreads", {}).get("nodes", [])
                  if t.get("comments", {}).get("nodes")
                  and ((t["comments"]["nodes"][0].get("author") or {}).get("login") == "coderabbitai"))
    return {
        "n": n, "pr": pr, "created": created, "merged": merged, "runs": info, "heads": heads, "green": green,
        "first_green": fg, "first_ready": fr, "verdicts": vs, "nogo": ng,
        "rt_strict": strict, "rt_loose": loose, "same_head": same, "f_min": f_min, "g_min": g_min,
        "ready_to_merge_h": hrs(merged - fr) if fr else None,
        "open_to_merge_h": hrs(merged - created),
        "success": sum(1 for r in runs if r.get("conclusion") == "success"),
        "cancelled": sum(1 for r in runs if r.get("conclusion") == "cancelled"),
        "red": sum(1 for i in info if i["red"]), "sup": sum(1 for i in info if i["sup"]),
        "cr_threads": threads, "pushed": pushed,
    }


def g1_rounds(ledger, branches, until):
    dur, rounds, finds = defaultdict(int), set(), set()
    for o in ledger:
        if o.get("branch") not in branches or not o.get("ts") or parse_ts(o["ts"]) > until:
            continue
        key, k = (o.get("branch"), o.get("head")), o.get("kind")
        if k == "attempt" and isinstance(o.get("duration_secs"), (int, float)):
            dur[key] = max(dur[key], o["duration_secs"])
        elif k == "round-scope":
            rounds.add(key)
        elif k == "finding":
            finds.add(key)
    return [dur[k] / 60.0 for k in sorted(rounds)], len(rounds & finds)


def adoption(ledger, branches, until):
    last = {}
    for o in ledger:
        if o.get("kind") == "impacted" and o.get("branch") in branches and o.get("ts") and parse_ts(o["ts"]) <= until:
            last[(o["branch"], o.get("head"))] = o
    reaching = [o for o in last.values() if (o.get("impacted_n") or 0) > 0]
    return reaching, [o for o in reaching if o.get("local_pass")]


def catch_rate(adopted, results):
    failed_at, unread = {}, set()
    for p in results:
        for i in p["runs"]:
            if i["red"]:
                key = (p["pr"]["headRefName"], i["sha"])
                failed_at.setdefault(key, set()).update(i["suites"] or [])
                if i["suites"] is None:
                    unread.add(key)
    have_ci = {(p["pr"]["headRefName"], i["sha"]) for p in results for i in p["runs"]}
    seen = missed = unknown = 0
    for o in adopted:
        key = (o["branch"], o.get("head"))
        if key not in have_ci:
            continue
        if set(o.get("local_pass") or []) & failed_at.get(key, set()):
            missed += 1
        elif key in unread:
            unknown += 1
            continue
        seen += 1
    return seen, missed, unknown


def shared_red(results):
    reds = [(p["n"], i) for p in results for i in p["runs"] if i["red"]]
    named = [(n, i) for n, i in reds if i["suites"]]
    shared = 0
    for n, i in named:
        t = parse_ts(i["r"]["createdAt"])
        hit = False
        for m, o in named:
            if m != n and set(o["suites"]) & set(i["suites"]) and abs((parse_ts(o["r"]["createdAt"]) - t).total_seconds()) <= 86400:
                hit = True
                break
        shared += hit
    return len(reds), len(named), shared


def heavy_minutes(results):
    heavy = gate = 0.0
    runs_with = 0
    for p in results:
        for i in p["runs"]:
            used = False
            for j in i["times"] or []:
                if not (j.get("startedAt") and j.get("completedAt")):
                    continue
                m = (parse_ts(j["completedAt"]) - parse_ts(j["startedAt"])).total_seconds() / 60.0
                base = j.get("name", "").split(" (")[0]
                if base in HEAVY:
                    heavy += m
                    used = True
                elif base == GATE_JOB:
                    gate += m
                    used = True
            runs_with += used
    return runs_with, heavy, gate


def hold_replay(results, cap):
    nogo_h = av = av_first = loose = 0.0
    for p in results:
        runs = [i["r"] for i in p["runs"]]
        wall = dict((i["id"], i["wall"]) for i in p["runs"])
        first_sha = runs[0]["headSha"] if runs else None
        for k, r in enumerate(runs):
            nxt = [parse_ts(o["createdAt"]) for o in runs[k + 1:] if o["headSha"] != r["headSha"]]
            hit = bool(nxt) and (min(nxt) - parse_ts(r["createdAt"])) <= timedelta(minutes=cap)
            w = wall[r["databaseId"]] / 3600.0
            if hit:
                loose += w
            if r["headSha"] in p["nogo"]:
                nogo_h += w
                if hit:
                    av += w
                    if r["headSha"] == first_sha:
                        av_first += w
    return nogo_h, av, av_first, loose


PR_COLUMNS = ("pr", "created", "merged", "first_green", "first_ready", "ready_to_merge_h", "open_to_merge_h",
              "runs", "heads_ci", "success", "cancelled", "judge_verdicts", "judge_nogo", "nogo_ci_roundtrips",
              "cr_threads", "red", "superseded", "nogo_strict_roundtrips")


def tsv_row(p):
    def iso(t):
        return t.isoformat() if t else None
    vals = (p["n"], p["pr"]["createdAt"], p["pr"]["mergedAt"], iso(p["first_green"]), iso(p["first_ready"]),
            p["ready_to_merge_h"], p["open_to_merge_h"], len(p["runs"]), len(p["heads"]), p["success"],
            p["cancelled"], len(p["verdicts"]), len(p["nogo"]), p["rt_loose"], p["cr_threads"], p["red"], p["sup"],
            p["rt_strict"])
    return "\t".join(str(v) for v in vals)


def report(results, src, args, cut, until, requests):
    out = []
    emit = out.append
    emit("WINDOW %s cut=%s prs=%d" % (args.window or "next=%s after=%s" % (args.next, args.after),
                                      cut.strftime("%Y-%m-%dT%H:%M:%SZ"), len(results)))
    emit("PRS: %s" % fmt_ranges([p["n"] for p in results]))
    cut_off = [p["n"] for p in results if truncated(p["pr"])]
    if cut_off:
        emit("TRUNCATED prs=%s: past 100 commits or review threads, so strict round trips and cr_threads "
             "may be undercounted" % fmt_ranges(cut_off))
    for p in results:
        emit("PR %d created=%s merged=%s runs=%d heads=%d success=%d cancelled=%d red=%d superseded=%d "
             "verdicts=%d nogo=%d same_head=%d rt_strict=%d rt_loose=%d first_green=%s first_ready=%s "
             "ready_to_merge_h=%s open_to_merge_h=%s"
             % (p["n"], p["pr"]["createdAt"], p["pr"]["mergedAt"], len(p["runs"]), len(p["heads"]), p["success"],
                p["cancelled"], p["red"], p["sup"], len(p["verdicts"]), len(p["nogo"]), p["same_head"],
                p["rt_strict"], p["rt_loose"], p["first_green"].isoformat() if p["first_green"] else None,
                p["first_ready"].isoformat() if p["first_ready"] else None, p["ready_to_merge_h"],
                p["open_to_merge_h"]))
        for i in p["runs"]:
            emit("RUN %d pr=%d head=%s conclusion=%s superseded=%d red=%d wall_s=%d"
                 % (i["id"], p["n"], i["sha"][:8], i["r"].get("conclusion"), int(i["sup"]), int(i["red"]), i["wall"]))

    regimes = (("all", results),
               ("post", [p for p in results if p["created"] >= cut]),
               ("pre", [p for p in results if p["merged"] < cut]))
    figures = (("open_to_merge_h", lambda p: [p["open_to_merge_h"]]),
               ("ready_to_merge_h", lambda p: [p["ready_to_merge_h"]]),
               ("heads_ci", lambda p: [len(p["heads"])]),
               ("runs", lambda p: [len(p["runs"])]),
               ("red", lambda p: [p["red"]]),
               ("superseded", lambda p: [p["sup"]]),
               ("rt_strict", lambda p: [p["rt_strict"]]),
               ("rt_loose", lambda p: [p["rt_loose"]]),
               ("verdicts", lambda p: [len(p["verdicts"])]),
               ("nogo_to_green_min", lambda p: p["g_min"]))
    for name, ps in regimes:
        emit("POP regime=%s prs=%d" % (name, len(ps)))
        for fname, fn in figures:
            xs = [x for p in ps for x in fn(p)]
            emit("FIG regime=%s figure=%s %s" % (name, fname, summ_ready(xs) if fname == "ready_to_merge_h" else summ(xs)))

    j_min = []
    for p in results:
        for v in p["verdicts"]:
            w = judge_wait_min(v, p["n"], requests)
            if w is not None:
                j_min.append(w)
    emit("D10 J %s" % summ(j_min))
    emit("D10 F %s" % summ([x for p in results for x in p["f_min"]]))
    emit("D10 nogo_to_green_min %s" % summ([x for p in results for x in p["g_min"]]))

    branches = set(p["pr"]["headRefName"] for p in results)
    rounds, with_finding = g1_rounds(src.ledger(), branches, until)
    emit("D10 g1 rounds=%d with_finding=%d finding_pct=%s round_min %s"
         % (len(rounds), with_finding, pct(with_finding, len(rounds)),
            " ".join(summ(rounds).split(" ")[1:3]) if rounds else "median=0.00 p90=0.00"))
    reaching, adopted = adoption(src.ledger(), branches, until)
    emit("D10 adoption reaching=%d adopted=%d share_pct=%s" % (len(reaching), len(adopted), pct(len(adopted), len(reaching))))
    seen, missed, unread_n = catch_rate(adopted, results)
    emit("D10 catch_rate adopted=%d missed=%d caught=%d share_pct=%s%s" % (
        seen, missed, seen - missed, pct(seen - missed, seen), " unknown=%d" % unread_n if unread_n else ""))

    unread, unknown = [], 0
    for p in results:
        judged = p["verdicts"][-1]["head"] if p["verdicts"] else "base"
        files = src.compare(p["pr"], judged)
        if files is None:
            unknown += 1
            continue
        unread.append(unread_nontest_lines(files))
    emit("D10 unread_nontest_lines total=%d prs=%d %s%s" % (
        sum(unread), len(unread), " ".join(summ(unread).split(" ")[1:4]) if unread else "median=0.00 p90=0.00 mean=0.00",
        " unknown=%d" % unknown if unknown else ""))
    emit("D10 verdicts_per_pr %s" % summ([len(p["verdicts"]) for p in results]))

    ng_runs = [(p, i) for p in results for i in p["runs"] if i["sha"] in p["nogo"]]
    ng_h = sum(i["wall"] for _, i in ng_runs) / 3600.0
    tot_h = sum(i["wall"] for p in results for i in p["runs"]) / 3600.0
    emit("D10 nogo_run_hours runs=%d heads=%d hours=%.2f of_hours=%.2f share_pct=%s"
         % (len(ng_runs), len(set((p["n"], i["sha"]) for p, i in ng_runs)), ng_h, tot_h, pct(ng_h, tot_h)))

    reds, named, shared = shared_red(results)
    emit("D10 shared_red red_runs=%d with_suites=%d shared=%d share_pct=%s" % (reds, named, shared, pct(shared, named)))
    runs_with, heavy, gate = heavy_minutes(results)
    n = len(results) or 1
    emit("D10 heavy_minutes runs_with_job_times=%d heavy_total=%.2f per_pr=%.2f gate_idle_total=%.2f gate_idle_per_pr=%.2f"
         % (runs_with, heavy, heavy / n, gate, gate / n))

    post = regimes[1][1]
    post_h = sum(i["wall"] for p in post for i in p["runs"]) / 3600.0
    for cap in HOLD_CAPS:
        nogo_h, av, av_first, loose = hold_replay(post, cap)
        emit("REPLAY regime=post cap=%d avoided_h=%.2f of_nogo_h=%.2f share_pct=%s first_heads_h=%.2f loose_h=%.2f"
             % (cap, av, nogo_h, pct(av, post_h), av_first, loose))
    out.extend(v0_lines(results, src, requests, until, branches))
    return out


def judged_heads(p):
    """The first verdict of each judged head, oldest first."""
    seen = {}
    for v in p["verdicts"]:
        seen.setdefault(v["head"], v)
    return list(seen.values())


def fix_heads(p):
    """Judged heads whose first verdict came after a NO-GO on another head of the same PR."""
    return [v for v in judged_heads(p)
            if any(o["v"] == "NO-GO" and o["head"] != v["head"] and o["at"] < v["at"] for o in p["verdicts"])]


def minutes(a, b):
    return (a - b).total_seconds() / 60.0


def job_base(j):
    return j.get("name", "").split(" (")[0]


def critic_rounds_on_red(ledger, branches, until):
    """Critic rounds started on a tip whose latest earlier `impacted` (suites rung) row is not ok. Rounds with no
    such row are counted apart. R0 has no impacted row, so it is not read."""
    rounds, imp = {}, defaultdict(list)
    for o in ledger:
        if o.get("branch") not in branches or not o.get("ts") or parse_ts(o["ts"]) > until:
            continue
        key = (o["branch"], o.get("head"))
        if o.get("kind") == "round-scope":
            at = parse_ts(o["ts"])
            rounds[key] = min(rounds.get(key, at), at)
        elif o.get("kind") == "impacted":
            imp[key].append((parse_ts(o["ts"]), o))
    red = missing = 0
    for key, at in rounds.items():
        prior = sorted(((t, o) for t, o in imp.get(key, []) if t <= at), key=lambda x: x[0])
        if not prior:
            missing += 1
            continue
        o = prior[-1][1]
        red += not (o.get("status") == "ok" and (o.get("rc") or 0) == 0 and (o.get("unverdicted_n") or 0) == 0)
    return len(rounds), red, missing


def cheap_only_red(results):
    """Red runs whose red jobs are all outside HEAVY while the shell-unit shards all passed."""
    red = cheap = unread = 0
    for p in results:
        for i in p["runs"]:
            if not i["red"]:
                continue
            red += 1
            rows = i["times"]
            if not rows:
                unread += 1
                continue
            bad = [j for j in rows if j.get("conclusion") == "failure" and not j.get("name", "").startswith("fail-fast")]
            shards = [j for j in rows if job_base(j) == "shell-unit-shard"]
            if bad and all(job_base(j) not in HEAVY for j in bad) and shards \
                    and all(j.get("conclusion") == "success" for j in shards):
                cheap += 1
    return red, cheap, unread


def v0_lines(results, src, requests, until, branches):
    """Format per-PR and aggregate ship-loop metrics across rungs (pushed/unpushed NO-GOs, CI waste, timing, red runs)."""
    out = []
    emit = out.append
    pushed_n = unpushed_n = 0
    for p in results:
        a = sum(1 for h in p["nogo"] if h in p["pushed"])
        b = len(p["nogo"]) - a
        pushed_n += a
        unpushed_n += b
        emit("V0PR %d nogo_pushed=%d nogo_unpushed=%d" % (p["n"], a, b))
    emit("V0 nogo nogo_pushed=%d nogo_unpushed=%d unpushed_pct=%s"
         % (pushed_n, unpushed_n, pct(unpushed_n, pushed_n + unpushed_n)))

    emit("V0 first_green_to_merge_min %s" % summ_p75([minutes(p["merged"], p["first_green"]) for p in results if p["first_green"]]))
    final = []
    for p in results:
        gos = [v for v in p["verdicts"] if v["v"] == "GO"]
        if p["green"] and gos:
            final.append(minutes(gos[-1]["at"], max(p["green"].values())))
    emit("V0 final_green_to_final_go_min %s" % summ_p75(final))

    seen = after = 0
    for p in results:
        for v in p["verdicts"]:
            g = p["green"].get(v["head"])
            if g is not None:
                seen += 1
                after += v["at"] > g
    emit("V0 verdicts_after_green verdicts=%d after=%d share_pct=%s" % (seen, after, pct(after, seen)))

    first = later = 0
    for p in results:
        first_sha = p["runs"][0]["sha"] if p["runs"] else None
        for i in p["runs"]:
            v = p["nogo"].get(i["sha"])
            if v and parse_ts(i["r"]["createdAt"]) < v["at"]:
                if i["sha"] == first_sha:
                    first += 1
                else:
                    later += 1
    n = len(results) or 1
    emit("V0 nogo_head_ci_runs prs=%d first_heads=%d later_heads=%d first_per_pr=%.2f later_per_pr=%.2f"
         % (len(results), first, later, first / float(n), later / float(n)))

    rounds, red, missing = critic_rounds_on_red(src.ledger(), branches, until)
    emit("V0 critic_rounds_on_red rounds=%d red=%d share_pct=%s%s"
         % (rounds, red, pct(red, rounds), " no_suites_row=%d" % missing if missing else ""))

    counts = [len(judged_heads(p)) for p in results]
    big = sum(c for c in counts if c >= 5)
    emit("V0 judged_heads_per_pr %s heads=%d in_5plus=%d share_5plus_pct=%s"
         % (summ_p75(counts), sum(counts), big, pct(big, sum(counts))))

    causes = defaultdict(int)
    for p in results:
        for v in p["verdicts"]:
            if v["v"] == "NO-GO":
                causes[v["cause"] or "none"] += 1
    emit("V0 nogo_cause total=%d%s" % (sum(causes.values()), "".join(" %s=%d" % kv for kv in sorted(causes.items()))))

    before = aft = no_green = no_dispatch = fixes = 0
    for p in results:
        for v in fix_heads(p):
            fixes += 1
            g = p["green"].get(v["head"])
            d = judge_request_at(v, p["n"], requests)
            if g is None:
                no_green += 1
            elif d is None:
                no_dispatch += 1
            elif d < g:
                before += 1
            else:
                aft += 1
    emit("V0 fix_head_judge fix_heads=%d before_green=%d after_green=%d no_green=%d no_dispatch=%d share_after_pct=%s"
         % (fixes, before, aft, no_green, no_dispatch, pct(aft, before + aft)))

    reds, cheap, unread = cheap_only_red(results)
    emit("V0 cheap_only_red red_runs=%d cheap_only=%d share_pct=%s unread=%d" % (reds, cheap, pct(cheap, reds), unread))

    judged = refused = 0
    for p in results:
        for v in fix_heads(p):
            if v["head"] not in p["pushed"]:
                judged += 1
                refused += v["v"] == "NO-GO"
    emit("V0 unpushed_fix_refusal judged=%d nogo=%d share_pct=%s" % (judged, refused, pct(refused, judged)))

    later_n = late_nogo = 0
    for p in results:
        first_sha = p["runs"][0]["sha"] if p["runs"] else None
        for v in judged_heads(p):
            g = p["green"].get(v["head"])
            if g is not None and v["head"] != first_sha:
                later_n += 1
                ng = p["nogo"].get(v["head"])
                late_nogo += bool(ng and ng["at"] > g)
    emit("V0 later_head_nogo_after_ci later_heads=%d nogo_after_ci=%d share_pct=%s" % (later_n, late_nogo, pct(late_nogo, later_n)))
    emit("V0 open_to_merge_h %s" % summ_p75([p["open_to_merge_h"] for p in results]))
    emit("V0 ready_to_merge_h %s" % (summ_p75([p["ready_to_merge_h"] for p in results])
                                    if any(p["ready_to_merge_h"] is not None for p in results) else "n=0: no READY bullets"))
    allv = [v for p in results for v in p["verdicts"]]
    yes = sum(1 for v in allv if v["pending"] == "yes")
    no = sum(1 for v in allv if v["pending"] == "no")
    emit("V0 pending_marker verdicts=%d yes=%d no=%d absent=%d share_yes_pct=%s"
         % (len(allv), yes, no, len(allv) - yes - no, pct(yes, len(allv))))
    return out


def main(argv):
    ap = argparse.ArgumentParser(description="Ship-loop metric: round trips, NO-GO-to-green time and CI minutes per PR.")
    ap.add_argument("--window", help="<from>..<to>, ISO instants (merged PRs in the window)")
    ap.add_argument("--next", type=int, help="the next N PRs merged after --after")
    ap.add_argument("--after", help="a merge commit sha (with --next)")
    ap.add_argument("--prs", help="PR number ranges, e.g. '5699, 5722, 5728-5729'")
    ap.add_argument("--bundle", help="read only prs.json, runs.json, jobs/, verdicts/, docs/, ledger.jsonl from this dir")
    ap.add_argument("--tsv", help="write the per-PR rows here")
    ap.add_argument("--cache", help="a directory holding each completed run's job rows, so a rerun after a gh rate limit resumes")
    ap.add_argument("--regime-cut", default=PR_5941_MERGE, help="ISO instant; default PR 5941's merge")
    ap.add_argument("--repo", help="owner/name; default: the repository gh resolves for this checkout")
    ap.add_argument("--suite-sample", type=int, default=30,
                    help="live mode: how many red runs get their failed suites read from job logs")
    args = ap.parse_args(argv)
    if bool(args.window) == bool(args.next is not None):
        ap.error("give exactly one of --window or --next with --after")
    if args.next is not None and not args.after:
        ap.error("--next needs --after <sha>")

    cut = parse_ts(args.regime_cut)
    src = Bundle(args.bundle) if args.bundle else Live(args.repo, args.suite_sample, args.cache)
    only = parse_ranges(args.prs) if args.prs else None

    if args.window:
        lo_s, _, hi_s = args.window.partition("..")
        lo, hi = parse_ts(lo_s), parse_ts(hi_s)
        prs = [p for p in src.prs(lo, hi) if lo <= parse_ts(p["mergedAt"]) <= hi]
    else:
        after_t = src.after_time(args.after)
        later = [p for p in src.prs(after_t, datetime.now(UTC) + timedelta(days=1))
                 if parse_ts(p["mergedAt"]) > after_t
                 and not (p.get("mergeCommit") or {}).get("oid", "").startswith(args.after)]
        later.sort(key=lambda p: (p["mergedAt"], p["number"]))
        prs = later[:args.next]
        lo = after_t
    if only is not None:
        prs = [p for p in prs if p["number"] in only]
    prs.sort(key=lambda p: p["number"])
    until = max([parse_ts(p["mergedAt"]) for p in prs] + [lo]) + timedelta(days=1)

    by_branch = defaultdict(list)
    for r in src.runs(prs):
        by_branch[r["headBranch"]].append(r)
    verdicts = read_verdicts(src)
    ready, requests = read_docs(src)

    red_ids, results = set(), []
    for p in prs:
        results.append(analyse(p, pr_runs(p, by_branch), src, verdicts, ready, requests, red_ids))
    if isinstance(src, Live):
        for p in results:
            for i in p["runs"]:
                if i["red"]:
                    i["suites"] = src.failed_suites(i["r"], i["times"], red_ids)

    sys.stdout.write("\n".join(report(results, src, args, cut, until, requests)) + "\n")
    if args.tsv:
        with open(args.tsv, "w") as f:
            f.write("\t".join(PR_COLUMNS) + "\n")
            for p in results:
                f.write(tsv_row(p) + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
