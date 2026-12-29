#!/usr/bin/env bash
# evidence: test-claude-api.sh cuts the API lane suite into shards and runs every shard of every test file exactly once, through a pool that never holds more than API_LANE_TEST_JOBS node processes at a time, and any failing shard fails the suite, as does a shard that registers no case, and a TERM sent to the suite alone stops its node processes.
# not-shown: the wall-clock time of the real suite on a CI shard (the driver runs a stub node, not the tests), and the managed-call TERM cases, which need a real fleet manifest and /proc (https://man7.org/linux/man-pages/man5/proc.5.html)
# mutate: scripts/api-lane/test-claude-api.sh::"judge-call|2/4|judge-call.test.mjs"
# billed-exempt: hermetic evidence driver running test-claude-api.sh against a stub node; it makes no billed call
# verify: fix
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
suite=scripts/api-lane/test-claude-api.sh
[ -f "$suite" ] || fail "no suite at this ref"

work="$(mktemp -d "${TMPDIR:?}/ev-12077.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/live" || fail "no scratch folders"
# shellcheck disable=SC2016 # the stub's variables expand when the stub runs
printf '%s\n' \
  '#!/bin/bash' \
  'echo "$CLAUDE_API_TEST_PART $*" >>"$STUB_LOG"' \
  'mkdir "$STUB_LIVE/$$"' \
  '[ -z "${STUB_HANG:-}" ] || exec sleep 30' \
  'sleep 0.4' \
  'n=$(ls "$STUB_LIVE" | wc -l)' \
  'echo "$n" >>"$STUB_PEAK"' \
  'rmdir "$STUB_LIVE/$$"' \
  'case " ${STUB_FAIL:-} " in *" $CLAUDE_API_TEST_PART "*) exit 1 ;; esac' \
  'case " ${STUB_EMPTY:-} " in *" $CLAUDE_API_TEST_PART "*) echo "✔ ${!#} (1ms)" ;; esac' \
  'exit 0' >"$work/bin/node"
chmod +x "$work/bin/node"

run_suite() {
  : >"$work/calls"
  : >"$work/peak"
  PATH="$work/bin:$PATH" STUB_LOG="$work/calls" STUB_PEAK="$work/peak" STUB_LIVE="$work/live" API_LANE_TEST_JOBS=3 STUB_FAIL="${1:-}" \
    bash "$suite" >"$work/out" 2>&1
}

echo "1. a clean run: every shard once, at most 3 at a time"
run_suite
rc=$?
echo "   exit $rc, $(wc -l <"$work/calls" | tr -d ' ') node processes, peak $(sort -n "$work/peak" | tail -n 1 | tr -d " ") at once"
[ "$rc" -eq 0 ] || fail "the suite failed with every shard passing"

bad=''
for spec in judge-call:4 claude-api:2 claude-api-ledger:2 claude-api-routing:2 claude-api-chain:2 bulk-call:2 gemini-api:2 openai-api:1; do
  file="${spec%%:*}" n="${spec##*:}"
  for k in $(seq 1 "$n"); do
    c="$(grep -c "^$k/$n .*/$file\.test\.mjs\$" "$work/calls")"
    echo "   $file part $k/$n ran $c time(s)"
    [ "$c" = 1 ] || bad="$bad $file $k/$n ran $c times;"
  done
done
c="$(grep -c '^1/1 .*station-fallback\.test\.mjs .*shift-spend\.test\.mjs$' "$work/calls")"
echo "   station-fallback and shift-spend ran $c time(s)"
[ "$c" = 1 ] || bad="$bad station-fallback and shift-spend ran $c times;"
total="$(wc -l <"$work/calls" | tr -d ' ')"
[ "$total" = 18 ] || bad="$bad $total node processes, not 18;"
peak="$(sort -n "$work/peak" | tail -n 1 | tr -d " ")"
[ "${peak:-0}" -ge 2 ] || bad="$bad the shards never overlapped (peak ${peak:-0});"
[ "${peak:-0}" -le 3 ] || bad="$bad peak $peak exceeds API_LANE_TEST_JOBS=3;"
[ -z "$bad" ] || fail "$bad"

echo "2. one failing shard fails the suite"
run_suite "2/4"
rc=$?
echo "   exit $rc with judge-call part 2/4 failing"
[ "$rc" -ne 0 ] || fail "the suite passed with a failing shard"
grep -q '^== judge-call part 2/4$' "$work/out" || fail "the failing shard has no section in the output"
STUB_EMPTY="2/4" run_suite
rc=$?
echo "   exit $rc with judge-call part 2/4 registering no case"
[ "$rc" -ne 0 ] || fail "the suite passed with a shard that registers no case"
echo "3. a TERM to the suite alone reaches its node processes"
rm -rf "$work/live"
mkdir "$work/live" || fail "no scratch folders"
PATH="$work/bin:$PATH" STUB_LOG="$work/calls" STUB_PEAK="$work/peak" STUB_LIVE="$work/live" API_LANE_TEST_JOBS=3 STUB_HANG=1 \
  bash "$suite" >"$work/out" 2>&1 &
suite_pid=$!
tries=0
while [ -z "$(ls "$work/live")" ] && [ "$tries" -lt 100 ] && kill -0 "$suite_pid" 2>/dev/null; do
  sleep 0.1
  tries=$((tries + 1))
done
[ -n "$(ls "$work/live")" ] || fail "no stub node started, so the TERM check would prove nothing"
kill -0 "$suite_pid" 2>/dev/null || fail "the suite exited before the TERM"
kill -TERM "$suite_pid" || fail "cannot send the TERM to the suite"
wait "$suite_pid" 2>/dev/null
left=0
for d in "$work/live"/*; do
  [ -d "$d" ] || continue
  if kill -0 "${d##*/}" 2>/dev/null; then left=$((left + 1)); kill "${d##*/}" 2>/dev/null; fi
done
echo "   $left node process(es) left running after the TERM"
[ "$left" -eq 0 ] || fail "$left node processes outlived a TERM to the suite"
echo "EVIDENCE-CLAIM holds"
