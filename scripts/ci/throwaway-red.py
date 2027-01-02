p = "scripts/eval/review-panel/score.py"
s = open(p).read()
a = "why = apply_problem(fixtures, key_path, cid, src)"
assert s.count(a) == 1
open(p, "w").write(s.replace(a, "why = apply_problem(fixtures, key_path, cid, None)"))
