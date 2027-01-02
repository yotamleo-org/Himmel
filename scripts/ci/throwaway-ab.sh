#!/usr/bin/env bash
# Throwaway: one test as it is before or after the change, with its seconds and its case lines.
set -u
w="$RUNNER_TEMP/ab"
mkdir -p "$w/home"
if [ "$SIDE" = before ]; then
  git checkout -q "$BEFORE" || exit 1
fi
rm -f .github/workflows/throwaway-ab.yml
start=$SECONDS
case "$SUITE" in
  *.mjs) node --test "$SUITE" > "$w/out" 2>&1; rc=$?; tail -n 12 "$w/out"; exit "$rc" ;;
  *.ts) bun test "./$SUITE" > "$w/out" 2>&1; rc=$?; tail -n 8 "$w/out"; exit "$rc" ;;
esac
case "$SIDE:$NAME" in
  after:test-chief-c*|after:test-chief-b*) SUITE_LIVE_EXEMPT="" bash scripts/ci/live-witness.sh run --label "$NAME" -- bash "$SUITE" > "$w/out" 2>&1 ;;
  *) HOME="$w/home" bash "$SUITE" > "$w/out" 2>&1 ;;
esac
rc=$?
took=$((SECONDS - start))
grep -E '^ *(ok|PASS|FAIL|not ok|SKIP)' "$w/out" > "$w/cases"
echo "AB|$SIDE|$NAME|rc $rc|seconds $took|good $(grep -cE '^ *(ok|PASS)' "$w/cases")|bad $(grep -cE '^ *(FAIL|not ok)' "$w/cases")"
sed 's/^/CASE|/' "$w/cases"
grep -F "[LIVE-STATE]" "$w/out"
[ "$rc" -eq 0 ] || tail -n 40 "$w/out"
exit "$rc"
