#!/usr/bin/env bash
# evidence: core-check reads a ticket labelled spec-required as core, even when no changed path is on the core list (https://bun.sh/docs/cli/run)
# verify: feature
# mutate: scripts/jira/src/release/core.ts::return hit === undefined ? `CORE
# tools: bun
# not-shown: the built jira CLI and a real mirror (the ref's core.ts runs from source), the create --size label and MINERVA-SUGGEST line (the vitest suite covers those, https://vitest.dev/guide/) and macOS
set -uo pipefail

command -v bun >/dev/null 2>&1 || { echo "setup: no bun"; exit 2; }
[ -f scripts/jira/src/release/core.ts ] || { echo "setup: no core.ts"; exit 2; }

key=K-1
out=$(bun -e '
import { coreMatch } from "./scripts/jira/src/release/core.ts";
const snap = { key: process.argv[1], type: "Task", priority: "Medium", status: "To Do", labels: ["spec-required"] };
console.log(coreMatch([], [snap.key], { patterns: [], issues: new Map([[snap.key, snap]]) }).join("\n"));
' "$key" 2>&1)
rc=$?
printf '%s\n' "$out"

if [ "$rc" -eq 0 ] && [ "$out" = "CORE $key label spec-required" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: core-check did not read the spec-required label as core"
exit 1
