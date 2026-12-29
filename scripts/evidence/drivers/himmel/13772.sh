#!/usr/bin/env bash
# evidence: A red run of main orders one new worker per failing suite or job, at most three at once; a repeated red goes to the worker who has it, and nothing starts while no chief is active.
# verify: feature
# mutate: scripts/handover/chief-kit/red-main.sh:: and .state == \"active\"
# not-shown: a real webhook delivery and the dispatcher thread carrying out the orders (https://docs.github.com/webhooks); GitHub and the thread list are stand-ins here
set -uo pipefail

fail(){ echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
command -v jq >/dev/null 2>&1 || fail "no jq"

bash scripts/handover/chief-kit/test-red-main.sh || fail "not as claimed"
echo "EVIDENCE-CLAIM holds"
