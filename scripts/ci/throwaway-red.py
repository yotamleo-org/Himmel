"""Throwaway: the list and the limits as before the repair."""
p = "scripts/ci/run-shell-tests.sh"
s = open(p).read()
for o in ("scripts/test-check-ci-b.sh  extended\n", "scripts/test-check-ci-c.sh  extended\n"):
    assert s.count(o) == 1
    s = s.replace(o, "")
open(p, "w").write(s)
