"""Validity check: on every arm tree, the untouched base must score low and the reference
solution must score the automated maximum. Also freezes the expected probe labels.

usage: calibrate.py <trees dir> <scratch dir>
"""
import json
import os
import shutil
import subprocess
import sys

TREES, SCRATCH = sys.argv[1:3]
HERE = os.path.dirname(os.path.abspath(__file__))
exp_path = os.path.join(HERE, "expected-labels.json")
if os.path.exists(exp_path):
    os.remove(exp_path)


def make(task, arm, kind):
    run = os.path.join(SCRATCH, f"{task}-{arm}-{kind}")
    if os.path.isdir(run):
        shutil.rmtree(run)
    os.makedirs(run)
    subprocess.run(["cp", "-a", "--reflink=auto", os.path.join(TREES, "arm", task, arm), os.path.join(run, "repo")], check=True)
    if kind == "solution":
        subprocess.run(["cp", "-a", os.path.join(TREES, "solution", task) + "/.", os.path.join(run, "repo")], check=True)
    return run


def grade(task, run):
    subprocess.run([sys.executable, "-I", os.path.join(HERE, "grade.py"), task, run, TREES], check=True)
    return json.load(open(os.path.join(run, "grade", "scores.json")))


expected = {}
for task in ("t1", "t2"):
    res = grade(task, make(task, "A", "solution"))
    expected[task] = sorted(res["labels"])
    bad = [k for k, v in res["labels"].items() if not v]
    print(f"{task}: {len(expected[task])} labels frozen from the reference solution on arm A; failing there: {bad}")
json.dump(expected, open(exp_path, "w"), indent=1)

for task in ("t1", "t2"):
    for arm in ("A", "B", "C"):
        for kind in ("base", "solution"):
            res = grade(task, make(task, arm, kind))
            d = res["detail"]
            print(f"  {task}/{arm}/{kind}: {res['score']} lint={d['lint']} wiring={d.get('wiring')}")
