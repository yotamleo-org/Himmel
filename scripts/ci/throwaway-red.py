"""Throwaway: every brief loses its Writes line."""
p = "scripts/handover/chief-kit/gen-briefs.py"
s = open(p).read()
assert s.count("**Writes:**") >= 1
open(p, "w").write(s.replace("**Writes:**", "**Wrote:**"))
