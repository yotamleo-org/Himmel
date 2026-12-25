// Promise: the subtasks of a ticket are its real pull requests, cut by one rule, and nothing else.
import { test, expect } from "bun:test";
import { connections, subtasks } from "../public/status-ticket.js";
import fixture from "./fixtures/status-model.json";

const model = { ...fixture.model, closed: fixture.closed.tickets };
const ticket = (key: string) => [...fixture.model.tickets, ...fixture.closed.tickets].find((t) => t.key === key)!;
const more = fixture.more as Record<string, { merged: { number: number; day: string; title: string }[] }>;
const cut = (key: string) => subtasks(ticket(key), more[key].merged).map((s) => [s.name, s.step, s.parts.map((p) => p.number)]);

test("merged pull requests are cut into subtasks as in w21", () => {
  expect(cut("PROJ-6")).toEqual([
    ["Remaining work", "todo/part", []],
    ["S2 · Skip events that are already there", "done/merged", [103]],
    ["S1 · Read an event file", "done/merged", [101, 102]],
  ]);
  expect(cut("PROJ-13")).toEqual([
    ["A button back to today", "done/merged", [107]],
    ["Open on today", "done/merged", [105, 106]],
  ]);
});

test("a part named again later starts its own subtask, and a letter after its number stays inside it", () => {
  const merged = [
    { number: 5, day: "2026-01-09", title: "fix(a): [PROJ-6] last touch (S1)" },
    { number: 4, day: "2026-01-08", title: "feat(a): [PROJ-6] second half (Slice R6b part 3) (#4)" },
    { number: 3, day: "2026-01-07", title: "feat(a): [PROJ-6] first half (R6a)" },
    { number: 2, day: "2026-01-06", title: "docs: [PROJ-6] say what it does" },
    { number: 1, day: "2026-01-05", title: "feat(a): [PROJ-6] start (S1)" },
  ];
  expect(subtasks({ ...ticket("PROJ-6"), step: "done/merged" }, merged).map((s) => [s.label, s.parts.map((p) => p.number)])).toEqual([["S1", [5]], ["R6", [3, 4]], ["S1", [1, 2]]]);
});

test("each open pull request is a subtask in progress at its own step", () => {
  expect(cut("PROJ-12")).toEqual([["Pull request #123", "go/green", [123]], ["Pull request #124", "go/queue", [124]]]);
  expect(cut("PROJ-8")).toEqual([["Work in flight, no pull request yet", "agent/building", []]]);
  expect(cut("PROJ-1")).toEqual([]);
});

test("without titles the numbers alone still make the list", () => {
  expect(subtasks(ticket("PROJ-13"), null).map((s) => s.name)).toEqual(["Pull request #107", "Pull request #106", "Pull request #105"]);
});

test("children and waiting tickets of another version are listed apart, each once", () => {
  expect(connections(model, "PROJ-6")).toMatchObject({ waitsOn: [], neededBy: [], children: [], outside: ["PROJ-102"], parent: "PROJ-100" });
  expect(connections(model, "PROJ-8")).toMatchObject({ waitsOn: ["PROJ-12"], neededBy: ["PROJ-9"], outside: ["PROJ-103"] });
  expect(connections(model, "PROJ-100")).toMatchObject({ children: ["PROJ-2", "PROJ-3", "PROJ-6", "PROJ-8", "PROJ-13"], outside: [] });
});
