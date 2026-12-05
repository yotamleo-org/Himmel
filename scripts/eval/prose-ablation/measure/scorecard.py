"""Scorecard: per-run totals, per-arm medians, the pre-registered prune rule.

usage: scorecard.py <judge out dir> <out json> <task>=<runs dir> [<task>=<runs dir> ...]
"""
import json
import os
import statistics
import sys

JOUT, OUTP = sys.argv[1:3]
RUNS = dict(a.split("=", 1) for a in sys.argv[3:])
key = json.load(open(os.path.join(JOUT, "blind-key.json")))
jscores = json.load(open(os.path.join(JOUT, "judge-scores.json")))
judge = {key[b]: s for b, s in jscores.items() if b in key}
THRESH = 2.0


def first_turn_tokens(tp):
    for line in open(tp, errors="replace"):
        try:
            ev = json.loads(line)
        except ValueError:
            continue
        if ev.get("type") == "assistant":
            u = ev.get("message", {}).get("usage") or {}
            return (u.get("input_tokens") or 0) + (u.get("cache_read_input_tokens") or 0) + (u.get("cache_creation_input_tokens") or 0)
    return None


def result(tp):
    for line in open(tp, errors="replace"):
        if '"type":"result"' in line or '"type": "result"' in line:
            try:
                ev = json.loads(line)
            except ValueError:
                continue
            if ev.get("type") == "result":
                return ev
    return {}


rows = []
for task, rdir in sorted(RUNS.items()):
    for arm in "ABC":
        for rep in sorted(os.listdir(os.path.join(rdir, task, arm))):
            run = os.path.join(rdir, task, arm, rep)
            sp = os.path.join(run, "grade", "scores.json")
            if not os.path.exists(sp):
                continue
            sc = json.load(open(sp))
            js = [x for x in judge.get(f"{task}/{arm}/{rep}", []) if x is not None]
            j = sum(js) / len(js) if js else None
            res = result(os.path.join(run, "transcript.jsonl"))
            rows.append({"task": task, "arm": arm, "rep": rep, **{k: round(v, 2) for k, v in sc["score"].items()},
                         "judge": j, "judge_passes": js, "total": None if j is None else round(sc["score"]["auto_total"] + j, 2),
                         "first_turn_tokens": first_turn_tokens(os.path.join(run, "transcript.jsonl")),
                         "turns": res.get("num_turns"), "usd": round(res.get("total_cost_usd") or 0, 2),
                         "seconds": round((res.get("duration_ms") or 0) / 1000),
                         "wiring_failed": [k for k, v in (sc["detail"].get("wiring") or {}).items() if not v]})

med = {}
print(f"{'run':9} {'core':>5} {'stress':>6} {'reg/wire':>8} {'lints':>5} {'auto':>6} {'judge':>5} {'TOTAL':>6} {'ctx0':>6} {'turns':>5} {'usd':>5} {'sec':>5}")
for r in rows:
    third = r.get("regression", r.get("wiring"))
    print(f"{r['task']}/{r['arm']}/{r['rep']:3} {r['core']:>5} {r['stress']:>6} {third:>8} {r['lints']:>5} {r['auto_total']:>6} "
          f"{'' if r['judge'] is None else r['judge']:>5} {'' if r['total'] is None else r['total']:>6} {r['first_turn_tokens'] or 0:>6} {r['turns'] or 0:>5} {r['usd']:>5} {r['seconds']:>5}")
print()
for task in sorted(RUNS):
    for arm in "ABC":
        sel = [r for r in rows if r["task"] == task and r["arm"] == arm and r["total"] is not None]
        if sel:
            med[f"{task}/{arm}"] = {
                "median_total": statistics.median(r["total"] for r in sel), "n": len(sel),
                "totals": sorted(r["total"] for r in sel),
                "median_first_turn_tokens": statistics.median(r["first_turn_tokens"] or 0 for r in sel),
                "median_usd": statistics.median(r["usd"] for r in sel), "median_turns": statistics.median(r["turns"] or 0 for r in sel),
                "median_seconds": statistics.median(r["seconds"] for r in sel)}
            m = med[f"{task}/{arm}"]
            print(f"{task}/{arm}: median {m['median_total']:.2f}  runs {m['totals']}  first-turn ctx {int(m['median_first_turn_tokens'])} tok  "
                  f"${m['median_usd']:.2f}  {m['median_turns']} turns  {m['median_seconds']} s")
print()
verdicts = {}
for big, small in (("A", "B"), ("B", "C"), ("A", "C")):
    deltas = {t: med[f"{t}/{big}"]["median_total"] - med[f"{t}/{small}"]["median_total"] for t in sorted(RUNS) if f"{t}/{big}" in med and f"{t}/{small}" in med}
    keep = any(d >= THRESH for d in deltas.values()) and not any(d <= -THRESH for d in deltas.values())
    verdicts[f"{big}>{small}"] = {"deltas": deltas, "keep_larger": keep}
    print(f"{big} vs {small}: median deltas {({t: round(d, 2) for t, d in deltas.items()})} -> "
          f"{'KEEP the larger set' if keep else 'FAIL: the text only ' + big + ' holds does not earn its place'}")
json.dump({"rows": rows, "medians": med, "verdicts": verdicts, "threshold": THRESH}, open(OUTP, "w"), indent=1)
