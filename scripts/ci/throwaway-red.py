"""Throwaway: over a minute passes between two compared runs; side red also compares the raw output as before."""
import sys

d = "scripts/handover/chief-kit/"
for f, marks in (("tests/permanent-core-gate.sh", ["    retired_output=$("]),
                 ("testlib-next-dispatchable-series.sh", ['gh9="$(run9 ', 'b2="$(run9b '])):
    s = open(d + f).read()
    for m in marks:
        assert s.count(m) == 1, m
        s = s.replace(m, "sleep 61\n" + m)
    if sys.argv[1] == "red" and f.startswith("testlib"):
        a = s.index("without_age() {")
        b = s.index("\n", a)
        s = s[:a] + "without_age() { printf '%s\\n' \"$1\"; }" + s[b:]
    open(d + f, "w").write(s)
