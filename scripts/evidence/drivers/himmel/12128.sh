#!/usr/bin/env bash
# evidence: A review panel run whose origin/main advances mid-run completes against the base captured at start and spends one round, and a run whose own checkout moves, on the first attempt or on the retry, exits 7 and gives its round back so the counter is unchanged (on the retry, at most three times in one outage)
# verify: fix
# mutate: scripts/cr/panel-first-pass.sh::give_back_unanswered || [ "$gu_rc" -eq 9 ] ||
set -u
# not-shown: a live PR round with a real critic while origin/main advances (https://git-scm.com/docs/git-merge-base); the suite stubs the critic

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/cr/test-panel-first-pass-pr-base.sh ] || fail "no panel-first-pass base suite at this ref"

echo "1. bash scripts/cr/test-panel-first-pass-pr-base.sh"
out="$(bash scripts/cr/test-panel-first-pass-pr-base.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(ok|FAIL) - B\.(window|retry|commit|retry-commit):' | cut -c1-110
echo "   exit $rc"

[ "$rc" -eq 0 ] || fail "the panel-first-pass base suite failed"
for row in \
    "B.window: the round count rises by exactly one" \
    "B.retry: the round count rises by exactly one" \
    "B.commit: a checkout that moved still aborts (exit 7)" \
    "B.commit: the round count is unchanged" \
    "B.retry-commit: and gives the round back" \
    "B.retry-commit: the round count is unchanged"; do
    printf '%s\n' "$out" | grep -qF "ok - $row" || fail "no passing row: $row"
done
printf '%s\n' "$out" | grep -q '^FAIL - ' && fail "a row failed"
echo "EVIDENCE-CLAIM holds"
