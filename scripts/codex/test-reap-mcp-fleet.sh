#!/usr/bin/env bash
# Hermetic tests for reap-mcp-fleet.sh's descendant-walk logic and platform
# refusal. No real process table is touched: this file
# sources reap-mcp-fleet.sh (the sourcing guard skips production code, only
# defining functions - same seam shared-branch-lock.sh uses) and feeds
# _reap_descendants a synthetic proc-table fixture.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

fails=0
pass() { echo "  ok: $1"; }
fail() { echo "  FAIL: $1" >&2; fails=$((fails + 1)); }

_TIMEOUT_BIN=""
if command -v timeout >/dev/null 2>&1; then _TIMEOUT_BIN="timeout"
elif command -v gtimeout >/dev/null 2>&1; then _TIMEOUT_BIN="gtimeout"
else echo "test-reap-mcp-fleet.sh: no 'timeout'/'gtimeout' found -- hang protection disabled for this run" >&2
fi

# shellcheck source=scripts/codex/reap-mcp-fleet.sh
. "$SCRIPT_DIR/reap-mcp-fleet.sh"

TABLE_SANDBOX="500 1 100
501 500 110
502 501 111
503 502 112
700 1 50
701 700 200
702 700 201"

got="$(_reap_descendants "$TABLE_SANDBOX" 500 | sort -n | tr '\n' ',')"
want="501,502,503,"
if [ "$got" = "$want" ]; then
  pass "sandbox fleet {501,502,503} found via descendant walk (got=$got)"
else
  fail "sandbox fleet mismatch: got=$got want=$want"
fi

case ",$got" in
  *",701,"*) fail "live-claude MCP 701 wrongly reaped (not a descendant of 500)" ;;
  *) pass "live-claude MCP 701 spared" ;;
esac
case ",$got" in
  *",702,"*) fail "live-claude MCP 702 wrongly reaped (same process shape as 501, still not a descendant)" ;;
  *) pass "live-claude MCP 702 spared" ;;
esac
case ",$got" in
  *",500,"*) fail "dead root pid 500 itself must not be returned (only its descendants)" ;;
  *) pass "dead root pid 500 itself not returned" ;;
esac

TABLE_REUSE="510 1 100
511 510 50"
guarded="$(_reap_descendants "$TABLE_REUSE" 510 200 | tr '\n' ',')"
if [ -z "$guarded" ]; then
  pass "pid-reuse guard excludes a descendant that predates started-at"
else
  fail "pid-reuse guard did not exclude: $guarded"
fi
unread="$(_reap_descendants "510 1 100
511 510 -" 510 200 | tr '\n' ',')"
if [ -z "$unread" ]; then
  pass "a descendant whose age cannot be read is spared when started-at is given"
else
  fail "a descendant of unreadable age was listed: $unread"
fi
unguarded="$(_reap_descendants "$TABLE_REUSE" 510 | tr '\n' ',')"
if [ "$unguarded" = "511," ]; then
  pass "without started-at the same descendant IS found"
else
  fail "unguarded walk mismatch: got=$unguarded want=511,"
fi

ps() {
  case "$*" in
    "-eo pid,ppid,etime") printf '  PID  PPID     ELAPSED\n  600     1  1-02:03:04\n  601   600       05:06\n  602   600    01:02:03\n  603   600          ??\n' ;;
    *) return 1 ;;
  esac
}
date() { echo 1000000; }
got_table="$(_reap_ps_table | tr '\n' ',')"
unset -f ps date
want_table="600 1 906216,601 600 999694,602 600 996277,603 600 -,"
if [ "$got_table" = "$want_table" ]; then
  pass "where ps has no etimes, the start time comes from etime"
else
  fail "etime table mismatch: got=$got_table want=$want_table"
fi

empty_out="$(_reap_descendants "" 999 || true)"
if [ -z "$empty_out" ]; then
  pass "empty proc table -> no descendants"
else
  fail "empty proc table produced output: $empty_out"
fi
none_out="$(_reap_descendants "$TABLE_SANDBOX" 999999 || true)"
if [ -z "$none_out" ]; then
  pass "root pid with no children in the table -> no descendants"
else
  fail "no-children root produced output: $none_out"
fi

out="$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 5} bash "$SCRIPT_DIR/reap-mcp-fleet.sh" --root-pid 2>&1)"
rc=$?
if [ "$rc" -ne 0 ] && [ "$rc" -ne 124 ]; then
  pass "missing --root-pid value fails fast (rc=$rc, not a hang)"
else
  fail "missing --root-pid value: rc=$rc (want nonzero and not 124) out=$out"
fi
case "$out" in
  *"missing value for --root-pid"*) pass "missing --root-pid value names the flag" ;;
  *) fail "missing --root-pid value message: $out" ;;
esac

out="$(${_TIMEOUT_BIN:+"$_TIMEOUT_BIN" 5} bash "$SCRIPT_DIR/reap-mcp-fleet.sh" --root-pid 123 --started-at 2>&1)"
rc=$?
if [ "$rc" -ne 0 ] && [ "$rc" -ne 124 ]; then
  pass "missing --started-at value fails fast (rc=$rc, not a hang)"
else
  fail "missing --started-at value: rc=$rc (want nonzero and not 124) out=$out"
fi
case "$out" in
  *"missing value for --started-at"*) pass "missing --started-at value names the flag" ;;
  *) fail "missing --started-at value message: $out" ;;
esac

echo
if [ "$fails" -ne 0 ]; then
  echo "FAILED: $fails test(s)"
  exit 1
fi
echo "ALL PASS"
