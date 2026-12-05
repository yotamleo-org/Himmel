"""Pre-registration: freeze the scoring rule and the inputs that decide a verdict, then check them.

usage: prereg.py freeze <out.json> <file> [<file> ...]   after the pilot, before any arm A, B or R run
       prereg.py check <prereg.json>                     exit 1 and name every drift
Files worth freezing: final/arm-paths.tsv, final/domain-map.tsv, final/prune-scope.tsv,
final/prune-exempt.txt, each task's spec json and its prompt-<task>.md. run_one.py refuses an arm A,
B or R run when the arm-paths file or the prompt it is given is not among them. The rule is scoring.RULE.
"""
import csv
import hashlib
import json
import os
import sys


def sha(path):
    return hashlib.sha256(open(path, "rb").read()).hexdigest()


def rule_hash(rule):
    return hashlib.sha256(json.dumps(rule, sort_keys=True).encode()).hexdigest()


def freeze(out, files, rule):
    reg = {"rule": rule, "rule_sha256": rule_hash(rule),
           "files": {os.path.abspath(f): sha(f) for f in files}}
    json.dump(reg, open(out, "w"), indent=1, sort_keys=True)
    return reg


def check(path, rule):
    """Drift of the rule or of any frozen file. Empty list means the registration still holds."""
    try:
        reg = json.load(open(path))
    except (OSError, ValueError) as e:
        return [f"registration unreadable: {e}"]
    out = []
    if reg.get("rule_sha256") != rule_hash(rule):
        out.append("the scoring rule differs from the registered one")
    for f, h in sorted((reg.get("files") or {}).items()):
        if not os.path.exists(f):
            out.append(f"frozen file is gone: {f}")
        elif sha(f) != h:
            out.append(f"frozen file changed after registration: {f}")
    return out


def not_frozen(path, needed):
    """Inputs a run reads that the registration does not hash: a swapped arm-paths file would pass `check` otherwise."""
    try:
        with open(path) as f:
            frozen = set(json.load(f).get("files") or {})
    except (OSError, ValueError):
        return ["registration unreadable"]
    return [f"not part of the registration: {n}" for n in needed if os.path.abspath(n) not in frozen]


def read_scope(path):
    with open(path, newline="") as f:
        return [r for r in csv.DictReader(f, delimiter="\t") if r.get("path")]


if __name__ == "__main__":
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import scoring
    if len(sys.argv) >= 4 and sys.argv[1] == "freeze":
        freeze(sys.argv[2], sys.argv[3:], scoring.RULE)
        print(f"registered {len(sys.argv) - 3} files and the rule in {sys.argv[2]}")
    elif len(sys.argv) == 3 and sys.argv[1] == "check":
        bad = check(sys.argv[2], scoring.RULE)
        print("\n".join(bad) or "registration holds")
        sys.exit(1 if bad else 0)
    else:
        sys.exit(__doc__)
