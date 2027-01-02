#!/usr/bin/env bash
# Throwaway: one test as it is before or after the change, with its seconds and its case lines.
set -u
w="$RUNNER_TEMP/ab"
mkdir -p "$w/home"
if [ "$SIDE" = before ]; then
  git checkout -q "$BEFORE" || exit 1
fi
if [ "$SIDE" = red ]; then python3 -I scripts/ci/throwaway-red.py; fi
rm -f .github/workflows/throwaway-ab.yml
cat > "$w/c.sed" <<'SED'
s/^check() {.*/check() { if [ "$1" = "$2" ]; then echo "PASS $3"; else echo "FAIL: $3 - got $1 want $2"; fail=1; fi; }/
SED
case "$SUITE" in */test-pr-check-context*) sed -f "$w/c.sed" scripts/cr/test-pr-check-context.sh > "$w/ctx"; cat "$w/ctx" > scripts/cr/test-pr-check-context.sh; grep -n '^check()' scripts/cr/test-pr-check-context.sh ;; esac
start=$SECONDS
case "$SUITE" in
  canary/*)
    git ls-files "scripts/*/${SUITE#canary/}" > "$w/list"; cat "$w/list"
    SUITE_LIVE_EXEMPT=/dev/null SUITE_TIER_MODE=all bash scripts/ci/home-canary.sh --only-list "$w/list" . > "$w/out" 2>&1; rc=$?
    echo "AB|$SIDE|$NAME|rc $rc|seconds $((SECONDS - start))|good $(grep -c '^\[PASS\]' "$w/out")|bad $(grep -c '^\[FAIL\]' "$w/out")|live $(grep -c '^\[LIVE-STATE\]' "$w/out")"
    grep -E '^\[(PASS|FAIL|LIVE-STATE)\]|^live-witness|^home-canary' "$w/out"
    exit "$rc" ;;
esac
case "$SUITE" in
  *.mjs) node --test "$SUITE" > "$w/out" 2>&1; rc=$?; tail -n 12 "$w/out"; exit "$rc" ;;
  *.ts) bun test "./$SUITE" > "$w/out" 2>&1; rc=$?; tail -n 8 "$w/out"; exit "$rc" ;;
esac
cat > "$w/stamp.py" <<'PY'
import sys, time
t = time.time()
with open(sys.argv[1], "w") as o, open(sys.argv[2], "w") as a:
    for l in sys.stdin:
        o.write(l)
        a.write("AT|%.1f|%s" % (time.time() - t, l))
PY
prof=""
if [ "$SIDE" = prof ]; then
  cat > "$w/agg.py" <<'PY'
import sys, re, collections
for f in sys.argv[1:]:
    ev = []
    for l in open(f, errors="replace"):
        m = re.match(r"\++T\|(\d+)[.,](\d+)\|(\d+)\|([^|]*)\|(.*)", l)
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
  cat > "$w/prof.env" <<PE
exec 19>>"$w/trace"
BASH_XTRACEFD=19
PE
  printf '%s\n' "PS4='+T|\$EPOCHREALTIME|\$BASHPID|\${BASH_SOURCE[0]-c}:\$LINENO|'" 'set -x' >> "$w/prof.env"
  cat "$w/prof.env"
  prof="$w/prof.env"
fi
HOME="$w/home" BASH_ENV="$prof" bash "$SUITE" 2>&1 | python3 -I "$w/stamp.py" "$w/out" "$w/at"
rc=${PIPESTATUS[0]}
cat "$w/at"
[ -z "$prof" ] || { ls -l "$w/trace"; python3 -I "$w/agg.py" "$w/trace"; }
took=$((SECONDS - start))
grep -E '^ *(ok|PASS|FAIL|not ok|SKIP)' "$w/out" > "$w/cases"
echo "AB|$SIDE|$NAME|rc $rc|seconds $took|good $(grep -cE '^ *(ok|PASS)' "$w/cases")|bad $(grep -cE '^ *(FAIL|not ok)' "$w/cases")"
sed 's/^/CASE|/' "$w/cases"
[ "$rc" -eq 0 ] || tail -n 40 "$w/out"
exit "$rc"
