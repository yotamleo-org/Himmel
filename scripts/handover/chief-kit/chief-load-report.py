#!/usr/bin/env python3
"""chief-load-report.py - read the chief load record and print what one chief costs per worker.

  chief-load-report.py <bucket dir | chief-load.jsonl> [--last N] [--workers N] [--by-role]

Reads the rows chief-load-row.sh appends at each chief handover, and the backfill rows it appends to
chief-load-backfill.jsonl beside the record; writes nothing. A schema 1 row, a schema 2 row and a
backfill row (backfill: true, null for what a transcript cannot give) all read; a key a row lacks is
null. The two files are keyed by shift: for a shift in both, the live row is taken and only its null
fields are filled from the backfill row, so no shift counts twice. A shift only the backfill file
holds comes first, in file order, then the live rows. A resumed generation supersedes its provisional
pulse row before selecting the last N shifts.

Prints one line per shift of the last N (default 7): workers mean, hours, start-up context (at the
first waiter arm), end context, the shift's tokens per live worker-hour and the handover reason.
Then, over the rows that carry hours, workers and both contexts:
  g      tokens per live worker-hour = sum(ctx_end - ctx_start) / sum(workers_mean x hours)
  C_boot start-up context, the median ctx_start
  T(N)   hours a chief lasts with N live workers = (E - C_boot) / (g x N), where E is the mean
         ctx_end of the rows (each shift's peak context); N defaults to the rows' mean workers,
         sum(workers_mean x hours) / sum(hours). With no growth (g = 0) T(N) is undefined.

--by-role reads every row (or the last N with --last). A row with no role (schema 1 and 2) is a chief
row. Per role, over the rows that carry hours, workers and both contexts:
  r          tokens per live worker-hour, as g above
  s          start-up context, the median ctx_start
  per-wake   tokens per wake = sum(ctx_end - ctx_start) / sum(runs), over the rows with runs
  successions/h, startup/h  generations per hour of the role, and that times s
  cap        floor(6 x (100,000 - s) / r), clamped to 8..15
  gap-min    the mean minutes between runs = sum(hours) x 60 / sum(runs)
then the Chief's growth per hour against its mean workers, and the rows with no context figure,
counted per provider (a row with no provider field: t3 when its shift starts t3:, else claude).

Exit: 0 printed; 2 usage or an unreadable record; 3 no row carries the fields the figures need.
"""

import argparse
import json
import math
import os
import statistics
import sys


def read_rows(path):
    rows, seen = [], set()
    with open(path, errors="replace") as fh:
        for line in fh:
            try:
                r = json.loads(line)
            except ValueError:
                continue
            if not isinstance(r, dict):
                continue
            s = r.get("shift")
            if isinstance(s, str):
                if s in seen:
                    continue
                seen.add(s)
            rows.append(r)
    superseded = {r["supersedes"] for r in rows if isinstance(r.get("supersedes"), str)}
    return [r for r in rows if not (r.get("closed_by") == "pulse" and isinstance(r.get("shift"), str)
                                    and r["shift"] in superseded)]


def join(live, backfill):
    by_shift = {r["shift"]: r for r in backfill if isinstance(r.get("shift"), str)}
    live_shifts = {r["shift"] for r in live if isinstance(r.get("shift"), str)}
    out = [r for r in backfill if not (isinstance(r.get("shift"), str) and r["shift"] in live_shifts)]
    for r in live:
        row = dict(r)
        backed = by_shift.get(r["shift"], {}) if isinstance(r.get("shift"), str) else {}
        for k, v in backed.items():
            if k != "backfill" and row.get(k) is None and v is not None:
                row[k] = v
        out.append(row)
    return out


def num(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v)


def full_row(r):
    return (all(num(r.get(k)) for k in ("hours", "workers_mean", "ctx_start", "ctx_end"))
            and r["hours"] > 0 and r["workers_mean"] > 0)


def by_role(rows):
    roles, no_figure = {}, {}
    for r in rows:
        roles.setdefault(r.get("role") or "chief", []).append(r)
        if not (num(r.get("ctx_start")) and num(r.get("ctx_end"))):
            shift = r.get("shift")
            provider = r.get("provider") or ("t3" if isinstance(shift, str) and shift.startswith("t3:") else "claude")
            no_figure[provider] = no_figure.get(provider, 0) + 1
    printed = False
    for role, rs in roles.items():
        full = [r for r in rs if full_row(r)]
        if not full:
            continue
        printed = True
        hours = sum(r["hours"] for r in full)
        worker_hours = sum(r["workers_mean"] * r["hours"] for r in full)
        growth = sum(r["ctx_end"] - r["ctx_start"] for r in full)
        r_rate = growth / worker_hours
        s = statistics.median(r["ctx_start"] for r in full)
        with_runs = [r for r in full if num(r.get("runs")) and r["runs"] > 0]
        runs = sum(r["runs"] for r in with_runs)
        run_growth = sum(r["ctx_end"] - r["ctx_start"] for r in with_runs)
        run_hours = sum(r["hours"] for r in with_runs)
        timed = sum(r["hours"] for r in rs if num(r.get("hours")) and r["hours"] > 0)
        per_hour = len([r for r in rs if num(r.get("hours")) and r["hours"] > 0]) / timed if timed else None
        cap = min(15, max(8, math.floor(6 * (100000 - s) / r_rate))) if r_rate > 0 else None
        f = lambda v, spec: format(v, spec) if v is not None else "-"
        print("role %s rows %d hours %.2f workers %.1f r %s s %s per-wake %s successions/h %s startup/h %s cap %s gap-min %s" % (
            role, len(full), hours, worker_hours / hours, format(round(r_rate), ","), format(round(s), ","),
            f(round(run_growth / runs) if runs else None, ","), f(per_hour, ".2f"),
            f(round(per_hour * s) if per_hour is not None else None, ","), f(cap, "d"),
            f(run_hours * 60 / runs if runs else None, ".1f")))
        if role == "chief":
            print("chief growth per hour %s at workers %.1f" % (format(round(growth / hours), ","), worker_hours / hours))
    total = sum(no_figure.values())
    print("no figure: %d row%s%s" % (total, "" if total == 1 else "s", " (%s)" % ", ".join(
        "%s %d" % kv for kv in sorted(no_figure.items())) if no_figure else ""))
    if not printed:
        print("chief-load-report: no row carries hours, workers and both contexts", file=sys.stderr)
        return 3
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("record")
    ap.add_argument("--last", type=int)
    ap.add_argument("--workers", type=float)
    ap.add_argument("--by-role", action="store_true")
    a = ap.parse_args(argv)
    if a.workers is not None and not (math.isfinite(a.workers) and a.workers > 0):
        ap.error("--workers must be a finite number above 0")
    path = os.path.join(a.record, "chief-load.jsonl") if os.path.isdir(a.record) else a.record
    backfill_path = os.path.join(os.path.dirname(path), "chief-load-backfill.jsonl")
    try:
        backfill = read_rows(backfill_path) if os.path.isfile(backfill_path) else []
    except OSError as e:
        print("chief-load-report: cannot read %s: %s" % (backfill_path, e.strerror), file=sys.stderr)
        return 2
    try:
        live = read_rows(path)
    except OSError as e:
        if not (backfill and not os.path.exists(path) and os.path.basename(path) == "chief-load.jsonl"):
            print("chief-load-report: cannot read %s: %s" % (path, e.strerror), file=sys.stderr)
            return 2
        live = []
    rows = join(live, backfill)
    if a.by_role:
        return by_role(rows[-a.last:] if a.last and a.last > 0 else rows)
    last = 7 if a.last is None else a.last
    rows = rows[-last:] if last > 0 else rows
    full = [r for r in rows if full_row(r)]
    fmt = lambda v, f="%d": f % v if num(v) else "-"
    for r in rows:
        per = None
        if r in full:
            per = (r["ctx_end"] - r["ctx_start"]) / (r["workers_mean"] * r["hours"])
        print("shift %s workers %s hours %s start %s end %s per-worker-hour %s reason %s" % (
            r.get("shift", "-"), fmt(r.get("workers_mean"), "%.1f"), fmt(r.get("hours"), "%.2f"),
            fmt(r.get("ctx_start")), fmt(r.get("ctx_end")), fmt(per), r.get("reason") or "-"))
    counted = [r["refused_milestone_msgs"] for r in rows
               if isinstance(r.get("refused_milestone_msgs"), int) and not isinstance(r.get("refused_milestone_msgs"), bool)]
    if counted:
        print("refused milestone messages: %d over %d shifts that carry the field, %d shifts null (no field)" % (
            sum(counted), len(counted), len(rows) - len(counted)))
    else:
        print("refused milestone messages: null (no shift carries the field)")
    if not full:
        print("chief-load-report: no row of the last %d carries hours, workers and both contexts" % len(rows), file=sys.stderr)
        return 3
    hours = sum(r["hours"] for r in full)
    worker_hours = sum(r["workers_mean"] * r["hours"] for r in full)
    g = sum(r["ctx_end"] - r["ctx_start"] for r in full) / worker_hours
    boot = statistics.median(r["ctx_start"] for r in full)
    end = statistics.mean(r["ctx_end"] for r in full)
    n = a.workers if a.workers is not None else worker_hours / hours
    print("shifts %d of %d, chief-hours %.2f, worker-hours %.1f" % (len(full), len(rows), hours, worker_hours))
    print("tokens per live worker-hour: %s" % format(round(g), ","))
    print("start-up context (median at the first waiter arm): %s" % format(round(boot), ","))
    if g <= 0:
        print("T(%.1f) undefined: no context growth in these shifts" % n)
    else:
        print("T(%.1f) = %.2f h, handing over at the mean peak context %s" % (n, (end - boot) / (g * n), format(round(end), ",")))
    return 0


if __name__ == "__main__":
    sys.exit(main())
