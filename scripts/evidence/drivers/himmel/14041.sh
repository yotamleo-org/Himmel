#!/usr/bin/env bash
# verify: feature
# evidence: with made-up rows, every row of the list is on exactly one card of the Waves view, two rows of one ticket share it, what a row waits for is an arrow from a ticket, a pull request or another row, a person, a test run, a judge and a date are words on the card, and a wait on a row that is not on the list is named; run by Bun (https://bun.com/docs/test)
# tools: bun
# mutate: scripts/config-ui/public/status-items.js::const tie = (c, id, key) =>
# not-shown: the live list and database, and the page drawn in a browser (the Playwright suite, https://playwright.dev, drives that with made-up rows)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

command -v bun >/dev/null 2>&1 || { echo "setup: no bun"; exit 2; }
[ -f scripts/config-ui/tests/status-waves.test.ts ] || fail "no test of the Waves view"
grep -q 'export { cardsOf }' scripts/config-ui/public/status-waves.js || fail "the Waves view has no cards for the rows of the list"
(cd scripts/config-ui && bun test tests/status-waves.test.ts tests/status-work.test.ts tests/status-items.test.ts 2>&1) || fail "a test of the Waves view or of the list does not hold"
echo "EVIDENCE-CLAIM holds"
