"""Throwaway: the phase of the gate is never read as enforce."""
p = "scripts/lib/interaction-call.sh"
s = open(p).read()
o = '[ "$v" = enforce ]; }; then'
assert s.count(o) == 1
open(p, "w").write(s.replace(o, '[ "$v" = enforced ]; }; then'))
