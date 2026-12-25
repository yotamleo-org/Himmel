// Promise: Live shows who works on what, and never mistakes "cannot be read" for "nobody".
import { test, expect } from "bun:test";
import { bands, nowLine } from "../public/status-live.js";
import fixture from "./fixtures/status-model.json";

const model = structuredClone(fixture.model) as any;
const keys = (list: { key: string }[]) => list.map((t) => t.key);

test("a ticket is in one band at most, and the rest is counted", () => {
  const b = bands(model);
  expect(keys(b.now).sort()).toEqual(["PROJ-2", "PROJ-8", "PROJ-9"]);
  expect(keys(b.queue).sort()).toEqual(["PROJ-10", "PROJ-11", "PROJ-12"]);
  expect(keys(b.next)).toEqual(["PROJ-3", "PROJ-4", "PROJ-6", "PROJ-7"]);
  expect(keys(b.rest).sort()).toEqual(["PROJ-1", "PROJ-5"]);
  const all = [...b.now, ...b.queue, ...b.next, ...b.rest];
  expect(new Set(all).size).toBe(all.length);
  expect(all.length).toBe(model.counts.open);
});

test("Next in line goes by Jira priority, then the oldest ticket", () => {
  const t = (key: string, priority: string, created: string) => ({ ...model.tickets[3], key, priority, created, sessions: [] });
  const tickets = [t("PROJ-21", "Low", "2026-01-01"), t("PROJ-22", "High", "2026-01-03"), t("PROJ-23", "High", "2026-01-02"), t("PROJ-24", "", "2025-01-01")];
  expect(keys(bands({ ...model, tickets }).next)).toEqual(["PROJ-23", "PROJ-22", "PROJ-21", "PROJ-24"]);
});

test("a chief's session does not make a ticket worked on, and a closed ticket is in no band", () => {
  const closed = { ...fixture.closed.tickets[0], sessions: [{ kind: "build" }] };
  const b = bands({ ...model, tickets: [...model.tickets, closed] });
  expect(keys(b.now)).not.toContain("PROJ-4");
  expect(keys([...b.now, ...b.queue, ...b.next, ...b.rest])).not.toContain("PROJ-13");
});

test("an unreadable session store is not nobody", () => {
  expect(nowLine(model, 0)).toEqual(["0", "Nobody is working on these tickets."]);
  for (const state of ["error", "absent", "disabled"]) {
    const [n, text] = nowLine({ ...model, sources: { ...model.sources, t3: { state, stale: false } } }, 0);
    expect(n).toBe("–");
    expect(text).toContain("Live sessions cannot be read");
    expect(text).not.toContain("Nobody");
  }
});
