#!/usr/bin/env bash
# evidence: two scopes approving the same PR and head use one lock. Only the first sends the approval.
# not-shown: live GitHub and delivery (fixture services), simultaneous requests (covered by test-auto-go.sh)
# verify: fix
# mutate: scripts/handover/chief-kit/auto-go.sh::exec 8>>"$ROOT/.auto-go-$PR.$SHA.lock" || fail 9 'cannot open exact-head GO lock'
set -uo pipefail

fixture="$PWD/scripts/handover/chief-kit/test-auto-go.sh"
if [ ! -e .git ]; then
    git init -q && git add -A && git -c user.name=evidence -c user.email=evidence@invalid commit -qm tree || exit 2
fi
{
    sed '/^if _part a; then/,$d' "$fixture"
    cat <<'ROWS'
run 77 "$SHA"
echo "first scope: $RC $OUT"
first=$RC
USER_SLUG=u2 run 77 "$SHA"
echo "second scope: $RC $OUT"
locks=$(find "$HANDOVER_DIR" -name ".auto-go-77.$SHA.lock" -type f | wc -l | tr -d ' ')
sends=$(wc -l < "$tmp/busdir/sends" | tr -d ' ')
echo "locks: $locks, sends: $sends"
if [ "$first,$RC,$locks,$sends" != 0,10,1,1 ] || [[ "$OUT" != *"ESCALATE auto-go 9 "* ]]; then
    echo "EVIDENCE-CLAIM fails: both scopes must share one lock and send once"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
ROWS
} | bash -c 'source /dev/stdin' "$fixture"
