#!/usr/bin/env bash
# evidence: the latest stop of a hanging config UI suite leaves at least 60 s of the job's time limit beside the longest measured rest of the job, and a second try cut short by that stop still prints its output, names the test file and fails the suite (https://docs.github.com/actions/reference/limits)
# verify: fix
# mutate: scripts/ci/run-bun-tests.sh::total=650
# tools: bun
# not-shown: a real GitHub job with a hanging test, and the telegram suite, whose stop is unchanged (https://docs.github.com/actions/reference/limits)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset BUN_TEST_LIMIT_S BUN_TEST_TOTAL_S BUN_TEST_JOBS GITHUB_ACTIONS GITHUB_STEP_SUMMARY
src="$PWD"
w="$(mktemp -d "${HOME:?}/ev-13636.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, and the checkout guard exempts temp paths
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/blocked" "$w/quick" || fail "fixture folders"
printf 'import { test } from "bun:test";\ntest("ends at once", () => {});\n' | tee "$w/quick/a.test.ts" > "$w/blocked/a.test.ts"
cat > "$w/blocked/b.test.ts" <<'TS'
import { test } from "bun:test";
test("never returns", () => {
  console.log("output before the wait");
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0);
});
TS

rest=187
job="$(awk '/^  bun-suites:$/ { on = 1; next } on && /^  [a-z]/ { exit } on && $1 == "timeout-minutes:" { print $2 * 60; exit }' .github/workflows/ci.yml)"
(cd "$w" && bash -x "$src/scripts/ci/run-bun-tests.sh" scripts/config-ui quick > "$w/out" 2>&1) || fail "the quick suite did not pass"
total="$(sed -n 's/^+* total=//p' "$w/out" | tail -1)"
echo "job limit ${job:-none} s, longest rest $rest s, latest stop ${total:-none} s"
[[ ${job:-} =~ ^[0-9]+$ && ${total:-} =~ ^[0-9]+$ ]] || fail "a limit could not be read"
echo "left after a hang: $((job - rest - total)) s"
[ $((job - rest - total)) -ge 60 ] || fail "less than 60 s of the job are left"

for jobs in 1 2; do
  echo "a test that never ends, $jobs process(es), limit 6 s, latest stop 10 s"
  rc=0
  (cd "$w" && BUN_TEST_JOBS=$jobs BUN_TEST_LIMIT_S=6 BUN_TEST_TOTAL_S=10 timeout -s KILL 40 bash "$src/scripts/ci/run-bun-tests.sh" blocked blocked > "$w/out" 2>&1) || rc=$?
  echo "exit $rc"
  grep -qE '^\[TIMEOUT\] blocked — attempt 2: a bun process reached the [1-4] s limit and was stopped; last test file started: .*blocked/b\.test\.ts$' "$w/out" || fail "the second try was not cut short with a line that names the file"
  [ "$(grep -c 'output before the wait' "$w/out")" -eq 2 ] || fail "the output of both tries was not printed"
  { [ "$rc" -ne 0 ] && grep -q '^\[FAIL\] blocked — failed both attempts' "$w/out"; } || fail "the suite was not failed"
  echo "second try cut short, output printed twice, file named, suite failed"
done
echo "EVIDENCE-CLAIM holds"
exit 0
