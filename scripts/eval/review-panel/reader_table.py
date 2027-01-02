#!/usr/bin/env python3
"""reader_table.py <answers folder of one model>...: one row per model from the answers and the verdicts.

Only a finding that would stop the change counts as found or wrong; the last column holds those behind `left over:`."""
import glob
import json
import math
import os
import sys


def wilson(k, n, z=1.96):
    if not n:
        return "no number"
    p = k / n
    m, h = p + z * z / (2 * n), z * math.sqrt(p * (1 - p) / n + z * z / (4 * n * n))
    d = 1 + z * z / n
    return "%.0f %% (%d of %d; %.0f to %.0f)" % (100 * p, k, n, 100 * (m - h) / d, 100 * (m + h) / d)


print("| Model | Planted faults found | Findings that were right | Changes without a planted fault: a wrong finding | "
      "Unreadable | Middle time | Cost a change, list price | Tokens in, out | Left over: right of all |")
print("|---|---|---|---|---|---|---|---|---|")
for d in sys.argv[1:]:
    hit = seeded = right = found = clean = false = bad = 0
    secs, usd, left, tin, tout = [], [], [], 0, 0
    for g in sorted(glob.glob(d + "/*.grade.json")):
        x = json.load(open(g))
        rows = [json.loads(r) for r in open(g.replace(".grade.json", ".jsonl"))]
        res = next(r for r in reversed(rows) if r.get("type") == "result")
        secs.append(rows[0]["secs"])
        usd.append(res.get("total_cost_usd") or 0)
        u = res["usage"]
        tin += u["input_tokens"] + u["cache_read_input_tokens"] + u["cache_creation_input_tokens"]
        tout += u["output_tokens"]
        v = [f["verdict"] for f in x["findings"] if f.get("holds", True)]
        left += [f["verdict"] for f in x["findings"] if not f.get("holds", True)]
        bad += x["answer"] == "unreadable"
        found += len(v)
        right += sum(y != "wrong" for y in v)
        if x["seeded"]:
            seeded += 1
            hit += "planted" in v
        else:
            clean += 1
            false += "wrong" in v
    n = len(secs)
    print("| %s | %s | %s | %s | %d of %d | %.0f s | $%.3f | %d, %d | %d of %d |" % (
        os.path.basename(d.rstrip("/")), wilson(hit, seeded), wilson(right, found), wilson(false, clean), bad, n,
        sorted(secs)[n // 2], sum(usd) / n, tin // n, tout // n,
        sum(y != "wrong" for y in left), len(left)))
