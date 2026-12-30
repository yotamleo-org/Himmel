#!/usr/bin/env bash
# evidence: while one merge is at its merge call, a second merge of the repository runs its checks and makes no merge call of its own; when it can wait, it runs the checks once more after the first and then merges; a lone merge runs them once.
# verify: fix
# mutate: scripts/handover/merge-on-green.sh::|| _turn_take
# not-shown: the time a real merge takes and more than two merges side by side; GitHub is a stand-in here (https://cli.github.com/manual/gh_pr_merge)
set -uo pipefail
cd "${EVIDENCE_REPO:-.}" || { echo "EVIDENCE-CLAIM fails: no checkout"; exit 1; }

export MOG_LIB_ONLY=1
# shellcheck source=scripts/handover/test-merge-on-green.sh
. scripts/handover/test-merge-on-green.sh || { echo "EVIDENCE-CLAIM fails: no harness"; exit 1; }
export ARMAUTOMERGE=1 MOG_ANCHOR_GIT=1
w="$MOG_SUITE_TMP"

cat > "$w/s1" <<'EOF'
STUB_NUM=78 MERGE_TURN_WAIT=1 bash "$1/scripts/handover/merge-on-green.sh" >"$1/second.out" 2>&1
echo $? >"$1/second.rc"
EOF
cat > "$w/s2" <<'EOF'
( STUB_NUM=78 bash "$1/scripts/handover/merge-on-green.sh" >"$1/second.out" 2>&1; echo $? >"$1/second.rc" ) >/dev/null 2>&1 &
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30; do
    [ "$(cat "$1/scripts/check-ci.count")" = 2 ] && break
    sleep 1
done
sleep 3
echo "$(cat "$1/scripts/check-ci.count") $(grep -c '^pr merge ' "$GH_LOG") $(cat "$1/second.rc" 2>/dev/null)" >"$1/during"
EOF

bad=""
saw() {
    local checks calls second
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30; do
        [ "$4" = none ] || [ -s "$LAST_TMP/second.rc" ] && break
        sleep 1
    done
    checks=$(cd "$LAST_TMP/scripts" && cat check-ci.count)
    calls=$(grep -c '^pr merge ' "$LAST_GH_LOG")
    second=$(cat "$LAST_TMP/second.rc" 2>/dev/null)
    echo "$1: check runs ${checks:-0}, merge calls $calls, second merge ends ${second:-none}"
    [ "${checks:-0}" = "$2" ] && [ "$calls" = "$3" ] && [ "${second:-none}" = "$4" ] || bad="$bad $5"
}

STUB_MERGE_HOOK="$w/s1" run_mog 0 "a second merge that cannot wait"
saw "the second cannot wait" 2 1 31 busy

STUB_MERGE_HOOK="$w/s2" run_mog 0 "a second merge that waits"
saw "the second waits" 3 2 0 waited
during=$(cat "$LAST_TMP/during" 2>/dev/null)
echo "while the first merge was at its call: check runs, merge calls, second ended: $during"
[ "$during" = "2 1 " ] || bad="$bad early"

run_mog 0 "a lone merge"
saw "a lone merge" 1 1 none lone

[ "$FAIL" -eq 0 ] || bad="$bad first-merge-exit"
[ -z "$bad" ] || { echo "EVIDENCE-CLAIM fails:$bad"; exit 1; }
echo "EVIDENCE-CLAIM holds"
