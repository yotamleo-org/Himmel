#!/usr/bin/env bash
# evidence: a bun test process that never ends is stopped at its limit together with its child, its output is printed and a [TIMEOUT] line names the test file, while a process that ends in time passes (https://www.gnu.org/software/coreutils/)
# verify: fix
# mutate: scripts/ci/run-bun-tests.sh::${args[@]+"${args[@]}"} 2>&1 | tee
# tools: bun
# not-shown: the GitHub check and its job time limit (https://docs.github.com/actions/reference/limits), the several-process branch, the total time of a run, and the login test that left a stand-in behind
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset BUN_TEST_LIMIT_S BUN_TEST_TOTAL_S BUN_TEST_JOBS GITHUB_ACTIONS GITHUB_STEP_SUMMARY
src="$PWD"
w="$(mktemp -d "${HOME:?}/ev-13376.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
sid=""
reap() {
  local f line
  [ -n "$sid" ] || return 0
  for f in /proc/[0-9]*/stat; do
    { IFS= read -r line < "$f"; } 2>/dev/null || continue
    # shellcheck disable=SC2086
    set -- ${line##*) }
    [ "$4" != "$sid" ] || kill -KILL "${line%% *}" 2>/dev/null
  done
  sid=""
}
trap 'reap; rm -rf "$w"' EXIT
mkdir -p "$w/blocked" "$w/quick" || fail "fixture folders"
printf 'import { test } from "bun:test";\ntest("ends at once", () => {});\n' > "$w/quick/a.test.ts"
cat > "$w/blocked/b.test.ts" <<'TS'
import { test } from "bun:test";
import { spawn } from "node:child_process";
import { appendFileSync } from "node:fs";
test("never returns", () => {
  process.on("SIGTERM", () => {});
  const script = 'trap "" TERM; exec sleep 300';
  const child = spawn("sh", ["-c", script], { stdio: "inherit" });
  appendFileSync(process.env.EV_CHILDREN!, child.pid + "\n");
  console.log("output before the wait");
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0);
});
TS
export EV_CHILDREN="$w/children"

run() {
  local rc=0
  (cd "$w" && exec setsid timeout -s KILL 30 bash "$src/scripts/ci/run-bun-tests.sh" "$1" "$1" > "$w/out" 2>&1) &
  sid=$!
  wait "$sid" 2>/dev/null || rc=$?
  return "$rc"
}

echo "a process that ends in time, limit 3 s"
rc=0
BUN_TEST_JOBS=1 BUN_TEST_LIMIT_S=3 BUN_TEST_TOTAL_S=8 run quick || rc=$?
reap
grep -E '^\[(PASS|FAIL|TIMEOUT)\]' "$w/out"
{ [ "$rc" -eq 0 ] && grep -q '^\[PASS\] quick$' "$w/out"; } || fail "the quick suite did not pass (exit $rc)"

echo "a process that never ends and ignores SIGTERM, as does its child; limit 3 s, outer limit 30 s"
began=$SECONDS
rc=0
BUN_TEST_JOBS=1 BUN_TEST_LIMIT_S=3 BUN_TEST_TOTAL_S=8 run blocked || rc=$?
took=$((SECONDS - began))
alive=""
if [ -s "$w/children" ]; then
  while IFS= read -r pid; do
    kill -0 "$pid" 2>/dev/null || continue
    case "$(ps -o stat= -p "$pid")" in Z*) ;; *) alive="$alive $pid" ;; esac
  done < "$w/children"
fi
reap
grep -E 'output before the wait|^\[(PASS|FAIL|TIMEOUT)\]' "$w/out"
echo "exit $rc after $took s"
[ "$took" -lt 25 ] || fail "nothing stopped the process before the outer limit of 30 s"
grep -q 'output before the wait' "$w/out" || fail "the output of the stopped process was not printed"
grep -q '^\[TIMEOUT\] blocked — attempt 1: a bun process reached the 3 s limit and was stopped; last test file started: .*blocked/b\.test\.ts$' "$w/out" || fail "no [TIMEOUT] line names the test file"
{ [ "$rc" -ne 0 ] && grep -q '^\[FAIL\] blocked — failed both attempts' "$w/out"; } || fail "the suite was not failed (exit $rc)"
[ -s "$w/children" ] || fail "the blocking test started no child"
[ -z "$alive" ] || fail "a child of the stopped process lived on:$alive"
echo "EVIDENCE-CLAIM holds"
exit 0
