#!/usr/bin/env bash
# Smoke test for scripts/hooks/check-hook-lib-suites.sh.
#
# Builds throwaway git repos carrying fixture node:test suites, exercises each
# rc case, asserts exact rc. Usage: bash scripts/hooks/test-check-hook-lib-suites.sh
#
# Exit 0 if all cases pass, 1 otherwise.
#
# WHY THIS EXISTS, and why it is NOT circular. The motivating problem is
# guards that nobody runs. check-hook-lib-suites.sh is itself a guard, and it
# would have shipped with zero automated coverage. This suite is discovered
# automatically by scripts/ci/run-shell-tests.sh (`**/test-*.sh`), which the
# public CI shell-unit job runs — a surface that genuinely executes, unlike the
# ci.yml node --test steps the ticket originally proposed (see the script's own
# header for why those cannot work).
#
# It plants FIXTURE suites in a temp repo rather than running the real ones, so
# it stays fast and carries no dependency on .claude/settings.json — which is in
# PRIVATE_PATHS and is a hard 404 on the public mirror where this runs.
#
# shellcheck disable=SC2034  # R used inside eval'd test body strings
# shellcheck disable=SC2016  # single-quoted test body strings intentionally contain $
# shellcheck disable=SC2317  # fixture fns called indirectly via eval inside run_test
# shellcheck disable=SC2329  # same as SC2317 (alias in newer shellcheck versions)
set -uo pipefail

HOOKS="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HOOKS/check-hook-lib-suites.sh"

if ! command -v node >/dev/null 2>&1; then
  echo "SKIP: node not found — check-hook-lib-suites.sh cannot be exercised"
  exit 0
fi

TMPROOT=$(mktemp -d -t hooklibsuites.XXXXXX) || {
  echo "test-check-hook-lib-suites: cannot create the temporary root" >&2
  exit 1
}
trap 'rm -rf "$TMPROOT"' EXIT

PASSING_SUITE="import test from 'node:test';
import assert from 'node:assert/strict';
test('fixture passes', () => { assert.equal(1, 1); });
"
FAILING_SUITE="import test from 'node:test';
import assert from 'node:assert/strict';
test('fixture fails', () => { assert.equal(1, 2); });
"

setup_repo() {
  R=$(mktemp -d "$TMPROOT/repo.XXXXXX") || { echo "setup_repo: mktemp failed" >&2; exit 1; }
  git -C "$R" init -q || { echo "setup_repo: git init failed in $R" >&2; exit 1; }
  git -C "$R" config user.email t@t; git -C "$R" config user.name t
  mkdir -p "$R/scripts/hooks" "$R/scripts/lib"
  printf '%s' "$PASSING_SUITE" > "$R/scripts/hooks/fixture.test.mjs"
  printf '%s' "$PASSING_SUITE" > "$R/scripts/lib/fixture.test.mjs"
}

expect_rc() { local want=$1; shift; local rc=0; "$@" || rc=$?; [ "$rc" -eq "$want" ]; }

_failures=0
run_test() {
  local name="$1" body="$2" rc=0
  ( eval "$body" ) >/dev/null 2>&1 || rc=$?
  if [ "$rc" -eq 0 ]; then printf '  PASS  %s\n' "$name"
  else printf '  FAIL  %s (subshell rc=%s)\n' "$name" "$rc"; _failures=$((_failures + 1)); fi
}

run_test "both globs green → rc=0" '
  setup_repo; cd "$R";
  expect_rc 0 bash "$SCRIPT"
'

run_test "a failing scripts/hooks suite → rc=1" '
  setup_repo; cd "$R";
  printf "%s" "$FAILING_SUITE" > scripts/hooks/fixture.test.mjs;
  expect_rc 1 bash "$SCRIPT"
'

run_test "a failing scripts/lib suite → rc=1" '
  setup_repo; cd "$R";
  printf "%s" "$FAILING_SUITE" > scripts/lib/fixture.test.mjs;
  expect_rc 1 bash "$SCRIPT"
'

run_test "empty scripts/hooks glob fires the ls-guard → rc=1" '
  setup_repo; cd "$R";
  rm -f scripts/hooks/fixture.test.mjs;
  expect_rc 1 bash "$SCRIPT"
'

run_test "empty scripts/lib glob fires the ls-guard → rc=1" '
  setup_repo; cd "$R";
  rm -f scripts/lib/fixture.test.mjs;
  expect_rc 1 bash "$SCRIPT"
'

run_test "bare node --test on an empty glob still exits 0 (the ls-guard premise)" '
  setup_repo; cd "$R";
  rm -f scripts/hooks/fixture.test.mjs;
  expect_rc 0 node --test "scripts/hooks/*.test.mjs"
'

run_test "H1 HOOK_LIB_TEST_REPORT_DIR unset → base output, rc=0, no report written" '
  setup_repo; cd "$R";
  out=$(env -u HOOK_LIB_TEST_REPORT_DIR bash "$SCRIPT" 2>&1) || exit 1;
  [ "$out" = "$(printf "  ok  scripts/hooks/*.test.mjs\n  ok  scripts/lib/*.test.mjs")" ] || exit 1;
  [ -z "$(git status --porcelain --untracked-files=all | grep -v "fixture.test.mjs")" ]
'

run_test "H2 HOOK_LIB_TEST_REPORT_DIR set → hooks.jsonl and lib.jsonl, nothing else" '
  setup_repo; cd "$R";
  D="$R.report";
  HOOK_LIB_TEST_REPORT_DIR="$D" expect_rc 0 bash "$SCRIPT" || exit 1;
  grep -q "/scripts/hooks/fixture.test.mjs\"" "$D/hooks.jsonl" || exit 1;
  grep -q "/scripts/lib/fixture.test.mjs\"" "$D/lib.jsonl" || exit 1;
  [ "$(ls -A "$D" | tr "\n" " ")" = "hooks.jsonl lib.jsonl " ]
'

if [ "$_failures" -eq 0 ]; then
  printf 'check-hook-lib-suites: all cases passed\n'
  exit 0
fi
printf 'check-hook-lib-suites: %s case(s) FAILED\n' "$_failures"
exit 1
