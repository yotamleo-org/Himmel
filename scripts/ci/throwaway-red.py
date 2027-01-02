import re
p = "scripts/eval/review-panel/fixtures/real-007.patch"
s = open(p).read()
n = re.sub(r"(?m)^ (\S.*)$", r" \1 broken", s, count=1)
if n == s:
    n = re.sub(r"(?m)^ (.*\S.*)$", r" \1 broken", s, count=1)
assert n != s
open(p, "w").write(n)
p = "scripts/evidence/gate.sh"
s = open(p).read()
assert "scanner-error" in s and "stray-file" in s
open(p, "w").write(s.replace("scanner-error", "scanner-err").replace("stray-file", "stray"))
