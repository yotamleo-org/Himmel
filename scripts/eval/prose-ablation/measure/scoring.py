"""The scoring and keep rule of the final plan (section 4), fixed in code so it can be hashed.

usage: scoring.py pilot <score> <score>              the two arm C runs of a task: use | replace
       scoring.py <prereg.json> <runs.json> [<prune-scope.tsv>]
runs.json: a list of {"task", "arm", "rep", "probe", "judge"}; probe is 0..16, judge 0..4.
Prints one JSON object: a verdict per task (no task vetoes another), the root check, the top-ups owed.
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


def _scores(runs, task, arm):
    return sorted(total(r["probe"], r["judge"]) for r in runs if r["task"] == task and r["arm"] == arm)


def pilot_verdict(scores):
    """Two runs of arm C: the task is used only when both score 15 or less."""
    if len(scores) != RULE["pilot_runs"]:
        raise ValueError(f"a pilot is exactly {RULE['pilot_runs']} runs, got {len(scores)}")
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


def topup_owed(runs, task):
    """Every arm of the task gets two more runs, once, when any compared pair is a close call."""
    arms = {a: _scores(runs, task, a) for a in "ABC"}
    if any(len(v) > RULE["runs_per_arm"] for v in arms.values()):
        return False
    return any(close_call(arms[x], arms[y]) for x, y in RULE["pairs"])


def task_verdict(runs, task):
    s = {a: _scores(runs, task, a) for a in "ABCR"}
    med = {a: statistics.median(v) for a, v in s.items() if v}
    out = {"n": {a: len(v) for a, v in s.items() if v}, "medians": med}
    for big, small in RULE["pairs"]:
        if big in med and small in med:
            lead = med[big] - med[small]
            out[f"{big}-{small}"] = {"lead": round(lead, 2), "class": lead_class(lead)}
    bc = out.get("B-C")
    out["text_set"] = None if bc is None else ("keep" if bc["class"] == "earns" else ("hurt" if bc["class"] == "hurt" else "failed"))
    out["topup_owed"] = topup_owed(runs, task)
    return out


def root_check(runs):
    """Root rule lines earn their place when A leads R by 2.0 or more on either of the two tasks."""
    leads = {}
    for t in RULE["root_check_tasks"]:
        a, r = _scores(runs, t, "A"), _scores(runs, t, "R")
        if a and r:
            leads[t] = round(statistics.median(a) - statistics.median(r), 2)
    if len(leads) < len(RULE["root_check_tasks"]):
        return {"leads": leads, "verdict": "incomplete"}
    earned = any(v >= RULE["keep_lead"] for v in leads.values())
    return {"leads": leads, "verdict": "keep" if earned else "propose-cut"}


def scorecard(runs, scope_rows=()):
    tasks = sorted({r["task"] for r in runs})
    verdicts = {t: task_verdict(runs, t) for t in tasks}
    scope = {}
    for row in scope_rows:
        scope.setdefault(row["task"], []).append(row["path"])
    for t, v in verdicts.items():
        v["prune_scope"] = scope.get(t, []) if v["text_set"] in ("failed", "hurt") else []
    return {"rule": RULE, "tasks": verdicts, "root": root_check(runs)}


def main(argv):
    import os
    if argv and argv[0] == "pilot":
        print(pilot_verdict([float(x) for x in argv[1:]]))
        return
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import prereg
    bad = prereg.check(argv[0], RULE)
    if bad:
        sys.exit("scoring refused, the registered rule or inputs changed:\n  " + "\n  ".join(bad))
    runs = json.load(open(argv[1]))
    rows = prereg.read_scope(argv[2]) if len(argv) > 2 else []
    print(json.dumps(scorecard(runs, rows), indent=1, sort_keys=True))


if __name__ == "__main__":
    main(sys.argv[1:])
