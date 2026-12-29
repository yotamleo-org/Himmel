#!/usr/bin/env bash
# evidence: The API lane has no concurrency cap of its own: with the stub holding calls open the 11th and the 20th API calls are admitted, while a call with no credit is still refused and the chokepoint seam registry no longer names HIMMEL_API_MAX_CONCURRENT.
# not-shown: live paid API calls, which the stub replaces
# mutate: scripts/lib/test-chokepoint-seam-guard.sh::USAGE_PREFLIGHT_SEAMS="CADENCE_USAGE_MAX_PCT CADENCE_USAGE_BURST_CAP CADENCE_USAGE_STATUS_CMD CADENCE_USAGE_CACHE FLEET_ADMIT_TEST_HOOK FLEET_ADMIT_STALE_SECS CLAUDE_USAGE_CACHE CADENCE_USAGE_PRODUCER CADENCE_USAGE_NOW"
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/lib/usage-preflight.sh ] || fail "no usage-preflight at this ref"

echo "1. the api-lane cap switch is gone from the admission path and the seam registry"
if grep -rq 'HIMMEL_API_MAX_CONCURRENT' scripts/lib/usage-preflight.sh scripts/chokepoints.json scripts/lib/test-chokepoint-seam-guard.sh; then
    fail "HIMMEL_API_MAX_CONCURRENT is still named"
fi

echo "2. bash scripts/lib/test-chokepoint-seam-guard.sh"
out="$(bash scripts/lib/test-chokepoint-seam-guard.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(FAIL|[0-9]+ FAILED)'
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "the seam guard suite failed"

echo "3. node --test: 20 held api calls admitted, no-credit call refused"
out="$(node --test --test-name-pattern='no concurrency cap of its own' scripts/api-lane/claude-api.test.mjs 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(ℹ (pass|fail)|✖)'
echo "   exit $rc"
[ "$rc" -eq 0 ] || fail "the api-lane concurrency test failed"
grep -q '^ℹ pass 1$' <<<"$out" ||fail "the concurrency test did not run"
echo "EVIDENCE-CLAIM holds"
