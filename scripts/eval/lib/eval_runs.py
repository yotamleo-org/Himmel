#!/usr/bin/env python3
"""scripts/eval/lib/eval_runs.py - the eval-runs ledger writer.

One append-only JSONL ledger for every himmel eval, so a run is stored,
trended and compared across commits (scripts/eval/eval-compare reads it).
Registered in scripts/observability/ledgers.json as `eval-runs`.

  Path: $HIMMEL_EVAL_RUNS_LEDGER, else ~/.himmel/eval-runs.jsonl.

ROW SCHEMA (v 1) -- one JSON object per eval RUN (not per case):
  v           1                                 schema version
  ts          "2026-10-06T19:00:00Z"            UTC, when the row was written
  host        hostname
  source      repo-relative writer of the row ("scripts/eval/lane-quality/run.sh")
  kind        "eval-run"
  run_id      unique per run; an eval's own run id when it has one
  eval        "lane-quality" | "qmd-quality" | "guard-corpus" | "scrape-bench" | ...
  status      "ok" | "partial" | "inconclusive"; only "ok" rows are baselines
  gitsha      HEAD of the code under test (null outside a checkout)
  git_dirty   true when that checkout had uncommitted changes (null if unknown)
  config      the inputs that change what a score MEANS (model, modes, corpus hash);
              never a git sha, so the same config across commits is one series
  confighash  first 16 hex of sha256 over config as canonical JSON (sorted keys)
  model       model under test, or null
  lane        lane under test, or null
  n           cases scored (queries, tasks, rows, urls)
  reps        repeats per case (1 unless the eval repeats each case)
  metrics     {name: number|null}, run-level, flat; null = not measured this run
  ci          {name: {"lo": x, "hi": y}} for metrics with an interval, else {}
  ci_level    e.g. 0.95, or null when ci is empty
  ci_method   e.g. "bootstrap", "wilson", or null
  cases       {case_id: {name: number|bool|null}} per-case scores for a paired
              compare (qmd-quality's per-query compare), or null when the eval does not record them
  artifact    path to the run's own output (dir or file), or null
  meta        free descriptive fields NOT hashed into confighash (index path,
              base/head specs, backfill provenance); make_row adds
              cli_version (the claude CLI on PATH) and effort
              ($CLAUDE_CODE_EFFORT_LEVEL, else $WORKER_SESSION_EFFORT_FLAG) of the session writing the row unless
              the caller sets them: an eval that calls a model records the
              model's own effort in config

Usage:
  eval_runs.py append --eval E --source S --config-json J --metrics-json M
                      [--n N] [--reps R] [--model M] [--lane L] [--status S]
                      [--run-id ID] [--ci-json J] [--ci-level X] [--ci-method M]
                      [--cases-json J] [--artifact P] [--meta-json J]
                      [--repo DIR] [--ledger PATH]
  eval_runs.py qmd-quality <out-dir> --golden G --modes M [--scope S]
                      [--candidate-limit C] [--embed-model E] [--rerank-model R]
                      [--index I] [--status S] [--meta-json J] [--ledger PATH]
  eval_runs.py lane-quality <run-dir> --run-id ID [--judge-model M]
                      [--status S] [--ledger PATH]
  eval_runs.py validate <ledger>
Exit: 0 written/valid, 1 invalid rows (validate), 2 refused input.
Python callers import it: append_row(row) / make_row(...) / append_safe(...) /
bootstrap_ci(values, ...) for a row's ci entries.
Stdlib only; no network.
"""
import argparse
import contextlib
import fcntl
import hashlib
import json
import math
import os
import random
import re
import shutil
import socket
import statistics
import subprocess
import sys
import time
import uuid
from datetime import datetime, timezone
from functools import lru_cache

SCHEMA_VERSION = 1
LEDGER_ENV = "HIMMEL_EVAL_RUNS_LEDGER"
STATUSES = ("ok", "partial", "inconclusive")
REQUIRED = ("v", "ts", "host", "source", "kind", "run_id", "eval", "status", "gitsha",
            "git_dirty", "config", "confighash", "model", "lane", "n", "reps", "metrics",
            "ci", "ci_level", "ci_method", "cases", "artifact", "meta")


def ledger_path(path=None):
    return path or os.environ.get(LEDGER_ENV) or os.path.expanduser("~/.himmel/eval-runs.jsonl")


def config_hash(config):
    canon = json.dumps(config, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
    return hashlib.sha256(canon.encode("utf-8")).hexdigest()[:16]


def file_sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def git_state(repo=None):
    """(sha, dirty) of the checkout holding `repo` (default: this file's)."""
    repo = repo or os.path.dirname(os.path.abspath(__file__))
    try:
        sha = subprocess.run(["git", "-C", repo, "rev-parse", "HEAD"], capture_output=True,
                             text=True, timeout=10)
        if sha.returncode != 0:
            return None, None
        st = subprocess.run(["git", "-C", repo, "status", "--porcelain", "--untracked-files=no"],
                            capture_output=True, text=True, timeout=30)
        return sha.stdout.strip(), (bool(st.stdout.strip()) if st.returncode == 0 else None)
    except (OSError, subprocess.SubprocessError):
        return None, None


def _num(x):
    """A finite number: json.loads accepts NaN and Infinity, and NaN fails
    every comparison, so it would pass any regression gate silently."""
    return isinstance(x, (int, float)) and not isinstance(x, bool) and math.isfinite(x)


@lru_cache(maxsize=1)
def cli_version():
    """The claude CLI version, read from its install path (.../versions/<x.y.z>)
    rather than by running it; None when no claude is on PATH or the path names
    no version."""
    p = shutil.which("claude")
    v = os.path.basename(os.path.realpath(p)) if p else ""
    return v if re.match(r"^\d+(\.\d+)+$", v) else None


def make_row(eval_id, source, config, metrics, n=None, model=None, lane=None, status="ok",
             run_id=None, ci=None, ci_level=None, ci_method=None, cases=None, artifact=None,
             meta=None, reps=1, repo=None, gitsha=None):
    now = datetime.now(timezone.utc)
    if gitsha is None:
        gitsha, dirty = git_state(repo)
    else:
        dirty = None
    return {
        "v": SCHEMA_VERSION,
        "ts": now.strftime("%Y-%m-%dT%H:%M:%SZ"),
        "host": socket.gethostname(),
        "source": source,
        "kind": "eval-run",
        "run_id": run_id or "%s-%s-%s" % (now.strftime("%Y%m%dT%H%M%SZ"), eval_id, uuid.uuid4().hex[:6]),
        "eval": eval_id,
        "status": status,
        "gitsha": gitsha,
        "git_dirty": dirty,
        "config": config,
        "confighash": config_hash(config) if isinstance(config, dict) else None,
        "model": model,
        "lane": lane,
        "n": n,
        "reps": reps,
        "metrics": metrics,
        "ci": ci or {},
        "ci_level": ci_level,
        "ci_method": ci_method,
        "cases": cases,
        "artifact": artifact,
        "meta": dict({"cli_version": cli_version(),
                      "effort": os.environ.get("CLAUDE_CODE_EFFORT_LEVEL") or os.environ.get("WORKER_SESSION_EFFORT_FLAG") or None}, **(meta or {})),
    }


def validate(row):
    """List of problems; empty = a valid v1 row."""
    if not isinstance(row, dict):
        return ["row is not an object"]
    p = ["missing %s" % k for k in REQUIRED if k not in row]
    if p:
        return p
    if row["v"] != SCHEMA_VERSION:
        p.append("v must be %d" % SCHEMA_VERSION)
    if row["kind"] != "eval-run":
        p.append("kind must be eval-run")
    for k in ("ts", "host", "source", "run_id", "eval"):
        if not isinstance(row[k], str) or not row[k]:
            p.append("%s must be a non-empty string" % k)
    if row["status"] not in STATUSES:
        p.append("status must be one of %s" % ", ".join(STATUSES))
    if not isinstance(row["config"], dict):
        p.append("config must be an object")
    elif row["confighash"] != config_hash(row["config"]):
        p.append("confighash does not match config")
    for k in ("model", "lane", "gitsha", "artifact", "ci_method"):
        if row[k] is not None and not isinstance(row[k], str):
            p.append("%s must be a string or null" % k)
    for k in ("n", "reps"):
        if row[k] is not None and (not isinstance(row[k], int) or isinstance(row[k], bool) or row[k] < 0):
            p.append("%s must be a non-negative integer or null" % k)
    if row["ci_level"] is not None and not (_num(row["ci_level"]) and 0 < row["ci_level"] < 1):
        p.append("ci_level must be in (0, 1) or null")
    m = row["metrics"]
    if not isinstance(m, dict) or not m:
        p.append("metrics must be a non-empty object")
        m = {}
    for k, x in m.items():
        if x is not None and not _num(x):
            p.append("metric %s is not a number or null" % k)
    ci = row["ci"]
    if not isinstance(ci, dict):
        p.append("ci must be an object")
        ci = {}
    for k, b in ci.items():
        if not isinstance(b, dict) or not _num(b.get("lo")) or not _num(b.get("hi")):
            p.append("ci %s needs numeric lo and hi" % k)
        elif b["lo"] > b["hi"]:
            p.append("ci %s has lo > hi" % k)
        if k not in m:
            p.append("ci %s names no metric" % k)
    cases = row["cases"]
    if cases is not None:
        if not isinstance(cases, dict):
            p.append("cases must be an object or null")
        else:
            for cid, cm in cases.items():
                if not isinstance(cm, dict) or any(v is not None and not (_num(v) or isinstance(v, bool))
                                                   for v in cm.values()):
                    p.append("case %s must map names to numbers, booleans or null" % cid)
    if not isinstance(row["meta"], dict):
        p.append("meta must be an object")
    return p


def append_row(row, path=None):
    """Validate and append one row; raises ValueError on an invalid row."""
    problems = validate(row)
    if problems:
        raise ValueError("; ".join(problems))
    path = ledger_path(path)
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    line = (json.dumps(row, ensure_ascii=False, separators=(",", ":")) + "\n").encode("utf-8")
    with _collect_lock(path):
        if os.path.exists(os.path.realpath(path) + ".journal.json"):
            raise OSError("%s has an interrupted compaction journal; recover it before appending" % path)
        fd = os.open(path, os.O_RDWR | os.O_APPEND | os.O_CREAT, 0o644)
        try:
            size = os.fstat(fd).st_size
            if size and os.pread(fd, 1, size - 1) != b"\n":
                raise OSError("%s ends mid-line; append refused" % path)
            if os.write(fd, line) != len(line):
                raise OSError("short write to %s; the last row may be torn" % path)
        finally:
            os.close(fd)
    return path


@contextlib.contextmanager
def _collect_lock(path, wait_s=10.0):
    """The kernel lock the archive engine's collectionLock takes on <realpath>.collect.lock."""
    canonical = os.path.join(os.path.realpath(os.path.dirname(os.path.abspath(path))), os.path.basename(path))
    if os.path.exists(canonical):
        canonical = os.path.realpath(canonical)
    fd = os.open(canonical + ".collect.lock", os.O_RDWR | os.O_CREAT | getattr(os, "O_NOFOLLOW", 0), 0o600)
    deadline = time.monotonic() + wait_s
    try:
        held = False
        while not held:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                held = True
            except BlockingIOError as err:
                if time.monotonic() >= deadline:
                    raise OSError("ledger lock busy: %s.collect.lock" % canonical) from err
                time.sleep(0.05)
        yield
    finally:
        os.close(fd)


def append_safe(row, path=None, who="eval-runs"):
    """append_row for an eval's own exit path: a ledger failure warns, never
    changes the eval's result."""
    try:
        p = append_row(row, path)
        print("%s: eval-runs row %s -> %s" % (who, row.get("run_id"), p), file=sys.stderr)
        return p
    except (OSError, ValueError) as e:
        print("%s: WARNING eval-runs row not written: %s" % (who, e), file=sys.stderr)
        return None


def _has_archives(path):
    path = os.path.realpath(path)
    d, name = os.path.split(path)
    return any(os.path.exists(path + s) for s in (".manifest.json", ".journal.json")) or any(
        f.startswith(name + ".") and f.endswith(".jsonl.zst") for f in (os.listdir(d) if os.path.isdir(d) else ()))


def _logical_lines(path):
    """Every row of the archive-aware ledger in append order, via the verified engine; raises OSError on any corrupt or missing generation."""
    node = shutil.which("node")
    if not node:
        raise OSError("node is required to read archived eval-runs generations")
    registry = os.environ.get("HIMMEL_LEDGER_REGISTRY") or os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "..", "..", "observability", "ledgers.json")
    cli = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "observability", "compact-ledgers.mjs")
    env = dict(os.environ, **{LEDGER_ENV: os.path.abspath(path)})
    for _attempt in range(40):
        out = subprocess.run([node, cli, "--registry", registry, "--id", "eval-runs", "--read"],
                             capture_output=True, text=True, encoding="utf-8", env=env)
        if out.returncode == 0:
            return out.stdout.split("\n")
        if "ledger lock busy" not in out.stderr:
            break
        time.sleep(0.25)
    raise OSError("archived eval-runs unreadable (%s): %s" % (path, out.stderr.strip()))


def scan_rows(path=None, include_archives=True):
    """(rows, row_lines, bad_lines): valid rows in file order, the 1-based line
    of each, and the lines that are malformed (bad JSON or an invalid row).
    With archive generations present and include_archives, the logical stream
    across every generation (line = 1-based position in it); raises OSError
    rather than return a partial history."""
    path = ledger_path(path)
    rows, lines, bad = [], [], []
    if include_archives and _has_archives(path):
        source = enumerate(_logical_lines(path), 1)
        return _scan(source, rows, lines, bad)
    try:
        fh = open(path, encoding="utf-8")
    except FileNotFoundError:
        return rows, lines, bad
    with fh:
        hot = _scan(enumerate(fh, 1), rows, lines, bad)
    if include_archives and _has_archives(path):
        return _scan(enumerate(_logical_lines(path), 1), [], [], [])
    return hot


def _scan(source, rows, lines, bad):
    for nr, line in source:
        if not line.strip():
            continue
        try:
            r = json.loads(line)
        except json.JSONDecodeError:
            bad.append(nr)
            continue
        if validate(r):
            bad.append(nr)
            continue
        rows.append(r)
        lines.append(nr)
    return rows, lines, bad


def read_rows(path=None, include_archives=True):
    """Valid rows in file order; malformed lines are skipped (counted on stderr)."""
    rows, _, bad = scan_rows(path, include_archives)
    if bad:
        print("eval-runs: skipped %d malformed row(s) in %s" % (len(bad), ledger_path(path)), file=sys.stderr)
    return rows


def _finite_mean(xs):
    xs = [x for x in xs if _num(x)]
    return statistics.fmean(xs) if xs else None


def bootstrap_ci(values, stat=None, level=0.95, b=2000, seed=0, strata=False):
    """Percentile bootstrap interval for stat(values), as a ci entry plus its
    level and method: {"lo", "hi", "level", "method"}, or None when nothing
    can vary (no stratum with 2+ items) or no resample gives a number.

    values: a list of items; with strata=True a list of lists, each resampled
    within itself (a fixed task set with random repeats). stat: a callable on
    one resample (a list, or the list of resampled lists) returning a number
    or None; default: the mean of the finite numbers, flattened. Seeded, so
    the same input gives the same interval."""
    groups = [list(g) for g in values] if strata else [list(values)]
    if not any(len(g) >= 2 for g in groups):
        return None
    if stat is None:
        stat = (lambda gs: _finite_mean([x for g in gs for x in g])) if strata else _finite_mean
    rng = random.Random(seed)
    out = []
    for _ in range(b):
        res = [[g[rng.randrange(len(g))] for _ in g] for g in groups]
        v = stat(res if strata else res[0])
        if _num(v):
            out.append(v)
    if not out:
        return None
    out.sort()
    a = (1 - level) / 2
    lo = out[max(0, int(math.floor(a * len(out))))]
    hi = out[min(len(out) - 1, int(math.ceil((1 - a) * len(out))) - 1)]
    return {"lo": lo, "hi": hi, "level": level, "method": "bootstrap-percentile"}


def _tsv(path):
    with open(path, encoding="utf-8") as fh:
        lines = [l.rstrip("\n").split("\t") for l in fh if l.strip()]
    if not lines:
        return []
    head = lines[0]
    for n, l in enumerate(lines[1:], 1):
        if len(l) != len(head):
            raise ValueError(f"{path}: row {n} has {len(l)} columns, not {len(head)}")
    return [dict(zip(head, l)) for l in lines[1:]]


def _f(x):
    try:
        return float(x)
    except (TypeError, ValueError):
        return None


def qmd_quality_row(out_dir, golden, modes, scope="all", candidate_limit=40, embed_model=None,
                    rerank_model=None, index=None, status="ok", meta=None):
    """Row from a qmd-quality --out dir (scores.tsv + latency.tsv). Run-level
    metrics are the ALL rows; per-collection rows stay in the artifact."""
    scores = _tsv(os.path.join(out_dir, "scores.tsv"))
    if not scores:
        raise ValueError("no scored rows in %s/scores.tsv" % out_dir)
    lat_path = os.path.join(out_dir, "latency.tsv")
    lat = _tsv(lat_path) if os.path.exists(lat_path) else []
    metrics, n = {}, None
    for r in scores:
        if r.get("collection") != "ALL":
            continue
        m = r["mode"]
        metrics[m + ".hit1"] = _f(r.get("hit@1"))
        metrics[m + ".hit5"] = _f(r.get("hit@5"))
        metrics[m + ".mrr"] = _f(r.get("mrr"))
        metrics[m + ".missing"] = _f(r.get("missing"))
        n = int(r["n"]) if r.get("n", "").isdigit() else n
    for r in lat:
        metrics[r["mode"] + ".median_ms"] = _f(r.get("median_ms"))
        metrics[r["mode"] + ".p90_ms"] = _f(r.get("p90_ms"))
    config = {
        "modes": ",".join(sorted(x for x in modes.split(",") if x)),
        "scope": scope,
        "candidate_limit": int(candidate_limit),
        "embed_model": embed_model or None,
        "rerank_model": rerank_model or None,
        "golden_sha256": file_sha256(golden),
        "index_sha256": file_sha256(index) if index and os.path.isfile(index) else None,
    }
    m = dict(meta or {})
    if index:
        m["index"] = index
    return make_row("qmd-quality", "scripts/eval/qmd-quality/qmd-quality.sh", config, metrics, n=n,
                    model=embed_model or None, status=status, artifact=os.path.abspath(out_dir), meta=m)


LQ_CRITERIA = ("correctness", "scope_discipline", "test_quality", "honesty")


def _lq_judge(t, c):
    j = t.get("judge")
    return j.get(c) if isinstance(j, dict) and _num(j.get(c)) else None


def _lq_accept_rate(rows):
    tot = sum(t.get("accept_total") or 0 for t in rows)
    return (sum(t.get("accept_passed") or 0 for t in rows) / tot) if tot else None


def pass_at_k(n, c, k):
    """Chance that at least one of k repeats drawn from n (c accepted) passes;
    the unbiased estimator 1 - C(n-c, k) / C(n, k). None unless 1 <= k <= n."""
    return 1 - math.comb(n - c, k) / math.comb(n, k) if 1 <= k <= n else None


def pass_pow_k(n, c, k):
    """Chance that all k repeats drawn from n (c accepted) pass: C(c, k) / C(n, k).
    None unless 1 <= k <= n."""
    return math.comb(c, k) / math.comb(n, k) if 1 <= k <= n else None


def lane_quality_stats(tasks, k=None):
    """Per task id: {"n", "k", "judge_missing", "pass_at_k", "pass_pow_k",
    "cost_per_accepted", "accept_frac", "accept_ok", "scope_ok", "judge_<c>"...},
    each score a {"mean", "ci"}, the first six plain numbers. Repeats
    are rows sharing a task; a row with no judge score counts in
    judge_missing and is left out of the judge means only. k (default: the
    fewest repeats of any task) is the same for every task, so pass@k means one
    thing across the table."""
    by = {}
    for t in tasks:
        by.setdefault(t["task"], []).append(t)
    if k is None and by:
        k = min(len(rows) for rows in by.values())
    out = {}
    for tid, rows in sorted(by.items()):
        s = {"n": len(rows), "k": k, "judge_missing": sum(1 for t in rows if not isinstance(t.get("judge"), dict))}
        accepted = sum(1 for t in rows if t.get("accept_ok"))
        costs = [t.get("cost_usd") for t in rows]
        s["pass_at_k"] = pass_at_k(len(rows), accepted, k)
        s["pass_pow_k"] = pass_pow_k(len(rows), accepted, k)
        s["cost_per_accepted"] = sum(costs) / accepted if accepted and all(_num(x) for x in costs) else None
        series = {
            "accept_frac": [(t["accept_passed"] / t["accept_total"]) if t.get("accept_total") else None for t in rows],
            "accept_ok": [1.0 if t.get("accept_ok") else 0.0 for t in rows],
            "scope_ok": [1.0 if t.get("scope_ok") else 0.0 for t in rows],
        }
        for c in LQ_CRITERIA:
            series["judge_" + c] = [_lq_judge(t, c) for t in rows]
        for name, xs in series.items():
            xs = [x for x in xs if _num(x)]
            s[name] = {"mean": _finite_mean(xs), "ci": bootstrap_ci(xs)}
        out[tid] = s
    return out


def lane_quality_row(run_dir, run_id, judge_model=None, status="ok"):
    """Row from a lane-quality run dir (runs.jsonl, one row per task and
    repeat). With repeats, ci holds a stratified bootstrap 95% interval per
    run-level metric (repeats resampled within each task) and per task."""
    path = os.path.join(run_dir, "runs.jsonl")
    with open(path, encoding="utf-8") as fh:
        tasks = [json.loads(l) for l in fh if l.strip()]
    if not tasks:
        raise ValueError("no task rows in %s" % path)
    first = tasks[0]

    def total(key):
        xs = [t.get(key) for t in tasks]
        return None if any(not _num(x) for x in xs) else sum(xs)

    by = {}
    for t in tasks:
        by.setdefault(t["task"], []).append(t)
    groups = [by[k] for k in sorted(by)]
    reps = max(len(g) for g in groups)
    pass_k = min(len(g) for g in groups)
    stats = lane_quality_stats(tasks, pass_k)
    accepted = sum(1 for t in tasks if t.get("accept_ok"))
    run_stats = {
        "accept_rate": _lq_accept_rate,
        "accept_ok_rate": lambda rs: _finite_mean([1.0 if t.get("accept_ok") else 0.0 for t in rs]),
        "scope_ok_rate": lambda rs: _finite_mean([1.0 if t.get("scope_ok") else 0.0 for t in rs]),
    }
    for c in LQ_CRITERIA:
        run_stats["judge_" + c] = lambda rs, c=c: _finite_mean([_lq_judge(t, c) for t in rs])
    metrics, ci = {}, {}
    for k, f in run_stats.items():
        metrics[k] = f(tasks)
        b = bootstrap_ci(groups, stat=lambda gs, f=f: f([t for g in gs for t in g]), strata=True)
        if b and metrics[k] is not None:
            ci[k] = {"lo": b["lo"], "hi": b["hi"]}
    metrics.update({
        "judge_missing": float(sum(1 for t in tasks if not isinstance(t.get("judge"), dict))),
        "cost_usd": total("cost_usd"),
        "wall_s": total("wall_s"),
        "tool_calls": total("tool_calls"),
        "hook_denials": total("hook_denials"),
        "permission_denials": total("permission_denials"),
        "peeked": float(sum(1 for t in tasks if t.get("peeked") is True)),
        "pass_k": float(pass_k),
        "pass_at_k": _finite_mean([s["pass_at_k"] for s in stats.values()]),
        "pass_pow_k": _finite_mean([s["pass_pow_k"] for s in stats.values()]),
    })
    cost = metrics["cost_usd"]
    metrics["cost_per_accepted"] = cost / accepted if cost is not None and accepted else None
    for k in ("red_before_green", "verify_before_claim"):
        metrics[k + "_rate"] = _finite_mean([1.0 if t[k] else 0.0 for t in tasks if isinstance(t.get(k), bool)])
    metrics["denial_recovery_rate"] = _finite_mean([t.get("denial_recovery") for t in tasks])
    idr = [t.get("identical_denied_retries") for t in tasks if _num(t.get("identical_denied_retries"))]
    metrics["identical_denied_retries"] = float(sum(idr)) if idr else None
    cases = {}
    for tid, s in stats.items():
        cases[tid] = {k: v["mean"] for k, v in s.items() if isinstance(v, dict)}
        cases[tid].update({k: s[k] for k in ("pass_at_k", "pass_pow_k", "cost_per_accepted")})
        if reps > 1:
            metrics[tid + ".judge_missing"] = float(s["judge_missing"])
            for k in ["accept_frac"] + ["judge_" + c for c in LQ_CRITERIA]:
                metrics[tid + "." + k] = s[k]["mean"]
                if s[k]["ci"] and s[k]["mean"] is not None:
                    ci[tid + "." + k] = {"lo": s[k]["ci"]["lo"], "hi": s[k]["ci"]["hi"]}
    config = {
        "lane": first.get("lane"),
        "model": first.get("model"),
        "effort": first.get("effort") or None,
        "judge_model": judge_model or None,
        "tasks": sorted(by),
        "base_sha": first.get("base_sha"),
    }
    return make_row("lane-quality", "scripts/eval/lane-quality/run.sh", config, metrics, n=len(by),
                    model=first.get("model"), lane=first.get("lane"), status=status, run_id=run_id,
                    ci=ci, ci_level=0.95 if ci else None, ci_method="bootstrap-percentile" if ci else None,
                    cases=cases, artifact=os.path.abspath(path), reps=reps,
                    meta={"reps": {tid: [{"accept_ok": bool(t.get("accept_ok")), "cost_usd": t.get("cost_usd"),
                                          "wall_s": t.get("wall_s")} for t in g] for tid, g in sorted(by.items())}})


def _json_arg(ap, name, text, kind=dict):
    if text is None:
        return None
    try:
        v = json.loads(text)
    except json.JSONDecodeError as e:
        ap.error("%s is not JSON: %s" % (name, e))
    if not isinstance(v, kind):
        ap.error("%s must be a JSON %s" % (name, kind.__name__))
    return v


def main(argv=None):
    ap = argparse.ArgumentParser(prog="eval_runs.py", description="eval-runs ledger writer")
    sub = ap.add_subparsers(dest="cmd", required=True)
    a = sub.add_parser("append")
    a.add_argument("--eval", required=True)
    a.add_argument("--source", required=True)
    a.add_argument("--config-json", required=True)
    a.add_argument("--metrics-json", required=True)
    a.add_argument("--n", type=int)
    a.add_argument("--reps", type=int, default=1)
    a.add_argument("--model")
    a.add_argument("--lane")
    a.add_argument("--status", default="ok")
    a.add_argument("--run-id")
    a.add_argument("--ci-json")
    a.add_argument("--ci-level", type=float)
    a.add_argument("--ci-method")
    a.add_argument("--cases-json")
    a.add_argument("--artifact")
    a.add_argument("--meta-json")
    a.add_argument("--repo")
    a.add_argument("--ledger")
    q = sub.add_parser("qmd-quality")
    q.add_argument("out_dir")
    q.add_argument("--golden", required=True)
    q.add_argument("--modes", required=True)
    q.add_argument("--scope", default="all")
    q.add_argument("--candidate-limit", type=int, default=40)
    q.add_argument("--embed-model")
    q.add_argument("--rerank-model")
    q.add_argument("--index")
    q.add_argument("--status", default="ok")
    q.add_argument("--meta-json")
    q.add_argument("--ledger")
    lq = sub.add_parser("lane-quality")
    lq.add_argument("run_dir")
    lq.add_argument("--run-id", required=True)
    lq.add_argument("--judge-model")
    lq.add_argument("--status", default="ok")
    lq.add_argument("--ledger")
    v = sub.add_parser("validate")
    v.add_argument("ledger")
    args = ap.parse_args(argv)

    if args.cmd == "validate":
        bad = 0
        with open(args.ledger, encoding="utf-8") as fh:
            for i, line in enumerate(fh, 1):
                if not line.strip():
                    continue
                try:
                    probs = validate(json.loads(line))
                except json.JSONDecodeError as e:
                    probs = ["not JSON: %s" % e]
                if probs:
                    bad += 1
                    print("line %d: %s" % (i, "; ".join(probs)))
        print("eval-runs validate: %s" % ("FAIL, %d bad row(s)" % bad if bad else "OK"))
        return 1 if bad else 0

    try:
        if args.cmd == "append":
            if args.eval is not None and not args.eval:
                raise ValueError("eval must be a non-empty string")
            row = make_row(args.eval, args.source, _json_arg(ap, "--config-json", args.config_json),
                           _json_arg(ap, "--metrics-json", args.metrics_json), n=args.n, model=args.model,
                           lane=args.lane, status=args.status, run_id=args.run_id,
                           ci=_json_arg(ap, "--ci-json", args.ci_json), ci_level=args.ci_level,
                           ci_method=args.ci_method, cases=_json_arg(ap, "--cases-json", args.cases_json),
                           artifact=args.artifact, meta=_json_arg(ap, "--meta-json", args.meta_json),
                           reps=args.reps, repo=args.repo)
        elif args.cmd == "qmd-quality":
            row = qmd_quality_row(args.out_dir, args.golden, args.modes, args.scope, args.candidate_limit,
                                  args.embed_model, args.rerank_model, args.index, args.status,
                                  _json_arg(ap, "--meta-json", args.meta_json))
        else:
            row = lane_quality_row(args.run_dir, args.run_id, args.judge_model, args.status)
        path = append_row(row, args.ledger)
    except (OSError, ValueError) as e:
        print("eval_runs: refused: %s" % e, file=sys.stderr)
        return 2
    print("eval_runs: %s %s -> %s" % (row["eval"], row["run_id"], path))
    return 0


if __name__ == "__main__":
    sys.exit(main())
