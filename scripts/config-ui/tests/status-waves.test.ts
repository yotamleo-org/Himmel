// Promise: a ticket's wave is how many open blockers stand in a row before it, and a loop cannot hang the page.
import { test, expect } from "bun:test";
import { layers } from "../public/status-waves.js";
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
