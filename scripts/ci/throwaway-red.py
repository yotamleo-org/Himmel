"""Throwaway: the merge step forgets its line on a merge and answers a missing check with another exit code."""
p = "scripts/handover/merge-on-green.sh"
s = open(p).read()
assert s.count('audit "MERGED repo=') == 2 and s.count("    exit 18\n") == 3
s = s.replace('audit "MERGED repo=', 'audit "MARGED repo=').replace("    exit 18\n", "    exit 17\n")
open(p, "w").write(s)
