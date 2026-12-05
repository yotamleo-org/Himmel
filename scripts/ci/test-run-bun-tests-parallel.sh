#!/usr/bin/env bash
# A suite dir that runs serially, loses a bucket's retry, drops a file, or breaks the merged JUnit totals fails these rows.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RUNNER="${RUN_BUN_TESTS_SCRIPT:-$ROOT/scripts/ci/run-bun-tests.sh}"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/bun-par.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/home" "$tmp/fx/sub" "$tmp/runs" || exit 1
export HOME="$tmp/home"
export SUITE_FLAKE_REPO_ID=fixture-repo SUITE_FLAKE_LEDGER="$tmp/ledger.jsonl"
export BUN_PAR_RUNS="$tmp/runs"
unset GITHUB_ACTIONS GITHUB_STEP_SUMMARY BUN_TEST_JOBS BUN_PAR_FAIL_FILE BUN_PAR_PASSED_ONCE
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
{ [ "$rc" -eq 0 ] && grep -q '^\[FLAKE\] fx — passed on single retry' "$tmp/output"; } || { printf 'FAIL: a first-attempt failure that passes on retry must be FLAKE (rc=%s)\n' "$rc"; cat "$tmp/output"; exit 1; }
[ "$(runs_of f3)" -eq 2 ] && [ "$(runs_of f1)" -eq 1 ] || { printf 'FAIL: a flake must retry only its own bucket\n'; exit 1; }
{ [ -s "$tmp/ledger.jsonl" ] && grep -q 'failures="0"' "$tmp/out.xml"; } || { printf 'FAIL: flake must write the ledger row and a clean merged JUnit\n'; exit 1; }
printf 'PASS: a flaky bucket retries once alone, records FLAKE and leaves a clean merged JUnit\n'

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
