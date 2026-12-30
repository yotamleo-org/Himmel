#!/usr/bin/env bash
# evidence: When HEAD moves under scripts/config-ui past what the UI bundle was built from, the Config UI page offers a rebuild, and it offers none while they match.
# not-shown: a click in a browser, the real rebuild and service restart behind the button, the automatic update setting and the pull of new commits
# mutate: scripts/config-ui/freshness.ts::if (cui !== null && existsSync(join(web, "dist"))
# verify: feature
# tools: bun
set -uo pipefail

[ -f scripts/config-ui/freshness.ts ] || { echo "EVIDENCE-CLAIM fails: the page has no freshness reading"; exit 1; }
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="/dev/null"

if bun test ./scripts/config-ui/tests/freshness.test.ts -t "HEAD moves under scripts/config-ui|shows the update banner|/api/health serves freshness"; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: the page did not follow what the bundle was built from"
exit 1
