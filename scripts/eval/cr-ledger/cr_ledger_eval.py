#!/usr/bin/env python3
"""cr_ledger_eval.py - review-panel numbers from the CR ledger.

Pure over the ledger: no model call, no network, no writes. It reads the
append-only cr-critic-scores.jsonl that /pr-check writes, together with its
compacted <stem>.*.jsonl.zst archives (needs zstd), folds each finding's
amend records into its effective verdict (the same fold cr-scores.sh does),
and reports:

  * per critic: findings, agreed (agreed + fixed), disproved, deferred,
    unadjudicated, precision = agreed / (agreed + disproved), with a 95%
    bootstrap interval resampled by PR (branch), since findings on one PR are
    not independent;
  * the same split by severity, the deferral classes (fu_class) and the
    re-raise rate (a fingerprint raised again at a later head of its branch);
  * --sample N: a seeded sample of disproved findings, as JSONL, for hand
    coding (local only: it carries the finding and verdict text);
  * --coded FILE: checks a committed coded sample against the ledger and
    tallies its taxonomy classes, with intervals.

A critic is the panel slug plus the model that answered (joined from the
avail/attempt row of the same branch, head and slug), so a model re-pin shows
as a new critic: codex:gpt-6-sol, codex:gpt-6.1-sol. --until cuts both
findings and amends at one timestamp, so a published number re-runs exactly
while the ledger keeps growing.

--summary is the reviewer scorecard cr-scores.sh prints: one row per slug, responding model,
scope and verdict source (recorded-disposition, thread-state-inferred, unknown). Only recorded
dispositions carry author_agreement and acceptance_yield; advice needs 30 decided findings over
10 PRs in the same window and never says to remove a reviewer.

Usage:
  cr_ledger_eval.py [--ledger P] [--until TS] [--json]
  cr_ledger_eval.py [--ledger P] --summary [--since TS] [--until TS] [--artifact A] [--perspective P]
                    [--agreement-below PCT] [--json]
  cr_ledger_eval.py [--ledger P] [--until TS] --sample N [--seed S]
  cr_ledger_eval.py [--ledger P] [--until TS] --coded FILE [--json]
Default ledger: $CR_LEDGER, else <git common dir>/cr-critic-scores.jsonl.
"""
import argparse
import collections
import datetime
import hashlib
import json
import os
import random
import subprocess
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lib"))
from eval_runs import bootstrap_ci  # noqa: E402

SEP = "\x1f"
CLASSES = (
    "no-rationale",
    "re-raise",
    "wrong-claim",
    "unreachable",
    "intent-blind",
    "stale-head",
)
SEVERITY = {"crit": "critical", "critical": "critical",
            "imp": "important", "important": "important", "major": "important",
            "sug": "suggestion", "minor": "suggestion", "suggestion": "suggestion"}


def die(msg):
    print("cr_ledger_eval: " + msg, file=sys.stderr)
    sys.exit(2)


def default_ledger():
    env = os.environ.get("CR_LEDGER")
    if env:
        return env
    try:
        common = subprocess.run(["git", "rev-parse", "--path-format=absolute", "--git-common-dir"],
                                capture_output=True, text=True, check=True).stdout.strip()
    except (OSError, subprocess.CalledProcessError):
        die("no --ledger, no CR_LEDGER, and not inside a git checkout")
    return os.path.join(common, "cr-critic-scores.jsonl")


def key(head, fid, artifact, perspective):
    return SEP.join([head or "", fid or "", artifact or "diff", perspective or "off"])


def finding_id(k):
    """Stable public id: no branch, path or text, only a hash of the key."""
    return hashlib.sha256(k.encode()).hexdigest()[:12]


def parse_ts(ts):
    """An ISO-8601 timestamp as an aware UTC datetime, or None if it does not parse."""
    try:
        t = datetime.datetime.fromisoformat(str(ts).replace("Z", "+00:00"))
    except ValueError:
        return None
    return t.replace(tzinfo=datetime.timezone.utc) if t.tzinfo is None else t


def archive_lines(path):
    """The lines of the ledger's <stem>.*.jsonl.zst archives, oldest name first; an unreadable archive is refused."""
    parent, name = os.path.split(os.path.realpath(path))
    prefix = name.removesuffix(".jsonl") + "."
    lines = []
    for n in sorted(os.listdir(parent)):
        if not (n.startswith(prefix) and n[len(prefix):].endswith(".jsonl.zst")):
            continue
        try:
            out = subprocess.run(["zstd", "-dcq", "--", os.path.join(parent, n)], capture_output=True)
        except FileNotFoundError:
            die("cannot read ledger archive %s: zstd is not installed" % n)
        if out.returncode != 0 or not out.stdout.strip():
            die("cannot read ledger archive %s: corrupt, truncated or empty" % n)
        try:
            lines += out.stdout.decode("utf-8").split("\n")
        except UnicodeDecodeError:
            die("cannot read ledger archive %s: not UTF-8 text" % n)
    return lines


def load(path, until):
    if not os.path.isfile(path):
        die("ledger not found: " + path)
    cut = parse_ts(until) if until else None
    if until and cut is None:
        die("--until is not an ISO-8601 timestamp: " + until)
    rows, malformed = [], 0
    archived = archive_lines(path)
    with open(path, encoding="utf-8") as fh:
        lines = dict.fromkeys(archived + fh.read().split("\n")) if archived else fh
        for line in lines:
            if not line.strip():
                continue
            try:
                r = json.loads(line)
            except ValueError:
                malformed += 1
                continue
            if not isinstance(r, dict):
                malformed += 1
                continue
            ts = parse_ts(r.get("ts", "")) if cut else None
            if ts is not None and ts > cut:
                continue
            rows.append(r)
    return rows, malformed


RECORDED = "recorded-disposition"
INFERRED = "thread-state-inferred"
UNKNOWN_SOURCE = "unknown"
THREAD_RECORDER = "cr-thread-recorder"
PIPELINE_SOURCE = ""


def verdict_source(raw_source, amended):
    if amended:
        return RECORDED
    if raw_source == PIPELINE_SOURCE:
        return RECORDED
    if raw_source == THREAD_RECORDER:
        return INFERRED
    return UNKNOWN_SOURCE


def fold(rows):
    """Findings with their effective verdict and critic label, in ledger order."""
    amends = {}
    verdict_by = {}
    responding = {}
    for r in rows:
        if r.get("kind") == "amend" and isinstance(r.get("set"), dict):
            k = key(r.get("target_head"), r.get("finding_id"), r.get("artifact"), r.get("perspective"))
            merged = amends.setdefault(k, {})
            if r.get("reason"):
                merged["reason"] = r["reason"]
            merged.update(r["set"])
            if "verdict" in r["set"]:
                verdict_by[k] = r.get("src") or r.get("source") or "amend"
        elif r.get("kind") in ("avail", "attempt") and r.get("responding_model"):
            responding[(r.get("branch"), r.get("head"), r.get("model"), r.get("artifact") or "diff")] = r["responding_model"]
    out = []
    for r in rows:
        if r.get("kind") != "finding":
            continue
        k = key(r.get("head"), r.get("finding_id"), r.get("artifact"), r.get("perspective"))
        eff = dict(r)
        eff.update(amends.get(k, {}))
        v = eff.get("verdict")
        v = v.strip() if isinstance(v, str) else ""
        bucket = {"agreed": "agreed", "fixed": "agreed", "disproved": "disproved",
                  "deferred": "deferred"}.get(v, "unadjudicated")
        slug = r.get("model") or "unlabelled"
        rm = responding.get((r.get("branch"), r.get("head"), r.get("model"), r.get("artifact") or "diff"))
        raw_v = r.get("verdict")
        raw_source = r.get("source") if isinstance(r.get("source"), str) else ""
        out.append({
            "slug": slug,
            "responding_model": rm,
            "scope": "outside-diff" if slug == "coderabbit-outside" else (r.get("artifact") or "diff"),
            "verdict": v,
            "raw_verdict": raw_v.strip() if isinstance(raw_v, str) else "",
            "raw_source": raw_source,
            "amend_source": verdict_by.get(k, ""),
            "verdict_source": verdict_source(raw_source, k in verdict_by),
            "id": finding_id(k),
            "critic": slug + ":" + rm if rm else slug,
            "branch": r.get("branch") or "",
            "head": r.get("head") or "",
            "ts": r.get("ts") or "",
            "severity": SEVERITY.get(str(r.get("severity") or "").lower(), "unlabelled"),
            "bucket": bucket,
            "fu_class": eff.get("fu_class") or "",
            "fingerprint": r.get("fingerprint") or "",
            "reason": eff.get("reason") or "",
            "text": r.get("text") or "",
        })
    return out


def ratio_ci(findings, num, den):
    """Interval for sum(num)/sum(den), resampling whole PRs (branches)."""
    per = collections.defaultdict(lambda: [0, 0])
    for f in findings:
        if f["bucket"] in den:
            per[f["branch"]][1] += 1
            if f["bucket"] in num:
                per[f["branch"]][0] += 1
    items = [tuple(v) for v in per.values() if v[1]]
    if len(items) < 2:
        return None

    def stat(res):
        d = sum(x[1] for x in res)
        return sum(x[0] for x in res) / d if d else None
    ci = bootstrap_ci(items, stat=stat, b=2000, seed=0)
    return None if ci is None else {"lo": round(ci["lo"], 4), "hi": round(ci["hi"], 4)}


def split(findings):
    c = collections.Counter(f["bucket"] for f in findings)
    a, d = c["agreed"], c["disproved"]
    return {
        "n": len(findings),
        "prs": len({f["branch"] for f in findings}),
        "agreed": a, "disproved": d, "deferred": c["deferred"], "unadjudicated": c["unadjudicated"],
        "precision": round(a / (a + d), 4) if a + d else None,
        "precision_ci": ratio_ci(findings, {"agreed"}, {"agreed", "disproved"}),
        "disproved_share": round(d / len(findings), 4) if findings else None,
        "first": min((f["ts"] for f in findings), default=""),
        "last": max((f["ts"] for f in findings), default=""),
    }


def reraise(findings):
    seen = {}
    n = again = 0
    for f in sorted(findings, key=lambda f: f["ts"]):
        if not f["fingerprint"]:
            continue
        n += 1
        k = (f["branch"], f["fingerprint"])
        if k in seen and seen[k] != f["head"]:
            again += 1
        seen.setdefault(k, f["head"])
    return {"fingerprinted": n, "reraised": again,
            "rate": round(again / n, 4) if n else None}


def report(findings, malformed, until):
    by = collections.defaultdict(list)
    sev = collections.defaultdict(list)
    for f in findings:
        by[f["critic"]].append(f)
        sev[f["severity"]].append(f)
    deferred = collections.Counter(f["fu_class"] or "unclassed" for f in findings if f["bucket"] == "deferred")
    return {
        "until": until or None,
        "findings": len(findings),
        "malformed": malformed,
        "overall": split(findings),
        "critics": {c: split(fs) for c, fs in by.items()},
        "severity": {s: split(fs) for s, fs in sev.items()},
        "critic_severity": {c: {s: split([f for f in fs if f["severity"] == s])
                                for s in sorted({f["severity"] for f in fs})}
                            for c, fs in by.items()},
        "deferred_class": dict(deferred),
        "reraise": reraise(findings),
    }


def pr_unit(f):
    return f["branch"] or "head:" + f["head"]


def cut_until(rows, until):
    cut = parse_ts(until) if until else None
    if cut is None:
        return rows
    return [r for r in rows if not (parse_ts(r.get("ts", "")) or cut) > cut]


def in_window(findings, since, gating_only):
    lo = parse_ts(since) if since else None
    out = []
    for f in findings:
        if gating_only and f["severity"] not in ("critical", "important"):
            continue
        if lo is not None:
            t = parse_ts(f["ts"])
            if t is None or t < lo:
                continue
        out.append(f)
    return out


def ratio(k, n):
    return round(k / n, 4) if n else None


DECIDED = ("agreed", "disproved")
NO_RATIOS = {"decided": None, "decided_prs": None, "author_agreement": None, "author_agreement_ci": None,
             "acceptance_yield": None, "adjudication_coverage": None, "thread_state": None}


def recorded_ratios(fs):
    c = collections.Counter(f["bucket"] for f in fs)
    a, decided, n = c["agreed"], c["agreed"] + c["disproved"], len(fs)
    return dict(NO_RATIOS, decided=decided,
                decided_prs=len({pr_unit(f) for f in fs if f["bucket"] in DECIDED}),
                author_agreement=ratio(a, decided),
                author_agreement_ci=ratio_ci(fs, {"agreed"}, set(DECIDED)),
                acceptance_yield=ratio(a, n),
                adjudication_coverage=ratio(decided, n))


def thread_state_rates(fs):
    v, n = collections.Counter(f["raw_verdict"] for f in fs), len(fs)
    return dict(NO_RATIOS, thread_state={
        "resolved_after_change": v["fixed"], "resolved_without_change": v["disproved"], "open": v["unaddressed"],
        "resolved_after_change_rate": ratio(v["fixed"], n),
        "resolved_without_change_rate": ratio(v["disproved"], n),
        "open_rate": ratio(v["unaddressed"], n),
    })


RATIOS_BY_SOURCE = {RECORDED: recorded_ratios, INFERRED: thread_state_rates, UNKNOWN_SOURCE: lambda fs: dict(NO_RATIOS)}


def reviewer_summary(rows, since, until, gating_only=False, roster=None):
    findings = in_window(fold(cut_until(rows, until)), since, gating_only)
    groups = collections.defaultdict(list)
    for f in findings:
        groups[(f["slug"], f["responding_model"] or "unknown", f["scope"], f["verdict_source"])].append(f)
    out = []
    for (slug, model, scope, source), fs in groups.items():
        c = collections.Counter(f["bucket"] for f in fs)
        row = {
            "slug": slug, "responding_model": model, "scope": scope, "verdict_source": source,
            "reviewer": roster is not None and slug in roster,
            "total": len(fs), "agreed": c["agreed"], "disproved": c["disproved"], "deferred": c["deferred"],
            "unresolved": c["unadjudicated"], "prs": len({pr_unit(f) for f in fs}),
        }
        row.update(RATIOS_BY_SOURCE[source](fs))
        out.append(row)
    out.sort(key=lambda r: (not r["reviewer"], r["slug"], r["responding_model"], r["scope"], r["verdict_source"]))
    return out


MIN_DECIDED = 30
MIN_PRS = 10
DEFAULT_DAYS = 14
HISTORICAL_REVIEWERS = {"coderabbit-outside": "CodeRabbit's outside-diff findings"}


def default_window_start(until):
    end = parse_ts(until) if until else datetime.datetime.now(datetime.timezone.utc)
    day = end.date() - datetime.timedelta(days=DEFAULT_DAYS - 1)
    return day.strftime("%Y-%m-%dT00:00:00Z")


def roster_slugs(path):
    try:
        with open(path, encoding="utf-8") as fh:
            panel = json.load(fh).get("panel") or []
    except (OSError, ValueError, AttributeError):
        return None
    return {p["slug"] for p in panel if isinstance(p, dict) and p.get("slug") and not p.get("drop")} | set(HISTORICAL_REVIEWERS)


def advise(r, agreement_below):
    if not r["reviewer"]:
        return "not-a-reviewer", "not a reviewer (bookkeeping or unmapped slug); no reviewer advice"
    if r["responding_model"] == "unknown":
        return "unknown-model", "responding model not recorded; no advice"
    if r["decided"] < MIN_DECIDED or r["decided_prs"] < MIN_PRS:
        return "insufficient-evidence", ("insufficient evidence (%d decided over %d PR(s); needs >= %d decided over >= %d PRs)"
                                         % (r["decided"], r["decided_prs"], MIN_DECIDED, MIN_PRS))
    pct_v = 100 * r["author_agreement"]
    if pct_v < agreement_below:
        return "low-author-agreement", ("low author agreement; investigate (%.1f%% over %d decided, %d PRs; below %g%%)"
                                        % (pct_v, r["decided"], r["decided_prs"], agreement_below))
    return "ok", "ok (author agreement %.1f%% over %d decided, %d PRs)" % (pct_v, r["decided"], r["decided_prs"])


def summary_report(rows, since, until, roster, agreement_below, window_default, gating=False):
    srows = reviewer_summary(rows, since, until, gating, roster)
    rec = [r for r in srows if r["verdict_source"] == RECORDED]
    advice = []
    for r in rec:
        verdict, text = advise(r, agreement_below)
        advice.append({"slug": r["slug"], "responding_model": r["responding_model"], "scope": r["scope"],
                       "advice": verdict, "text": text})
    return {
        "since": since, "until": until, "window_default": window_default,
        "thresholds": {"min_decided": MIN_DECIDED, "min_prs": MIN_PRS, "agreement_below_pct": agreement_below},
        "roster": None if roster is None else sorted(roster),
        "rows": srows,
        "exclusions": {
            "deferred": sum(r["deferred"] for r in rec),
            "unresolved": sum(r["unresolved"] for r in rec),
            "thread_state_inferred": sum(r["total"] for r in srows if r["verdict_source"] == INFERRED),
            "unknown_source": sum(r["total"] for r in srows if r["verdict_source"] == UNKNOWN_SOURCE),
            "undated": sum(1 for f in fold(cut_until(rows, until)) if parse_ts(f["ts"]) is None) if since else 0,
        },
        "advice": advice,
    }


def print_summary(rep):
    span = "%s .. %s" % (rep["since"] or "(start)", rep["until"] or "now")
    print("=== Quality view: %s (%s) ===" % (span, "trailing %d days, the default" % DEFAULT_DAYS
                                            if rep["window_default"] else "explicit window"))
    print("author_agreement = agreed / (agreed + disproved), fixed counts as agreed, recorded dispositions only;")
    print("acceptance_yield = agreed / all findings, not precision; coverage = decided / all findings.")
    print("Thread-state-inferred (cr-thread-recorder) and unknown-source rows never enter author_agreement.")
    if rep["roster"] is None:
        print("NOTE: critics.json not readable, so no slug counts as a reviewer and no advice is given.")
    if not rep["rows"]:
        print("  no findings in this window")
    else:
        hdr = "  %-28s %-12s %-21s %5s %6s %6s %5s %5s %4s %8s %-13s %9s %8s"
        print(hdr % ("identity", "scope", "verdict_source", "total", "agreed", "disprv", "defer", "unres", "prs",
                     "auth_agr", "95% CI (PR)", "acc_yield", "coverage"))
        for r in rep["rows"]:
            ci = r["author_agreement_ci"]
            print(hdr % (r["slug"] + ":" + r["responding_model"], r["scope"], r["verdict_source"], r["total"],
                         r["agreed"], r["disproved"], r["deferred"], r["unresolved"], r["prs"],
                         pct(r["author_agreement"]) if r["author_agreement"] is not None else "-",
                         "[%.1f,%.1f]" % (100 * ci["lo"], 100 * ci["hi"]) if ci else "-",
                         pct(r["acceptance_yield"]) if r["acceptance_yield"] is not None else "-",
                         pct(r["adjudication_coverage"]) if r["adjudication_coverage"] is not None else "-"))
        inferred = [r for r in rep["rows"] if r["thread_state"]]
        if inferred:
            print("Thread-state proxy (cr-thread-recorder reads thread state, not an author's ruling):")
            th = "  %-28s %-12s %5s %20s %22s %14s"
            print(th % ("identity", "scope", "total", "resolved_after_change", "resolved_without_change", "open_at_merge"))
            for r in inferred:
                t = r["thread_state"]
                print(th % (r["slug"] + ":" + r["responding_model"], r["scope"], r["total"],
                            "%d (%s)" % (t["resolved_after_change"], pct(t["resolved_after_change_rate"])),
                            "%d (%s)" % (t["resolved_without_change"], pct(t["resolved_without_change_rate"])),
                            "%d (%s)" % (t["open"], pct(t["open_rate"]))))
    x = rep["exclusions"]
    print("Not in author_agreement: %d deferred, %d unresolved, %d thread-state-inferred, %d unknown-source, "
          "%d undated (no window holds them)."
          % (x["deferred"], x["unresolved"], x["thread_state_inferred"], x["unknown_source"], x["undated"]))
    print("\n=== Advice (same window, recorded dispositions only; %d decided / %d PRs is a display default) ==="
          % (MIN_DECIDED, MIN_PRS))
    others = []
    for a in rep["advice"]:
        ident = a["slug"] + ":" + a["responding_model"]
        if a["advice"] == "not-a-reviewer":
            others.append(ident if a["scope"] == "diff" else ident + " " + a["scope"])
        else:
            print("  %-28s %-12s %s" % (ident, a["scope"], a["text"]))
    if others:
        print("  not a reviewer (bookkeeping or unmapped slug), no reviewer advice: " + ", ".join(sorted(set(others))))
    if not rep["advice"]:
        print("  no recorded dispositions in this window")
    print("  No reviewer is removed automatically; reviewer modes and precision settings are unchanged.")


def coded(findings, path):
    disproved = {f["id"]: f for f in findings if f["bucket"] == "disproved"}
    if not os.path.isfile(path):
        die("coded sample not found: " + path)
    rows, seen = [], set()
    with open(path, encoding="utf-8") as fh:
        header = fh.readline().rstrip("\n").split("\t")
        if header[:3] != ["id", "critic", "class"]:
            die("coded sample header must start id<TAB>critic<TAB>class")
        for n, line in enumerate(fh, 2):
            if not line.strip():
                continue
            cols = line.rstrip("\n").split("\t")
            if len(cols) < 3:
                die("%s:%d: fewer than three columns" % (path, n))
            fid, critic, cls = cols[:3]
            if fid in seen:
                die("%s:%d: duplicate finding id %s" % (path, n, fid))
            seen.add(fid)
            if fid not in disproved:
                die("%s:%d: %s is not a disproved finding in this ledger cut" % (path, n, fid))
            if disproved[fid]["critic"] != critic:
                die("%s:%d: %s is %s in the ledger, not %s" % (path, n, fid, disproved[fid]["critic"], critic))
            if cls not in CLASSES:
                die("%s:%d: undeclared class %r (declared: %s)" % (path, n, cls, ", ".join(CLASSES)))
            rows.append(dict(disproved[fid], cls=cls))
    counts = collections.Counter(r["cls"] for r in rows)
    out = {"n": len(rows), "prs": len({r["branch"] for r in rows}), "counts": dict(counts), "share": {}, "ci": {}}
    for cls in CLASSES:
        out["share"][cls] = round(counts[cls] / len(rows), 4) if rows else None
        tagged = [dict(r, bucket="hit" if r["cls"] == cls else "miss") for r in rows]
        out["ci"][cls] = ratio_ci(tagged, {"hit"}, {"hit", "miss"})
    return out


def pct(x):
    return "n/a" if x is None else "%.1f%%" % (100 * x)


def ci_s(ci):
    return "" if not ci else "[%.1f, %.1f]" % (100 * ci["lo"], 100 * ci["hi"])


def print_table(rep, tax):
    print("CR ledger cut: until=%s  findings=%d  malformed-lines=%d"
          % (rep["until"] or "(none)", rep["findings"], rep["malformed"]))
    hdr = "%-26s %6s %5s %6s %6s %6s %6s %9s %-14s %s"
    print(hdr % ("critic", "n", "prs", "agreed", "disprv", "defer", "unadj", "precision", "95% CI (PR)", "span"))

    def row(name, s):
        print(hdr % (name, s["n"], s["prs"], s["agreed"], s["disproved"], s["deferred"], s["unadjudicated"],
                     pct(s["precision"]), ci_s(s["precision_ci"]), s["first"][:10] + ".." + s["last"][:10]))
    for name, s in sorted(rep["critics"].items(), key=lambda kv: kv[1]["first"]):
        row(name, s)
    row("ALL", rep["overall"])
    print("\nby severity:")
    for name in ("critical", "important", "suggestion", "unlabelled"):
        if name in rep["severity"]:
            row(name, rep["severity"][name])
    print("\nby critic and severity (critics with 200+ findings):")
    for name, s in sorted(rep["critics"].items(), key=lambda kv: kv[1]["first"]):
        if s["n"] >= 200:
            for sv in ("critical", "important", "suggestion"):
                if sv in rep["critic_severity"][name]:
                    row(name + " " + sv[:4], rep["critic_severity"][name][sv])
    print("\ndeferred by class:",", ".join("%s=%d" % kv for kv in sorted(rep["deferred_class"].items())))
    rr = rep["reraise"]
    print("re-raise: %d of %d fingerprinted findings (%s) repeat a fingerprint already raised at an earlier head of the same PR"
          % (rr["reraised"], rr["fingerprinted"], pct(rr["rate"])))
    if tax:
        print("\ncoded sample of disproved findings: n=%d over %d PRs" % (tax["n"], tax["prs"]))
        for cls in CLASSES:
            print("  %-13s %3d  %6s  %s" % (cls, tax["counts"].get(cls, 0), pct(tax["share"][cls]), ci_s(tax["ci"][cls])))


def main(argv=None):
    ap = argparse.ArgumentParser(description="Review-panel numbers from the CR ledger (no model call).")
    ap.add_argument("--ledger")
    ap.add_argument("--until", help="ISO-8601 UTC cutoff applied to findings and amends, e.g. 2026-10-06T20:00:00Z")
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--sample", type=int, help="print N seeded disproved findings as JSONL, for hand coding")
    ap.add_argument("--seed", type=int, default=4482)
    ap.add_argument("--coded", help="coded sample TSV (id, critic, class, note) to check and tally")
    ap.add_argument("--summary", action="store_true",
                    help="the reviewer scorecard: per slug + responding model + scope + verdict source, with advice")
    ap.add_argument("--since", help="ISO-8601 start of the --summary window (default: the %d days ending at --until, else now)" % DEFAULT_DAYS)
    ap.add_argument("--gating", action="store_true", help="--summary: only critical and important findings")
    ap.add_argument("--artifact", help="--summary: only findings and amends of this artifact")
    ap.add_argument("--perspective", help="--summary: only findings and amends of this perspective")
    ap.add_argument("--agreement-below", type=float, default=40.0,
                    help="--summary: author_agreement %% under which advice says investigate")
    a = ap.parse_args(argv)
    if a.sample is not None and a.sample < 0:
        die("--sample must be a non-negative count, not %d" % a.sample)
    if a.since and parse_ts(a.since) is None:
        die("--since is not an ISO-8601 timestamp: " + a.since)
    rows, malformed = load(a.ledger or default_ledger(), a.until)
    if a.summary:
        rows = [r for r in rows if r.get("kind") not in ("finding", "amend") or (
            (not a.artifact or (r.get("artifact") or "diff") == a.artifact)
            and (not a.perspective or (r.get("perspective") or "off") == a.perspective))]
        since = a.since or default_window_start(a.until)
        if a.until and parse_ts(since) > parse_ts(a.until):
            die("--since %s is after --until %s" % (since, a.until))
        roster = roster_slugs(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "handover", "critics.json"))
        rep = summary_report(rows, since, a.until, roster, a.agreement_below, not a.since, a.gating)
        rep["malformed"] = malformed
        if a.json:
            print(json.dumps(rep, indent=2, sort_keys=True))
        else:
            print_summary(rep)
        return 0
    findings = fold(rows)
    if a.sample is not None:
        pool = sorted((f for f in findings if f["bucket"] == "disproved"), key=lambda f: f["id"])
        pick = random.Random(a.seed).sample(pool, min(a.sample, len(pool)))
        for f in sorted(pick, key=lambda f: f["ts"]):
            print(json.dumps({k: f[k] for k in ("id", "critic", "severity", "ts", "reason", "text")}, ensure_ascii=False))
        return 0
    rep = report(findings, malformed, a.until)
    tax = coded(findings, a.coded) if a.coded else None
    if tax:
        rep["taxonomy"] = tax
    if a.json:
        print(json.dumps(rep, indent=2, sort_keys=True))
    else:
        print_table(rep, tax)
    return 0


if __name__ == "__main__":
    sys.exit(main())
