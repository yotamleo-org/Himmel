#!/usr/bin/env bash
# evidence: jira create refuses when its duplicate search fails (HTTP 400 or a network error), naming the failure, and still passes a search that succeeds with no match (https://bun.sh/docs/test/mocks).
# verify: fix
# tools: bun
# mutate: scripts/jira/src/commands/create.ts::async function openMatches(jql: string)::+4
# not-shown: a live Jira search and the whole command with its POST (the duplicate gate runs from the ref's source against a stand-in fetch for https://developer.atlassian.com/cloud/jira/platform/), HTTP 500 which the vitest suite covers
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 2
command -v bun >/dev/null || { echo "setup: no bun"; exit 2; }
[ -f scripts/jira/src/commands/create.ts ] || { echo "setup: no create.ts"; exit 2; }

NO_COLOR=1 bun --no-install - <<'JS' || { echo 'EVIDENCE-CLAIM fails: a failed duplicate search did not refuse the create'; exit 1; }
import { mock } from "bun:test";
const host = "127.0.0.1:9";
Object.assign(process.env, { JIRA_BASE_URL: `https://${host}`, JIRA_ALLOW_HOST: host, JIRA_EMAIL: "u", JIRA_API_TOKEN: "t" });
mock.module("commander", () => ({ InvalidArgumentError: Error, Command: class {} }));
const { refuseOpenDuplicate } = await import("./scripts/jira/src/commands/create.ts");

let answer;
globalThis.fetch = async () => answer();
const searches = [
  ["open follow-up search", "short title", { followUpOf: "FIX-1" }],
  ["topic search", "short title", { desc: "placement release manager backlog version ticket operator emergency" }],
];
const failures = [
  ["HTTP 400", () => new Response("bad jql", { status: 400 })],
  ["socket closed", () => { throw new TypeError("socket closed"); }],
];
let ok = true;
for (const [search, title, options] of searches) {
  for (const [name, fail] of failures) {
    answer = fail;
    const got = await refuseOpenDuplicate("FIX", title, options).then(() => "passed: the ticket would be filed", (e) => e.message);
    console.log(`${search}, ${name}: ${got}`);
    ok &&= got.startsWith("jira create refused, nothing was filed: the duplicate search failed (") && got.includes(name);
  }
  answer = () => new Response(JSON.stringify({ issues: [] }), { status: 200, headers: { "content-type": "application/json" } });
  const clean = await refuseOpenDuplicate("FIX", title, options).then(() => "passed", (e) => e.message);
  console.log(`${search}, no match: ${clean}`);
  ok &&= clean === "passed";
}
process.exit(ok ? 0 : 1);
JS
echo 'EVIDENCE-CLAIM holds'
