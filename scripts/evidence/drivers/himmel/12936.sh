#!/usr/bin/env bash
# evidence: The hourly seven_day burst brake warns instead of refusing while a usage lift is active: a standing lift and a window lift both PROCEED with a stderr warning, while no lift, a cleared lift and a seven_day at 100 still refuse with SKIPPED-BANK.
# verify: fix
# mutate: scripts/lib/usage-preflight.sh::emit SKIPPED-BANK "$_burst_base"
# not-shown: a live Claude usage cache and a real operator lift, which the suite writes as fixtures in a scratch home (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/lib/usage-preflight.sh ] || fail "no usage-preflight at this ref"
[ -f scripts/lib/test-bank-preflight.sh ] || fail "no bank-preflight suite at this ref"

echo "1. run the suite: bash scripts/lib/test-bank-preflight.sh (full run)"
out="$(bash scripts/lib/test-bank-preflight.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(FAIL|[0-9]+ FAILED)' | cut -c1-120
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "the bank-preflight suite failed"

echo "2. the lifted burst rows and their refusing controls ran and held"
for row in \
    "burst lift: standing lift, degraded +10 in 57 min -> PROCEED" \
    "burst lift: standing lift warns on stderr" \
    "burst lift: window lift, degraded +10 in 57 min -> PROCEED" \
    "burst lift: window lift warns on stderr" \
    "burst lift: standing lift, seven_day 100 still -> SKIPPED-BANK" \
    "burst lift: window lift, seven_day 100 still -> SKIPPED-BANK" \
    "burst lift: lift cleared, same burst -> SKIPPED-BANK" \
    "burst: degraded, +10 in 57 min, no lift -> SKIPPED-BANK"
do
    grep -qxF "ok - $row" <<<"$out" || fail "row did not pass: $row"
    echo "   ok - $row"
done
echo "EVIDENCE-CLAIM holds"
