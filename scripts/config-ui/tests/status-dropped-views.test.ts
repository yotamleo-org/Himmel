// Promise: Now, Live and Breakdown count the dropped work with one function, a piece with a ticket is that ticket, and let go is closed, not done.
import { test, expect } from "bun:test";
import { droppedCounts } from "../public/status-dropped.js";
import type { DbFacts, DbRow } from "../status-db";
import { buildStatus, type Facts, type Issue } from "../status-model";
import type { Src, SrcId } from "../status-types";

const issue = (k: number, x: Partial<Issue> = {}): [string, Issue] => [`PROJ-${k}`, {
  k, p: "PROJ", sn: "To Do", cat: "To Do", res: "", fv: ["v0.9.1"], labels: [], sector: "", upd: "", title: `Ticket ${k}`, blockedBy: [], type: "Task", priority: "", parent: null, created: "", ...x,
}];
const piece = (key: string, x: Record<string, string> = {}, audit = "a1"): DbRow => ({ id: `p-${audit}-${key}`, type: "piece", state: "open", owner: null, changed: "", body: { audit, key, text: `Piece ${key}`, worth: "3", ...x } });
const gone = (key: string): DbRow => ({ id: `w-${key}`, type: "work", state: "done", owner: null, changed: "", body: { text: "Row", end: "letgo", why: "the phone does it", pieces: [`a1#${key}`] } });
const SOURCES = Object.fromEntries((["jira", "db", "git", "t3", "workers", "promises", "owed", "github"] as SrcId[]).map((id) => [id, { state: "ok", stale: false }])) as Record<SrcId, Src>;
const rows = [
  piece("PROJ-1"), piece("PROJ-1", {}, "a2"), piece("PROJ-2"), gone("PROJ-2"), piece("PROJ-3"), piece("PROJ-4"),
  piece("L1", { version: "v0.9.1" }), piece("L2"), piece("L3", { version: "v0.9.2" }), piece("L4", { version: "no such version" }), piece("L5"), gone("L5"),
];
const facts: Facts = {
  jira: { issues: new Map([issue(1), issue(2), issue(3, { fv: ["v0.9.2"] }), issue(4, { sn: "Done", cat: "Done", res: "Done" }), issue(5)]), current: "v0.9.1", versions: [{ n: "v0.9.1", rel: false, date: "" }, { n: "v0.9.2", rel: false, date: "" }] },
  db: { enabled: true, lastIngest: null, tickets: [], prs: [], queue: [], holds: [], openSubtasks: new Map(), partial: new Set(), rows } as DbFacts,
  git: new Map(), t3: [], workers: {}, promises: null, owed: [], github: null, sources: SOURCES, slug: "o/n",
};
const of = (version: string | null = null) => buildStatus(facts, version, Date.parse("2026-01-15T12:00:00Z"));
const ids = (list: { key: string }[]) => list.map((p) => p.key).sort();

test("a ticket with a piece carries the mark, and one whose pieces were let go is closed, not done", () => {
  const { model, closed } = of();
  expect(model.tickets.map((t) => [t.key, t.dropped ?? false])).toEqual([["PROJ-1", true], ["PROJ-5", false]]);
  const two = closed.tickets.find((t) => t.key === "PROJ-2")!;
  expect([two.step, two.letGo, two.dropped]).toEqual(["done/dropped", "the phone does it", true]);
  expect([model.counts.open, model.counts.done, model.counts.total, model.counts.dropped]).toEqual([2, 1, 3, 1]);
  expect(model.versions.find((v) => v.name === "v0.9.1")).toMatchObject({ total: 3, done: 1 });
});

test("Now, Live and Breakdown count the same rows with one function and agree, a ticket of two audits once", () => {
  const pieces = of().model.work!.audit!.pieces, now = droppedCounts(pieces), here = droppedCounts(pieces, "v0.9.1");
  expect(ids(now.open)).toEqual(["L1", "L2", "L3", "L4", "PROJ-1", "PROJ-3", "PROJ-4"]);
  expect(ids(now.units.filter((p) => p.state === "letgo"))).toEqual(["L5", "PROJ-2"]);
  expect(ids(here.here)).toEqual(["L1", "PROJ-1", "PROJ-4"]);
  expect(ids(here.none)).toEqual(["L2", "L4"]);
  expect(ids(here.gone)).toEqual(["L5", "PROJ-2"]);
  expect(here.here.length + here.none.length + here.elsewhere).toBe(now.open.length);
});

test("a ticket of another version is not left out of its version", () => {
  const pieces = of("v0.9.2").model.work!.audit!.pieces;
  expect(ids(droppedCounts(pieces, "v0.9.2").here)).toEqual(["L3", "PROJ-3"]);
});

test("without a Jira copy a let-go ticket is closed too, and every piece is in view", () => {
  const db = { ...facts.db!, tickets: ["PROJ-1", "PROJ-2"].map((key) => ({ key, state: "live", malformed: false })) };
  const { model, closed } = buildStatus({ ...facts, jira: null, db }, null, Date.parse("2026-01-15T12:00:00Z"));
  expect(model.tickets.map((t) => [t.key, t.dropped ?? false])).toEqual([["PROJ-1", true]]);
  expect(closed.tickets.map((t) => [t.key, t.step, t.letGo])).toEqual([["PROJ-2", "done/dropped", "the phone does it"]]);
  const pieces = model.work!.audit!.pieces, all = droppedCounts(pieces, null);
  expect([all.here.length, all.none.length, all.elsewhere]).toEqual([droppedCounts(pieces).open.length, 0, 0]);
});
