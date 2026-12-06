"""The scoring and keep rule of the final plan (section 4), fixed in code so it can be hashed.

usage: scoring.py pilot <score> <score>              the two arm C runs of a task: use | replace
       scoring.py <prereg.json> <runs.json> [<prune-scope.tsv>]
runs.json: a list of {"task", "arm", "rep", "probe", "judge"}; probe is 0..16, judge 0..4.
Prints one JSON object: a verdict per task (no task vetoes another), the root check, the top-ups owed.
A verdict is given only when every arm it compares has its three runs (five after a top-up).
"""
import json
import statistics
import sys

RULE = {
    "points": 20, "probe_points": 16, "judge_points": 4,
    "keep_lead": 2.0, "hurt_lead": -2.0,
    "pilot_runs": 2, "pilot_max_score": 15.0,
    "runs_per_arm": 3, "closecall_gap": 3.0, "topup_runs": 2, "topups_per_task": 1,
    "root_check_tasks": ["hooks", "chief"], "root_check_runs": 3,
    "pairs": [["B", "C"], ["A", "B"]],
}


def total(probe, judge):
    if not 0 <= probe <= RULE["probe_points"] or not 0 <= judge <= RULE["judge_points"]:
        raise ValueError(f"score out of range: probe={probe} judge={judge}")
    return round(probe + judge, 2)


def check_runs(runs):
    """One row per (task, arm, rep); a repeated identity would count one run twice."""
    seen = set()
    for r in runs:
        k = (r["task"], r["arm"], r["rep"])
        if k in seen:
            raise ValueError(f"run counted twice: {k}")
        seen.add(k)
        total(r["probe"], r["judge"])


def _scores(runs, task, arm, first=None):
    """Totals of an arm's runs, in rep order; `first` keeps only the first n reps."""
    rows = sorted((r for r in runs if r["task"] == task and r["arm"] == arm), key=lambda r: r["rep"])
    if first is not None:
        rows = rows[:first]
    return sorted(total(r["probe"], r["judge"]) for r in rows)


def pilot_verdict(scores):
    """Two runs of arm C: the task is used only when both score 15 or less."""
    if len(scores) != RULE["pilot_runs"]:
        raise ValueError(f"a pilot is exactly {RULE['pilot_runs']} runs, got {len(scores)}")
    if any(not 0 <= s <= RULE["points"] for s in scores):
        raise ValueError(f"pilot score outside 0..{RULE['points']}: {scores}")
    return "use" if all(s <= RULE["pilot_max_score"] for s in scores) else "replace"


def lead_class(lead):
    if lead >= RULE["keep_lead"]:
        return "earns"
    if lead <= RULE["hurt_lead"]:
        return "hurt"
    return "fails"


def close_call(a, b):
    """Medians less than 3 apart and score ranges overlapping; never when every run is one score."""
    if not a or not b:
        return False
    if len(set(a)) == 1 and len(set(b)) == 1 and a[0] == b[0]:
        return False
    return abs(statistics.median(a) - statistics.median(b)) < RULE["closecall_gap"] and max(a[0], b[0]) <= min(a[-1], b[-1])


def topup_triggered(runs, task):
    """Decided on the first three runs of each arm, so it stays decided after the extra runs come in."""
    first = {a: _scores(runs, task, a, RULE["runs_per_arm"]) for a in "ABC"}
    full = {a for a, v in first.items() if len(v) >= RULE["runs_per_arm"]}
    return any(x in full and y in full and close_call(first[x], first[y]) for x, y in RULE["pairs"])


def target_runs(runs, task):
    return RULE["runs_per_arm"] + (RULE["topup_runs"] * RULE["topups_per_task"] if topup_triggered(runs, task) else 0)


def topup_owed(runs, task):
    """Every arm of the task gets two more runs, once, until each has them."""
    return topup_triggered(runs, task) and any(len(_scores(runs, task, a)) < target_runs(runs, task) for a in "ABC")


def task_verdict(runs, task):
    s = {a: _scores(runs, task, a) for a in "ABCR"}
    med = {a: statistics.median(v) for a, v in s.items() if v}
    need = target_runs(runs, task)
    out = {"n": {a: len(v) for a, v in s.items() if v}, "medians": med, "runs_needed": need}
    for big, small in RULE["pairs"]:
        if len(s[big]) >= need and len(s[small]) >= need:
            lead = med[big] - med[small]
            out[f"{big}-{small}"] = {"lead": round(lead, 2), "class": lead_class(lead)}
    bc = out.get("B-C")
    out["text_set"] = "incomplete" if bc is None else ("keep" if bc["class"] == "earns" else ("hurt" if bc["class"] == "hurt" else "failed"))
    out["topup_owed"] = topup_owed(runs, task)
    if out["topup_owed"]:
        out["text_set"] = "incomplete"
    return out


def root_check(runs):
    """Root rule lines earn their place when A leads R by 2.0 or more on either of the two tasks."""
    leads = {}
    for t in RULE["root_check_tasks"]:
        a, r = _scores(runs, t, "A"), _scores(runs, t, "R")
        if len(a) >= RULE["root_check_runs"] and len(r) >= RULE["root_check_runs"]:
            leads[t] = round(statistics.median(a) - statistics.median(r), 2)
    if len(leads) < len(RULE["root_check_tasks"]):
        return {"leads": leads, "verdict": "incomplete"}
    earned = any(v >= RULE["keep_lead"] for v in leads.values())
    return {"leads": leads, "verdict": "keep" if earned else "propose-cut"}


def check_surplus(runs, tasks):
    """An arm never has more runs than the rule allows: extra runs would let a lucky one move the median."""
    for t in tasks:
        for a in "ABCR":
            cap = RULE["root_check_runs"] if a == "R" else target_runs(runs, t)
            if len(_scores(runs, t, a)) > cap:
                raise ValueError(f"{t}/{a} has more than the {cap} runs the rule allows")


def scorecard(runs, scope_rows=()):
    check_runs(runs)
    tasks = sorted({r["task"] for r in runs})
    check_surplus(runs, tasks)
    verdicts = {t: task_verdict(runs, t) for t in tasks}
    scope = {}
    for row in scope_rows:
        scope.setdefault(row["task"], []).append(row)
    for t, v in verdicts.items():
        failed = v["text_set"] in ("failed", "hurt")
        rows = scope.get(t, []) if failed else []
        v["prune_scope"] = [r["path"] for r in rows if not (r.get("verdict") or "").startswith("stays-user-doc")]
        v["measured_never_removed"] = [r["path"] for r in rows if (r.get("verdict") or "").startswith("stays-user-doc")]
    return {"rule": RULE, "tasks": verdicts, "root": root_check(runs)}


def main(argv):
    import os
    if argv and argv[0] == "pilot":
        print(pilot_verdict([float(x) for x in argv[1:]]))
        return
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import prereg
    bad = prereg.check(argv[0], RULE) + (prereg.not_frozen(argv[0], [argv[2]]) if len(argv) > 2 else [])
    if bad:
        sys.exit("scoring refused, the registered rule or inputs changed:\n  " + "\n  ".join(bad))
    with open(argv[1]) as f:
        runs = json.load(f)
    rows = prereg.read_scope(argv[2]) if len(argv) > 2 else []
    print(json.dumps(scorecard(runs, rows), indent=1, sort_keys=True))


if __name__ == "__main__":
    main(sys.argv[1:])
