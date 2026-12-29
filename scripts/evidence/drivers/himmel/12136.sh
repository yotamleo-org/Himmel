#!/usr/bin/env bash
# verify: feature
# mutate: scripts/eval/lib/disjoint-graders.sh::echo "disjoint-graders: $role '$g' is the same vendor ($gv) as '$s'; pick a grader from another vendor" >&2::+1
# evidence: for each of the five coding substrates (claude, codex, antigravity, grok, copilot) the lane-quality and review-panel harnesses pick graders and critics of another vendor, drive the mocked openai-api and gemini-api launchers, and exit 64 only when a caller names a same-vendor grader or critic (https://github.com/yotamleo-org/Himmel).
# not-shown: a live openai-api or gemini-api grading call, which needs a funded account and a spend grant (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
for s in scripts/eval/lane-quality/test-disjoint-graders.sh scripts/eval/review-panel/test-disjoint-subject.sh; do
    [ -f "$s" ] || fail "no suite $s at this ref"
done
if ! git rev-parse --git-dir >/dev/null 2>&1; then
    git init -q . || fail "cannot seed a checkout for the review-panel stamp"
    git add -A || fail "cannot seed a checkout for the review-panel stamp"
    git -c user.name=evidence -c user.email=evidence@localhost commit -q -m evidence || fail "cannot seed a checkout for the review-panel stamp"
fi
for s in scripts/eval/lane-quality/test-disjoint-graders.sh scripts/eval/review-panel/test-disjoint-subject.sh; do
    [ -f "$s" ] || fail "no suite $s at this ref"
    echo "1. bash $s"
    out="$(bash "$s" 2>&1)"
    rc=$?
    printf '%s\n' "$out" | grep -E '^test-disjoint-[a-z]*:'
    echo "   exit $rc"
    [ "$rc" -eq 0 ] || fail "$s failed"
    grep -q ' passed, 0 failed$' <<<"$out" || fail "$s did not report a clean pass"
done
echo "EVIDENCE-CLAIM holds"
