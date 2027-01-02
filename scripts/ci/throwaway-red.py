"""Throwaway: the state check forgets the new part again."""
p = "scripts/handover/chief-kit/test-tick-state-db.sh"
s = open(p).read()
a = r" -e '^scripts/handover/test-merge-on-green-c\.sh$'"
assert s.count(a) == 1
open(p, "w").write(s.replace(a, ""))
