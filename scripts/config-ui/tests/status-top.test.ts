// Tests: scripts/config-ui/status-top.ts
// Promise: the top of the first view says the goal, what is in front, what was in front in the last two days, what is parked, and when a line last moved.
import { test, expect } from "bun:test";
import type { DbRow, OrderWrite } from "../status-db";
import { topOf } from "../status-top";

const NOW = Date.parse("2026-01-15T12:00:00Z"), ago = (h: number) => new Date(NOW - h * 3_600_000).toISOString();
const line = (id: string, state: string, rank: number, body: Record<string, unknown> = {}): DbRow => ({ id, type: "line", state, owner: "lead-7", changed: ago(1), body: { what: `Line ${id}`, rank, ...body } });
const heading = (text: string): DbRow => ({ id: "heading", type: "heading", state: "open", owner: null, changed: ago(1), body: { text } });
type Spot = [place: string, rank: number];
const moved = (hours: number, id: string, before: Spot | null, after: Spot, why = "asked"): OrderWrite => ({ ts: ago(hours), why, changes: [{ id, before: before && { place: before[0], rank: before[1] }, after: { place: after[0], rank: after[1] } }] });
const top = (rows: DbRow[], log: OrderWrite[] = [], plain = (s: string) => s) => topOf(rows, log, plain, NOW)!;

test("without a line there is no top, also when a heading is written or every line was dropped", () => {
  expect(topOf([heading("A goal")], [], (s) => s, NOW)).toBeNull();
  expect(topOf([line("a", "dropped", 1)], [], (s) => s, NOW)).toBeNull();
});

test("the lines come by place and rank, with their sentence, and without tickets or an owner", () => {
  const t = top([line("b", "front", 2), line("p", "parked", 1), line("a", "front", 1, { sentence: "Half done.", tickets: "PROJ-1" }), line("z", "behind", 1), heading("Phones for everybody")]);
  expect(t).toStrictEqual({ heading: "Phones for everybody", front: [{ title: "Line a", note: "Half done." }, { title: "Line b" }], moved: [], parked: ["Line p"], changed: null });
  expect(JSON.stringify(t)).not.toMatch(/PROJ-1|lead-7/);
});

test("front lines are active when runs starts with the whole word now in any case", () => {
  const rows = ["now", "Now", "Now, building", "NOW working", "nowhere", "not now"].map((runs, i) => line(runs, "front", i + 1, { runs }));
  expect(top(rows).front.filter((r) => r.now).map((r) => r.title)).toEqual(["Line now", "Line Now", "Line Now, building", "Line NOW working"]);
});

test("a line is named as moved back for two days after it was in front, and only while it is behind", () => {
  const log = [moved(49, "old", ["front", 1], ["behind", 1]), moved(47, "new", ["front", 1], ["behind", 1]), moved(5, "again", ["front", 2], ["behind", 2]), moved(4, "again", ["behind", 2], ["front", 1]),
    moved(3, "detour", ["front", 2], ["parked", 1]), moved(2, "detour", ["parked", 1], ["behind", 3]), moved(1, "low", ["behind", 1], ["behind", 4])];
  const rows = [line("again", "front", 1), line("new", "behind", 1), line("old", "behind", 2), line("detour", "behind", 3), line("low", "behind", 4)];
  expect(top(rows, log).moved).toEqual(["Line new", "Line detour"]);
});

test("the last change is the last write that moved a line, not a new sentence", () => {
  const log = [moved(9, "a", null, ["front", 1], "first order"), moved(6, "a", ["front", 1], ["front", 2], "phones first"), moved(1, "a", ["front", 2], ["front", 2], "state update")];
  expect(top([line("a", "front", 2)], log).changed).toEqual({ at: ago(6), why: "phones first" });
  expect(top([line("a", "front", 1)], log.slice(0, 1)).changed).toEqual({ at: ago(9), why: "first order" });
});

test("without the history of the order, what moved back is not known", () => {
  expect(topOf([line("a", "behind", 1)], null, (s) => s, NOW)!.moved).toBeNull();
});

test("every text of the top goes through the page's filter for paths and secrets", () => {
  const rows = [heading("raw goal"), line("a", "front", 1, { what: "raw name", sentence: "raw state" }), line("b", "behind", 1, { what: "raw back" }), line("c", "parked", 1, { what: "raw parked" })];
  const t = top(rows, [moved(1, "b", ["front", 1], ["behind", 1], "raw reason")], (s) => s.replace("raw", "clean"));
  expect(JSON.stringify(t)).not.toContain("raw");
  expect([t.heading, t.front[0].note, t.moved, t.parked, t.changed!.why]).toEqual(["clean goal", "clean state", ["clean back"], ["clean parked"], "clean reason"]);
});
