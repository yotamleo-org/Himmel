#!/usr/bin/env bash
# scripts/lib/test-pr-body-contract.sh - hermetic tests for pr-body-contract.sh.
#
# Platform guard: Bash plus python3 (pr_remainder.py), no network.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=pr-body-contract.sh
. "$HERE/pr-body-contract.sh"

PASS=0
FAIL=0
check() {
    local rc=0
    pr_body_contract_check "$3" "$4" "$5" >/dev/null 2>&1 || rc=$?
    if [ "$rc" -eq "$2" ]; then echo "  PASS: $1"; PASS=$((PASS+1)); else echo "  FAIL: $1 (rc=$rc, want $2)"; FAIL=$((FAIL+1)); fi
}

COV=$'## Ticket coverage\n- the ask: done\n'
check "no coverage section is refused" 1 $'## Summary\nx\n' ACME-1 no
check "a coverage heading with no list line is refused" 1 $'## Ticket coverage\nprose only\n' ACME-1 no
check "a numbered list line is accepted" 0 $'## Ticket coverage\n1. the ask: done\n' ACME-1 no
check "a valid complete body is accepted" 0 "$COV" ACME-1 no
check "CRLF line endings are accepted" 0 $'## Ticket coverage\r\n- the ask: done\r\n' ACME-1 no
check "a partial body with no remainder is refused" 1 "$COV" ACME-1 yes
check "a partial body with Remaining: is accepted" 0 "$COV"$'\nRemaining: slice two\n' ACME-1 yes
check "a partial body deferring to another ticket is refused as a hand-off" 1 $'## Ticket coverage\n- slice two: deferred -> ACME-2\n' ACME-1 yes
check "a partial body deferring to its own ticket keeps the remainder" 0 $'## Ticket coverage\n- slice two: deferred -> ACME-1\n' ACME-1 yes
check "a partial check with no key only checks coverage" 0 "$COV" "" yes

echo "test summary: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
