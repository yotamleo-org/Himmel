#!/usr/bin/env bash
# evidence: Status asks again when remounted with an unfinished answer and retries after two seconds while the read is pending.
# verify: fix
# mutate: scripts/config-ui/public/status-page.js::|| answer.owed?.reading
# tools: bun
# not-shown: the configuration feed and the browser on macOS. The page runs with a simulated clock and responses under Bun (https://bun.sh).
set -u

cd "${EVIDENCE_REPO:-.}" || exit 2
command -v bun >/dev/null || exit 2
name='Status retries after two seconds across a remount'
if result="$(bun test ./scripts/config-ui/tests/status-page.test.ts -t "^$name$" 2>&1)" &&
    grep -Eq '^[[:space:]]*1 pass$' <<<"$result"; then
    echo "EVIDENCE-CLAIM holds: $name"
else
    echo "EVIDENCE-CLAIM fails: $name"
    exit 1
fi
