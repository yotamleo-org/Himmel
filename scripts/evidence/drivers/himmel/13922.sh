#!/usr/bin/env bash
# evidence: With stubbed GitHub and delivery, the chief hears once per missing approval and never for recorded merges. Daily searches check 217 merges once each. Failed reads, full searches and --last preserve an existing cursor.
# verify: feature
# mutate: scripts/handover/unrecorded-merges.sh::reported+=
# not-shown: Live GitHub reads, delivery to the chief and scheduling.
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
t=scripts/handover/test-unrecorded-merges.sh
[ -f "$t" ] || fail "no report test at this ref"

echo "1. the report test, with made-up merges"
out="$(bash "$t" 2>&1)"
rc=$?
sed -n -e '/^PASS/p' -e 's/^\(FAIL: [^:]*\).*/\1/p' <<<"$out"
echo "   exit $rc"

[ "$rc" -eq 0 ] || fail "the report test failed"
grep -q '^PASS: 217 merges across four searches' <<<"$out" || fail "daily searches were not demonstrated"
grep -q '^PASS: unrecorded-merges$' <<<"$out" || fail "the test did not report a pass"
echo "EVIDENCE-CLAIM holds"
