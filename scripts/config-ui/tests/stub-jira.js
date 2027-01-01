// A stand-in for the Jira CLI: it records each call in $STUB_JIRA_LOG and answers `history` with $STUB_JIRA_RAW, else with two stage moves and one other change.
const { appendFileSync } = require("node:fs");
const { STUB_JIRA_LOG, STUB_JIRA_RAW, STUB_JIRA_FAIL, JIRA_PROJECT_KEY } = process.env;
appendFileSync(STUB_JIRA_LOG, JSON.stringify({ argv: process.argv.slice(2), project: JIRA_PROJECT_KEY ?? null }) + "\n");
if (STUB_JIRA_FAIL) process.exit(1);
const change = (created, field, fromString, toString) => ({ created, author: { displayName: "Bot" }, items: [{ field, fromString, toString }] });
console.log(STUB_JIRA_RAW ?? JSON.stringify([
  change("2026-10-27T09:00:00.000+0000", "status", "To Do", "In Progress"),
  change("2026-10-27T12:00:00.000+0000", "Fix Version", null, "v1"),
  change("2026-10-28T08:00:00.000+0000", "status", "In Progress", "In Review"),
]));
