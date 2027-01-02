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
HOME="$w/home" bash "$SUITE" 2>&1 | python3 -Iuc 'import sys,time
t=time.time()
for l in sys.stdin: print("AT|%.1f|%s" % (time.time()-t, l.strip()))' > "$w/stamped"
rc=${PIPESTATUS[0]}
grep -E "PASS|FAIL|==" "$w/stamped"
sed "s/^AT|[0-9.]*|//" "$w/stamped" > "$w/out"
took=$((SECONDS - start))
grep -E '^ *(ok|PASS|FAIL|not ok|SKIP)' "$w/out" > "$w/cases"
echo "AB|$SIDE|$NAME|rc $rc|seconds $took|good $(grep -cE '^ *(ok|PASS)' "$w/cases")|bad $(grep -cE '^ *(FAIL|not ok)' "$w/cases")"
sed 's/^/CASE|/' "$w/cases"
[ "$rc" -eq 0 ] || tail -n 40 "$w/out"
exit "$rc"
