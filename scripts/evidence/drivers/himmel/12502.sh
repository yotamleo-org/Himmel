#!/usr/bin/env bash
# evidence: the chief's Telegram reply path runs the scope-pushback check, and the CI entry runs the knockout gate, which catches a change no suite notices
# not-shown: a live chief reply over Telegram, a live pull_request run of the Knockout gate workflow, and the four scripts left for the next slice
# tools: bun
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

echo "chief reply path: scope change answered with and without Cost: and Split:"
bun test scripts/telegram/chief-route.test.ts -t 'pushback check' || fail "the reply path does not flag the missing lines"

echo "knockout gate through its CI entry: vacuous change, report mode, workflow call"
out="$(bash scripts/ci/test-knockout-gate.sh)" || fail "the knockout suite is red"
printf '%s\n' "$out" | grep -E '^ok - ci-' || fail "no CI entry rows ran"
echo "EVIDENCE-CLAIM holds"
exit 0
