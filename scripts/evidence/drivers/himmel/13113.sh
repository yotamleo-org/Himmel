#!/usr/bin/env bash
# evidence: The evidence verifier no longer blocks a vendored plugin html file as unread ui-not-judged, because paths.tsv now lists the plugin, docs, evidence and eval trees as non-ui, while a real UI change still stays unread unless a judge verdict signed with the GO key names its exact head and attests both a Playwright journey and a read of the screenshots; an unsigned, tampered, half-attested or other-head verdict clears nothing.
# verify: feature
# mutate: scripts/evidence/verify.py::ui_path = any(v.class_match('ui', p)
# not-shown: a real Playwright run and a real screenshot read, which the judge session does before it signs (https://playwright.dev)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/verify/test-check26.sh ] || fail "no check 26 suite at this ref"

export HIMMEL_TMP_ROOT="${HIMMEL_TMP_ROOT:-$HOME/himmel_tmp}"
echo "1. bash scripts/verify/test-check26.sh"
out="$(bash scripts/verify/test-check26.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(ok|FAIL) - 26p[0-9]'
echo "   exit $rc"

for row in 26p4 26p5 26p6 26p7; do
    printf '%s\n' "$out" | grep -q "^ok - $row: " || fail "no passing $row row"
done
printf '%s\n' "$out" | grep -q '^FAIL - ' && fail "a check 26 row failed"
[ "$rc" -eq 0 ] || fail "the check 26 suite failed"
echo "EVIDENCE-CLAIM holds"
