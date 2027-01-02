p = "scripts/handover/chief-kit/next-dispatchable.sh"
s = open(p).read()
assert "LOCAL" in s and "stale-gh" in s
open(p, "w").write(s.replace("LOCAL", "LOCL").replace("stale-gh", "stale-g"))
