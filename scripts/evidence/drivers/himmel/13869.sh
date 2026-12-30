#!/usr/bin/env bash
# evidence: while another merge has the repository's turn, a queued merge runs its checks and makes no merge call; after it waits for the turn it runs the checks once more and merges; a merge that did not wait runs them once.
# verify: fix
# mutate: scripts/handover/merge-on-green.sh::|| _turn_take
# not-shown: the time a real merge takes and several live merges side by side; GitHub is a stand-in here (https://cli.github.com/manual/gh_pr_merge)
set -uo pipefail
cd "${EVIDENCE_REPO:-.}" || { echo "EVIDENCE-CLAIM fails: no checkout"; exit 1; }

export MOG_LIB_ONLY=1
# shellcheck source=scripts/handover/test-merge-on-green.sh
. scripts/handover/test-merge-on-green.sh || { echo "EVIDENCE-CLAIM fails: no harness"; exit 1; }
. scripts/lib/flock.sh || { echo "EVIDENCE-CLAIM fails: no lock helper"; exit 1; }
export ARMAUTOMERGE=1
mkdir -p "$HOME/.himmel/state"
lock="$HOME/.himmel/state/merge-on-green.owner-repo.turn.lock"

hold() {
    rm -f "$MOG_SUITE_TMP/ev.held"
    ( exec 4>>"$lock"; himmel_flock -n 4 || exit 1; : > "$MOG_SUITE_TMP/ev.held"; exec sleep "$1" ) &
    holder=$!
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        [ -e "$MOG_SUITE_TMP/ev.held" ] && return 0
        sleep 0.1
    done
    echo "EVIDENCE-CLAIM fails: the stand-in merge did not take the turn"
    exit 1
}
bad=""
saw() {
    local checks calls
    checks=$(cat "$LAST_TMP/scripts/check-ci.count" 2>/dev/null)
    calls=$(grep -c '^pr merge ' "$LAST_GH_LOG")
    echo "$1: check runs ${checks:-0}, merge calls $calls"
    [ "${checks:-0}" = "$2" ] && [ "$calls" = "$3" ] || bad="$bad $4"
}

hold 30
MERGE_TURN_WAIT=1 run_mog 31 "another merge has the turn"
saw "while another merge has the turn" 1 0 held-turn
kill "$holder" 2>/dev/null
wait "$holder" 2>/dev/null

hold 3
run_mog 0 "the turn frees"
saw "after waiting for the turn" 2 1 after-wait

run_mog 0 "a lone merge"
saw "with nothing to wait for" 1 1 lone

[ "$FAIL" -eq 0 ] || bad="$bad exit-code"
[ -z "$bad" ] || { echo "EVIDENCE-CLAIM fails:$bad"; exit 1; }
echo "EVIDENCE-CLAIM holds"
