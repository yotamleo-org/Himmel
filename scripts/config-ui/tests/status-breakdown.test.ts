// Promise: a number in Breakdown is the length of the list that opens behind it, whatever the filters say.
import { test, expect } from "bun:test";
import { match, rowsOf, unfinishedCount } from "../public/status-breakdown.js";
import { indexOf } from "../public/status.js";
import fixture from "./fixtures/status-model.json";

const model = { ...fixture.model, closed: fixture.closed.tickets };
const all = [...fixture.model.tickets, ...fixture.closed.tickets];
const { epics } = indexOf(model);
const kept = (ui: Record<string, unknown>) => all.filter((t) => match(t, { epics, ...ui })).map((t) => t.key.replace("PROJ-", "")).join(" ");
const rows = (ui: Record<string, unknown>) => rowsOf(model, { epics, ...ui }).map((r) => [r.name, r.tickets.length]);

test("eight filters combine", () => {
  expect(kept({ promise: "2" })).toBe("4 5 7 9");
  expect(kept({ group: "PROJ-100" })).toBe("2 3 6 8 13");
  expect(kept({ group: "area:Reports" })).toBe("1 4 5 7 9");
  expect(kept({ type: "Bug" })).toBe("4 11");
  expect(kept({ prio: "Highest" })).toBe("3 8 12");
  expect(kept({ jira: "To Do" })).toBe("2 3 4 5 6 7");
  expect(kept({ label: "docs" })).toBe("4 11");
  expect(kept({ area: "Platform" })).toBe("10 11 12");
  expect(kept({ blocked: "1" })).toBe("5 11");
  expect(kept({ owed: "1" })).toBe("7");
  expect(kept({ promise: "2", group: "area:Reports", type: "Task", prio: "Medium", jira: "To Do", area: "Reports", owed: "1" })).toBe("7");
  expect(kept({ promise: "2", group: "area:Reports", type: "Bug", prio: "High", jira: "To Do", label: "docs", area: "Reports", blocked: "1" })).toBe("");
});

test("unfinished work is the open tickets labelled as the rest of an earlier ask", () => {
  const label = (t) => (/-(2|4|13)$/.test(t.key) ? "remainder" : /-5$/.test(t.key) ? "residual" : "");
  const marked = all.map((t) => ({ ...t, labels: [...t.labels, label(t)] }));
  expect(marked.filter((t) => match(t, { epics, unfinished: "1" })).map((t) => t.key)).toEqual(["PROJ-2", "PROJ-4"]);
  expect(unfinishedCount(marked, { epics })).toBe(2);
  expect(unfinishedCount(marked, { epics, type: "Bug" })).toBe(1);
});

test("search takes a name or a number, and combines with a step and a hidden column", () => {
  expect(kept({ q: "CALENDAR" })).toBe("1 10 13");
  expect(kept({ q: "proj-12" })).toBe("12");
  expect(kept({ q: "calendar", step: "todo/backlog,done/merged" })).toBe("1 13");
  expect(kept({ q: "calendar", hide: "todo,checks" })).toBe("13");
});

test("a ticket closed without being built is listed only when its own step is asked for", () => {
  expect(kept({})).not.toContain("14");
  expect(kept({ step: "done/dropped" })).toBe("14");
});

test("a promise opens its epics and areas, by title", () => {
  expect(rows({})).toEqual([["Calendar", 6], ["Reports", 4], ["Outside the promises", 3]]);
  expect(rows({ promise: "1" })).toEqual([["Calendar that people use every day", 5], ["Platform", 1]]);
  expect(rows({ promise: "2" })).toEqual([["Reports", 4]]);
  expect(rowsOf(model, { epics, promise: "1" }).map((r) => r.kind)).toEqual(["epic", "area"]);
});

test("promises that share a heading are told apart by number and sentence", () => {
  const promises = model.promises.map((p) => ({ ...p, part: "Also in this version" }));
  const names = rowsOf({ ...model, promises }, { epics }).map((r) => r.name);
  expect(names).toEqual([...model.promises.map((p) => `${p.n}. ${p.text}`), "Outside the promises"]);
});

test("a priority opens its promises, and the last level has no rows", () => {
  expect(rows({ by: "prio" })).toEqual([["Highest", 3], ["High", 6], ["Medium", 3], ["Low", 1]]);
  expect(rows({ by: "prio", prio: "High" })).toEqual([["Calendar", 3], ["Reports", 2], ["Outside the promises", 1]]);
  expect(rows({ by: "prio", prio: "High", promise: "1" })).toEqual([]);
  expect(rows({ promise: "1", group: "PROJ-100" })).toEqual([]);
});

test("an epic says how many of its children sit in another version", () => {
  const outside = { ...model.outside, "PROJ-105": { title: "Share a calendar", type: "Story", version: "v0.9.2", jira: "To Do", done: false, parent: "PROJ-100" } };
  const [epic] = rowsOf({ ...model, outside }, { epics, promise: "1" });
  expect(epic.elsewhere).toBe(1);
});
