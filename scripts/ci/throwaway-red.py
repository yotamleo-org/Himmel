def swap(p, *pairs):
    s = open(p).read()
    for a, b in pairs:
        assert a in s, a
        s = s.replace(a, b)
    open(p, "w").write(s)


swap("scripts/check-ci.sh", ("verdict exit=", "verdict exits="), ("mergeStateStatus", "mergeStateStat"))
swap("scripts/cr/impacted-suites.sh", ("fast-local-lock", "fast-local-lok"), ("LOCAL-FAST", "LOCAL-FST"), ("NOT ACCEPTED", "NOT ACEPTED"))
