#!/usr/bin/env bash
# evidence: core-check still asks for a spec on a core Bug ranked Highest or Blocker, and a red-main label still lifts that ask (https://bun.sh/docs/cli/run)
# verify: feature
# mutate: scripts/jira/src/release/core.ts::return emergencyOf(snap) ?? (snap.type
# tools: bun
# not-shown: the built jira CLI and a real mirror (the ref's core.ts runs from source), the operator waive-spec record (the vitest suite covers it, https://vitest.dev/guide/) and macOS
set -uo pipefail

command -v bun >/dev/null 2>&1 || { echo "setup: no bun"; exit 2; }
[ -f scripts/jira/src/release/core.ts ] || { echo "setup: no core.ts"; exit 2; }

out=$(bun -e '
import { coreMatch } from "./scripts/jira/src/release/core.ts";
const snaps = [["K-1", "Highest", []], ["K-2", "Blocker", []], ["K-3", "Highest", ["red-main"]]]
  .map(([key, priority, labels]) => ({ key, type: "Bug", priority, status: "To Do", labels }));
console.log(coreMatch(["core.sh"], snaps.map((s) => s.key), {
  patterns: ["^core\\.sh$"], issues: new Map(snaps.map((s) => [s.key, s])), records: [],
  signer: { records: [], unreadable: null, issues: null }, specFor: () => ({ missing: "no spec" }),
}).join("\n"));
' 2>&1)
rc=$?
printf '%s\n' "$out"

want='BYPASS-NEEDS-SPEC K-1 bug no spec (bypass: issue type Bug)
BYPASS-NEEDS-SPEC K-2 bug no spec (bypass: issue type Bug)
BYPASS K-3 emergency label red-main'
if [ "$rc" -eq 0 ] && [ "$out" = "$want" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: a priority rank changed what core-check asks for"
exit 1
