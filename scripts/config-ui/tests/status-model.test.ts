// Promise: every number of the Status page follows one rule per fact, with Jira first.
import { test, expect } from "bun:test";
import { stepOf, type Issue, type StepFacts } from "../status-model";

const issue = (x: Partial<Issue> = {}): Issue => ({
  k: 13, p: "PROJ", sn: "To Do", cat: "To Do", res: "", fv: ["v0.9.1"], labels: [], sector: "Calendar", upd: "2026-01-12T09:00:00.000Z",
  title: "Open the calendar on today", blockedBy: [], type: "Story", priority: "High", parent: null, created: "2026-01-05T09:00:00.000Z", ...x,
});
const facts = (x: Partial<StepFacts> = {}): StepFacts => ({ prs: [], sessions: [], openBlockers: [], held: false, ...x });

test("Jira decides Done", () => {
  const done = issue({ sn: "Done", cat: "Done", res: "Done" });
  expect(stepOf(done, facts())).toBe("done/merged");
  expect(stepOf(done, facts({
    prs: [{ repo: "example/repo", number: 120, draft: false, step: "review/open", ci: "unknown", ticket: "PROJ-13" }],
    sessions: [{ threadId: "thread-1", title: "PROJ-13 Build", kind: "build", role: "worker", model: null, since: null }],
    openBlockers: ["PROJ-12"], held: true,
  }))).toBe("done/merged");
});
