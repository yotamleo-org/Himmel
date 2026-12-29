#!/usr/bin/env bash
# evidence: A red main orders one new worker for the whole episode up to the next green run; a later red goes to that worker, nothing starts while no chief is active, and the episode closes only with a lesson on a green main.
# verify: feature
# mutate: scripts/handover/chief-kit/red-main.sh:: and .state == \"active\"
# not-shown: a real webhook delivery and the dispatcher thread carrying out the orders (https://docs.github.com/webhooks); GitHub and the thread list are stand-ins here
set -uo pipefail

fail(){ echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
command -v jq >/dev/null 2>&1 || fail "no jq"

bash scripts/handover/chief-kit/test-red-main.sh || fail "not as claimed"
echo "EVIDENCE-CLAIM holds"
