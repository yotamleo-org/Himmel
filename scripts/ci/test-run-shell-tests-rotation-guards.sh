#!/usr/bin/env bash
# test-run-shell-tests-rotation-guards.sh: run-shell-tests.sh rotation cases 17g-17j: when rotation is off.
set -uo pipefail

# shellcheck source=run-shell-tests-fixture.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "$0")" && pwd)/run-shell-tests-fixture.sh"
unset SUITE_ROTATE SUITE_JOBS

echo "== Case 17 (guards): rotation disables itself rather than guessing (17g-17j) =="
sb17=$(mktemp -d "${TMPDIR:-/tmp}/himmel-suite-rotate.XXXXXX") || {
  echo "FAIL: Case 17 sandbox: mktemp -d failed"
  exit 1
}
order17="$sb17/order.log"
cursor17="$sb17/rotate.cursor"
mk_rotate_sandbox "$sb17" "$order17"

echo "== Case 17g: HOME unset does not crash the runner (FIX 3) =="
: > "$order17"
out17g=$(env -u HOME -u SUITE_ROTATE_STATE SUITE_RUN_BUDGET=600 bash "$RUNNER" "$sb17" 2>&1)
rc17g=$?
if [ "$rc17g" -eq 0 ]; then
  pass "17g: HOME unset -> run still completes, rc 0"
else
  fail "17g: expected exit 0 got $rc17g; output: $out17g"
fi
if grepq "$out17g" -iF 'unbound variable' || grepq "$out17g" -iF 'HOME: parameter not set'; then
  fail "17g: runner aborted on HOME; output: $out17g"
else
  pass "17g: no unbound-variable abort on HOME"
fi

echo "== Case 17h: HOME unset disables rotation, no shared-root path (FIX 4) =="
: > "$order17"
out17h=$(env -u HOME -u SUITE_ROTATE_STATE SUITE_RUN_BUDGET="$RST_ROTATE_BUDGET" bash "$RUNNER" "$sb17" 2>&1)
rc17h=$?
if [ "$rc17h" -eq 1 ]; then
  pass "17h: HOME unset, truncating budget -> still exit 1"
else
  fail "17h: expected exit 1 got $rc17h; output: $out17h"
fi
if grepq "$out17h" -F 'NOTE: rotation — disabled'; then
  pass "17h: rotation-disabled NOTE explains the missing resume point"
else
  fail "17h: expected a 'NOTE: rotation — disabled' line; output: $out17h"
fi
if grepq "$out17h" -F '/.himmel/himmel-shell-suite'; then
  fail "17h: the dangerous root-rooted cursor path was constructed; output: $out17h"
else
  pass "17h: no /.himmel path was ever synthesised (this is the assertion that fails pre-FIX-4)"
fi

echo "== Case 17i: --skip-extra narrows the plan, cursor stays untouched (FIX 8) =="
: > "$order17"
printf 'test-b.sh\n' > "$cursor17"
before17i=$(cat "$cursor17")
out17i=$(SUITE_ROTATE_STATE="$cursor17" SUITE_RUN_BUDGET=600 bash "$RUNNER" "$sb17" --skip-extra test-c.sh 2>&1)
rc17i=$?
if [ "$rc17i" -eq 0 ]; then
  pass "17i: narrowed (--skip-extra) run completes -> exit 0"
else
  fail "17i: expected exit 0 got $rc17i; output: $out17i"
fi
if grepq "$out17i" -F 'NOTE: rotation — left untouched'; then
  pass "17i: left-untouched NOTE names the narrowing"
else
  fail "17i: expected a 'NOTE: rotation — left untouched' line; output: $out17i"
fi
if [ -f "$cursor17" ] && [ "$(cat "$cursor17" 2>/dev/null)" = "$before17i" ]; then
  pass "17i: cursor file untouched by a narrowed completing run (pre-FIX-8 this would have been cleared)"
else
  fail "17i: expected the cursor to remain '$before17i' at $cursor17; got: $(cat "$cursor17" 2>/dev/null || echo '<missing>')"
fi

echo "== Case 17j: SUITE_TIER_MODE=fast narrows the plan, cursor stays untouched (FIX 8) =="
: > "$order17"
printf 'test-b.sh\n' > "$cursor17"
before17j=$(cat "$cursor17")
out17j=$(SUITE_ROTATE_STATE="$cursor17" SUITE_RUN_BUDGET=600 SUITE_TIER_MODE=fast \
  SUITE_TIER='test-c.sh  extended  # test override' \
  bash "$RUNNER" "$sb17" 2>&1)
rc17j=$?
if [ "$rc17j" -eq 0 ]; then
  pass "17j: narrowed (SUITE_TIER_MODE=fast) run completes -> exit 0"
else
  fail "17j: expected exit 0 got $rc17j; output: $out17j"
fi
if grepq "$out17j" -F 'NOTE: rotation — left untouched'; then
  pass "17j: left-untouched NOTE names the narrowing"
else
  fail "17j: expected a 'NOTE: rotation — left untouched' line; output: $out17j"
fi
if [ -f "$cursor17" ] && [ "$(cat "$cursor17" 2>/dev/null)" = "$before17j" ]; then
  pass "17j: cursor file untouched by a narrowed completing run (pre-FIX-8 this would have been cleared)"
else
  fail "17j: expected the cursor to remain '$before17j' at $cursor17; got: $(cat "$cursor17" 2>/dev/null || echo '<missing>')"
fi


rm -rf "$sb17"

rst_tally
