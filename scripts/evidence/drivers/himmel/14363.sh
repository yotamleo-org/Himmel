#!/usr/bin/env bash
# evidence: The opt-in code graph accepts T3 thread IDs and keeps completed chunks. Failed chunks stay unstamped without falling back to direct Claude.
# verify: feature
# mutate: scripts/graphify/semantic-update.sh::ln -s "$HERE/semantic-t3-shim.mjs" "$WORK/bin/claude"
# not-shown: A live provider or the T3 user interface. The command records its arguments and returns a fixture (https://github.com/pingdotgg/t3code).
set -uo pipefail
cd "${EVIDENCE_REPO:-.}" || exit 2
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
grep -q '^test_t3_transport()' scripts/graphify/test-semantic-update.sh || fail "no T3 extraction case"
out="$(bash scripts/graphify/test-semantic-update.sh --t3 2>&1)" || { echo "$out"; fail "the T3 extraction case failed"; }
echo "$out"
grep -q 'ok: T3 thread returned one structured graph' <<< "$out" || fail "no graph from T3"
echo "EVIDENCE-CLAIM holds"
