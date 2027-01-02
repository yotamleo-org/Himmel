"""Throwaway: a wait for a suite slot whose deadline is over ends with 76 instead of 75."""
p = "scripts/lib/suite-semaphore.sh"
s = open(p).read()
for o in ("            rc=75\n", "            return 75\n", "expired 75\n"):
    assert s.count(o) == 1, o
    s = s.replace(o, o.replace("75", "76"))
open(p, "w").write(s)
