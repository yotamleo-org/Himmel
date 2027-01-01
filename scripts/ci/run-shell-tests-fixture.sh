#!/usr/bin/env bash
# scripts/ci/run-shell-tests-fixture.sh — shared fixtures for the
# test-run-shell-tests* family.
# Platform guard: this library is sourced by the bash-only suites in its own
grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

RST_FIXTURE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUNNER="$RST_FIXTURE_DIR/run-shell-tests.sh"

if [ ! -f "$RUNNER" ]; then
  echo "FAIL: runner not found at $RUNNER"
  exit 1
fi

# shellcheck source=../lib/prim.sh
# shellcheck disable=SC1091
. "$RST_FIXTURE_DIR/../lib/prim.sh" || { echo "FAIL: cannot load scripts/lib/prim.sh"; exit 1; }
SUITE_LOCK_SANDBOX=$(tmpdir) || {
  echo "FAIL: could not create the fixture sandbox (tmpdir failed)"
  exit 1
}
export SUITE_LOCK_DIR="$SUITE_LOCK_SANDBOX/suite.lock"
export SUITE_HOST_LOCK="$SUITE_LOCK_SANDBOX/host"
export SUITE_ROTATE_STATE="$SUITE_LOCK_SANDBOX/rotate.cursor"
export HIMMEL_CGROUP_EVENTS_LEDGER="$SUITE_LOCK_SANDBOX/cgroup-events.jsonl"
export SUITE_FLAKE_LEDGER="$SUITE_LOCK_SANDBOX/flake-ledger.jsonl"
export HIMMEL_BATCH_SCOPE=1
trap 'rm -rf "$SUITE_LOCK_SANDBOX"' EXIT

unset SUITE_TIER_MODE SUITE_CHANGED_SINCE SUITE_STOP_ON_FAIL
unset FAIL_LOG_DIR

# shellcheck disable=SC2034  # read by red-control.sh, which the repo's lint
RED_CONTROL_TMPDIR="$SUITE_LOCK_SANDBOX"
# shellcheck source=../lib/red-control.sh
# shellcheck disable=SC1091
. "$RST_FIXTURE_DIR/../lib/red-control.sh"

failures=0
pass() { printf '  PASS  %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures + 1)); }

rst_tally() {
  echo
  if [ "$failures" -eq 0 ]; then
    echo "OK: all cases passed"
    exit 0
  else
    echo "FAIL: $failures case(s) failed"
    exit 1
  fi
}

RST_ROTATE_SLEEP=3
# shellcheck disable=SC2034  # read by the test-run-shell-tests-rotation*.sh suites that source this file
RST_ROTATE_BUDGET=2
if [ "$(uname -s)" = Darwin ]; then
  RST_ROTATE_SLEEP=12
  # shellcheck disable=SC2034  # read by the test-run-shell-tests-rotation*.sh suites that source this file
  RST_ROTATE_BUDGET=10
fi
mk_rotate_sandbox() {
  local _d="$1" _order="$2" _c _dur
  if [ -z "$_d" ] || [ ! -d "$_d" ]; then
    echo "FAIL: mk_rotate_sandbox: '$_d' is not a directory"
    return 1
  fi
  : > "$_order"
  for _c in a b c d e f; do
    _dur=0
    [ "$_c" = "a" ] && _dur=$RST_ROTATE_SLEEP
    cat > "$_d/test-$_c.sh" <<SHEOF
#!/usr/bin/env bash
sleep $_dur
echo test-$_c.sh >> "$_order"
exit 0
SHEOF
    chmod +x "$_d/test-$_c.sh"
  done
}
