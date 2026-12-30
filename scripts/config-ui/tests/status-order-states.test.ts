// Promise: every line of the order of work shows one state and what it waits for, and a ticket has the same state there and among the dropped work.
import { test, expect } from "bun:test";
import type { DbRow } from "../status-db";
import { buildStatus, type Facts, type Issue } from "../status-model";

const NOW = Date.parse("2026-01-15T12:00:00Z");
const issue = (k: number, x: Partial<Issue> = {}): Issue => ({
  k, p: "PROJ", sn: "To Do", cat: "To Do", res: "", fv: [], labels: [], sector: "", upd: "", title: `Ticket ${k}`, blockedBy: [], type: "Task", priority: "", parent: null, created: "", ...x,
});
const DONE = { sn: "Done", cat: "Done", res: "Done" }, WONT = { sn: "Won't Do", cat: "Done", res: "" };
const dbRow = (id: string, type: string, state: string, body: Record<string, unknown>): DbRow => ({ id, type, state, owner: null, changed: new Date(NOW).toISOString(), body });
const work = (id: string, state: string, where: string, body: Record<string, unknown> = {}) => dbRow(id, "work", state, { text: `Row ${id}`, who: "builder-1", waits: "", next: "", where, kind: "work", ...body });
const line = (rank: number, tickets: string) => dbRow(`line${rank}`, "line", "front", { what: `Line ${rank}`, rank, tickets });

function build(lines: string[], o: { issues?: Issue[]; rows?: DbRow[]; merged?: string[]; prs?: string[]; unread?: string[]; slices?: string[]; noJira?: true } = {}) {
  const sources = Object.fromEntries(["jira", "db", "git", "t3", "workers", "promises", "owed", "github"].map((id) => [id, { state: o.unread?.includes(id) ? "error" : "ok", stale: false }]));
  const facts = {
    jira: o.noJira ? null : { issues: new Map((o.issues ?? []).map((i) => [`PROJ-${i.k}`, i])), versions: [], current: null }, git: new Map((o.merged ?? []).map((k) => [k, [{ number: 9 }]])),
    t3: [], workers: null, promises: null, owed: null, github: null, slug: "o/n", sources,
    db: { enabled: true, lastIngest: null, tickets: [], queue: [], holds: [], openSubtasks: new Map((o.slices ?? []).map((k) => [k, 1])), partial: new Set(),
      prs: (o.prs ?? []).map((ticket, n) => ({ repo: "o/n", number: 20 + n, ticket, branch: "x", head: "", draft: false })),
      rows: [...lines.map((keys, n) => line(n + 1, keys)), ...(o.rows ?? [])] },
  } as unknown as Facts;
  return buildStatus(facts, null, NOW).model;
}
const shown = (m: ReturnType<typeof build>) => m.order!.rows.map((r) => [r.state, r.done === undefined ? "" : `${r.done}/${r.of}`, r.why ?? ""]);

test("14220: one state for each line, with the tickets on main and the wait of the open rest", () => {
  const m = build(["PROJ-1", "PROJ-2", "PROJ-3", "PROJ-4", "PROJ-5", "PROJ-1, PROJ-2, PROJ-6", "PROJ-7", "", "PROJ-8"], {
    issues: [issue(1, DONE), issue(2), issue(3), issue(4), issue(5), issue(6), issue(7, WONT), issue(8)],
    merged: ["PROJ-5"], prs: ["PROJ-2"],
    rows: [work("a", "running", "PROJ-3"), work("b", "waiting", "PROJ-4", { waits: "the palette" }), work("c", "waiting", "PROJ-5", { waits: "a phone to test on" }), work("d", "letgo", "PROJ-7", { end: "letgo", why: "the phone does it" })],
  });
  expect(shown(m)).toEqual([
    ["main", "1/1", ""], ["review", "0/1", ""], ["working", "0/1", ""], ["waits", "0/1", "the palette"], ["part", "0/1", "a phone to test on"],
    ["review", "1/3", ""], ["letgo", "0/0", "the phone does it"], ["unknown", "0/0", "the line names no ticket"], ["unknown", "0/1", ""],
  ]);
});

test("14220: a ticket merged and still open in Jira is on main", () => {
  expect(shown(build(["PROJ-1"], { issues: [issue(1, { sn: "In Progress", cat: "In Progress" })], merged: ["PROJ-1"] }))).toEqual([["main", "1/1", ""]]);
});

test("14220: a ticket closed as won't do keeps its line and says so", () => {
  expect(shown(build(["PROJ-1"], { issues: [issue(1, WONT)] }))).toEqual([["letgo", "0/0", "closed in Jira as Won't Do"]]);
});

test("14220: a source that was not read gives not known with its name, and what is known stays", () => {
  expect(shown(build(["PROJ-1", "PROJ-2"], { issues: [issue(1), issue(2, DONE)], unread: ["github"] }))).toEqual([["unknown", "0/1", "GitHub could not be read"], ["main", "1/1", ""]]);
});

test("14220: a work row that only mentions a ticket in its words changes no state", () => {
  const rows = [work("a", "running", "", { text: "Notes about PROJ-1", next: "after PROJ-1", waits: "PROJ-1" })];
  expect(shown(build(["PROJ-1"], { issues: [issue(1)], rows }))).toEqual(shown(build(["PROJ-1"], { issues: [issue(1)] })));
});

test("14220: a ticket has the same state in the order and among the dropped work", () => {
  const piece = (key: string) => dbRow(`p-${key}`, "piece", "open", { audit: "a", key, text: `Piece ${key}` });
  const m = build(["PROJ-1", "PROJ-2", "PROJ-3"], {
    issues: [issue(1), issue(2), issue(3)], prs: ["PROJ-1"], merged: ["PROJ-2"],
    rows: [dbRow("l", "list", "open", { text: "ledger" }), piece("PROJ-1"), piece("PROJ-2"), piece("PROJ-3")],
  });
  const dropped = Object.fromEntries(m.work!.audit!.pieces.map((p) => [p.key, p.state]));
  expect(m.order!.rows.map((r) => r.state)).toEqual(["review", "main", "nobody"]);
  expect(dropped).toEqual({ "PROJ-1": "review", "PROJ-2": "main", "PROJ-3": "nobody" });
});

test("14220: a merged ticket with a slice still open is part on main", () => {
  expect(shown(build(["PROJ-1"], { issues: [issue(1)], merged: ["PROJ-1"], slices: ["PROJ-1"] }))).toEqual([["part", "0/1", ""]]);
});

test("14220: a list of open work that was not read is named", () => {
  const rows = [dbRow("l", "list", "open", { text: "ledger", failed: "2026-01-15T00:00:00Z" })];
  expect(shown(build(["PROJ-1"], { issues: [issue(1)], rows }))).toEqual([["unknown", "0/1", "the list of open work could not be read"]]);
});

test("14220: without a Jira copy a piece and its line still agree", () => {
  const rows = [dbRow("l", "list", "open", { text: "ledger" }), dbRow("p", "piece", "open", { audit: "a", key: "PROJ-1", text: "Piece" })];
  const m = build(["PROJ-1"], { noJira: true, merged: ["PROJ-1"], rows });
  expect([m.order!.rows[0].state, m.work!.audit!.pieces[0].state]).toEqual(["main", "main"]);
});

test("14220: a ticket the Jira copy does not hold has the same state on its line and on its piece", () => {
  const rows = [dbRow("l", "list", "open", { text: "ledger" }), dbRow("p", "piece", "open", { audit: "a", key: "PROJ-1", text: "Piece" })];
  const both = (merged: string[]) => {
    const m = build(["PROJ-1"], { merged, rows });
    return [m.order!.rows[0].state, m.work!.audit!.pieces[0].state];
  };
  expect([both(["PROJ-1"]), both([])]).toEqual([["main", "main"], ["nobody", "nobody"]]);
});

test("14220: a row that is still open names what it waits for, on a part and on nobody", () => {
  const rows = [work("a", "open", "PROJ-1", { main: "part", waits: "a judge" }), work("b", "open", "PROJ-2", { waits: "a change to merge" })];
  expect(shown(build(["PROJ-1", "PROJ-2"], { issues: [issue(1), issue(2)], rows }))).toEqual([["part", "0/1", "a judge"], ["nobody", "0/1", "a change to merge"]]);
});

test("14220: nobody is not said while a source that could show otherwise failed", () => {
  const rows = [work("a", "open", "PROJ-1", { who: "" })];
  expect(shown(build(["PROJ-1"], { issues: [issue(1)], rows, unread: ["t3"] }))).toEqual([["unknown", "0/1", "the live sessions could not be read"]]);
  expect(shown(build(["PROJ-1"], { issues: [issue(1)], rows }))).toEqual([["nobody", "0/1", ""]]);
});
