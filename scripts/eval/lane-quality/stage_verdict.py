#!/usr/bin/env python3
"""stage_verdict.py <stage out dir> - the result table of one Opus-or-Sonnet stage.

Reads what stage.sh wrote: <out>/<class>/<task>/<cell>/runs.jsonl for each call and <out>/stage.jsonl for
the stage's own end. Prints, per class, the tasks finished, the tasks accepted by each cell, the mean cost
of each cell, the cost of the Sonnet-first and the Opus-first policy under each judge price, and the verdict.

A task is finished when both of its cells ran to an outcome; a timeout or a launcher error is an outcome and
counts as not accepted. A share is accepted tasks over finished tasks, compared as exact fractions.
A policy through acceptance costs: Sonnet first, the Sonnet run plus, for the share that failed, one judge
refusal and an Opus run; Opus first, the Opus run plus, for the share that failed, one judge refusal and a
second Opus run.

Exit 0 with the table, 2 when the folder holds no stage output.
"""

import glob
import json
import os
import sys
from fractions import Fraction

CLASSES = ("many-file", "spec-backed", "bug-fix", "ordinary")
JUDGE_PRICES = (1.16, 8.23)
MIN_FINISHED = 4
THIRD = Fraction(1, 3)
TWO_THIRDS = Fraction(2, 3)
DASH = "–"


def arm_of(model):
    name = (model or "").lower()
    if "sonnet" in name:
        return "sonnet"
    if "opus" in name:
        return "opus"
    return None


def last_row(path):
    row = None
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            if line.strip():
                row = json.loads(line)
    return row


def outcome_of(row):
    if row.get("status") == "timeout":
        return "timeout"
    if row.get("plumbing"):
        return str(row["plumbing"])
    return "accepted" if row.get("accept_ok") is True else "rejected"


def load_runs(out):
    runs = []
    for path in sorted(glob.glob(os.path.join(out, "*", "*", "*", "runs.jsonl"))):
        parts = path.split(os.sep)
        klass, task = parts[-4], parts[-3]
        if klass not in CLASSES:
            continue
        row = last_row(path)
        arm = arm_of(row.get("model")) if row else None
        if arm is None:
            continue
        cost = row.get("cost_usd")
        runs.append({"class": klass, "task": task, "arm": arm, "cell": "%s:%s" % (row["model"], row.get("effort") or ""),
                     "outcome": outcome_of(row), "cost": cost if isinstance(cost, (int, float)) else None})
    return runs


def mean(values):
    known = [v for v in values if v is not None]
    return sum(known) / len(known) if known else 0.0


def verdict_for(share_s, share_o, cost_sf, cost_of):
    if share_o - share_s >= THIRD and (cost_sf > cost_of or share_s <= THIRD):
        return "Opus first"
    if share_o <= share_s or (share_s >= TWO_THIRDS and cost_sf <= cost_of):
        return "Sonnet first"
    return "undecided"


def summarise(klass, runs):
    by_task = {}
    for r in runs:
        if r["class"] == klass:
            by_task.setdefault(r["task"], {})[r["arm"]] = r
    finished = [t for t in sorted(by_task) if "sonnet" in by_task[t] and "opus" in by_task[t]]
    row = {"class": klass, "finished": len(finished)}
    if len(finished) < MIN_FINISHED:
        row["verdicts"] = ["not tested"] * 3
        row["accepted"] = (sum(by_task[t]["sonnet"]["outcome"] == "accepted" for t in finished),
                           sum(by_task[t]["opus"]["outcome"] == "accepted" for t in finished))
        row["means"] = (mean([by_task[t]["sonnet"]["cost"] for t in finished]), mean([by_task[t]["opus"]["cost"] for t in finished]))
        row["policy"] = None
        return row
    acc_s = sum(by_task[t]["sonnet"]["outcome"] == "accepted" for t in finished)
    acc_o = sum(by_task[t]["opus"]["outcome"] == "accepted" for t in finished)
    cost_s = mean([by_task[t]["sonnet"]["cost"] for t in finished])
    cost_o = mean([by_task[t]["opus"]["cost"] for t in finished])
    share_s, share_o = Fraction(acc_s, len(finished)), Fraction(acc_o, len(finished))
    policy, verdicts = [], []
    for price in JUDGE_PRICES:
        sf = cost_s + float(1 - share_s) * (price + cost_o)
        of = cost_o + float(1 - share_o) * (price + cost_o)
        policy.append((sf, of))
        verdicts.append(verdict_for(share_s, share_o, sf, of))
    overall = verdicts[0] if verdicts[0] == verdicts[1] else "undecided"
    row.update({"accepted": (acc_s, acc_o), "means": (cost_s, cost_o), "policy": policy, "verdicts": verdicts + [overall]})
    return row


def stage_line(out):
    path = os.path.join(out, "stage.jsonl")
    end = None
    if os.path.isfile(path):
        with open(path, encoding="utf-8") as fh:
            for line in fh:
                try:
                    ev = json.loads(line)
                except ValueError:
                    continue
                if ev.get("event") == "end":
                    end = ev
    if end is None:
        return "stage: partial (no end event)"
    if end.get("result") == "complete":
        return "stage: complete"
    return ("stage: partial %s" % (end.get("reason") or "")).rstrip()


def money(value):
    return "%.2f" % value


def main(argv):
    if len(argv) != 1:
        print("usage: stage_verdict.py <stage out dir>", file=sys.stderr)
        return 2
    out = argv[0]
    runs = load_runs(out) if os.path.isdir(out) else []
    if not runs:
        print("stage_verdict: no stage output under %s" % out, file=sys.stderr)
        return 2
    print("# Stage result")
    print()
    print(stage_line(out))
    print()
    print("| class | finished | accepted Sonnet | accepted Opus | mean cost Sonnet | mean cost Opus | "
          "Sonnet first @%.2f | Opus first @%.2f | Sonnet first @%.2f | Opus first @%.2f | verdict @%.2f | verdict @%.2f | verdict |"
          % (JUDGE_PRICES[0], JUDGE_PRICES[0], JUDGE_PRICES[1], JUDGE_PRICES[1], JUDGE_PRICES[0], JUDGE_PRICES[1]))
    print("|---|---|---|---|---|---|---|---|---|---|---|---|---|")
    for klass in CLASSES:
        r = summarise(klass, runs)
        policy = r["policy"]
        cells = [money(policy[0][0]), money(policy[0][1]), money(policy[1][0]), money(policy[1][1])] if policy else [DASH] * 4
        print("| %s | %d | %d | %d | %s | %s | %s | %s |" % (
            klass, r["finished"], r["accepted"][0], r["accepted"][1], money(r["means"][0]), money(r["means"][1]),
            " | ".join(cells), " | ".join(r["verdicts"])))
    print()
    print("| run | cell | outcome | cost USD |")
    print("|---|---|---|---|")
    for klass in CLASSES:
        for r in sorted((x for x in runs if x["class"] == klass), key=lambda x: (x["task"], x["arm"])):
            print("| %s/%s | %s | %s | %s |" % (klass, r["task"], r["cell"], r["outcome"], money(r["cost"]) if r["cost"] is not None else "unknown"))
    unfinished = []
    for klass in CLASSES:
        arms = {}
        for r in runs:
            if r["class"] == klass:
                arms.setdefault(r["task"], set()).add(r["arm"])
        unfinished += ["%s/%s (only %s ran)" % (klass, t, sorted(a)[0]) for t, a in sorted(arms.items()) if len(a) == 1]
    if unfinished:
        print()
        print("Unfinished tasks, not counted:")
        for line in unfinished:
            print("- %s" % line)
    print()
    print("Notes:")
    print("- A task is finished when both cells ran to an outcome; a timeout or a launcher error is an outcome and counts as not accepted.")
    print("- A class with fewer than %d finished tasks reads not tested." % MIN_FINISHED)
    print("- Thresholds are differences of shares of the finished tasks (accepted over finished): Opus first when Opus's share is ahead by "
          "one third or more and either Sonnet first costs more or Sonnet's share is one third or less; Sonnet first when Opus's share is "
          "no higher, or Sonnet's share is two thirds or more and Sonnet first costs no more; otherwise undecided, and undecided when the "
          "two judge prices (%.2f and %.2f USD) disagree." % JUDGE_PRICES)
    print("- Bank: the stage ran on API credit only and never fell back to the subscription (decision 1137).")
    print("- Guard work off the trust list keeps the router's rule W3, and a class row keeps W3's review; this table writes no routing row.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
