"""Throwaway: the chooser of main, with the new cases."""
import subprocess
p = "scripts/ci/pick-tests.sh"
s = open(p).read()
i = s.index("starts=$(git"); j = s.index("picked=$picked${parts:+"); j = s.index("\n", j); j = s.index("\n", j + 1) + 1 if s[j-1] == "'" else j + 1
t = s[:i] + s[j:]
assert "starts" not in t and "parts" not in t, t[i-100:i+200]
open(p, "w").write(t)
