#!/usr/bin/env bash
# verify: feature
# evidence: on a made-up order of work every line shows one state, the tickets on main and what the open rest waits for, and a ticket has the same state among the dropped work, run by Bun (https://bun.com/docs/runtime) on the model of the Status page
# tools: bun
# mutate: scripts/config-ui/status-model.ts::    const why = open.find((s) => s.why && (s.state === "unknown") === (state === "unknown"))?.why;
# not-shown: the page in a real browser (the Playwright journey of 14220 in scripts/config-ui/tests/e2e/status.e2e.ts, https://playwright.dev) and the live records
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
command -v bun >/dev/null 2>&1 || { echo "setup: no bun"; exit 2; }
cd "${EVIDENCE_REPO:-.}/scripts/config-ui" || exit 2

bun test tests/status-order-states.test.ts || fail "a line of the order has no state or the wrong one"

echo "EVIDENCE-CLAIM holds"
