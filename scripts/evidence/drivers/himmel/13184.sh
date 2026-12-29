#!/usr/bin/env bash
# evidence: the merge guard's test suite finishes 75 or more of its cases in its first 25 seconds, and it still fails when the guard stops refusing unresolved review threads.
# verify: fix
# mutate: scripts/hooks/test-block-unresolved-cr-merge.sh::fail=$((fail+g_fail))
# not-shown: the whole suite's time and case count, and its time on a hosted runner (https://docs.github.com/en/actions/reference/runners/github-hosted-runners)
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 2
. scripts/lib/prim.sh || exit 2
. scripts/lib/portable-timeout.sh || exit 2
w=$(tmpdir) || exit 2
trap 'rm -rf "$w"' EXIT
hook="scripts/hooks/block-unresolved-cr-merge.sh"
suite="scripts/hooks/test-block-unresolved-cr-merge.sh"
refusal="if [ \"\$rc\" = \"2\" ]; then"
bad=""

[ "$(grep -cxF "$refusal" "$hook")" = 1 ] || { echo 'setup: the review-thread refusal is not on exactly one line'; exit 2; }
for tree in shipped weakened; do
    mkdir -p "$w/$tree/scripts" || exit 2
    cp -R scripts/hooks scripts/lib scripts/cr "$w/$tree/scripts/" || exit 2
    mkdir -p "$w/$tree/scripts/handover" || exit 2
    cp scripts/handover/merge-on-green.sh "$w/$tree/scripts/handover/" || exit 2
    awk '/^g_/ && !/^g_(detector|harness)\(/ { print; print "return 0"; next } { print }' "$suite" >"$w/$tree/$suite" || exit 2
done
awk -v r="$refusal" '$0 == r { print "if false; then"; next } { print }' "$hook" >"$w/weakened/$hook" || exit 2

run() {
    local rc=0
    mkdir -p "$w/tmp-$1" || return
    (cd "$2" && TMPDIR="$w/tmp-$1" timeout --kill-after=2 "$3" bash "$suite") >"$w/$1.out" 2>&1 || rc=$?
    echo "$rc" >"$w/$1.rc"
}
run whole . 28 &
grouped=0
if grep -q '^g_detector() {$' "$suite"; then
    grouped=1
    run shipped "$w/shipped" 45 &
    run weakened "$w/weakened" 45 &
fi
sleep 25
find "$w/tmp-whole" "$w/whole.out" -name '*.out' -exec cat {} + >"$w/seen"
wait
done_cases=$(grep '^ok ' "$w/seen" | sort -u | grep -c .)
if [ "$done_cases" -ge 75 ]; then
    echo 'whole suite, first 25 seconds: 75 or more cases finished'
else
    echo 'whole suite, first 25 seconds: under 75 cases finished'
    bad="$bad slow"
fi
if [ "$grouped" = 1 ]; then
    read -r rc <"$w/shipped.rc" || rc=none
    echo "review-thread cases, shipped guard: suite exit $rc"
    [ "$rc" = 0 ] || bad="$bad shipped-guard-exit-$rc"
    read -r rc <"$w/weakened.rc" || rc=none
    echo "review-thread cases, guard without that refusal: suite exit $rc"
    grep '^FAIL ' "$w/weakened.out"
    [ "$rc" = 1 ] || bad="$bad weakened-guard-exit-$rc"
    grep -q '^FAIL flag-before-verb-gated (rc=0 want=2)$' "$w/weakened.out" || bad="$bad no-merge-named"
else
    echo 'review-thread cases: not in a group of their own, so no control ran'
    bad="$bad no-control"
fi
if [ -z "$bad" ]; then
    echo 'EVIDENCE-CLAIM holds'
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
