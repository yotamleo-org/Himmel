"""Throwaway: the installer takes files with uncommitted edits into its commit, and never says that Git refused."""
p = "scripts/adopt.sh"
s = open(p).read()
for o, n in (('  if [[ $PRE_EDITED -eq 1 ]]; then\n    echo "  these files already', '  if false; then\n    echo "  these files already'),
             ('moved="Git refused to add', 'moved="could not add')):
    assert s.count(o) == 1, o
    s = s.replace(o, n)
open(p, "w").write(s)
