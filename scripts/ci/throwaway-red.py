"""Throwaway: every refusal of go.sh ends with 1 instead of its own number."""
import re

p = "scripts/handover/chief-kit/go.sh"
s = open(p).read()
s, n = re.subn(r"(?m)^(\s+(?:\[.*\|\| )?)exit (10|11)\b", r"\1exit 1", s)
assert n > 20, n
open(p, "w").write(s)
