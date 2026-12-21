#!/usr/bin/env bash
# evidence: the adopt plugins VM check expects exactly the starter plugin ids that an external core adopt enables, not the full maintainer floor
# verify: fix
# mutate: scripts/vm/adopt-plugins-e2e.sh:26
set -u
# not-shown: the live himmel-ar-1 guest run, which needs the operator's VM host (https://github.com/yotamleo-org/Himmel)

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/vm/test-adopt-plugins-e2e-floor.sh ] || fail "no floor suite at this ref"

echo "1. run the adopt e2e floor suite"
out="$(bash scripts/vm/test-adopt-plugins-e2e-floor.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(PASS|FAIL|adopt-plugins-e2e floor:)' | sed -e "s/: got .*//" -e "s# in /.*##"
echo "   exit $rc"

[ "$rc" -eq 0 ] || fail "the floor suite failed"
printf '%s\n' "$out" | grep -q ' 0 failed$' || fail "the suite did not report a clean pass"
echo "EVIDENCE-CLAIM holds"
