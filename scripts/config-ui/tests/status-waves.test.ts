// Promise: a ticket's wave is how many open blockers stand in a row before it, and a loop cannot hang the page.
import { test, expect } from "bun:test";
import { cardsOf, layers } from "../public/status-waves.js";
import { workOf } from "../status-work";
import fixture from "./fixtures/status-model.json";

const { tickets, outside } = fixture.model as any;
const chain = (links: Record<string, string[]>) => Object.entries(links).map(([key, blockedBy]) => ({ key, blockedBy, step: "todo/waits" }));

test("depth follows the blockers, from wave 0", () => {
  const { layer, loose } = layers(tickets, outside);
  expect(["PROJ-12", "PROJ-8", "PROJ-9", "PROJ-5"].map((k) => layer.get(k))).toEqual([0, 1, 2, 3]);
  expect(layer.get("PROJ-101")).toBe(0);
  for (const t of tickets) expect(layer.has(t.key), t.key).toBe(true);
  expect(loose).toBe(6);
});

test("the longest row of blockers counts, not the first one read", () => {
  const { layer } = layers(chain({ A: ["C", "D"], C: [], D: ["E"], E: [] }), {});
  expect(layer.get("A")).toBe(2);
});

test("a closed blocker and one that does not exist hold nothing", () => {
  const { layer } = layers(tickets, { ...outside, "PROJ-101": { ...outside["PROJ-101"], done: true } });
  expect(layer.get("PROJ-3")).toBe(0);
  expect(layer.get("PROJ-4")).toBe(0);
  expect(layer.has("PROJ-999")).toBe(false);
  expect(layer.has("PROJ-101")).toBe(false);
});

test("a loop is marked and the layout ends", () => {
  const { layer, loops } = layers(tickets, outside);
  expect(loops).toHaveLength(1);
  expect(["PROJ-10>PROJ-11", "PROJ-11>PROJ-10"]).toContain(loops[0]);
  expect([layer.get("PROJ-10"), layer.get("PROJ-11")].sort()).toEqual([0, 1]);
  expect(layers(chain({ A: ["A"] }), {}).loops).toEqual(["A>A"]);
});

test("a row of 20,000 blockers is laid out", () => {
  const long = Object.fromEntries(Array.from({ length: 20_000 }, (_, i) => [`K${i}`, i ? [`K${i - 1}`] : []]));
  expect(layers(chain(long).reverse(), {}).layer.get("K19999")).toBe(19_999);
});

const piece = (ref: string, x: Record<string, unknown> = {}) => ({ id: `id-${ref}`, type: "work", state: "waiting", owner: null, changed: "", body: { src: `ledger:${ref}`, text: ref, who: "builder-1", ...x } });
const listOf = (rows: unknown[], prs: { number: number; ticket: string | null; state?: string }[] | null = null) =>
  workOf(rows as any, [], (s) => s, Date.now(), { busy: new Set<string>(), prs })!;
const arrows = (cards: Map<string, any>) => Object.fromEntries([...cards.values()].filter((c) => c.after.size).map((c) => [c.id, [...c.after].sort()]));

test("every row of the list is on one card, and two rows of one ticket share it", () => {
  const work = listOf([piece("L1", { where: "PROJ-1" }), piece("L2", { where: "PROJ-1" }), piece("L3"), piece("L4", { who: "", where: "PROJ-99" })]);
  const { cards } = cardsOf(work, [], {});
  expect([...cards.keys()].sort()).toEqual(["L3", "PROJ-1", "PROJ-99"]);
  expect([...cards.values()].reduce((n, c) => n + c.rows.length, 0)).toBe(work.total);
});

test("a ticket of the version and its row are one card", () => {
  const { cards } = cardsOf(listOf([piece("L1", { where: "PROJ-1" })]), [{ key: "PROJ-1", step: "todo/waits", blockedBy: [], prs: [] }], {});
  expect(cards.size).toBe(1);
  expect(cards.get("PROJ-1")!.ticket).toBeTruthy();
});

test("what a row waits for is an arrow from a ticket, a pull request or a row, and both when two stand there", () => {
  const work = listOf([piece("L1", { wakes: "main:PROJ-9 + row:L2" }), piece("L2", { where: "PR 41" }), piece("L3", { wakes: "main:#41" }), piece("L4", { wakes: "main:#50" })]);
  const { cards, missing } = cardsOf(work, [], {});
  expect(arrows(cards)).toEqual({ L1: ["L2", "PROJ-9"], L3: ["L2"], L4: ["#50"] });
  expect(missing).toEqual([]);
});

test("a person, a test run, a judge and a date are words on the card and no arrow", () => {
  const work = listOf([piece("L1", { wakes: "person:Ann + run:nightly + judge + date:1 May" })]);
  expect(work.waiting[0].tags).toEqual(["waits for a person: Ann", "waits for a test run", "waits for a judge", "waits until 1 May"]);
  expect(arrows(cardsOf(work, [], {}).cards)).toEqual({});
});

test("a merged change, a finished ticket and the row's own pull request hold nothing", () => {
  const work = listOf([piece("L1", { wakes: "main:#40 + main:PROJ-5" }), piece("L2", { where: "PR 41", wakes: "main:#41" })], [{ number: 41, ticket: null }]);
  const { cards } = cardsOf(work, [{ key: "PROJ-5", step: "done/merged", blockedBy: [], prs: [] }], {});
  expect(arrows(cards)).toEqual({});
});

test("a row that waits for a row which is not on the list is named", () => {
  expect(cardsOf(listOf([piece("L1", { wakes: "row:L77" })]), [], {}).missing).toEqual([["L1", "L77"]]);
});

test("the state of each open pull request comes with the list", () => {
  expect(listOf([piece("L1")], [{ number: 41, ticket: null, state: "draft" }]).prState).toEqual({ 41: "draft" });
});

test("a row that waits for nothing says nothing, and a merge after a time is still an arrow", () => {
  const work = listOf([piece("L1", { wakes: "now" }), piece("L2", { wakes: "main:PROJ-9 after 2026-01-02 10:00" }), piece("L3", { wakes: "thread:abc" })]);
  const tags = Object.fromEntries(work.waiting.map((r) => [r.ref, r.tags]));
  expect(tags).toEqual({ L1: [], L2: [], L3: ["waits for a thread"] });
  expect(arrows(cardsOf(work, [], {}).cards)).toEqual({ L2: ["PROJ-9"] });
});
