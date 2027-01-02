// Promise: Now, Live and Breakdown count the dropped work with one function, a piece with a ticket is that ticket, and a let-go piece is closed, not done, without closing its ticket.
import { test, expect } from "bun:test";
import { droppedBlock, droppedCounts, dropsFor } from "../public/status-dropped.js";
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
  piece("PROJ-1"), piece("PROJ-1", {}, "a2"), piece("PROJ-2"), gone("PROJ-2"), piece("PROJ-3"), piece("PROJ-4"), piece("PROJ-6"), gone("PROJ-6"),
  piece("L1", { version: "v0.9.1" }), piece("L2"), piece("L3", { version: "v0.9.2" }), piece("L4", { version: "no such version" }), piece("L5"), gone("L5"),
];
const facts: Facts = {
  jira: { issues: new Map([issue(1), issue(2), issue(3, { fv: ["v0.9.2"] }), issue(4, { sn: "Done", cat: "Done", res: "Done" }), issue(5), issue(6, { sn: "Done", cat: "Done", res: "Done" })]), current: "v0.9.1", versions: [{ n: "v0.9.1", rel: false, date: "" }, { n: "v0.9.2", rel: false, date: "" }] },
  db: { enabled: true, lastIngest: null, tickets: [], prs: [], queue: [], holds: [], openSubtasks: new Map(), partial: new Set(), rows } as DbFacts,
  git: new Map(), t3: [], workers: {}, promises: null, owed: [], github: null, sources: SOURCES, slug: "o/n",
};
const of = (version: string | null = null) => buildStatus(facts, version, Date.parse("2026-01-15T12:00:00Z"));
const ids = (list: { key: string }[]) => list.map((p) => p.key).sort();

const PR = { repo: "o/n", number: 12, ticket: "PROJ-2", branch: "b", author: "a", head: "", draft: false };

test("a let-go piece closes no ticket: an open one stays open and a done one stays done", () => {
  const { model, closed } = of();
  expect(model.tickets.map((t) => [t.key, t.dropped ?? false])).toEqual([["PROJ-1", true], ["PROJ-2", false], ["PROJ-5", false]]);
  expect(closed.tickets.map((t) => [t.key, t.step])).toEqual([["PROJ-4", "done/merged"], ["PROJ-6", "done/merged"]]);
  expect([model.counts.open, model.counts.done, model.counts.total, model.counts.dropped]).toEqual([3, 2, 5, 0]);
  expect(model.versions.find((v) => v.name === "v0.9.1")).toMatchObject({ total: 5, done: 2 });
});

test("an open ticket with a let-go piece and a pull request stays at its pull request", () => {
  const { model } = buildStatus({ ...facts, db: { ...facts.db!, prs: [PR] } }, null, Date.parse("2026-01-15T12:00:00Z"));
  expect(model.tickets.find((t) => t.key === "PROJ-2")!.prs.map((p) => p.number)).toEqual([12]);
});

test("Now, Live and Breakdown count the same rows with one function and agree, a ticket of two audits once", () => {
  const pieces = of().model.work!.audit!.pieces, now = droppedCounts(pieces), here = droppedCounts(pieces, "v0.9.1");
  expect(ids(now.open)).toEqual(["L1", "L2", "L3", "L4", "PROJ-1", "PROJ-3", "PROJ-4"]);
  expect(ids(now.units.filter((p) => p.state === "letgo"))).toEqual(["L5", "PROJ-2", "PROJ-6"]);
  expect(ids(here.here)).toEqual(["L1", "PROJ-1", "PROJ-4"]);
  expect(ids(here.none)).toEqual(["L2", "L4"]);
  expect(ids(here.gone)).toEqual(["L5", "PROJ-2", "PROJ-6"]);
  expect(here.here.length + here.none.length + here.elsewhere).toBe(now.open.length);
});

test("a ticket of another version is not left out of its version", () => {
  const pieces = of("v0.9.2").model.work!.audit!.pieces;
  expect(ids(droppedCounts(pieces, "v0.9.2").here)).toEqual(["L3", "PROJ-3"]);
});

test("without a Jira copy a let-go piece closes no ticket either, and every piece is in view", () => {
  const db = { ...facts.db!, tickets: ["PROJ-1", "PROJ-2"].map((key) => ({ key, state: "live", malformed: false })) };
  const { model, closed } = buildStatus({ ...facts, jira: null, db }, null, Date.parse("2026-01-15T12:00:00Z"));
  expect(model.tickets.map((t) => [t.key, t.dropped ?? false])).toEqual([["PROJ-1", true], ["PROJ-2", false]]);
  expect(closed.tickets).toEqual([]);
  const pieces = model.work!.audit!.pieces, all = droppedCounts(pieces, null);
  expect([all.here.length, all.none.length, all.elsewhere]).toEqual([droppedCounts(pieces).open.length, 0, 0]);
});

const work = (id: string, pieces: string[], body: Record<string, string> = {}): DbRow => ({ id, type: "work", state: body.end ? "done" : "open", owner: null, changed: "", body: { text: id, pieces, ...body } });
const model = (extra: DbRow[]) => buildStatus({ ...facts, db: { ...facts.db!, rows: extra } }, null, Date.parse("2026-01-15T12:00:00Z")).model;

test("a row that names one ticket gives it to its other piece, which is then in that version and shown once", () => {
  const audit = model([piece("PROJ-1"), piece("L6"), work("w", ["a1#PROJ-1", "a1#L6"])]).work!.audit!;
  expect(audit.pieces.map((p) => [p.key, p.ticket, p.version]).sort()).toEqual([["L6", "PROJ-1", "v0.9.1"], ["PROJ-1", "PROJ-1", "v0.9.1"]]);
  const { open, none } = droppedCounts(audit.pieces, "v0.9.1");
  expect([open.length, none.length]).toEqual([1, 0]);
  const let_ = model([piece("PROJ-1"), piece("L6"), work("w", ["a1#PROJ-1", "a1#L6"], { end: "letgo", why: "one copy" })]).work!.audit!;
  expect(droppedCounts(let_.pieces, "v0.9.1").gone.length).toBe(1);
});

test("a ticket with one piece let go and one open is in the filter and under Let go", () => {
  const got = model([piece("PROJ-1"), gone("PROJ-1"), piece("PROJ-1", {}, "a2")]);
  const { open, gone: let_ } = droppedCounts(got.work!.audit!.pieces);
  expect([open.length, let_.length, got.tickets.find((t) => t.key === "PROJ-1")!.dropped]).toEqual([1, 1, true]);
});

test("the filters on Now find the second audit's piece of a ticket", () => {
  const second = piece("PROJ-1", { text: "the other words", worth: "5" }, "a2");
  const shown = model([piece("PROJ-1"), second, work("w", [])]).work;
  const el = () => ({ dataset: {} as Record<string, string>, kids: [] as unknown[], append(...kids: unknown[]) { this.kids.push(...kids); }, setAttribute() {} });
  const before = (globalThis as { document?: unknown }).document;
  (globalThis as { document?: unknown }).document = { createElement: el };
  try {
    for (const ui of [{ da: "a2" }, { da: "a1" }, { dq: "other words" }, { dw: "5" }, { dw: "3" }, {}]) {
      const drawn: string[] = [];
      const walk = (e: any) => { if (e?.dataset?.work) drawn.push(e.dataset.work); e?.kids?.forEach(walk); };
      walk(droppedBlock(shown, { all: "pieces", ...ui }, () => {}, Date.parse("2026-01-15T12:00:00Z")));
      expect([JSON.stringify(ui), drawn.length]).toEqual([JSON.stringify(ui), 1]);
    }
  } finally {
    (globalThis as { document?: unknown }).document = before;
  }
});

test("each row of the order says its own dropped work, and more pieces do not make the page look through the rows more often", () => {
  const ask = (n: number) => {
    let looks = 0;
    const rows = Array.from({ length: 40 }, (_, i) => ({ get keys() { looks++; return [`PROJ-${i}`, "PROJ-shared"]; } }));
    const drops = dropsFor(rows, [{ id: "s", state: "nobody", ticket: "PROJ-shared", version: "v1", text: "Shared" }, ...Array.from({ length: n }, (_, i) => ({ id: `p${i}`, state: "nobody", ticket: `PROJ-${i}`, version: "v1", text: `Piece ${i}` }))], "v1", false);
    return { said: rows.map((r) => drops.under(r)), looks };
  };
  const one = ask(1), many = ask(40);
  expect(many.said[0]).toEqual([expect.stringContaining("Dropped: Shared"), expect.stringContaining("Dropped: Piece 0 ")]);
  expect(many.said.slice(1)).toEqual(Array.from({ length: 39 }, (_, i) => [expect.stringContaining(`Dropped: Piece ${i + 1} `)]));
  expect(many.looks).toBe(one.looks);
});
