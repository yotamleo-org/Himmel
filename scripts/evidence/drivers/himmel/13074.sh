#!/usr/bin/env bash
# verify: feature
# mutate: scripts/station-ops/test-bypass-launchd.sh:148
# evidence: The bypass-flag tier scan finds an unrowed switch read as $NAME, ${NAME}, ${NAME:=x}, ${NAME:+x}, ${NAME:?x}, [ -v NAME ], [[ -v NAME ]] or ${!name}, and finds names ending in BYPASS, _OK, _DISABLE, _NO_FETCH or _OFF and names starting SKIP_, while it reports no rowed name, comment, awk -v, longer name, bare word or test script, and every switch the tree reads has a tier row.
# not-shown: a read in a language other than shell, and an indirect read whose name is built at run time, which the scan cannot see (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/station-ops/test-bypass-launchd.sh ] || fail "no bypass-launchd suite at this ref"

echo "1. bash scripts/station-ops/test-bypass-launchd.sh"
out="$(bash scripts/station-ops/test-bypass-launchd.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(==.*13074|  FAIL|bypass-launchd:)'
echo "   exit $rc"

[ "$rc" -eq 0 ] || fail "the bypass-launchd suite failed"
printf '%s\n' "$out" | grep -q ' passed, 0 failed$' || fail "the suite did not report a clean pass"
n=$(printf '%s\n' "$out" | grep -c '^  PASS  RED 13074')
echo "2. 13074 scan assertions passed: $n"
[ "$n" -ge 19 ] || fail "the suite has only $n of the 19 tier-scan assertions at this ref"
echo "EVIDENCE-CLAIM holds"
