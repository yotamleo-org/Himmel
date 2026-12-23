#!/usr/bin/env bash
# evidence: the merge-go and refused-shapes chief sections no longer restate go.sh exit 4, go.sh exit 8 and merge-on-green.sh exit 21, which those scripts print themselves, and no longer carry the fixed JIRA_BASE_URL shadow row or the stale config-file remark.
# verify: hygiene
# not-shown: a live chief session reading the trimmed sections (https://github.com/yotamleo-org/Himmel)
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
g=docs/handover/chief-sections/merge-go.md
r=docs/handover/chief-sections/refused-shapes.md
[ -f "$g" ] && [ -f "$r" ] || { echo "setup: $g or $r absent"; exit 2; }

echo "1. the removed prose is absent"
for p in 'refuses (exit 4) unless' 'gets no GO. The worker' 'GO exits 8' 'with exit 21' 'JIRA_BASE_URL is not set' 'config (its '; do
  if grep -qF -e "$p" "$g" "$r"; then fail "still present: $p"; fi
done

echo "2. the enforcing scripts still print the rule themselves"
grep -q 'ready-check.sh did not PASS' scripts/handover/chief-kit/go.sh || fail "go.sh exit 4 message gone"
grep -q 'Have an independent judge rule GO' scripts/handover/chief-kit/go.sh || fail "go.sh exit 8 message gone"
grep -q 'trust-path gate' scripts/handover/merge-on-green.sh || fail "merge-on-green.sh exit 21 message gone"

echo "3. the kept instructions are still there"
grep -qF -e '--trust-reviewed <qid> <pr> <head>' "$g" || fail "the trust-reviewed command was lost"

echo "4. python3 -I scripts/evidence/verify.py --explain-policy --class hygiene --touched yes --headers verify --deletions-only"
out="$(python3 -I scripts/evidence/verify.py --explain-policy --class hygiene --touched yes --headers verify --deletions-only 2>&1)"
[ "$out" = "pass" ] || fail "policy did not pass: $out"

echo 'EVIDENCE-CLAIM holds'
