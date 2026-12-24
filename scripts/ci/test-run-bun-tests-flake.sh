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
if [ "$rc" -ne 0 ] || [ "$(<"$tmp/count")" != 2 ] || [ ! -s "$tmp/ledger.jsonl" ]; then
  printf 'FAIL: bun fail-then-pass must retry once and record FLAKE (rc=%s)\n' "$rc"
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
[ "$rc" -eq 0 ] && [ "$(<"$tmp/count")" = 2 ] && [ -s "$tmp/ledger.jsonl" ] || { printf 'FAIL: exit-0-then-complete must retry once and pass as FLAKE (rc=%s)\n' "$rc"; exit 1; }
grep -q '\[FLAKE\]' "$tmp/output" || exit 1
grep -q 'Ran 1 test' "$tmp/output" || exit 1
printf 'PASS: a retry that prints its Ran line still passes as FLAKE\n'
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
[ "$rc" -eq 0 ] && [ "$(<"$tmp/stub-count")" = 2 ] || { printf 'FAIL: a bun that exits 86 with no witness hit must be retried like any failure (rc=%s calls=%s)\n' "$rc" "$(cat "$tmp/stub-count" 2>/dev/null)"; exit 1; }
grep -q '^\[FLAKE\] scripts/config-ui — passed on single retry (first rc=86' "$tmp/output" || { printf 'FAIL: no FLAKE line for the retried bun exit 86\n'; exit 1; }
! grep -q 'live-state write' "$tmp/output" || { printf 'FAIL: a bun exit 86 with no witness hit was called a live-state write\n'; exit 1; }
printf 'PASS: a bun exit 86 with no witness hit is retried, not called a live-state write\n'
BUN_TEST_LIMIT_S=3 run_stub_case hangonce
if [ "$rc" -ne 0 ] || [ "$(<"$tmp/stub-count")" != 2 ] || ! jq -e 'select(.kind == "flake" and (.case | contains("[TIMEOUT] scripts/config-ui")) and (.case | contains("last test file started")))' "$tmp/ledger.jsonl" > /dev/null; then printf 'FAIL: a hang that passes on the retry must be recorded with its [TIMEOUT] line (rc=%s)\n' "$rc"; cat "$tmp/ledger.jsonl" 2>/dev/null; exit 1; fi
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
printf '12 passed, 0 failed\n'
