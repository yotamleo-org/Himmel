#!/usr/bin/env bash
# evidence: with a stub in place of snyk, a mark counts only when the finding's id, rule and file all match it, so an id that moved to another finding is untriaged and the summary names what the row holds.
# not-shown: a live Snyk scan
# mutate: scripts/security/snyk-scan.sh::if (r[$5] == $2 && w[$5] == f)
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/security/test-snyk-scan.sh ] || fail "no scan suite at this ref"

echo "1. bash scripts/security/test-snyk-scan.sh"
out="$(bash scripts/security/test-snyk-scan.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(FAIL|passed=|PASS .*(triaged|moved|row))'
echo "   exit $rc"

grep -q '^PASS a triaged id that moved to another file is untriaged and exits 1$' <<< "$out" || fail "a moved id was counted as triaged"
grep -q '^PASS a triaged id that moved to another rule is untriaged and exits 1$' <<< "$out" || fail "a changed rule was counted as triaged"
grep -q '^PASS the summary names the file the row holds$' <<< "$out" || fail "the summary did not name what the row holds"
[ "$rc" -eq 0 ] || fail "the scan suite failed"
echo "EVIDENCE-CLAIM holds"
