#!/usr/bin/env bash
# verify: feature
# evidence: on made-up projects, the Board's Project filter is a project name that holds across its tabs, the sync and librarian lists follow it and say when a filter left nothing, a stale Sector index no longer hides the cards, a card offers the Sectors of every ticket of its project, and himmelctl ui passes --project on to the server, run by Bun (https://bun.sh/docs/cli/test)
# tools: bun
# mutate: scripts/himmelctl/bin.js::args.project = [...(args.project || []), key];
# not-shown: the Board drawn in a browser (the Playwright suite, https://playwright.dev, drives that), the tile with several open tickets at 390 px, and the Jira sync plan, which the server does not send today
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

command -v node >/dev/null 2>&1 || { echo "setup: no node"; exit 2; }
command -v bun >/dev/null 2>&1 || { echo "setup: no bun"; exit 2; }
cd "${EVIDENCE_REPO:-.}/scripts/config-ui" || exit 2

bun test tests/roadmap.test.ts -t '8964|8986|8850|8954|8955' || fail "a Board filter, list or launcher row is red"

echo "EVIDENCE-CLAIM holds"
