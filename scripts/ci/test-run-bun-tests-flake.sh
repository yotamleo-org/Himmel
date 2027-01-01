#!/usr/bin/env bash
# A lost retry, false-green double failure, or missing case/cost metadata breaks these rows.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/bun-flake.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/home" || exit 1
export HOME="$tmp/home"
export SUITE_FLAKE_REPO_ID=fixture-repo GITHUB_RUN_ID=424242 GITHUB_ACTIONS=true
export SUITE_FLAKE_LEDGER="$tmp/ledger.jsonl" GITHUB_STEP_SUMMARY="$tmp/summary"
export BUN_FLAKE_COUNT="$tmp/count"
unset NO_RESULT_DIR BUN_JOB_STARTED BUN_TEST_LIMIT_S BUN_TEST_TOTAL_S
cat > "$tmp/service-mode.test.ts" <<'TS'
import { test, expect } from "bun:test";
import { existsSync, readFileSync, writeFileSync } from "node:fs";
const path = process.env.BUN_FLAKE_COUNT!;
const count = existsSync(path) ? Number(readFileSync(path, "utf8")) + 1 : 1;
writeFileSync(path, String(count));
test("service mode starts", () => expect(count).toBeGreaterThan(Number(process.env.FAIL_RUNS)));
TS
run_case() {
  rm -f "$tmp/count" "$tmp/ledger.jsonl" "$tmp/summary"
  export FAIL_RUNS="$1"
  rc=0
  if [ -f "$ROOT/scripts/ci/run-bun-tests.sh" ]; then
    bash "$ROOT/scripts/ci/run-bun-tests.sh" scripts/config-ui "$tmp/service-mode.test.ts" > "$tmp/output" 2>&1 || rc=$?
  else
    bun test "$tmp/service-mode.test.ts" > "$tmp/output" 2>&1 || rc=$?
  fi
}
run_case 1
if [ "$rc" -ne 1 ] || [ "$(<"$tmp/count")" != 2 ] || [ ! -s "$tmp/ledger.jsonl" ]; then
  printf 'FAIL: bun fail-then-pass must retry once, record FLAKE and be red (rc=%s)\n' "$rc"
  exit 1
fi
jq -e 'select(.v == 1 and .kind == "flake" and .source == "run-bun-tests" and .suite == "scripts/config-ui" and .repo == "fixture-repo" and .run == "424242" and .rc == 1 and (.host | length > 0) and (.sha | length == 40) and (.ts > 0) and (.retry_elapsed_ms >= 0) and (.case | contains("service-mode.test.ts")))' "$tmp/ledger.jsonl" > /dev/null || exit 1
grep -q '\[FLAKE\]' "$tmp/output" || exit 1
grep -q '::warning title=FLAKE::' "$tmp/output" || exit 1
grep -q 'scripts/config-ui' "$tmp/summary" || exit 1
printf 'PASS: bun retry records shared envelope, service-mode case, cost, warning and summary\n'
run_case 2
[ "$rc" -ne 0 ] && [ "$(<"$tmp/count")" = 2 ] && [ ! -s "$tmp/ledger.jsonl" ] || exit 1
grep -q '\[FAIL\]' "$tmp/output" || exit 1
printf 'PASS: double failure stays FAIL with no flake row\n'
run_case 0
[ "$rc" -eq 0 ] && [ "$(<"$tmp/count")" = 1 ] && [ ! -s "$tmp/ledger.jsonl" ] || exit 1
printf 'PASS: first-pass success runs once without a flake row\n'
cat > "$tmp/exit-early.test.ts" <<'TS'
import { test } from "bun:test";
import { existsSync, readFileSync, writeFileSync } from "node:fs";
const path = process.env.BUN_FLAKE_COUNT!;
const count = existsSync(path) ? Number(readFileSync(path, "utf8")) + 1 : 1;
writeFileSync(path, String(count));
test("exits 0 before the summary", () => { if (count <= Number(process.env.EXIT_RUNS)) process.exit(0); });
TS
run_exit_case() {
  rm -f "$tmp/count" "$tmp/ledger.jsonl" "$tmp/summary"
  export EXIT_RUNS="$1"
  rc=0
  bash "$ROOT/scripts/ci/run-bun-tests.sh" scripts/config-ui "$tmp/exit-early.test.ts" > "$tmp/output" 2>&1 || rc=$?
}
run_exit_case 2
[ "$rc" -ne 0 ] && [ "$(<"$tmp/count")" = 2 ] && [ ! -s "$tmp/ledger.jsonl" ] || { printf 'FAIL: a run that exits 0 with no Ran line on both attempts must fail (rc=%s)\n' "$rc"; exit 1; }
grep -q '\[FAIL\]' "$tmp/output" || exit 1
! grep -q '\[PASS\]' "$tmp/output" || exit 1
printf 'PASS: a run killed before its Ran line is FAIL, never PASS\n'
run_exit_case 1
[ "$rc" -eq 1 ] && [ "$(<"$tmp/count")" = 2 ] && [ -s "$tmp/ledger.jsonl" ] || { printf 'FAIL: exit-0-then-complete must retry once and end as FLAKE (rc=%s)\n' "$rc"; exit 1; }
grep -q '\[FLAKE\]' "$tmp/output" || exit 1
grep -q 'Ran 1 test' "$tmp/output" || exit 1
printf 'PASS: a retry that prints its Ran line is a FLAKE\n'
mkdir -p "$tmp/stubbin" || exit 1
cat > "$tmp/stubbin/bun" <<'STUB'
#!/usr/bin/env bash
n=0
[ -f "$BUN_STUB_COUNT" ] && n=$(<"$BUN_STUB_COUNT")
n=$((n + 1))
printf '%s' "$n" > "$BUN_STUB_COUNT"
live_write() { mkdir -p "$HOME/.claude" || exit 1; : > "$HOME/.claude/x" || exit 1; }
case "$BUN_STUB_MODE" in
  live) live_write ;;
  livenonl) live_write; printf 'Ran 1 test across 1 file'; exit 0 ;;
  rc86) if [ "$n" -eq 1 ]; then exit 86; fi ;;
  hangonce) if [ "$n" -eq 1 ]; then printf '(fail) %0290d\n' 1 2 3 4; exec sleep 300; fi ;;
  failthenlive) if [ "$n" -eq 1 ]; then exit 1; fi; live_write ;;
  hang) exec sleep 300 ;;
  crashlate) for i in {1..16}; do echo row; sleep 0.3; done; if [ "$n" -eq 1 ]; then exit 137; fi; exec sleep 300 ;;
  failhang) printf '(fail) a row\n'; exec sleep 300 ;;
  failthenhang) if [ "$n" -eq 1 ]; then printf '(fail) a row\nRan 1 test across 1 file\n'; exit 1; fi; exec sleep 300 ;;
  crashthenhang) if [ "$n" -eq 1 ]; then exit 1; fi; exec sleep 300 ;;
  hangthenlive) if [ "$n" -eq 1 ]; then exec sleep 300; fi; live_write ;;
  pair) case "$*" in *b.test.ts*) printf '(fail) a row\nRan 1 test across 1 file\n'; exit 1 ;; *) exec sleep 300 ;; esac ;;
  own)
    own=$(mktemp -d "${TMPDIR:-/tmp}/bun-stub.XXXXXX") || exit 1
    : > "$own/x" || exit 1
    rm -rf "$own" || exit 1 ;;
esac
printf 'Ran 1 test across 1 file\n'
STUB
chmod +x "$tmp/stubbin/bun"
run_stub_case() {
  rm -f "$tmp/stub-count" "$tmp/ledger.jsonl" "$tmp/summary"
  rc=0
  BUN_STUB_MODE="$1" BUN_STUB_COUNT="$tmp/stub-count" SUITE_LIVE_EXEMPT='' PATH="$tmp/stubbin:$PATH" \
    bash "$ROOT/scripts/ci/run-bun-tests.sh" scripts/config-ui "$tmp/stub.test.ts" > "$tmp/output" 2>&1 || rc=$?
}
run_stub_case live
[ "$rc" -eq 86 ] && [ "$(<"$tmp/stub-count")" = 1 ] && [ ! -s "$tmp/ledger.jsonl" ] || { printf 'FAIL: a bun that writes the live state must fail once, never retried (rc=%s calls=%s)\n' "$rc" "$(cat "$tmp/stub-count" 2>/dev/null)"; exit 1; }
grep -q '^\[LIVE-STATE\] bun:scripts/config-ui — ' "$tmp/output" || { printf 'FAIL: no [LIVE-STATE] line for the live write\n'; exit 1; }
grep -q '^\[FAIL\] scripts/config-ui — live-state write (not retried)$' "$tmp/output" || { printf 'FAIL: no live-state FAIL line\n'; exit 1; }
! grep -q '\[PASS\]' "$tmp/output" || exit 1
printf 'PASS: a bun that writes the live state fails once, never retried\n'
run_stub_case own
[ "$rc" -eq 0 ] && [ "$(<"$tmp/stub-count")" = 1 ] && [ ! -s "$tmp/ledger.jsonl" ] || { printf 'FAIL: a bun that writes only its own temp must pass (rc=%s)\n' "$rc"; exit 1; }
grep -q '^live-witness: on, bun:scripts/config-ui, 0 hits, cmd rc=0$' "$tmp/output" || { printf 'FAIL: no live-witness summary line for the clean bun\n'; exit 1; }
grep -q '^\[PASS\] scripts/config-ui$' "$tmp/output" || exit 1
printf 'PASS: a bun that writes only its own temp passes with the witness line\n'
run_stub_case rc86
[ "$rc" -eq 1 ] && [ "$(<"$tmp/stub-count")" = 2 ] || { printf 'FAIL: a bun that exits 86 with no witness hit must be retried like any failure (rc=%s calls=%s)\n' "$rc" "$(cat "$tmp/stub-count" 2>/dev/null)"; exit 1; }
grep -q '^\[FLAKE\] scripts/config-ui — passed on single retry (first rc=86' "$tmp/output" || { printf 'FAIL: no FLAKE line for the retried bun exit 86\n'; exit 1; }
! grep -q 'live-state write' "$tmp/output" || { printf 'FAIL: a bun exit 86 with no witness hit was called a live-state write\n'; exit 1; }
printf 'PASS: a bun exit 86 with no witness hit is retried, not called a live-state write\n'
BUN_TEST_LIMIT_S=3 run_stub_case hangonce
if [ "$rc" -ne 1 ] || [ "$(<"$tmp/stub-count")" != 2 ] || ! jq -e 'select(.kind == "flake" and (.case | contains("[TIMEOUT] scripts/config-ui")) and (.case | contains("last test file started")))' "$tmp/ledger.jsonl" > /dev/null; then printf 'FAIL: a hang that passes on the retry must be recorded with its [TIMEOUT] line (rc=%s)\n' "$rc"; cat "$tmp/ledger.jsonl" 2>/dev/null; exit 1; fi
printf 'PASS: a hang that passes on the retry is recorded with its [TIMEOUT] line\n'
run_stub_case failthenlive
[ "$rc" -eq 86 ] && [ "$(<"$tmp/stub-count")" = 2 ] || { printf 'FAIL: a retry that writes the live state must exit 86 (rc=%s calls=%s)\n' "$rc" "$(cat "$tmp/stub-count" 2>/dev/null)"; exit 1; }
grep -q '^\[FAIL\] scripts/config-ui — live-state write on the retry$' "$tmp/output" || { printf 'FAIL: a live write on the retry was not reported as one\n'; exit 1; }
! grep -q 'failed both attempts' "$tmp/output" || { printf 'FAIL: a live write on the retry was reported as a plain double failure\n'; exit 1; }
printf 'PASS: a live-state write on the retry is reported as one\n'
run_stub_case livenonl
[ "$rc" -eq 86 ] && [ "$(<"$tmp/stub-count")" = 1 ] || { printf 'FAIL: a live write after output with no trailing newline must fail once, never retried (rc=%s calls=%s)\n' "$rc" "$(cat "$tmp/stub-count" 2>/dev/null)"; exit 1; }
grep -q '^\[FAIL\] scripts/config-ui — live-state write (not retried)$' "$tmp/output" || { printf 'FAIL: a live write glued to unterminated output was not reported as one\n'; exit 1; }
printf 'PASS: a live-state write glued to unterminated bun output still fails once\n'
rc=0
BUN_STUB_MODE=own BUN_STUB_COUNT="$tmp/stub-count" TMPDIR="$tmp/no-such-dir" bash "$tmp/stubbin/bun" > "$tmp/stub-output" 2>&1 || rc=$?
if [ "$rc" -eq 0 ] || grep -q 'Ran 1 test' "$tmp/stub-output"; then
  printf 'FAIL: the own-temp stub printed its Ran line though its mktemp failed (rc=%s)\n' "$rc"
  exit 1
fi
printf 'PASS: the own-temp stub fails before the Ran line when its temp setup fails\n'

mkdir -p "$tmp/pair" || exit 1
: > "$tmp/pair/a.test.ts"
: > "$tmp/pair/b.test.ts"
nr_failed=0
nr_case() {
  local mode="$1" target="$2"
  shift 2
  rm -rf "$tmp/nr"
  rm -f "$tmp/stub-count" "$tmp/ledger.jsonl" "$tmp/summary"
  rc=0
  env NO_RESULT_DIR="$tmp/nr" BUN_TEST_LIMIT_S=3 BUN_TEST_JOBS=2 BUN_STUB_MODE="$mode" \
    BUN_STUB_COUNT="$tmp/stub-count" SUITE_LIVE_EXEMPT='' PATH="$tmp/stubbin:$PATH" "$@" \
    bash "$ROOT/scripts/ci/run-bun-tests.sh" scripts/config-ui "$target" ${nr_also:+"$nr_also"} > "$tmp/output" 2>&1 || rc=$?
}
nr_also=''
nr_row() {
  local want="$1" name="$2" got=absent
  [ ! -f "$tmp/nr/no-result.txt" ] || got=$(<"$tmp/nr/no-result.txt")
  if [ "$got" = "$want" ] && [ "$rc" -ne 0 ]; then
    printf 'PASS: %s\n' "$name"
  else
    printf 'FAIL: %s (rc=%s, no-result.txt: %s)\n' "$name" "$rc" "$got"
    cat "$tmp/output"
    nr_failed=1
  fi
}
nr_case hang "$tmp/stub.test.ts"
nr_row scripts/config-ui 'D4 a process over its limit twice writes no-result.txt'
nr_case pair "$tmp/pair"
nr_row absent 'D4 a failing test in another process: no file'
nr_case failhang "$tmp/stub.test.ts"
nr_row absent 'D4 a (fail) line before the limit: no file'
nr_case failthenhang "$tmp/stub.test.ts"
nr_row absent 'D4 failed first, then stopped: no file'
nr_case crashthenhang "$tmp/stub.test.ts"
nr_row absent 'D4 crashed first without a (fail) line, then stopped: no file'
nr_case crashlate "$tmp/stub.test.ts" BUN_TEST_TOTAL_S=30
nr_row absent 'D4 killed by something else past its limit, then stopped: no file'
nr_case hangthenlive "$tmp/stub.test.ts"
nr_row absent 'D4 stopped first, then a live-state write: no file'
nr_case hang "$tmp/stub.test.ts" NO_RESULT_DIR=
nr_row absent 'D4 without NO_RESULT_DIR nothing is written'
cat > "$tmp/hang.test.ts" <<'TS'
import { test } from "bun:test";
test("never ends", () => { Bun.sleepSync(600000); });
TS
cat > "$tmp/fail-hang.test.ts" <<'TS'
import { test, expect } from "bun:test";
test("fails first", () => expect(1).toBe(2));
test("never ends", () => { Bun.sleepSync(600000); });
TS
nr_case unused "$tmp/hang.test.ts" BUN_TEST_LIMIT_S=5 PATH="$PATH"
nr_row scripts/config-ui 'D4 a real bun over its limit twice writes no-result.txt'
nr_case unused "$tmp/fail-hang.test.ts" BUN_TEST_LIMIT_S=5 PATH="$PATH"
grep -q '(fail)' "$tmp/output" || { printf 'FAIL: D4 a real bun printed no (fail) line before it was stopped\n'; nr_failed=1; }
nr_row absent 'D4 a real bun that failed a test and then hung: no file'
mkdir -p "$tmp/load" || exit 1
printf 'import "./not-there";\n' > "$tmp/load/a-load.test.ts"
cp "$tmp/hang.test.ts" "$tmp/load/b-hang.test.ts" || exit 1
nr_also="$tmp/load/b-hang.test.ts"
nr_case unused "$tmp/load/a-load.test.ts" BUN_TEST_LIMIT_S=5 PATH="$PATH"
nr_also=''
if ! grep -q '^# Unhandled error between tests' "$tmp/output" || ! grep -q '^\[TIMEOUT\] ' "$tmp/output"; then
  printf 'FAIL: D4 the load error and the hang did not both happen\n'
  nr_failed=1
fi
nr_row absent 'D4 a real bun that could not load a test file and then hung: no file'

nr_case own "$tmp/stub.test.ts" BUN_JOB_STARTED=$(($(date +%s) - 1501))
nr_row scripts/config-ui 'D5 the job has had its 25 minutes: red, and no-result.txt'
if [ -e "$tmp/stub-count" ] || ! grep -q '^\[TIMEOUT\] scripts/config-ui ' "$tmp/output"; then
  printf 'FAIL: D5 bun was started, or no [TIMEOUT] line, though no time was left\n'
  nr_failed=1
fi
before=$SECONDS
nr_case hang "$tmp/stub.test.ts" BUN_TEST_LIMIT_S=30 BUN_JOB_STARTED=$(($(date +%s) - 1495))
nr_row scripts/config-ui 'D5 a few seconds left: stopped by the job clock'
[ $((SECONDS - before)) -lt 25 ] || { printf 'FAIL: D5 the process got its own limit, not what was left\n'; nr_failed=1; }
nr_case own "$tmp/stub.test.ts" BUN_JOB_STARTED="$(date +%s)"
if [ "$rc" -eq 0 ] && [ ! -e "$tmp/nr/no-result.txt" ]; then
  printf 'PASS: D5 a job that has just started runs as before\n'
else
  printf 'FAIL: D5 a job that has just started (rc=%s)\n' "$rc"
  nr_failed=1
fi
[ "$nr_failed" -eq 0 ] || exit 1
printf '26 passed, 0 failed\n'
