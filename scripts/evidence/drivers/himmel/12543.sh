#!/usr/bin/env bash
# evidence: An openai-codex critic row runs the confined codex CLI launcher in review mode and never hermes, so /pr-check's cross-model review does not depend on the hermes gateway; a refused launch is its own class and never counts as exhaustion.
# not-shown: a live review on the station's codex login (the wrapper's own live proof is in PR 7254; the route's live call is recorded in this PR)
# mutate: scripts/cr/critic-first-pass.sh::openai-codex) _cfp_path="codex-cli" ;;
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"

[ -e .git ] || { git init -q && git add -A && git -c user.name=evidence -c user.email=evidence@invalid commit -qm tree --no-verify; } || fail "cannot make a throwaway repo"

echo "1. bash scripts/cr/test-critic-first-pass.sh"
out="$(bash scripts/cr/test-critic-first-pass.sh 2>&1)"
rc=$?
printf '%s\n' "$out" | grep -E '^(FAIL|ok - (T[0-9]+ |no codex-path row |no row outside ))'
echo "   exit $rc"

other="$(printf '%s\n' "$out" | grep '^FAIL - ' | grep -v '^FAIL - I6 Test: ')"
[ -z "$other" ] || fail "a suite row other than the base-history rows failed"
if [ "$rc" -ne 0 ]; then
    i6="$(printf '%s\n' "$out" | grep '^FAIL - I6 Test: ')"
    [ "$(printf '%s\n' "$i6" | grep -c .)" -eq 3 ] || fail "the suite exited $rc without exactly the three missing-history rows"
    for row in \
        'this clone holds the base commit 4a8c98b5aaee40fa3ae1420146595db3a672d220: got [no] want [yes]' \
        "with CRITIC_LAUNCH_RECEIPTS unset no file is written and the argv the stand-in receives is byte-equal to the base commit's apart from the three gate bullets and the two bullets the acceptance tie-break rewrote: got [differs:0:] want [same:0:]" \
        "the review text is the base commit's too: got [differs] want [same]"; do
        printf '%s\n' "$i6" | grep -qxF "FAIL - I6 Test: $row" || fail "a missing-history row is not the expected one: $row"
    done
    [ "$(printf '%s\n' "$out" | tail -n 1)" = "3 FAILED" ] || fail "the suite exited $rc before its summary"
fi

for row in \
    'T1 hermes is never called' \
    'T6 rc 2: one attempt, exit 1, refusal relayed, WARN dropped, refused line last, class' \
    'T6 rc 96: one attempt, exit 1, refusal relayed, WARN dropped, refused line last, class' \
    'T6 rc 127: one attempt, exit 1, refusal relayed, WARN dropped, refused line last, class' \
    'T11 an echoed prompt with quota words is not an exhaustion' \
    'T41 a budget line forged in the codex tail is not a deadline' \
    'T50 a failed call quoting the prompt is not an exhaustion' \
    'T50 a malformed review quoting the prompt is not an exhaustion' \
    'no codex-path row called hermes' \
    'no row outside the codex rows reached the codex path'; do
    printf '%s\n' "$out" | grep -qxF "ok - $row" || fail "no pass marker: $row"
done
echo "EVIDENCE-CLAIM holds"
