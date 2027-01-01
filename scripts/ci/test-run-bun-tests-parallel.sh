#!/usr/bin/env bash
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RUNNER="${RUN_BUN_TESTS_SCRIPT:-$ROOT/scripts/ci/run-bun-tests.sh}"
# shellcheck source=scripts/lib/prim.sh
. "$ROOT/scripts/lib/prim.sh" || exit 1
tmp=$(tmpdir) || exit 1
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/home" "$tmp/fx/sub" "$tmp/runs" || exit 1
export HOME="$tmp/home"
export SUITE_FLAKE_REPO_ID=fixture-repo SUITE_FLAKE_LEDGER="$tmp/ledger.jsonl"
export BUN_PAR_RUNS="$tmp/runs"
unset GITHUB_ACTIONS GITHUB_STEP_SUMMARY BUN_TEST_JOBS BUN_TEST_LIMIT_S BUN_TEST_TOTAL_S BUN_PAR_FAIL_FILE BUN_PAR_PASSED_ONCE
i=1
while [ "$i" -le 6 ]; do
  cat > "$tmp/fx/f$i.test.ts" <<TS
import { test, expect } from "bun:test";
import { appendFileSync } from "node:fs";
appendFileSync(process.env.BUN_PAR_RUNS + "/f$i", "x\n");
test("f$i one", () => expect(1).toBe(1));
test("f$i two", () => expect(process.env.BUN_PAR_FAIL_FILE === "f$i" && !process.env.BUN_PAR_PASSED_ONCE ? 0 : 2).toBe(2));
TS
  i=$((i + 1))
done
cat > "$tmp/fx/sub/deep.test.ts" <<'TS'
import { test, expect } from "bun:test";
test("deep", () => expect(1).toBe(1));
TS
cat > "$tmp/fx/skip.test.mjs" <<'TS'
import { test, expect } from "bun:test";
test("skipped by pattern", () => expect(1).toBe(2));
TS
runs_of() { wc -l < "$tmp/runs/$1" 2>/dev/null || printf 0; }
run() {
  rm -rf "$tmp/runs" "$tmp/ledger.jsonl" "$tmp/out.xml"
  mkdir -p "$tmp/runs" || exit 1
  rc=0
  (cd "$tmp" && bash "$RUNNER" fx "$@" > "$tmp/output" 2>&1) || rc=$?
}
ran_lines() { grep -c '^Ran [0-9]* tests\{0,1\} across' "$tmp/output"; }

run fx --path-ignore-patterns='fx/*.mjs' --reporter=junit --reporter-outfile="$tmp/out.xml"
[ "$rc" -eq 0 ] || { printf 'FAIL: parallel suite must pass (rc=%s)\n' "$rc"; cat "$tmp/output"; exit 1; }
[ "$(ran_lines)" -eq 4 ] || { printf 'FAIL: 7 files must run as 4 buckets, got %s Ran lines\n' "$(ran_lines)"; exit 1; }
for f in f1 f2 f3 f4 f5 f6; do [ "$(runs_of "$f")" -eq 1 ] || { printf 'FAIL: %s must run exactly once\n' "$f"; exit 1; }; done
[ "$(grep -c '<testsuite name=' "$tmp/out.xml")" -eq 7 ] || { printf 'FAIL: merged JUnit must hold all 7 files\n'; exit 1; }
grep -q '^<testsuites name="bun test" tests="13" assertions="13" failures="0" skipped="0" ' "$tmp/out.xml" || { printf 'FAIL: merged JUnit totals wrong\n'; head -2 "$tmp/out.xml"; exit 1; }
! grep -q 'skip.test.mjs' "$tmp/out.xml" || { printf 'FAIL: an ignored file ran\n'; exit 1; }
grep -q '^\[PASS\] fx$' "$tmp/output" || exit 1
printf 'PASS: a multi-file suite runs as 4 buckets with merged JUnit totals and the ignore pattern honoured\n'

run fx --path-ignore-patterns 'fx/*.mjs' --dots --reporter=junit --reporter-outfile "$tmp/out.xml"
[ "$rc" -eq 0 ] && [ "$(ran_lines)" -eq 4 ] && [ "$(grep -c '<testsuite name=' "$tmp/out.xml")" -eq 7 ] || { printf 'FAIL: space-separated flag forms must parallelise too (rc=%s)\n' "$rc"; exit 1; }
printf 'PASS: space-separated flag forms parallelise and merge\n'

BUN_TEST_JOBS=1 run fx --path-ignore-patterns='fx/*.mjs'
[ "$rc" -eq 0 ] && [ "$(ran_lines)" -eq 1 ] || { printf 'FAIL: BUN_TEST_JOBS=1 must run one bun (rc=%s ran=%s)\n' "$rc" "$(ran_lines)"; exit 1; }
printf 'PASS: BUN_TEST_JOBS=1 runs serially\n'

BUN_TEST_JOBS=2 run fx --path-ignore-patterns='fx/*.mjs'
[ "$rc" -eq 0 ] && [ "$(ran_lines)" -eq 2 ] || { printf 'FAIL: BUN_TEST_JOBS=2 must run 2 buckets (rc=%s ran=%s)\n' "$rc" "$(ran_lines)"; exit 1; }
BUN_TEST_JOBS=99 run fx --path-ignore-patterns='fx/*.mjs'
[ "$rc" -eq 0 ] && [ "$(ran_lines)" -eq 7 ] || { printf 'FAIL: BUN_TEST_JOBS=99 must cap at the file count (rc=%s ran=%s)\n' "$rc" "$(ran_lines)"; exit 1; }
printf 'PASS: BUN_TEST_JOBS sets the bucket count, bounded by the file count\n'

mkdir -p "$tmp/split" || exit 1
cat > "$tmp/split/s.test.ts" <<'TS'
import { test, expect } from "bun:test";
import { appendFileSync } from "node:fs";
const RUN_PARTS = 3;
const [part, parts] = (process.env.BUN_TEST_PART ?? "1/1").split("/").map(Number);
appendFileSync(process.env.BUN_PAR_RUNS + "/s", `${part}/${parts}\n`);
test(`part ${part} of ${RUN_PARTS}`, () => expect(parts).toBe(RUN_PARTS));
appendFileSync(process.env.BUN_PAR_RUNS + "/live", "+\n");
Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 1500);
appendFileSync(process.env.BUN_PAR_RUNS + "/live", "-\n");
TS
cp "$tmp/fx/f1.test.ts" "$tmp/split/f1.test.ts"
rm -rf "$tmp/runs" "$tmp/out.xml"; mkdir -p "$tmp/runs" || exit 1
rc=0
(cd "$tmp" && bash "$RUNNER" split split --reporter=junit --reporter-outfile="$tmp/out.xml" > "$tmp/output" 2>&1) || rc=$?
{ [ "$rc" -eq 0 ] && [ "$(ran_lines)" -eq 4 ] && [ "$(sort "$tmp/runs/s" | tr '\n' ' ')" = "1/3 2/3 3/3 " ] && [ "$(runs_of f1)" -eq 1 ] && grep -q '^<testsuites name="bun test" tests="5" ' "$tmp/out.xml"; } ||
  { printf 'FAIL: a file that asks for 3 parts must run once a part, beside the other files, with one report (rc=%s)\n' "$rc"; cat "$tmp/output"; exit 1; }
printf 'PASS: a file that asks for parts runs once a part\n'
rm -rf "$tmp/runs"; mkdir -p "$tmp/runs" || exit 1
rc=0
(cd "$tmp" && BUN_TEST_JOBS=2 bash "$RUNNER" split split > "$tmp/output" 2>&1) || rc=$?
most=$(awk '$1 == "+" { if (++n > m) m = n } $1 == "-" { n-- } END { print m + 0 }' "$tmp/runs/live")
{ [ "$rc" -eq 0 ] && [ "$(sort "$tmp/runs/s" | tr '\n' ' ')" = "1/3 2/3 3/3 " ] && [ "$most" -le 2 ]; } ||
  { printf 'FAIL: parts must run no more than BUN_TEST_JOBS at once (rc=%s at once=%s)\n' "$rc" "$most"; cat "$tmp/output"; exit 1; }
printf 'PASS: parts run no more than BUN_TEST_JOBS at once\n'

rc=0
(cd "$tmp" && bash "$RUNNER" fx fx/f1.test.ts > "$tmp/output" 2>&1) || rc=$?
[ "$rc" -eq 0 ] && [ "$(ran_lines)" -eq 1 ] || { printf 'FAIL: a single file must run once (rc=%s)\n' "$rc"; exit 1; }
printf 'PASS: a single-file invocation runs serially\n'

run fx --path-ignore-patterns='fx/*.mjs' --reporter=junit --reporter-outfile="$tmp/out.xml"
rm -rf "$tmp/runs" "$tmp/ledger.jsonl"
mkdir -p "$tmp/runs"
rc=0
(cd "$tmp" && BUN_PAR_FAIL_FILE=f3 bash "$RUNNER" fx fx --path-ignore-patterns='fx/*.mjs' --reporter=junit --reporter-outfile="$tmp/out.xml" > "$tmp/output" 2>&1) || rc=$?
{ [ "$rc" -ne 0 ] && grep -q '^\[FAIL\] fx — failed both attempts' "$tmp/output"; } || { printf 'FAIL: a bucket failing twice must fail the suite (rc=%s)\n' "$rc"; exit 1; }
[ "$(runs_of f3)" -eq 2 ] && [ "$(runs_of f1)" -eq 1 ] && [ "$(runs_of f6)" -eq 1 ] || { printf 'FAIL: only the failing bucket may be retried (f1=%s f3=%s f6=%s)\n' "$(runs_of f1)" "$(runs_of f3)" "$(runs_of f6)"; exit 1; }
grep -q 'failures="1"' "$tmp/out.xml" || { printf 'FAIL: the merged JUnit must carry the failure\n'; exit 1; }
printf 'PASS: a double-failing bucket fails the suite and only its files re-run\n'

cat > "$tmp/fx/f3.test.ts" <<'TS'
import { test, expect } from "bun:test";
import { appendFileSync, readFileSync } from "node:fs";
const path = process.env.BUN_PAR_RUNS + "/f3";
appendFileSync(path, "x\n");
test("f3 flaky", () => expect(readFileSync(path, "utf8").split("\n").length - 1).toBeGreaterThan(1));
TS
run fx --path-ignore-patterns='fx/*.mjs' --reporter=junit --reporter-outfile="$tmp/out.xml"
{ [ "$rc" -eq 1 ] && grep -q '^\[FLAKE\] fx — passed on single retry' "$tmp/output"; } || { printf 'FAIL: a first-attempt failure that passes on retry must be FLAKE and red (rc=%s)\n' "$rc"; cat "$tmp/output"; exit 1; }
[ "$(runs_of f3)" -eq 2 ] && [ "$(runs_of f1)" -eq 1 ] || { printf 'FAIL: a flake must retry only its own bucket\n'; exit 1; }
{ [ -s "$tmp/ledger.jsonl" ] && grep -q '<testsuites .*failures="1"' "$tmp/out.xml"; } || { printf 'FAIL: flake must write the ledger row and a merged JUnit that keeps the first failure\n'; exit 1; }
printf 'PASS: a flaky bucket retries once alone, records FLAKE and keeps its first failure in the merged JUnit\n'
rm -rf "$tmp/runs" "$tmp/out.xml" "$tmp/ledger.jsonl"; mkdir -p "$tmp/runs" || exit 1
rc=0
(cd "$tmp" && BUN_PAR_FAIL_FILE=f2 bash "$RUNNER" fx fx --path-ignore-patterns='fx/*.mjs' --reporter=junit --reporter-outfile="$tmp/out.xml" > "$tmp/output" 2>&1) || rc=$?
{ [ "$rc" -eq 1 ] && grep -q '^\[FAIL\] fx — failed both attempts' "$tmp/output" && [ "$(runs_of f3)" -eq 2 ] && grep -q '<testsuites .*failures="3"' "$tmp/out.xml"; } ||
  { printf 'FAIL: a flake beside a bucket that fails twice must keep its first failure in the merged JUnit (rc=%s)\n' "$rc"; cat "$tmp/output"; exit 1; }
printf 'PASS: a flake beside a bucket that fails twice keeps its first failure\n'
{ grep -q '^\[FLAKE\] fx — these passed on the single retry' "$tmp/output" && [ "$(wc -l < "$tmp/ledger.jsonl")" -eq 1 ] && grep -q 'f3 flaky' "$tmp/ledger.jsonl" && ! grep -q 'f2 two' "$tmp/ledger.jsonl"; } ||
  { printf 'FAIL: a flake beside a lasting failure must be named and written to the ledger alone\n'; cat "$tmp/output" "$tmp/ledger.jsonl"; exit 1; }
printf 'PASS: a flake beside a lasting failure is named and written to the ledger\n'

mkdir -p "$tmp/mix" || exit 1
cat > "$tmp/mix/a.test.ts" <<'TS'
import { test, expect } from "bun:test";
test("same name", () => expect(1).toBe(2));
TS
cat > "$tmp/mix/b.spec.ts" <<'TS'
import { test, expect } from "bun:test";
import { appendFileSync, readFileSync } from "node:fs";
const path = process.env.BUN_PAR_RUNS + "/b";
appendFileSync(path, "x\n");
const second = readFileSync(path, "utf8").split("\n").length > 2;
test("same name", () => expect(second).toBe(true));
(second ? test.skip : test)("left out", () => expect(1).toBe(2));
TS
rm -rf "$tmp/runs" "$tmp/ledger.jsonl"; mkdir -p "$tmp/runs" || exit 1
rc=0
(cd "$tmp" && BUN_TEST_JOBS=1 GITHUB_STEP_SUMMARY="$tmp/summary" bash "$RUNNER" mix mix --dots > "$tmp/output" 2>&1) || rc=$?
{ [ "$rc" -eq 1 ] && [ "$(wc -l < "$tmp/ledger.jsonl")" -eq 1 ] && grep -q 'b\.spec\.ts:.*same name' "$tmp/ledger.jsonl" && ! grep -q 'a\.test\.ts\|left out' "$tmp/ledger.jsonl"; } ||
  { printf 'FAIL: only a test that ran and passed on the retry is a flake, under its own file (rc=%s)\n' "$rc"; cat "$tmp/output" "$tmp/ledger.jsonl"; exit 1; }
{ grep -q '^### FLAKE: some tests passed on the single retry, others failed twice$' "$tmp/summary" && ! grep -q 'suite passed' "$tmp/summary"; } ||
  { printf 'FAIL: the summary must not say that a suite with a lasting failure passed\n'; cat "$tmp/summary"; exit 1; }
printf 'PASS: a skipped test is no flake, a spec file keeps its own name, and the summary names the lasting failure\n'
mkdir -p "$tmp/turns" || exit 1
cat > "$tmp/turns/both.test.ts" <<'TS'
import { test, expect } from "bun:test";
import { appendFileSync, readFileSync } from "node:fs";
const path = process.env.BUN_PAR_RUNS + "/both";
appendFileSync(path, "x\n");
const turn = readFileSync(path, "utf8").split("\n").length - 1;
test("only the first try fails", () => expect(turn).toBeGreaterThan(1));
test("only the second try fails", () => expect(turn).toBe(1));
TS
cp "$tmp/fx/f1.test.ts" "$tmp/turns/f1.test.ts" || exit 1
for jobs in 1 2; do
  rm -rf "$tmp/runs" "$tmp/out.xml"; mkdir -p "$tmp/runs" || exit 1
  rc=0
  (cd "$tmp" && BUN_TEST_JOBS=$jobs bash "$RUNNER" turns turns --reporter=junit --reporter-outfile="$tmp/out.xml" > "$tmp/output" 2>&1) || rc=$?
  { [ "$rc" -eq 1 ] && [ "$(grep -c '<failure' "$tmp/out.xml")" -eq 2 ] && [ "$(grep -c '^<testsuites ' "$tmp/out.xml")" -eq 1 ] && grep -q '<testsuites .*failures="2"' "$tmp/out.xml"; } ||
    { printf 'FAIL: the report must hold the failures of both tries (jobs=%s rc=%s)\n' "$jobs" "$rc"; cat "$tmp/output" "$tmp/out.xml"; exit 1; }
done
printf 'PASS: a bucket that fails twice reports the failures of both tries\n'

mkdir -p "$tmp/stubbin" || exit 1
cat > "$tmp/stubbin/bun" <<'STUB'
#!/usr/bin/env bash
printf 'x\n' >> "$BUN_STUB_COUNT"
mkdir -p "$HOME/.claude" || exit 1
case "$BUN_STUB_MODE" in
  live) : > "$HOME/.claude/x" ;;
  silent) exit 0 ;;
esac
printf 'Ran 1 test across 1 file\n'
STUB
chmod +x "$tmp/stubbin/bun"
stub() {
  rm -f "$tmp/stub-count" "$tmp/ledger.jsonl"
  rc=0
  (cd "$tmp" && BUN_STUB_MODE="$1" BUN_STUB_COUNT="$tmp/stub-count" SUITE_LIVE_EXEMPT='' PATH="$tmp/stubbin:$PATH" bash "$RUNNER" fx fx --path-ignore-patterns='fx/*.mjs' > "$tmp/output" 2>&1) || rc=$?
}
stub live
[ "$rc" -eq 86 ] && [ "$(wc -l < "$tmp/stub-count")" -eq 4 ] || { printf 'FAIL: a live-state write in a bucket must exit 86 with no retry (rc=%s calls=%s)\n' "$rc" "$(wc -l < "$tmp/stub-count")"; exit 1; }
grep -q '^\[FAIL\] fx — live-state write (not retried)$' "$tmp/output" || exit 1
printf 'PASS: a live-state write in a bucket exits 86 and is never retried\n'
stub silent
[ "$rc" -ne 0 ] && [ "$(wc -l < "$tmp/stub-count")" -eq 8 ] || { printf 'FAIL: buckets that exit 0 with no Ran line must fail after one retry each (rc=%s calls=%s)\n' "$rc" "$(wc -l < "$tmp/stub-count")"; exit 1; }
! grep -q '\[PASS\]' "$tmp/output" || exit 1
printf 'PASS: a bucket with no Ran line is a failure, retried once\n'
rm -f "$tmp/stub-count" "$tmp/out.xml"
rc=0
(cd "$tmp" && BUN_STUB_MODE=ok BUN_STUB_COUNT="$tmp/stub-count" SUITE_LIVE_EXEMPT='' PATH="$tmp/stubbin:$PATH" bash "$RUNNER" fx fx --path-ignore-patterns='fx/*.mjs' --reporter=junit --reporter-outfile="$tmp/out.xml" > "$tmp/output" 2>&1) || rc=$?
{ [ "$rc" -ne 0 ] && [ ! -e "$tmp/out.xml" ] && grep -q 'could not merge the bucket JUnit reports' "$tmp/output" && ! grep -q '\[PASS\]' "$tmp/output"; } || { printf 'FAIL: a bucket that writes no JUnit report must fail the suite (rc=%s)\n' "$rc"; exit 1; }
printf 'PASS: a missing bucket JUnit report fails the suite instead of merging a partial one\n'

# shellcheck source=scripts/lib/portable-timeout.sh
. "$ROOT/scripts/lib/portable-timeout.sh" || exit 1
mkdir -p "$tmp/hang" "$tmp/near" || exit 1
export BUN_HANG_PID="$tmp/child.pid"
printf 'import { test } from "bun:test";\ntest("ok", () => {});\n' > "$tmp/hang/a-quick.test.ts"
cat > "$tmp/hang/b-blocks.test.ts" <<'TS'
import { test } from "bun:test";
import { spawn } from "node:child_process";
import { appendFileSync } from "node:fs";
test("never ends", () => {
  if (process.env.BUN_HANG_DEAF) process.on("SIGTERM", () => {});
  appendFileSync(process.env.BUN_HANG_PID!, spawn("sh", ["-c", 'trap "" TERM; exec sleep 300'], { stdio: "inherit" }).pid + "\n");
  console.log("output before the wait");
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0);
});
TS
hang() {
  rm -f "$BUN_HANG_PID"
  rc=0
  (cd "$tmp" && timeout -k 5 90 bash "$RUNNER" hang "$@" > "$tmp/output" 2>&1) || rc=$?
}
stopped() {
  local pid
  { { [ "$rc" -eq 137 ] || [ "$rc" -eq 124 ]; } &&
    [ "$(grep -c '^\[TIMEOUT\] hang — attempt [12]: .* last test file started: .*hang/b-blocks\.test\.ts$' "$tmp/output")" -eq 2 ] &&
    grep -q "^\[FAIL\] hang — failed both attempts (first rc=$rc, retry rc=$rc)\$" "$tmp/output" &&
    grep -q 'output before the wait' "$tmp/output" &&
    grep -q '^\[LOOK\] hang attempt 1 after .*no sign of progress, stopping it' "$tmp/output" &&
    grep -q '^live-witness: on, bun:hang, 0 hits' "$tmp/output"; } || { printf 'FAIL: %s (rc=%s)\n' "$1" "$rc"; cat "$tmp/output"; exit 1; }
  [ "$(wc -l < "$BUN_HANG_PID")" -eq 2 ] || { printf 'FAIL: %s: the blocking test did not run twice\n' "$1"; exit 1; }
  while IFS= read -r pid; do
    kill -0 "$pid" 2>/dev/null || continue
    case "$(ps -o stat= -p "$pid")" in Z*) continue ;; esac
    kill -KILL "$pid"; printf 'FAIL: %s: a child of the stopped process lived on\n' "$1"; exit 1
  done < "$BUN_HANG_PID"
}
BUN_HANG_DEAF=1 BUN_TEST_LIMIT_S=6 BUN_TEST_TOTAL_S=10 hang hang
stopped 'several processes at the limit'
grep -q 'attempt 2: a bun process reached the [1-4] s limit' "$tmp/output" ||
  { printf 'FAIL: with several processes the rerun must end at the total\n'; cat "$tmp/output"; exit 1; }
printf 'PASS: with several processes a blocked one that ignores SIGTERM is stopped at the limit, named, printed and failed\n'

BUN_TEST_JOBS=1 BUN_TEST_LIMIT_S=8 BUN_TEST_TOTAL_S=14 hang hang
stopped 'one process at the limit'
{ grep -q 'attempt 1: a bun process reached the 8 s limit' "$tmp/output" && grep -q 'attempt 2: a bun process reached the [1-6] s limit' "$tmp/output"; } ||
  { printf 'FAIL: the rerun must get what is left of the total\n'; cat "$tmp/output"; exit 1; }
printf 'PASS: with one process a child that ignores SIGTERM ends too, and the rerun gets what is left of the total\n'

printf 'import { test } from "bun:test";\ntest("ends in time", () => { Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 3000); });\n' > "$tmp/near/n.test.ts"
rc=0
(cd "$tmp" && BUN_TEST_LIMIT_S=5 timeout -k 5 90 bash "$RUNNER" near near > "$tmp/output" 2>&1) || rc=$?
{ [ "$rc" -eq 0 ] && grep -q '^\[PASS\] near$' "$tmp/output" && ! grep -q 'TIMEOUT' "$tmp/output"; } || { printf 'FAIL: a process ending inside the limit must pass (rc=%s)\n' "$rc"; cat "$tmp/output"; exit 1; }
printf 'PASS: a process that ends just inside the limit is not stopped\n'
mkdir -p "$tmp/slow" || exit 1
printf 'import { test } from "bun:test";\nfor (let i = 0; i < 18; i++) test("row " + i, () => { console.log("row " + i); Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 400); });\n' > "$tmp/slow/s.test.ts"
slow() {
  rc=0
  (cd "$tmp" && BUN_TEST_LIMIT_S=3 BUN_TEST_TOTAL_S="$1" timeout -k 5 90 bash "$RUNNER" slow slow > "$tmp/output" 2>&1) || rc=$?
}
slow 60
{ [ "$rc" -eq 0 ] && grep -q '^\[PASS\] slow$' "$tmp/output" && grep -q '^\[LOOK\] slow attempt 1 after .*still working, not stopped$' "$tmp/output" && ! grep -q 'TIMEOUT' "$tmp/output"; } ||
  { printf 'FAIL: a process that still writes past the limit must not be stopped (rc=%s)\n' "$rc"; cat "$tmp/output"; exit 1; }
printf 'PASS: a process that still writes past the limit is not stopped\n'
slow 5
{ [ "$rc" -ne 0 ] && grep -q '^\[LOOK\] slow attempt 1 after .*the run has no time left, stopping it' "$tmp/output" && grep -q '^\[FAIL\] slow' "$tmp/output"; } ||
  { printf 'FAIL: a process that still writes must end with the total, red (rc=%s)\n' "$rc"; cat "$tmp/output"; exit 1; }
printf 'PASS: a process that still writes ends with the total, and red\n'

limits_of() {
  rc=0
  (cd "$tmp" && bash -x "$RUNNER" "$1" fx/f1.test.ts > "$tmp/output" 2>&1) || rc=$?
  [ "$rc" -eq 0 ] && [ "$(sed -n 's/^+* limit=//p' "$tmp/output" | tail -1)" = "$2" ] && [ "$(sed -n 's/^+* total=//p' "$tmp/output" | tail -1)" = "$3" ] ||
    { printf 'FAIL: %s (rc=%s limit=%s total=%s)\n' "$4" "$rc" "$(sed -n 's/^+* limit=//p' "$tmp/output" | tail -1)" "$(sed -n 's/^+* total=//p' "$tmp/output" | tail -1)"; exit 1; }
}
limits_of scripts/telegram 600 840 'telegram keeps the longer limit and total'
BUN_TEST_LIMIT_S=500 limits_of scripts/telegram 500 1000 'a limit set by hand raises the total to two rounds of it'
limits_of scripts/config-ui 360 650 'config-ui must have the shorter total'
total=$(sed -n 's/^+* total=//p' "$tmp/output" | tail -1)
printf 'PASS: the total is 840 s for telegram and 650 s for config-ui unless BUN_TEST_LIMIT_S raises it\n'
job=$(awk '/^  bun-suites:$/ { on = 1; next } on && /^  [a-z]/ { exit } on && $1 == "timeout-minutes:" { print $2 * 60; exit }' "$ROOT/.github/workflows/ci.yml")
[ $((total + 187 + 60)) -le "${job:-0}" ] || { printf 'FAIL: a hanging config-ui test must leave 60 s of the job (total=%s rest=187 job=%s)\n' "$total" "$job"; exit 1; }
printf 'PASS: a hanging config-ui test ends with at least 60 s of the job left\n'

mkdir -p "$tmp/pre/fx" || exit 1
printf '[test]\npreload = ["./own.ts"]\n' > "$tmp/pre/bunfig.toml"
printf '(globalThis as any).fromBunfig = true;\n' > "$tmp/pre/own.ts"
printf 'import { test, expect } from "bun:test";\ntest("bunfig preload", () => expect((globalThis as any).fromBunfig).toBe(true));\n' > "$tmp/pre/fx/p.test.ts"
rc=0
(cd "$tmp/pre" && bash "$RUNNER" fx fx > "$tmp/output" 2>&1) || rc=$?
{ [ "$rc" -eq 0 ] && grep -q '^\[PASS\] fx$' "$tmp/output"; } || { printf 'FAIL: the preload of bunfig.toml must load beside the runner'"'"'s own (rc=%s)\n' "$rc"; cat "$tmp/output"; exit 1; }
printf 'PASS: the preload of bunfig.toml still loads beside the runner'"'"'s own --preload\n'
