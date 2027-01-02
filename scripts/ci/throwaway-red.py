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

g = "scripts/hooks/block-unresolved-cr-merge.sh"
y = open(g).read()
assert y.count("sleep 0.05") == 1
open(g, "w").write(y.replace("sleep 0.05", "sleep 0.2").replace("secs * 20", "secs * 5"))
AGG = 'import sys, re, collections\nfor f in sys.argv[1:]:\n    ev = []\n    for l in open(f, errors="replace"):\n        m = re.match(r"\\++T\\|(\\d+)[.,](\\d+)\\|(\\d+)\\|([^|]*)\\|(.*)", l)\n        if m: ev.append((float(m[1] + "." + m[2]), m[4].split("/")[-1], m[5][:90]))\n    ev.sort(key=lambda e: e[0])\n    s = collections.Counter(); n = collections.Counter(); ex = {}\n    for x, y in zip(ev, ev[1:]):\n        s[x[1]] += y[0] - x[0]; n[x[1]] += 1; ex.setdefault(x[1], x[2])\n    by = collections.Counter()\n    for k, v in s.items(): by[k.split(":")[0]] += v\n    print("PROF|%s|total %.1f|lines %d" % (f.split("/")[-1], ev[-1][0] - ev[0][0], len(ev)))\n    for k, v in by.most_common(14): print("PROF|  file %6.2f %s" % (v, k))\n    for k, v in s.most_common(45): print("PROF|  %6.2f x%-5d %s  %s" % (v, n[k], k, ex[k]))\n'
t = open("scripts/test-uninstall-two-projects.sh").read()
run = 'for c in $cases; do "case_$c" > "$TMP/$c.out" 2>&1 & done'
assert t.count(run) == 1 and t.count("set --\n") == 1
nine = t.replace("set --\n", "set --\ncases='a b c d e f g h i'\n").replace(
    run, 'for c in $cases; do ( s=$SECONDS; "case_$c" > "$TMP/$c.out" 2>&1; echo "PROF|case $c took $((SECONDS - s))" ) & done')
open("scripts/test-throwaway-nine.sh", "w").write(nine)
env = """cat > "$TMP/prof.env" <<'PE'
exec 19>>"$PROF"
BASH_XTRACEFD=19
PS4='+T|$EPOCHREALTIME|$BASHPID|${BASH_SOURCE[0]-c}:$LINENO|'
set -x
PE
"""
one = t.replace("set --\n", "set --\ncases='b'\n").replace(run, env + run)
u = 'bash "$R/scripts/uninstall.sh" --yes'
assert one.count(u) >= 1
one = one.replace(u, 'BASH_ENV="$TMP/prof.env" PROF="$TMP/un.trace" ' + u, 1)
one = one.replace('echo "RESULT:', "cat > \"$TMP/agg.py\" <<'PY'\n" + AGG + 'PY\npython3 -I "$TMP/agg.py" "$TMP/un.trace"\necho "RESULT:')
open("scripts/test-throwaway-one.sh", "w").write(one)
