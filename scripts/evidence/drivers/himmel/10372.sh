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
printf '{"headRefOid":"%s","state":"OPEN"}\n' "$SHA" > "$tmp/gc/head-77.json"
: > "$tmp/gc/links-$KP-1.txt"
run 77 "$SHA"
echo "first scope: exit $RC"
first=$RC
USER_SLUG=u2 run 77 "$SHA"
echo "second scope: exit $RC"
locks=$(find "$HANDOVER_DIR" -name ".auto-go-77.$SHA.lock" -type f | wc -l | tr -d ' ')
sends=0
if [ -f "$tmp/busdir/sends" ]; then sends=$(wc -l < "$tmp/busdir/sends" | tr -d ' '); fi
echo "locks: $locks, sends: $sends"
if [ "$first,$RC,$locks,$sends" != 0,10,1,1 ] || [[ "$OUT" != *"ESCALATE auto-go 9 "* ]]; then
    echo "EVIDENCE-CLAIM fails: both scopes must share one lock and send once"
    exit 1
fi
echo "EVIDENCE-CLAIM holds"
ROWS
} | bash -c 'source /dev/stdin' "$fixture"
