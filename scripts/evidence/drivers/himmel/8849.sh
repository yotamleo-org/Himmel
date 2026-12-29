#!/usr/bin/env bash
# evidence: the critic-panel suite gives the same result in a worker session as in CI: a station critics.local.json in the inherited cache directory no longer overrides the suite's own overlay row
# verify: fix
# mutate: scripts/cr/test-critic-panel.sh::export HIMMELCTL_CACHE_DIR="$tmp/himmelctl-cache"
# not-shown: a real worker session on the operator's station with its own critics.local.json (https://github.com/yotamleo-org/Himmel); a decoy in a scratch cache directory stands in for the station file
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$(pwd)"
[ -f scripts/cr/test-critic-panel.sh ] || fail "no critic-panel suite at this ref"
w="$(mktemp -d "${TMPDIR:?}/ev-8849.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/station-cache" || fail "fixture folders"
printf '%s' '{"panel":[{"slug":"stationonly","model":"fake/station","provider":"test","tier":"free","effort":"medium"}]}' > "$w/station-cache/critics.local.json" || fail "could not write station overlay"

echo "1. bash scripts/cr/test-critic-panel.sh with the station cache dir and a worker session's variables inherited"
rc=0
out="$(
    export HIMMELCTL_CACHE_DIR="$w/station-cache"
    export WORKER_SESSION_REMOTE_CONTROL="a worker"
    export WORKER_SESSION_REPO="$w/leaked"
    bash "$repo/scripts/cr/test-critic-panel.sh" 2>&1
)" || rc=$?
printf '%s\n' "$out" | grep -E '^(ok - O[0-9]|FAIL)'
echo "   exit $rc"

printf '%s\n' "$out" | grep -q '^FAIL - O1: local overlay used when present:' && fail "the station overlay won over the suite's fixture overlay (row O1)"
printf '%s\n' "$out" | grep -q '^ok - O1: local overlay used when present' || fail "row O1 did not run and pass"
[ "$rc" -eq 0 ] || fail "the suite failed under the inherited station cache directory"
echo "EVIDENCE-CLAIM holds"
