// Promise: every piece of an audit has exactly one state from the rows that name it, and leaves the open part only as on main or let go with a reason.
import { test, expect } from "bun:test";
import type { DbRow } from "../status-db";
import { workOf } from "../status-work";

const NOW = Date.parse("2030-01-15T12:00:00Z");
const asIs = (s: string) => s;
const AUDIT = "2030-01-01-made-up";
const piece = (key: string, worth = "3", audit = AUDIT, text = `Piece ${key}`): DbRow => ({ id: `p-${audit}-${key}`, type: "piece", state: "open", owner: null, changed: "", body: { audit, key, text, worth } });
const row = (id: string, state: string, pieces: string[], body: Record<string, unknown> = {}, owner: string | null = null): DbRow => ({ id, type: "work", state, owner, changed: "2030-01-15T11:00:00Z", body: { text: `Row ${id}`, who: "builder-1", waits: "", next: "", where: "", kind: "work", pieces: pieces.map((k) => `${AUDIT}#${k}`), ...body } });
const count = (audit: string, n: number): DbRow => ({ id: `l-${audit}`, type: "list", state: "open", owner: null, changed: "", body: { text: `audit:${audit}`, written: "2030-01-01T00:00:00Z", count: String(n) } });
const of = (rows: DbRow[]) => workOf(rows, [], asIs, NOW)!.audit!;
const states = (rows: DbRow[]) => Object.fromEntries(of(rows).pieces.map((p) => [p.key, p.state]));

test("without an audit there is no section", () => {
  expect(workOf([row("a", "running", ["K1"])], [], asIs, NOW)!.audit).toBeUndefined();
});

test("each piece has one state from its row, and a piece without a row has nobody on it", () => {
  expect(states([
    ...["K1", "K2", "K3", "K4", "K5", "K6", "K7"].map((k) => piece(k)),
    row("2", "running", ["K2"]), row("3", "waiting", ["K3"], { waits: "the palette" }), row("4", "running", ["K4"], { main: "part" }),
    row("5", "done", ["K5"], { end: "done", proof: "PR #12" }), row("6", "done", ["K6"], { end: "letgo", why: "the phone does it" }), row("7", "open", ["K7"]),
  ])).toEqual({ K1: "nobody", K2: "working", K3: "waits", K4: "part", K5: "main", K6: "letgo", K7: "nobody" });
});

test("a name beside a piece takes it out of nothing", () => {
  expect(states([piece("K1"), piece("K2"), piece("K3"), row("1", "open", ["K1"], {}, "thread-9"), row("2", "waiting", ["K2"], { who: "" }), row("3", "claimed", ["K3"], {}, "thread-9")])).toEqual({ K1: "nobody", K2: "nobody", K3: "working" });
});

test("a done row that names no change and a let go row without a reason leave the piece open, and say so", () => {
  const got = of([piece("K1"), piece("K2"), row("1", "done", ["K1"], { end: "done", proof: "" }), row("2", "done", ["K2"], { end: "letgo", why: "" })]).pieces;
  expect(got.map((p) => [p.key, p.state, p.note])).toEqual([["K1", "nobody", "Its row says done and names no commit or merged change."], ["K2", "nobody", "Its row says let go and gives no reason."]]);
});

test("a piece named by several rows counts once, an open row wins over a closed one, and one row can name several pieces", () => {
  const got = of([
    piece("K1"), piece("K2"), piece("K3"),
    row("1", "done", ["K1"], { end: "done", proof: "PR #1" }), row("2", "running", ["K1", "K2"]), row("3", "waiting", ["K2"], { waits: "a turn" }),
    row("4", "done", ["K3"], { end: "done", proof: "PR #3", main: "part" }),
  ]).pieces;
  expect(got.map((p) => [p.key, p.state]).sort()).toEqual([["K1", "working"], ["K2", "working"], ["K3", "part"]]);
});

test("a row that only mentions a piece is not taken for its row", () => {
  expect(states([piece("PROJ-7"), { ...row("1", "running", [], { text: "Finish PROJ-7", where: "PROJ-7", next: `see ${AUDIT}#PROJ-7` }) }])).toEqual({ "PROJ-7": "nobody" });
});

test("the reason, the change and what a piece waits for come with it, and the worth orders the pieces of one state", () => {
  const got = of([
    piece("K1", "2"), piece("K2", "5"), piece("K3", "4"), piece("K4", "1"),
    row("3", "waiting", ["K3"], { waits: "the palette", next: "pick one" }), row("4", "done", ["K4"], { end: "done", proof: "commit 1a2b3c4" }),
  ]).pieces;
  expect(got.map((p) => [p.key, p.worth, p.state, p.who, p.waits, p.next, p.note])).toEqual([
    ["K2", 5, "nobody", "", "", "", ""], ["K1", 2, "nobody", "", "", "", ""], ["K3", 4, "waits", "builder-1", "the palette", "pick one", ""], ["K4", 1, "main", "builder-1", "", "", "commit 1a2b3c4"],
  ]);
});

test("later audits are shown beside the first, and a piece that did not arrive is counted as missing", () => {
  const got = of([piece("K1"), piece("K1", "3", "2030-02-01-later"), count(AUDIT, 3), count("2030-02-01-later", 1), row("1", "running", ["K1"])]);
  expect(got.pieces.map((p) => [p.audit, p.state])).toEqual([["2030-02-01-later", "nobody"], [AUDIT, "working"]]);
  expect(got.missing).toBe(2);
});

test("a closed row that says part does not beat an open row that does not", () => {
  expect(states([
    piece("K1"), piece("K2"), piece("K3"),
    row("1", "done", ["K1", "K2", "K3"], { end: "done", proof: "PR #3", main: "part" }),
    row("2", "running", ["K1"]), row("3", "open", ["K2"]), row("4", "waiting", ["K3"], { waits: "a turn" }),
  ])).toEqual({ K1: "working", K2: "nobody", K3: "waits" });
});

test("a piece takes the ticket of a row that names exactly one ticket, and of no row that names several", () => {
  const got = of([piece("PROJ-8"), piece("PROJ-9"), piece("L1"), piece("L2"), piece("L3"), row("1", "open", ["PROJ-9", "L1"]), row("2", "open", ["PROJ-8", "PROJ-9", "L2"])]).pieces;
  expect(Object.fromEntries(got.map((p) => [p.key, p.ticket]))).toEqual({ "PROJ-8": "PROJ-8", "PROJ-9": "PROJ-9", L1: "PROJ-9", L2: null, L3: null });
});

test("live-linked audit pieces carry their work row id while closed or unlinked pieces omit it", () => {
  const got = of([
    piece("K1"), piece("K2"), piece("K3"), piece("K4"),
    row("live-row", "running", ["K1"]),
    row("done-row", "done", ["K2"], { end: "done", proof: "PR #12" }),
    row("letgo-row", "done", ["K3"], { end: "letgo", why: "replaced" }),
  ]).pieces;
  expect(Object.fromEntries(got.map((p) => [p.key, p.rowId ?? null]))).toEqual({ K1: "live-row", K2: null, K3: null, K4: null });
});
