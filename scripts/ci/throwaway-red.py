import os
c = "scripts/cr/pr-check-context.sh"
x = open(c).read()
new = """        while [ "$d" != "${d%/*}" ]; do
            d=${d%/*}
"""
assert x.count(new) == 1
if ".." in os.environ["SUITE"]:
    x = x.replace(new, "        while false; do\n")
else:
    x = x.replace(new, """        while d=$(dirname "$d") && [ "$d" != . ]; do\n""")
open(c, "w").write(x)
t = open("scripts/test-adopt-claude-only-gate.sh").read()
cut = t.index('echo "ok: C2')
t = t[:cut]
a = 'adopt_project claude-only "$hermetic_path" || fail "C1'
assert t.count(a) == 1
env = '''cat > "$work/prof.env" <<'PE'
exec 19>>"$PROF"
BASH_XTRACEFD=19
PS4='+T|$EPOCHREALTIME|$BASHPID|${BASH_SOURCE[0]-c}:$LINENO|'
set -x
PE
export PROF="$work/adopt.trace" BASH_ENV="$work/prof.env"
'''
t = t.replace(a, env + a)
b = 'rc=0; out=$(gate_run claude-only "$claude_ok" 2>&1) || rc=$?'
assert t.count(b) == 1
t = t.replace(b, 'export PROF="$work/gate.trace"\n' + b)
t += '''
export PROF="$work/uninstall.trace"
( cd "$work/claude-only" && HOME="$work/claude-only-home" HIMMEL_UNINSTALL_REAL_HOME=1 bash "$repo_root/scripts/uninstall.sh" --yes --skip-tasks </dev/null ) >/dev/null 2>&1; echo "uninstall rc $?"
unset BASH_ENV PROF
cat > "$work/agg.py" <<'PY'
import sys, re, collections
for f in sys.argv[1:]:
    ev = []
    for l in open(f, errors="replace"):
        m = re.match(r"\\++T\\|(\\d+)[.,](\\d+)\\|(\\d+)\\|([^|]*)\\|(.*)", l)
        if m: ev.append((float(m[1] + "." + m[2]), m[4].split("/")[-1], m[5][:90]))
    ev.sort(key=lambda e: e[0])
    s = collections.Counter(); n = collections.Counter(); ex = {}
    for x, y in zip(ev, ev[1:]):
        s[x[1]] += y[0] - x[0]; n[x[1]] += 1; ex.setdefault(x[1], x[2])
    by = collections.Counter()
    for k, v in s.items(): by[k.split(":")[0]] += v
    print("PROF|%s|total %.1f|lines %d" % (f.split("/")[-1], ev[-1][0] - ev[0][0], len(ev)))
    for k, v in by.most_common(14): print("PROF|  file %6.2f %s" % (v, k))
    for k, v in s.most_common(45): print("PROF|  %6.2f x%-5d %s  %s" % (v, n[k], k, ex[k]))
PY
"$real_python3" -I "$work/agg.py" "$work/adopt.trace" "$work/gate.trace" "$work/uninstall.trace"
echo "ok: profile"
'''
open("scripts/test-throwaway-prof.sh", "w").write(t)
