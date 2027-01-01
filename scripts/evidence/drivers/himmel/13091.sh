#!/usr/bin/env bash
# evidence: Jira filing omits the backlog label and recognizes Backlog without a label and the legacy label only on To Do, excluding started and closed work (https://bun.sh/docs/test/mocks).
# verify: fix
# tools: bun
# mutate: scripts/jira/src/release/filing-rules.ts::if (status.toLowerCase() === 'backlog') return true;
# not-shown: live Jira transitions and migration (https://developer.atlassian.com/cloud/jira/platform/rest/v3/api-group-issues/)
set -uo pipefail
export HIMMEL_SECRETS_KEYRING=off

cd "${EVIDENCE_REPO:-.}" || exit 2
command -v bun >/dev/null || exit 2
NO_COLOR=1 bun --no-install - <<'JS' || { echo 'EVIDENCE-CLAIM fails: backlog classification'; exit 1; }
import * as rules from "./scripts/jira/src/release/filing-rules.ts";
import { mock } from "bun:test";
mock.module("commander", () => ({ InvalidArgumentError: Error, Command: class {} }));
const { placeAtFiling } = await import("./scripts/jira/src/commands/create.ts");
const filed = placeAtFiling({ type: "Task", backlog: true }, ["standalone"], false, false);
console.log("--backlog filing labels", filed.labels);
if (filed.labels.join(",") !== "standalone") process.exit(1);
const cases = [
  ["Backlog", [], true], ["BACKLOG", [], true], ["To Do", [], false],
  ["to do", ["backlog"], true], ["Done", ["backlog"], false],
  ["Closed", ["backlog"], false], ["Won't Do", ["backlog"], false],
  ["In Review", ["backlog"], false], ["IN CI", ["backlog"], false],
];
for (const [status, labels, expected] of cases) {
  const actual = rules.isBacklog(status, labels);
  console.log(status, labels, "backlog =", actual);
  if (actual !== expected) process.exit(1);
}
JS
echo 'EVIDENCE-CLAIM holds'
