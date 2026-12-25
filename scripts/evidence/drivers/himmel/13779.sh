#!/usr/bin/env bash
# evidence: one command closes and reopens an open pull request for a run on today's main, never leaves it closed without saying so, and refuses without touching a pull request that cannot take a run
# verify: feature
# mutate: scripts/handover/chief-kit/fresh-ci.sh::gh pr close "$pr" >/dev/null || rc=1
# not-shown: a close and reopen on a real pull request, https://docs.github.com/en/actions/reference/workflows-and-actions/events-that-trigger-workflows#pull_request
set -u

fail() { echo "EVIDENCE-CLAIM fails: $(printf '%s' "$1" | tr '\n' ' ')"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE

[ -f scripts/handover/chief-kit/fresh-ci.sh ] || fail "fresh-ci.sh missing from the checkout"
command -v jq >/dev/null || fail "no jq"

echo "the command against a stubbed forge"
out="$(bash scripts/handover/chief-kit/test-fresh-ci.sh 2>&1)" || fail "$(printf '%s\n' "$out" | grep 'FAIL' | head -3)"
printf '%s\n' "$out"

echo "EVIDENCE-CLAIM holds"
