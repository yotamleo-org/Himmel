// shift.ts — the shift helper: the cut rule, shifts.jsonl under one writer, the span-and-attribution function.
import { test, expect, afterEach, setSystemTime } from "bun:test";
import { Database } from "bun:sqlite";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import * as shiftMod from "../shift";
import { DEFAULTS, appendShift, attribute, chiefSpans, chiefsOf, iso, liveBoards, liveChiefs, mergedIn, nameOf, readLocks, readMerged, readShifts, redactShift, rowsOf, step, tick, viewOf, type Lock, type Row, type Span, type State, type View } from "../shift";
import { redactDeep } from "../../himmelctl/lib/redact.js";
import { applySection } from "../../handover/chief-kit/board-section.mjs";
import { renderShift } from "../public/shift.js";
import { startServer } from "../server";
import { renderBoard } from "../public/roadmap.js";
import { readRoadmap } from "../roadmap";
const KP = "HIMMEL";
const PFX_H = "HIMMEL";

const OFF = 60;
const T = (s: string) => Date.parse(s);
const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });
const tmp = () => { const d = mkdtempSync(join(tmpdir(), "shift-")); cleanups.push(() => rmSync(d, { recursive: true, force: true })); return d; };
const row = (id: string, extra: Partial<Row> = {}): Row => ({ id, name: "day", opened: id, closed: "2026-10-27T20:00+01:00", why: "cut", zone: "+01:00", chiefs: [], buckets: ["himmel"], gap: [], ...extra });

test("a fleet idle for 60 minutes closes the shift at the last lock release, not 60 minutes later", () => {
  let st: State = { open: { opened: T("2026-10-27T08:00+01:00"), lastHeld: T("2026-10-27T14:00+01:00"), buckets: ["himmel"], offsetMin: OFF }, closedAt: null };
  let r = step(st, { now: T("2026-10-27T14:10+01:00"), locks: [{ bucket: "himmel", role: "worker", at: T("2026-10-27T14:10+01:00") }], lastEnd: null, chiefLiveAt: null }, DEFAULTS, OFF);
  expect(r.closed).toBeUndefined();
  st = r.state;
  r = step(st, { now: T("2026-10-27T15:10+01:00"), locks: [], lastEnd: null, chiefLiveAt: null }, DEFAULTS, OFF);
  expect(r.closed?.closed).toBe("2026-10-27T14:10+01:00");
  expect(r.closed?.why).toBe("idle");
  expect(r.state.open).toBeNull();
});

test("a shift is not closed before the 60 minutes have passed", () => {
  const st: State = { open: { opened: T("2026-10-27T08:00+01:00"), lastHeld: T("2026-10-27T14:10+01:00"), buckets: ["himmel"], offsetMin: OFF }, closedAt: null };
  const r = step(st, { now: T("2026-10-27T15:09+01:00"), locks: [], lastEnd: null, chiefLiveAt: null }, DEFAULTS, OFF);
  expect(r.closed).toBeUndefined();
});

test("a WRAPPED stamp newer than the last seen lock is the last release", () => {
  const st: State = { open: { opened: T("2026-10-27T08:00+01:00"), lastHeld: T("2026-10-27T13:00+01:00"), buckets: ["himmel"], offsetMin: OFF }, closedAt: null };
  const r = step(st, { now: T("2026-10-27T15:00+01:00"), locks: [], lastEnd: T("2026-10-27T13:40+01:00"), chiefLiveAt: null }, DEFAULTS, OFF);
  expect(r.closed?.closed).toBe("2026-10-27T13:40+01:00");
});

test("a voice-bucket chief opens a shift and holds off the idle close", () => {
  const dir = tmp();
  const lock = join(dir, ".locks", "queue", "yotamleo__himmel-voice__HIMMEL-nextleg-2026-10-27A-voice-chief.lock");
  mkdirSync(lock, { recursive: true });
  writeFileSync(join(lock, "owner.json"), JSON.stringify({ session: "s", handover: join(dir, "yotamleo", "himmel-voice", "HIMMEL-nextleg-2026-10-27A-voice-chief.md"), heartbeat: "2026-10-27T10:00:00Z" }));
  const locks = readLocks(dir);
  expect(locks).toEqual([{ bucket: "himmel-voice", role: "chief", doc: "HIMMEL-nextleg-2026-10-27A-voice-chief", at: T("2026-10-27T10:00:00Z") }]);
  let r = step({ open: null, closedAt: null }, { now: T("2026-10-27T10:05:00Z"), locks, lastEnd: null, chiefLiveAt: T("2026-10-27T10:00:00Z") }, DEFAULTS, OFF);
  expect(r.state.open?.buckets).toEqual(["himmel-voice"]);
  expect(r.state.open?.opened).toBe(T("2026-10-27T10:00:00Z"));
  r = step(r.state, { now: T("2026-10-27T13:00:00Z"), locks, lastEnd: null, chiefLiveAt: null }, DEFAULTS, OFF);
  expect(r.closed).toBeUndefined();
});

test("the same shift id appended twice leaves one row", async () => {
  const f = join(tmp(), "shifts.jsonl");
  expect(await appendShift(f, row("2026-10-27T08:00+01:00"))).toBe("added");
  expect(await appendShift(f, row("2026-10-27T08:00+01:00"))).toBe("exists");
  expect(readFileSync(f, "utf8").trim().split("\n")).toHaveLength(1);
});

test("two concurrent writers leave one row per id", async () => {
  const f = join(tmp(), "shifts.jsonl");
  const code = `import { appendShift } from ${JSON.stringify(join(import.meta.dir, "../shift"))};
for (const id of ["a", "b", "c", "d"]) await appendShift(${JSON.stringify(f)}, { id, name: "day", opened: id, closed: id, why: "idle", zone: "+01:00", chiefs: [], buckets: [], gap: [] });`;
  const run = () => Bun.spawn(["bun", "-e", code], { stdout: "pipe", stderr: "pipe" });
  const procs = [run(), run(), run()];
  for (const p of procs) expect(await p.exited).toBe(0);
  const ids = readFileSync(f, "utf8").trim().split("\n").map((l) => JSON.parse(l).id).sort();
  expect(ids).toEqual(["a", "b", "c", "d"]);
});

test("tick with readOnly returns the recorded state and writes no state file or shift row; without it the same poll writes the state file", async () => {
  const d = tmp(), f = join(d, "shifts.jsonl"), now = T("2026-10-27T12:00+01:00");
  const snap = await tick({ root: d, file: f, now, readOnly: true, merged: async () => { throw new Error("a read-only poll reads no PR list"); } });
  expect(snap.state).toEqual({ open: null, closedAt: null });
  expect(snap.closed).toEqual([]);
  expect(readdirSync(d)).toEqual([]);
  await tick({ root: d, file: f, now, merged: async () => [] });
  expect(existsSync(`${f}.state.json`)).toBe(true);
});

test("a shift that closes after midnight is returned once, with ISO times that carry an offset", async () => {
  const f = join(tmp(), "shifts.jsonl");
  const r = row("2026-10-27T23:00+01:00", { name: "night", closed: "2026-10-28T01:30+01:00", why: "idle" });
  await appendShift(f, r); await appendShift(f, r);
  const rows = readShifts(f);
  expect(rows).toHaveLength(1);
  expect(rows[0].opened).toMatch(/T\d\d:\d\d[+-]\d\d:\d\d$/);
  expect(rows[0].closed).toMatch(/T\d\d:\d\d[+-]\d\d:\d\d$/);
  expect(T(rows[0].closed)).toBeGreaterThan(T(rows[0].opened));
});

test("iso writes the offset and names the shift by when it opened", () => {
  expect(iso(T("2026-10-27T20:00+01:00"), 60)).toBe("2026-10-27T20:00+01:00");
  expect(iso(T("2026-10-27T20:00+01:00"), -330)).toBe("2026-10-27T13:30-05:30");
  expect(nameOf(T("2026-10-27T19:30+01:00"), 60, DEFAULTS)).toBe("day");
  expect(nameOf(T("2026-10-27T20:00+01:00"), 60, DEFAULTS)).toBe("night");
  expect(nameOf(T("2026-10-28T07:59+01:00"), 60, DEFAULTS)).toBe("night");
  expect(nameOf(T("2026-10-28T08:00+01:00"), 60, DEFAULTS)).toBe("day");
});

test("a PR merged exactly at the close time is in the next shift, not this one", () => {
  const prs = [{ number: 1, mergedAt: "2026-10-27T19:59:59Z" }, { number: 2, mergedAt: "2026-10-27T20:00:00Z" }, { number: 3, mergedAt: "2026-10-27T08:00:00Z" }];
  const open = T("2026-10-27T08:00:00Z"), cut = T("2026-10-27T20:00:00Z");
  expect(mergedIn(prs, open, cut, cut + 1).map((p) => p.number)).toEqual([1, 3]);
  expect(mergedIn(prs, cut, null, cut + 1000).map((p) => p.number)).toEqual([2]);
});

test("a clock cut closes a shift once it has run 4 hours, and the next one opens at that minute", () => {
  const st: State = { open: { opened: T("2026-10-27T10:00+01:00"), lastHeld: T("2026-10-27T20:00+01:00"), buckets: ["himmel"], offsetMin: OFF }, closedAt: null };
  const lock = [{ bucket: "himmel", role: "worker" as const, at: T("2026-10-27T20:05+01:00") }];
  const r = step(st, { now: T("2026-10-27T20:05+01:00"), locks: lock, lastEnd: null, chiefLiveAt: null }, DEFAULTS, OFF);
  expect(r.closed?.closed).toBe("2026-10-27T20:00+01:00");
  expect(r.closed?.why).toBe("cut");
  expect(r.state.open?.opened).toBe(T("2026-10-27T20:00+01:00"));
});

test("a shift younger than 4 hours at a cut time runs on to the next cut", () => {
  const st: State = { open: { opened: T("2026-10-27T19:30+01:00"), lastHeld: T("2026-10-27T20:05+01:00"), buckets: ["himmel"], offsetMin: OFF }, closedAt: null };
  const lock = [{ bucket: "himmel", role: "worker" as const, at: T("2026-10-27T20:05+01:00") }];
  expect(step(st, { now: T("2026-10-27T20:05+01:00"), locks: lock, lastEnd: null, chiefLiveAt: null }, DEFAULTS, OFF).closed).toBeUndefined();
  const r = step(st, { now: T("2026-10-28T08:05+01:00"), locks: lock, lastEnd: null, chiefLiveAt: null }, DEFAULTS, OFF);
  expect(r.closed?.closed).toBe("2026-10-28T08:00+01:00");
});

const doc = (date: string, bullets: string[], pred?: string) => `# X — CHIEF${pred ? ` — successor to ${pred}.md` : ""} (${date})\n\n## Results\n${bullets.join("\n")}\n`;

test("a chief's span runs from its first LIVE to its last WRAPPED, a doc with no LIVE bullet starts at its predecessor's WRAPPED (approx)", () => {
  const spans = chiefSpans([
    { name: "A-chief", bucket: "himmel", text: doc("x", ["- 08:00 LIVE — a", "- 08:50 WRAPPED — done"]) },
    { name: "B-chief", bucket: "himmel", text: doc("x", ["- 09:30 WRAPPED — done"], "A-chief-2026-10-27") },
  ].map((d) => ({ ...d, name: `${d.name}-2026-10-27` })), OFF);
  const a = spans.find((s) => s.name === "A-chief-2026-10-27")!;
  const b = spans.find((s) => s.name === "B-chief-2026-10-27")!;
  expect(iso(a.start, OFF)).toBe("2026-10-27T08:00+01:00");
  expect(iso(a.end!, OFF)).toBe("2026-10-27T08:50+01:00");
  expect(a.approx).toBe(false);
  expect(iso(b.start, OFF)).toBe("2026-10-27T08:50+01:00");
  expect(b.approx).toBe(true);
});

test("stamps roll over at midnight", () => {
  const [s] = chiefSpans([{ name: "C-chief-2026-10-27", bucket: "himmel", text: doc("x", ["- 23:30 LIVE — a", "- 00:20 WRAPPED — done"]) }], OFF);
  expect(iso(s.end!, OFF)).toBe("2026-10-28T00:20+01:00");
});

test("a PR counts under the chief whose span holds its merge, a merge in a hand-over gap is named for both and counted once", () => {
  const spans = [
    { name: "A", bucket: "himmel", start: T("2026-10-27T08:00Z"), end: T("2026-10-27T09:00Z"), approx: false },
    { name: "B", bucket: "himmel", start: T("2026-10-27T09:20Z"), end: T("2026-10-27T10:00Z"), approx: false },
  ];
  const prs = [{ number: 1, mergedAt: "2026-10-27T08:30:00Z" }, { number: 2, mergedAt: "2026-10-27T09:10:00Z" }, { number: 3, mergedAt: "2026-10-27T09:30:00Z" }];
  const a = attribute(spans, prs, T("2026-10-27T11:00Z"));
  expect(a.perChief).toEqual({ A: [1, 2], B: [2, 3] });
  expect(a.gap).toEqual([{ pr: 2, chiefs: ["A", "B"] }]);
  expect(a.total).toBe(3);
});

const board = {
  console: { name: "chief-A" },
  needs_you: [{ worker: "L1", verb: "go", action: "GO #12", detail: "", since: "2026-10-27T10:00:00Z" }, { worker: "L2", verb: "unblock", action: "answer the finding", since: "2026-10-27T09:00:00Z" }],
  workers: [
    { worker: "L1", ticket: `${PFX_H}-1`, goal: "one", state: "ready-for-go", stage: "go", pr: { number: 12 } },
    { worker: "L2", ticket: `${PFX_H}-2`, goal: "two", state: "blocked", stage: "live" },
    { worker: "L3", ticket: `${PFX_H}-3`, goal: "three", state: "working", stage: "live", stages: { live: "2026-10-27T08:30:00Z" } },
    { worker: "L4", ticket: `${PFX_H}-4`, goal: "four", state: "working", stage: "pr", stages: { live: "2026-10-27T08:00:00Z" }, pr: { number: 14 } },
    { worker: "L5", ticket: `${PFX_H}-5`, goal: "five", state: "working", stage: "merged" },
  ],
};
const open = { opened: T("2026-10-27T08:00+01:00"), lastHeld: T("2026-10-27T12:00+01:00"), buckets: ["himmel"], offsetMin: OFF };
const snap = (o: typeof open | null) => ({ state: { open: o, closedAt: null } as State, spans: [{ name: "chief-A", bucket: "himmel", start: T("2026-10-27T08:05+01:00"), end: null, approx: false }], locks: [], offsetMin: OFF });
const NOW = T("2026-10-27T12:00+01:00");

test("rowsOf: Waiting is only what the data marks as the operator's, Running is live and PR-open work that is not waiting, oldest first", () => {
  const r = rowsOf([board]);
  expect(r.waiting).toEqual([]);
  expect(r.running.map((x) => [x.ticket, x.stage])).toEqual([[`${KP}-4`, "in review"], [`${KP}-3`, "building"]]);
});

test("rowsOf: a go, decide, unblock or act row addressed to the chief never lands in Waiting on you", () => {
  const workers = [1, 2, 3, 4].map((n) => ({ worker: `L${n}`, ticket: `HIMMEL-${n}`, goal: "g", state: "working", stage: "live" }));
  const needs_you = [{ worker: "L1", verb: "go", action: "judge and GO PR #12" }, { worker: "L2", verb: "decide", action: "rule on the FINDING" }, { worker: "L3", verb: "unblock", action: "clear the BLOCKED worker" }, { worker: "L4", verb: "act", action: "close the worker window" }];
  const r = rowsOf([{ console: { name: "chief-A" }, workers, needs_you }]);
  expect(r.waiting).toEqual([]);
  expect(r.running).toEqual([]);
});

test("viewOf: an open shift lists chiefs, Waiting, Running and the PRs merged inside it, named for the chief whose span holds the merge", () => {
  const merged = [{ number: 20, title: "feat: a", mergedAt: "2026-10-27T09:00:00Z" }, { number: 21, title: "fix: b", mergedAt: "2026-10-27T06:00:00Z" }];
  const v = viewOf({ now: NOW, rows: [], snap: snap(open), id: null, merged, boards: [board] });
  expect(v.state).toBe("open");
  expect(v.shift?.name).toBe("day");
  expect(v.shift?.id).toBe("2026-10-27T08:00+01:00");
  expect(v.waiting.length).toBe(0);
  expect(v.shipped.map((s) => s.number)).toEqual([20]);
  expect(v.shipped[0].chief).toBe("chief-A");
});

test("viewOf: no open shift is the empty state with a last-shift line", () => {
  const rows = [row("2026-10-27T08:00+01:00", { chiefs: [{ name: "A", bucket: "himmel", span: { start: "x", end: null, approx: false }, prs: [1, 2] }] })];
  const v = viewOf({ now: T("2026-10-27T22:00+01:00"), rows, snap: snap(null), id: null, merged: [], boards: [] });
  expect(v.state).toBe("idle");
  expect(v.last).toMatchObject({ id: "2026-10-27T08:00+01:00", chiefs: 1, shipped: 2 });
  expect(v.waiting).toEqual([]);
});

test("viewOf: a closed shift by id carries its record, its merges are half-open at the close and its pager links the neighbours", () => {
  const rows = [row("2026-10-26T20:00+01:00", { name: "night", closed: "2026-10-27T08:00+01:00" }), row("2026-10-27T08:00+01:00"), row("2026-10-27T20:00+01:00", { name: "night", closed: "2026-10-28T08:00+01:00" })];
  const merged = [{ number: 1, title: "t", mergedAt: "2026-10-27T19:00:00Z" }, { number: 2, title: "t", mergedAt: "2026-10-27T07:00:00Z" }];
  const v = viewOf({ now: T("2026-10-29T00:00+01:00"), rows, snap: snap(null), id: "2026-10-27T08:00+01:00", merged, boards: [] });
  expect(v.shift?.closed).toBe("2026-10-27T20:00+01:00");
  expect(v.shipped.map((s) => s.number)).toEqual([2]);
  expect(v.pager).toEqual({ prev: "2026-10-26T20:00+01:00", next: "2026-10-27T20:00+01:00" });
});

const pageView = (over: Partial<View> = {}): View => ({ ...viewOf({ now: NOW, rows: [], snap: snap(open), id: null, merged: [{ number: 20, title: "feat: a", mergedAt: "2026-10-27T09:00:00Z" }], boards: [board], owed: { state: "ok", unread: [], items: [{ actor: "operator", source: "owed ledger", key: null, title: "pick the v1.1.3 cut?", ctx: "o1 (ask) in owed.jsonl", act: "do what the row names" }] } }), ...over });

test("the Shift page draws Waiting, Running and Shipped over a mid-shift fixture, Waiting rows only link out", () => {
  const html = renderShift(pageView(), {});
  for (const id of ["sh-waiting", "sh-running", "sh-shipped"]) expect(html).toContain(`id="${id}"`);
  expect(html).toContain("pick the v1.1.3 cut?");
  expect(html).toContain('<h2 id="h-sh-waiting">Waiting on you <b>1</b></h2>');
  expect(html).not.toContain("judge and GO");
  expect(html).toContain("#20");
  expect(html).not.toContain("<button");
  expect(html).not.toContain("No shift is open");
});

test("10764: an open signature and an owed proof the operator owes are numbered Needs you items, and the empty state is not printed", () => {
  const owed = { state: "ok" as const, unread: [], items: [
    { actor: "operator" as const, source: "unsigned spec" as const, key: `${KP}-9`, title: "sign the v1.1.3 spec", ctx: "SPEC CLEAN", act: "sign the spec" },
    { actor: "operator" as const, source: "owed ledger" as const, key: null, title: "run the VM upgrade proof", ctx: "o2 (proof) in owed.jsonl", act: "run the proof" },
    { actor: "chief" as const, source: "owed ledger" as const, key: null, title: "chief validates a proof", ctx: "o3 (proof)", act: "x" },
  ] };
  const v = viewOf({ now: NOW, rows: [], snap: snap(open), id: null, merged: [], boards: [board], owed });
  expect(v.waiting.map((w) => w.title)).toEqual(["sign the v1.1.3 spec", "run the VM upgrade proof"]);
  const html = renderShift(v, {});
  expect(html).toContain('<ol class="sh-list needs-you"><li><b>Needs you:</b>');
  expect(html).toContain("run the VM upgrade proof");
  expect(html).not.toContain("Nothing is waiting on you.");
  const unread = renderShift(viewOf({ now: NOW, rows: [], snap: snap(open), id: null, merged: [], boards: [board], owed: { state: "absent", reason: "no bucket" } }), {});
  expect(unread).not.toContain("Nothing is waiting on you.");
  expect(unread).toContain("could not be read");
  const partial = renderShift(viewOf({ now: NOW, rows: [], snap: snap(open), id: null, merged: [], boards: [board], owed: { ...owed, unread: ["owed ledger"] } }), {});
  expect(partial).toContain("What you owe could not be read (owed ledger)");
  expect(partial).toContain("run the VM upgrade proof");
});

test("the Shift page with no open shift says so and names the last shift", () => {
  const rows = [row("2026-10-27T08:00+01:00")];
  const html = renderShift(viewOf({ now: T("2026-10-27T22:00+01:00"), rows, snap: snap(null), id: null, merged: [], boards: [] }), {});
  expect(html).toContain("No shift is open");
  expect(html).toContain("2026-10-27");
  expect(html).toContain("A shift opens when a chief goes live.");
  expect(html).not.toContain("takes a queue lock");
  expect(html).not.toContain('id="sh-waiting"');
});

test("the Shift page escapes what boards and PR titles carry", () => {
  const html = renderShift(pageView({ shipped: [{ number: 9, title: "<img src=x onerror=1>", mergedAt: "2026-10-27T09:00:00Z", chief: null }] }), {});
  expect(html).not.toContain("<img src=x");
  expect(html).toContain("&lt;img");
});

test("the Shift page escapes a persisted stamp and shipped count that carry markup", () => {
  const bad = "<img src=x onerror=1>";
  const rows = [row("2026-10-27T08:00+01:00", { closed: bad })];
  const closedHtml = renderShift(viewOf({ now: T("2026-10-29T00:00+01:00"), rows: [{ ...rows[0], opened: bad, closed: bad }], snap: snap(null), id: bad, merged: [], boards: [] }), {});
  const idle = viewOf({ now: T("2026-10-27T22:00+01:00"), rows: [row("2026-10-27T08:00+01:00")], snap: snap(null), id: null, merged: [], boards: [] });
  const idleHtml = renderShift({ ...idle, last: { ...idle.last!, shipped: bad as unknown as number } }, {});
  for (const html of [closedHtml, idleHtml]) expect(html).not.toContain("<img src=x");
  expect(idleHtml).toContain("&lt;img");
});

test("Shift dates its update from the running agents' rows when they are older than the tick", () => {
  expect(renderShift(pageView(), {})).toContain("updated 12:00");
  expect(renderShift(pageView({ t3At: T("2026-10-27T11:58+01:00") }), {})).toContain("updated 11:58");
  expect(renderShift(pageView({ t3At: T("2026-10-27T12:01+01:00") }), {})).toContain("updated 12:00");
});

test("the Shift page links nowhere that does not exist yet", () => {
  expect(renderShift(pageView(), {})).not.toContain("morning-report");
});

test("a closed shift draws the pager and Carried to the next shift", () => {
  const v = viewOf({ now: T("2026-10-29T00:00+01:00"), rows: [row("2026-10-26T20:00+01:00"), row("2026-10-27T08:00+01:00", { carried: [{ ticket: `${KP}-7`, title: "left over", stage: "in review", pr: 30 }] })], snap: snap(null), id: "2026-10-27T08:00+01:00", merged: [], boards: [] });
  const html = renderShift(v, {});
  expect(html).toContain('href="#/shift/2026-10-26T20%3A00%2B01%3A00"');
  expect(html).toContain('id="sh-carried"');
  expect(html).toContain(`${KP}-7`);
});

const TOKEN = "t".repeat(64);
const MIN_MS = 60_000;
const STUB = join(import.meta.dir, "stub-himmelctl.js");
function boot(opts: { rows?: Row[]; chief?: boolean; prs?: unknown[]; ghFails?: boolean; board?: unknown; boardScript?: string; cp?: string }) {
  const dir = tmp();
  let name = "";
  const root = join(dir, "root"), home = join(dir, "home");
  mkdirSync(home); mkdirSync(root);
  const file = join(dir, "shifts.jsonl");
  if (opts.rows) writeFileSync(file, opts.rows.map((r) => JSON.stringify(r)).join("\n") + "\n");
  if (opts.chief) {
    const at = new Date(Date.now() - 2 * MIN_MS), p2 = (n: number) => String(n).padStart(2, "0");
    name = `HIMMEL-nextleg-${at.getFullYear()}-${p2(at.getMonth() + 1)}-${p2(at.getDate())}A-roadmap-chief`;
    mkdirSync(join(root, "yotamleo", "himmel"), { recursive: true });
    writeFileSync(join(root, "yotamleo", "himmel", `${name}.md`), doc("x", [`- ${p2(at.getHours())}:${p2(at.getMinutes())} LIVE — up`]));
    if (opts.board !== undefined) writeFileSync(join(root, "yotamleo", "himmel", `${name}.board.json`), JSON.stringify(opts.board));
    const lock = join(root, ".locks", "queue", `yotamleo__himmel__${name}.lock`);
    mkdirSync(lock, { recursive: true });
    writeFileSync(join(lock, "owner.json"), JSON.stringify({ session: "s", handover: join(root, "yotamleo", "himmel", `${name}.md`), heartbeat: new Date().toISOString() }));
  }
  writeFileSync(join(dir, "prs.json"), JSON.stringify(opts.prs ?? []));
  const gh = join(dir, "gh.sh");
  writeFileSync(gh, opts.ghFails ? "#!/bin/sh\nexit 1\n" : "#!/bin/sh\necho \"$1 $2 $3 $4\" >> " + join(dir, "gh-calls") + "\ncat " + join(dir, "prs.json") + "\n", { mode: 0o755 });
  const serverOpts = { onIdle: () => {}, port: 0, token: TOKEN, boardScript: opts.boardScript, env: { PATH: process.env.PATH, CONFIG_UI_HIMMELCTL: STUB, CONFIG_UI_IDLE_MS: "60000", HOME: home, HANDOVER_DIR: root, SHIFTS_FILE: file, GH_CMD: gh, ...(opts.cp ? { CP_STATE_DIR: opts.cp } : {}) } };
  const s = startServer(serverOpts);
  cleanups.push(() => s.stop());
  return { s, file, dir, root, name };
}
const getShift = (port: number, q = "", init: RequestInit = { headers: { "X-Himmel-Token": TOKEN } }) => fetch("http://127.0.0.1:" + port + "/api/shift" + q, init);

test("GET /api/shift: no token is 401, a POST is 405, a malformed id is 400", async () => {
  const { s } = boot({});
  expect((await getShift(s.port, "", {})).status).toBe(401);
  expect((await getShift(s.port, "", { method: "POST", headers: { "X-Himmel-Token": TOKEN } })).status).toBe(405);
  expect((await getShift(s.port, "?id=../../etc")).status).toBe(400);
});

test("GET /api/shift: a chief holding a lock opens a shift and the PRs gh lists land in Shipped", async () => {
  const merged = new Date().toISOString();
  const { s, file } = boot({ chief: true, prs: [{ number: 77, title: "feat: x", mergedAt: merged, headRefName: "b" }] });
  const v = await (await getShift(s.port)).json();
  expect(v.state).toBe("open");
  expect(v.shipped.map((p: { number: number }) => p.number)).toEqual([77]);
  expect(v.buckets).toEqual(["himmel"]);
  expect(readShifts(file)).toEqual([]);
});

test("GET /api/shift reads an already open shift's merged PRs once per request", async () => {
  const { s, dir } = boot({ chief: true, prs: [] });
  const calls = () => readFileSync(join(dir, "gh-calls"), "utf8").split("\n").filter((l) => l === "pr list --state merged").length;
  await (await getShift(s.port)).json();
  const before = calls();
  await (await getShift(s.port)).json();
  expect(calls() - before).toBe(1);
});

test("GET /api/shift?id=: a closed shift comes back with its record and the merges inside its window only", async () => {
  const r = row("2026-10-27T08:00+01:00", { closed: "2026-10-27T20:00+01:00" });
  const prs = [{ number: 1, title: "in", mergedAt: "2026-10-27T10:00:00Z" }, { number: 2, title: "at the close", mergedAt: "2026-10-27T19:00:00Z" }];
  const { s } = boot({ rows: [r], prs });
  const v = await (await getShift(s.port, "?id=" + encodeURIComponent(r.id))).json();
  expect(v.shift.closed).toBe("2026-10-27T20:00+01:00");
  expect(v.shipped.map((p: { number: number }) => p.number)).toEqual([1]);
});

test("GET /api/shift with no open shift and no locks is the empty state naming the last shift", async () => {
  const { s } = boot({ rows: [row("2026-10-27T08:00+01:00")] });
  const v = await (await getShift(s.port)).json();
  expect(v.state).toBe("idle");
  expect(v.last.id).toBe("2026-10-27T08:00+01:00");
});

const writeState = (file: string, open: { opened: number; lastHeld: number }, at?: number) =>
  writeFileSync(file + ".state.json", JSON.stringify({ open: { ...open, buckets: ["himmel"], offsetMin: OFF }, closedAt: null, at }));

test("a shift cut while the fleet is idle opens no successor, so nothing closes before it opened", () => {
  const st: State = { open: { opened: T("2026-10-27T08:00+01:00"), lastHeld: T("2026-10-27T19:30+01:00"), buckets: ["himmel"], offsetMin: OFF }, closedAt: null };
  const r = step(st, { now: T("2026-10-27T21:00+01:00"), locks: [], lastEnd: null, chiefLiveAt: null }, DEFAULTS, OFF);
  expect(r.closed?.closed).toBe("2026-10-27T20:00+01:00");
  expect(r.closed?.why).toBe("cut");
  expect(r.state.open).toBeNull();
  const again = step(r.state, { now: T("2026-10-27T22:00+01:00"), locks: [], lastEnd: null, chiefLiveAt: null }, DEFAULTS, OFF);
  expect(again.closed).toBeUndefined();
});

test("a failed merged-PR read closes no shift, and the next good read records its PRs", async () => {
  const dir = tmp(), file = join(dir, "shifts.jsonl");
  writeState(file, { opened: T("2026-10-27T08:00+01:00"), lastHeld: T("2026-10-27T10:00+01:00") });
  const now = T("2026-10-27T12:00+01:00");
  await tick({ root: dir, file, now, merged: async () => null });
  expect(readShifts(file)).toEqual([]);
  const r = await tick({ root: dir, file, now, merged: async () => [{ number: 5, mergedAt: "2026-10-27T09:00:00Z" }] });
  expect(r.closed.length).toBe(1);
  expect(readShifts(file).length).toBe(1);
});

test("a poll older than the last one applied leaves the shift's last release where it was", async () => {
  const dir = tmp(), file = join(dir, "shifts.jsonl");
  const lock = join(dir, ".locks", "queue", `yotamleo__himmel__${KP}-9-w.lock`);
  mkdirSync(lock, { recursive: true });
  writeFileSync(join(lock, "owner.json"), JSON.stringify({ session: "s", handover: join(dir, "yotamleo", "himmel", `${KP}-9-w.md`), heartbeat: "2026-10-27T10:00:00Z" }));
  const later = T("2026-10-27T12:00+01:00");
  writeState(file, { opened: T("2026-10-27T08:00+01:00"), lastHeld: later }, later);
  const r = await tick({ root: dir, file, now: T("2026-10-27T11:59+01:00"), merged: async () => [] });
  expect(r.state.open?.lastHeld).toBe(later);
});

test("the Shift page's Fleet link goes to the Fleet page it is given, not to a route that does not exist", () => {
  const html = renderShift(pageView(), { fleet: "/agui/#t=abc" });
  expect(html).toContain('href="/agui/#t=abc"');
  expect(html).not.toContain('href="#/fleet"');
});

test("a closed shift's continuing chief ends at the close, not at now", () => {
  const chief = { name: "HIMMEL-nextleg-2026-10-27A-roadmap-chief", bucket: "himmel", span: { start: "2026-10-27T08:00+01:00", end: null, approx: false }, prs: [] };
  const v = viewOf({ now: T("2026-10-29T00:00+01:00"), rows: [row("2026-10-27T08:00+01:00", { chiefs: [chief] })], snap: snap(null), id: "2026-10-27T08:00+01:00", merged: [], boards: [] });
  const html = renderShift(v, {});
  expect(html).not.toContain("to now");
  expect(html).toContain("to 20:00");
});

test("only the chief doc that holds a lock is live: an older unwrapped doc in the same bucket is not", () => {
  const span = (name: string) => ({ name, bucket: "himmel", start: T("2026-10-27T08:00Z"), end: null, approx: false });
  const locks = [{ bucket: "himmel", role: "chief" as const, doc: "B-chief", at: T("2026-10-27T10:00Z") }];
  expect(liveChiefs([span("A-chief"), span("B-chief")], locks).map((s) => s.name)).toEqual(["B-chief"]);
  expect(liveChiefs([span("B-chief")], [{ ...locks[0], role: "worker" as const }])).toEqual([]);
});

test("a full gh page is split until every PR is read, so a busy shift is never recorded short", async () => {
  const dir = tmp();
  const base = T("2026-10-27T08:00:00Z"), N = 250;
  writeFileSync(join(dir, "prs.json"), JSON.stringify(Array.from({ length: N }, (_, i) => ({ number: i + 1, title: "t", mergedAt: new Date(base + i * MIN_MS).toISOString() }))));
  const gh = join(dir, "gh.js");
  writeFileSync(gh, `#!/usr/bin/env bun
import { readFileSync } from "node:fs";
const a = process.argv, m = /merged:(\\S+)\\.\\.(\\S+)/.exec(a[a.indexOf("--search") + 1]);
const lo = Date.parse(m[1]), hi = Date.parse(m[2]);
const all = JSON.parse(readFileSync(process.env.GH_PRS, "utf8"));
console.log(JSON.stringify(all.filter((p) => { const t = Date.parse(p.mergedAt); return t >= lo && t <= hi; }).slice(0, Number(a[a.indexOf("--limit") + 1]))));
`, { mode: 0o755 });
  const prs = await readMerged({ PATH: process.env.PATH, GH_CMD: gh, GH_PRS: join(dir, "prs.json") }, dir, base, base + N * MIN_MS);
  expect(prs?.map((p) => p.number).sort((x, y) => x - y)).toEqual(Array.from({ length: N }, (_, i) => i + 1));
});

test("a merged-PR list that could not be read is said so on the page, never shown as an empty shift", () => {
  const v = viewOf({ now: NOW, rows: [], snap: snap(open), id: null, merged: null, boards: [board] });
  expect(v.mergedUnread).toBe(true);
  const html = renderShift(v, {});
  expect(html).toContain("could not be read");
  expect(html).not.toContain("Nothing merged in this shift");
  expect(viewOf({ now: NOW, rows: [], snap: snap(open), id: null, merged: [], boards: [board] }).mergedUnread).toBe(false);
});

test("a chief doc that never wrapped and holds no lock ends at its last stamp, so it is not credited with later merges", () => {
  const d = { name: "A-chief-2026-10-27", bucket: "himmel", text: doc("x", ["- 08:00 LIVE — a", "- 09:00 progress"]) };
  expect(iso(chiefSpans([d], OFF, new Set())[0].end!, OFF)).toBe("2026-10-27T09:00+01:00");
  expect(chiefSpans([d], OFF, new Set(["A-chief-2026-10-27"]))[0].end).toBeNull();
  expect(chiefSpans([d], OFF)[0].end).toBeNull();
});

test("a closed shift records every PR merged in it, and the last-shift line counts them all", async () => {
  const dir = tmp(), file = join(dir, "shifts.jsonl");
  writeState(file, { opened: T("2026-10-27T08:00+01:00"), lastHeld: T("2026-10-27T10:00+01:00") });
  await tick({ root: dir, file, now: T("2026-10-27T12:00+01:00"), merged: async () => [{ number: 5, title: "t", mergedAt: "2026-10-27T08:30:00Z" }] });
  const [r] = readShifts(file);
  expect(r.shipped).toBe(1);
  expect(r.chiefs).toEqual([]);
  expect(viewOf({ now: T("2026-10-27T22:00+01:00"), rows: [r], snap: snap(null), id: null, merged: [], boards: [] }).last?.shipped).toBe(1);
});

test("refreshing a closed shift stays on that shift, and an unread PR list shows no count", () => {
  const closedView = viewOf({ now: T("2026-10-29T00:00+01:00"), rows: [row("2026-10-27T08:00+01:00")], snap: snap(null), id: "2026-10-27T08:00+01:00", merged: [], boards: [] });
  expect(renderShift(closedView, {})).toContain('href="#/shift/2026-10-27T08%3A00%2B01%3A00" data-act="refresh-shift"');
  expect(renderShift(pageView(), {})).toContain('href="#/shift" data-act="refresh-shift"');
  const unread = renderShift(pageView({ mergedUnread: true, shipped: [] }), {});
  expect(unread).not.toContain("Shipped this shift <b>0</b>");
  expect(unread).toContain("Shipped this shift</h2>");
});

test("GET /api/shift: a gh failure comes back as an unread PR list, not an empty one", async () => {
  const { s } = boot({ chief: true, ghFails: true });
  const v = await (await getShift(s.port)).json();
  expect(v.state).toBe("open");
  expect(v.mergedUnread).toBe(true);
});

const LONG_RUN36 = "aB3dE5gH7jK9".repeat(3);
const chiefView = (chief: string): View => ({
  ...pageView(),
  chiefs: [{ name: chief, bucket: "himmel", span: { start: "2026-10-27T08:00+01:00", end: null, approx: false }, prs: [] }],
  waiting: [{ kind: "GO", ticket: null, title: "t", detail: "d", since: null, pr: null, chief }],
  shipped: [{ number: 1, title: "x", mergedAt: "2026-10-27T09:00:00Z", chief }],
  gap: [{ pr: 1, chiefs: [chief, chief] }],
});

test("GET /api/shift: a live chief's 40-character doc name comes back readable", async () => {
  const { s } = boot({ chief: true });
  const v = await (await getShift(s.port)).json();
  expect(v.chiefs[0].name).toMatch(/^HIMMEL-nextleg-\d{4}-\d{2}-\d{2}A-roadmap-chief$/);
  expect(v.chiefs[0].name.length).toBeGreaterThanOrEqual(32);
});

test("redactShift: a strict chief doc name passes in every chief-name field, a 32+ character random token in the same fields is still redacted", () => {
  const real = "HIMMEL-nextleg-2026-10-31LO-roadmap-chief";
  const ok = redactShift(chiefView(real), redactDeep);
  expect([ok.chiefs[0].name, ok.waiting[0].chief, ok.shipped[0].chief, ...ok.gap[0].chiefs]).toEqual([real, real, real, real, real]);
  for (const bad of ["HIMMEL-" + LONG_RUN36, "HIMMEL-nextleg-2026-10-31A-" + LONG_RUN36 + "-chief", real + "-" + LONG_RUN36]) {
    const out = redactShift(chiefView(bad), redactDeep);
    expect([out.chiefs[0].name, out.waiting[0].chief, out.shipped[0].chief, ...out.gap[0].chiefs]).toEqual(Array(5).fill("‹redacted›"));
  }
});

test("redactShift: a doc name in a free-text field stays readable", () => {
  const real = "HIMMEL-nextleg-2026-10-31LO-roadmap-chief";
  const v = chiefView(real);
  v.waiting[0].title = real;
  v.shipped[0].title = real;
  const out = redactShift(v, redactDeep);
  expect([out.waiting[0].title, out.shipped[0].title]).toEqual([real, real]);
});

test("redactShift: a doc name after a prefix stays readable, a doc-name shape that carries a token shape or a random run is still redacted", () => {
  const real = "HIMMEL-nextleg-2026-10-31LO-roadmap-chief";
  const aws = "AK" + "IA" + "ABCDEFGHIJKLMNOP";
  const fields = (v: View) => [v.chiefs[0].name, v.waiting[0].chief, v.shipped[0].chief, ...v.gap[0].chiefs];
  const viaToken = fields(redactShift(chiefView(aws + "-nextleg-2026-10-31A-roadmap-chief"), redactDeep));
  for (const f of viaToken) expect(f).not.toContain(aws);
  for (const f of fields(redactShift(chiefView("abc " + real), redactDeep))) expect(f).toContain(real);
  for (const bad of ["abc " + LONG_RUN36, "Zx-" + LONG_RUN36]) {
    for (const f of fields(redactShift(chiefView(bad), redactDeep))) expect(f).not.toContain(LONG_RUN36);
  }
});

const LONG_CHIEF = "HIMMEL-nextleg-2026-11-01AB-roadmap-chief";
const busyView = () => pageView({
  chiefs: [{ name: LONG_CHIEF, bucket: "himmel", span: { start: "2026-10-27T08:05+01:00", end: null, approx: false }, prs: [4507] }],
  shipped: [{ number: 4507, title: `fix(ui): [${KP}-8606] fixture PR 7`, mergedAt: "2026-10-27T09:00:00Z", chief: LONG_CHIEF }],
});

test("a shipped row is the ticket link and the plain title, with the PR and merge time under it and no chief name", () => {
  const html = renderShift(busyView(), {});
  const shipped = html.slice(html.indexOf('id="sh-shipped"'));
  expect(shipped).toContain(`<a href="#/status?t=${KP}-8606">${KP}-8606</a>`);
  expect(shipped).toContain("<b>fixture PR 7</b>");
  expect(shipped).not.toContain("fix(ui)");
  expect(shipped).not.toContain(`[${KP}-8606]`);
  expect(shipped).toContain("#4507");
  expect(shipped).toContain("merged 10:00");
  expect(shipped).not.toContain(LONG_CHIEF);
});

test("a shipped title with no commit prefix or key keeps its text and shows no key link", () => {
  const html = renderShift(pageView({ shipped: [{ number: 9, title: "just words", mergedAt: "2026-10-27T09:00:00Z", chief: null }] }), {});
  const from = html.indexOf('id="sh-shipped"');
  const shipped = html.slice(from, html.indexOf("</section>", from));
  expect(shipped).toContain("<b>just words</b>");
  expect(shipped).not.toContain('href="#/status');
});

test("a shipped title whose prefix is not a commit type keeps the whole prefix", () => {
  const html = renderShift(pageView({ shipped: [{ number: 9, title: "Authentication: reject expired tokens", mergedAt: "2026-10-27T09:00:00Z", chief: null }] }), {});
  const from = html.indexOf('id="sh-shipped"');
  expect(html.slice(from, html.indexOf("</section>", from))).toContain("<b>Authentication: reject expired tokens</b>");
});

test("the chief strip labels a segment with its doc's run letters, the full name stays in the hover", () => {
  const html = renderShift(busyView(), {});
  const chiefs = html.slice(html.indexOf('id="sh-chiefs"'), html.indexOf('id="sh-waiting"'));
  expect(chiefs).toMatch(/<td class="cseg[^"]*"[^>]*>AB<small>1<\/small><\/td>/);
  expect(chiefs).not.toMatch(/>[^<]*HIMMEL-nextleg[^<]*<small>/);
  expect(chiefs).toContain(`title="${LONG_CHIEF}:`);
});

test("an open shift draws the shift-open pill, the updated line and the Not here footer, and Running and Shipped share a two-column row", () => {
  const html = renderShift(busyView(), {});
  expect(html).toContain("shift open");
  expect(html).toContain("updated 12:00");
  expect(html).toContain("Not here, on purpose:");
  const cols = html.slice(html.indexOf('<div class="sh-cols">'));
  expect(cols.indexOf('id="sh-running"')).toBeGreaterThan(-1);
  expect(cols.indexOf('id="sh-shipped"')).toBeGreaterThan(cols.indexOf('id="sh-running"'));
  expect(html.slice(0, html.indexOf('<div class="sh-cols">'))).not.toContain('id="sh-shipped"');
});

test("a closed shift has no shift-open pill and no updated line", () => {
  const v = viewOf({ now: T("2026-10-29T00:00+01:00"), rows: [row("2026-10-27T08:00+01:00")], snap: snap(null), id: "2026-10-27T08:00+01:00", merged: [], boards: [] });
  const html = renderShift(v, {});
  expect(html).not.toContain("shift open");
  expect(html).not.toContain("updated ");
});

const fileBoard = { console: { name: "stub-chief" }, workers: [{ worker: "L1", ticket: `${PFX_H}-1`, goal: "one live leg", state: "working", stage: "live", stages: { live: "2026-10-27T08:00:00Z" } }], needs_you: [] };

test("GET /api/shift: a live chief with a board file shows the legs in it, not an empty Running list", async () => {
  const { s } = boot({ chief: true, board: fileBoard });
  const v = await (await getShift(s.port)).json();
  expect(v.running.length).toBe(1);
  expect(v.running[0].ticket).toBe(`${KP}-1`);
  expect(v.boardMissing).toEqual([]);
});

const chiefLocks = (name: string, at = Date.now()): Lock[] => [{ bucket: "himmel", role: "chief", doc: name, at }];
const chiefSpan = (name: string): Span[] => [{ name, bucket: "himmel", start: 0, end: null, approx: false }];
const liveLeg = { worker: "L1", ticket: `${PFX_H}-1`, goal: "one live leg", state: "working", stage: "live", stages: { live: "2026-10-27T08:00:00Z" } };
function chiefDocIn(root: string, name: string) {
  mkdirSync(join(root, "yotamleo", "himmel"), { recursive: true });
  writeFileSync(join(root, "yotamleo", "himmel", `${name}.md`), "x");
}

test("liveBoards: the injected reader decides: a board gives rows, null gives boardMissing, an error gives boardError", async () => {
  const root = tmp(), name = "HIMMEL-nextleg-2026-10-27A-roadmap-chief";
  chiefDocIn(root, name);
  const ok = await liveBoards(root, chiefLocks(name), chiefSpan(name), async () => ({ workers: [liveLeg] }));
  expect(rowsOf(ok.boards).running.length).toBe(1);
  expect([ok.missing, ok.error]).toEqual([[], []]);
  const none = await liveBoards(root, chiefLocks(name), chiefSpan(name), async () => null);
  expect([none.boards, none.missing]).toEqual([[], [name]]);
  const bad = await liveBoards(root, chiefLocks(name), chiefSpan(name), async () => ({ error: "board.mjs: gh is down\nat line 2" }));
  expect([bad.boards, bad.missing, bad.error]).toEqual([[], [], [{ chief: name, error: "board.mjs: gh is down" }]]);
});

test("10947: a chief doc's Live-state decisions: line records rulings already made, so it never lands in Waiting on you", async () => {
  const root = tmp(), name = "HIMMEL-nextleg-2026-10-27A-roadmap-chief";
  chiefDocIn(root, name);
  writeFileSync(join(root, "yotamleo", "himmel", `${name}.md`), `# c\n\n## Live state\n\nepics: ${KP}-1=2\ndecisions: O-77 ruled 2026-11-24 (verbatim-decision-x.txt); ${KP}-9 cut approved\n\n## Results\n- 09:00 LIVE\n`);
  const lv = await liveBoards(root, chiefLocks(name), chiefSpan(name), async () => ({ workers: [liveLeg] }));
  expect(rowsOf(lv.boards).waiting).toEqual([]);
  expect(rowsOf(lv.boards).running.length).toBe(1);
  expect(renderShift(viewOf({ now: NOW, rows: [], snap: snap(open), id: null, merged: [], boards: lv.boards }), {})).not.toContain("O-77 ruled");
});

test("liveBoards: a chief whose lock heartbeat is past the queue-lock TTL is dead: its board is not shown, and it is not reported missing", async () => {
  const root = tmp(), name = "HIMMEL-nextleg-2026-10-27A-roadmap-chief";
  chiefDocIn(root, name);
  const dead = await liveBoards(root, chiefLocks(name, Date.now() - 2 * 24 * 3_600_000), chiefSpan(name), async () => ({ workers: [liveLeg] }));
  expect([dead.boards, dead.missing, dead.error]).toEqual([[], [], []]);
  const alive = await liveBoards(root, chiefLocks(name), chiefSpan(name), async () => ({ workers: [liveLeg] }));
  expect(rowsOf(alive.boards).running.length).toBe(1);
});

test("the Shift page says a board is missing or failed instead of Nothing is running", () => {
  const base = { now: NOW, rows: [], snap: snap(open), id: null, merged: [], boards: [] };
  const missing = renderShift(viewOf({ ...base, boardMissing: ["chief-A"] }), {});
  expect(missing).toContain("No board for chief-A yet: it has not rendered one.");
  expect(missing).not.toContain("Nothing is running.");
  const failed = renderShift(viewOf({ ...base, boardError: [{ chief: "chief-A", error: "gh is down" }] }), {});
  expect(failed).toContain("Board for chief-A failed to build: gh is down");
  expect(failed).not.toContain("Nothing is running.");
  expect(renderShift(viewOf(base), {})).toContain("Nothing is running.");
  const mixed = renderShift(viewOf({ ...base, boards: [board], boardMissing: ["chief-B"] }), {});
  expect(mixed).toContain("No board for chief-B yet");
  expect(mixed).toContain(`${PFX_H}-3`);
});

test("a board note is escaped, and a 40-character chief doc name survives the redactor in the new fields", () => {
  const name = "HIMMEL-nextleg-2026-11-04PY-roadmap-chief";
  const v = redactShift(viewOf({ now: NOW, rows: [], snap: snap(open), id: null, merged: [], boards: [], boardMissing: [name], boardError: [{ chief: name, error: "<img src=x>" }] }), redactDeep);
  expect(v.boardMissing).toEqual([name]);
  expect(v.boardError[0].chief).toBe(name);
  expect(renderShift(v, {})).not.toContain("<img src=x>");
});

test("the CLI poll spawns no board build: a live chief without a board file is read from the file only", async () => {
  const dir = tmp();
  const { root } = boot({ chief: true });
  const gh = join(dir, "gh.sh");
  writeFileSync(gh, "#!/bin/sh\necho '[]'\n", { mode: 0o755 });
  const bin = join(dir, "bin");
  mkdirSync(bin);
  writeFileSync(join(bin, "node"), `#!/bin/sh\necho spawn >> ${join(dir, "node-spawns")}\nexec ${process.execPath} "$@"\n`, { mode: 0o755 });
  const file = join(dir, "cli-shifts.jsonl");
  const p = Bun.spawn([process.execPath, join(import.meta.dir, "..", "shift-cli.ts")], { env: { PATH: `${bin}:${process.env.PATH}`, HOME: dir, HANDOVER_DIR: root, SHIFTS_FILE: file, GH_CMD: gh }, stdout: "pipe", stderr: "pipe" });
  expect(await p.exited).toBe(0);
  expect(() => readFileSync(join(dir, "node-spawns"))).toThrow();
});

test("the Fleet board route and the Shift page serve the same board file", async () => {
  const { s, name } = boot({ chief: true, board: fileBoard });
  const shift = await (await getShift(s.port)).json();
  expect(shift.running.length).toBe(1);
  const fleet = await fetch(`http://127.0.0.1:${s.port}/api/agui/board?console=${name}`, { headers: { "X-Himmel-Token": TOKEN } });
  expect(fleet.status).toBe(200);
  expect((await fleet.json()).console.name).toBe("stub-chief");
});

test("a Shift payload carries no sections, whatever sits beside the chief's doc", async () => {
  const { s, root, name } = boot({ chief: true, board: fileBoard });
  await applySection(join(root, "yotamleo", "himmel", `${name}.md`), { kind: "set", id: "note", title: "Chief note", body: "SENTINEL-SECTION-BODY" });
  const fleet = await (await fetch(`http://127.0.0.1:${s.port}/api/agui/board?console=${name}`, { headers: { "X-Himmel-Token": TOKEN } })).json();
  expect(fleet.sections).toHaveLength(1);
  const text = JSON.stringify(await (await getShift(s.port)).json());
  expect(text).not.toContain("sections");
  expect(text).not.toContain("SENTINEL-SECTION-BODY");
});

test("a board file that does not parse shows on the page as a missing board, and the layout still has three tiles", async () => {
  const { s, root, name } = boot({ chief: true });
  writeFileSync(join(root, "yotamleo", "himmel", `${name}.board.json`), "{ not json");
  const v = await (await getShift(s.port)).json();
  expect(v.boardMissing).toEqual([name]);
  expect(v.boardError).toEqual([]);
  const html = renderShift(v, {});
  expect(html).toContain(`No board for ${name} yet`);
  expect(html.match(/class="tile /g)?.length).toBe(3);
  expect(html).toContain('id="sh-chiefs"');
});

test("a live chief with no board file shows no leg, a missing-board note, and runs no build", async () => {
  const dir = tmp(), marker = join(dir, "build-ran"), script = join(dir, "marker-board.mjs");
  writeFileSync(script, `import { writeFileSync } from "node:fs";\nwriteFileSync(${JSON.stringify(marker)}, "x");\n`);
  const { s, name } = boot({ chief: true, boardScript: script });
  const v = await (await getShift(s.port)).json();
  expect(v.running).toEqual([]);
  expect(v.boardMissing).toEqual([name]);
  expect(existsSync(marker)).toBe(false);
});

const mirrorTicket = (n: number, status: string) => ["---", `key: "HIMMEL-${n}"`, `type: "Task"`, `status: "${status}"`, `statusCategory: "${status}"`, `priority: "Medium"`, "labels: []", `fixVersions: ["v1.1.3"]`, "parent: null",
  `created: "2026-10-01T00:00:00.000+0000"`, `updated: "2026-10-02T00:00:00.000+0000"`, "resolution: null", "links:", "  blocks: []", "  blocked_by: []", "  relates: []", "---", "", `# HIMMEL-${n}: ticket ${n}`, "", "## Description", "", "x", "", "## Comments", "", "_(none)_", ""].join("\n");
async function owedStation(handoff = "<What only the operator can do: a merge, a credential, a dashboard flip.>", more: string[] = [], doneAsk = false) {
  const { readOwed } = await import("../board");
  const d = tmp(), mirror = join(d, "mirror"), home = join(d, "home");
  mkdirSync(mirror); mkdirSync(home); mkdirSync(join(d, "specs", "designs"), { recursive: true });
  writeFileSync(join(mirror, `${KP}-2.md`), mirrorTicket(2, "To Do"));
  writeFileSync(join(mirror, `${KP}-3.md`), mirrorTicket(3, "To Do"));
  writeFileSync(mirror + ".versions.tsv", "v1.1.3\tfalse\n");
  if (doneAsk) writeFileSync(join(mirror, `${KP}-4.md`), mirrorTicket(4, "Done"));
  const add = (id: string, o: object) => JSON.stringify({ op: "add", id, ...o });
  writeFileSync(join(d, "owed.jsonl"), [
    add("o1", { actor: "operator", key: `${KP}-2`, text: "run the proof", kind: "proof" }),
    add("o2", { actor: "operator", key: `${KP}-3`, text: "closed ask", kind: "ask" }), JSON.stringify({ op: "close", ref: "o2" }),
    add("o3", { actor: "chief", key: `${KP}-3`, text: "chief validates", kind: "step" }),
    add("o4", { actor: "operator", key: null, text: "loose ask", kind: "ask" }),
    ...(doneAsk ? [add("o5", { actor: "operator", key: `${KP}-4`, text: "approve the paid grant of a done ticket", kind: "ask" })] : []),
    ...more.map((text, i) => add(`m${i}`, { actor: "operator", key: null, text, kind: "ask" })),
  ].join("\n") + "\n");
  writeFileSync(join(d, "x-HANDOFF.md"), `## Open operator items\n\n${handoff}\n`);
  const doc = join(d, "c-chief.md");
  writeFileSync(doc, `## Live state\nqueue: ${KP}-2 operator words: approve paid TWO | ${KP}-3 chief runs the GO\n`);
  const o = readOwed({ PATH: process.env.PATH, HOME: home, HIMMEL_JIRA_MIRROR: mirror, HIMMEL_CHIEF_DOC: doc, HIMMEL_BUCKET_DIR: d } as never);
  if (o.state !== "ok") throw new Error(o.reason);
  return Object.assign(o, { mirror });
}

test("10947: one operator ask naming one ticket from two sources is one Waiting row, and the row says both", async () => {
  const o = await owedStation();
  const w = rowsOf([], o.items).waiting;
  expect(w.filter((x) => x.ticket === `${KP}-2`).length).toBe(1);
  expect(w.find((x) => x.ticket === `${KP}-2`)!.detail).toContain("run the proof");
  expect(w.find((x) => x.ticket === `${KP}-2`)!.detail).toContain("approve paid TWO");
});

test("10947: Waiting is the board's operator list from the same readOwed call: one row per ticket, one per keyless item, no template line, no chief step, no closed row", async () => {
  const o = await owedStation();
  const root = tmp(), name = "HIMMEL-nextleg-2026-10-27A-roadmap-chief";
  chiefDocIn(root, name);
  writeFileSync(join(root, "yotamleo", "himmel", `${name}.md`), `# c\n\n## Live state\n\ndecisions: O-77 ruled 2026-11-24 (verbatim-decision-x.txt); ${KP}-9 cut approved\n`);
  const lv = await liveBoards(root, chiefLocks(name), chiefSpan(name), async () => ({ workers: [liveLeg] }));
  const v = viewOf({ now: NOW, rows: [], snap: snap(open), id: null, merged: [], boards: lv.boards, owed: o });
  const html = renderShift(v, {});
  const boardWaiting = renderBoard(readRoadmap({ mirrorDir: o.mirror, workers: { state: "absent" } }), {}, { owed: o }).match(/<section id="rm-waiting"[\s\S]*?<\/section>/)?.[0] ?? "";
  expect(v.waiting.length).toBe(boardWaiting.match(/<li>/g)?.length);
  expect(v.waiting.map((x) => x.ticket ?? x.title).sort()).toEqual([`${KP}-2`, "loose ask"]);
  for (const w of v.waiting) expect(boardWaiting).toContain(w.ticket ?? w.title);
  for (const gone of ["What only the operator can do", "chief runs the GO", "chief validates", "closed ask", "O-77 ruled"]) {
    expect(html).not.toContain(gone);
    expect(boardWaiting).not.toContain(gone);
  }
  expect(html).toContain(`<h2 id="h-sh-waiting">Waiting on you <b>${v.waiting.length}</b></h2>`);
});

test("10947: a chief signature, a judge GO and a relaunch never reach Waiting on you; a bypass go code does; the Shift list and the board's operator list agree", async () => {
  const o = await owedStation("- the chief signs the v1.1.3 spec\n- the judge GO for PR 5900\n- relaunch N70947\n- type the bypass go code on your phone", ["chief signature on the release notes", "approve the bypass go code"]);
  const v = viewOf({ now: NOW, rows: [], snap: snap(open), id: null, merged: [], boards: [], owed: o });
  const boardWaiting = renderBoard(readRoadmap({ mirrorDir: o.mirror, workers: { state: "absent" } }), {}, { owed: o }).match(/<section id="rm-waiting"[\s\S]*?<\/section>/)?.[0] ?? "";
  const html = renderShift(v, {});
  for (const chiefs of ["chief signs the v1.1.3", "judge GO for PR 5900", "relaunch N70947", "chief signature on the release notes"]) {
    expect(html).not.toContain(chiefs);
    expect(boardWaiting).not.toContain(chiefs);
  }
  for (const operators of ["type the bypass go code on your phone", "approve the bypass go code", "loose ask"]) expect(html).toContain(operators);
  expect(v.waiting.length).toBe(boardWaiting.match(/<li>/g)?.length);
  for (const w of v.waiting) expect(boardWaiting).toContain(w.ticket ?? w.title);
});

test("10947: the Shift list is the hand-built list: one row per HANDOFF ask with its indented lines, no none line, no checked or struck item, no HANDOFF ask of a closed ticket, an open ledger row of a Done ticket stays, and the board's operator list agrees", async () => {
  const o = await owedStation(`- approve the held spend\n  - detail of the spend\n  wrapped text of the spend\n\n- [x] approve the paid seat (answered)\n- ~~approve the old account~~ done\n- ${KP}-4: approve the paid billing\n**None** other.`, ["approve the account renewal"], true);
  const v = viewOf({ now: NOW, rows: [], snap: snap(open), id: null, merged: [], boards: [], owed: o });
  const boardWaiting = renderBoard(readRoadmap({ mirrorDir: o.mirror, workers: { state: "absent" } }), {}, { owed: o }).match(/<section id="rm-waiting"[\s\S]*?<\/section>/)?.[0] ?? "";
  expect(v.waiting.map((w) => w.ticket ?? w.title).sort()).toEqual([`${KP}-2`, `${KP}-4`, "approve the account renewal", "approve the held spend detail of the spend wrapped text of the spend", "loose ask"]);
  expect(v.waiting.length).toBe(boardWaiting.match(/<li>/g)?.length);
  const html = renderShift(v, {});
  for (const gone of ["approve the paid seat", "old account", "paid billing", "None"]) {
    expect(html).not.toContain(gone);
    expect(boardWaiting).not.toContain(gone);
  }
});

test("live Waiting preserves the Status order and the finding covered by an operator step", () => {
  const ask = { id: "o1", key: "ACME-1", text: "Restore access", due: "2026-12-01", todo: "Approve access", why: "Your account", covers: [], also: ["An operator-critical finding"] };
  const needs = { asks: [ask, { ...ask, id: "o2", key: null, text: "Renew" }], owed: { state: "ok" as const } };
  const v = viewOf({ now: NOW, rows: [], snap: snap(open), id: null, merged: [], boards: [], needs });
  expect(v.waiting.map((w) => w.ticket)).toEqual(needs.asks.map((a) => a.key));
  expect(v.waiting[0].detail).toContain(ask.also[0]);
  expect(v.waiting[0].action).toBe(ask.todo);
});

test("Waiting shows imported actions in plain words and warns only about missing questions", () => {
  const ask = { id: "n1", key: null, text: "Check the calendar", part: "Now", now: true, due: "", todo: "Run `calendar --month`␤then confirm", why: "", covers: [], also: [] };
  const page = (reading: ("questions" | "github")[]) => viewOf({ now: NOW, rows: [], snap: snap(open), id: null, merged: [], boards: [],
    needs: { asks: [ask], owed: { state: "ok", reading } } });
  expect(renderShift(page(["github"]), {})).toContain("Run calendar --month then confirm");
  expect(page(["github"]).owedUnread).toBeNull();
  expect(page(["github", "questions"]).owedUnread).toContain("questions");
  for (const command of ["`git add .`.", "git add .", "`git add .`"]) {
    ask.todo = command;
    expect(page([]).waiting[0].action).toBe("git add .");
    expect(renderShift(page([]), {})).toContain("git add .</span>");
  }
});

const cpRegistry = (entries: Record<string, Record<string, unknown>>) => {
  const dir = tmp();
  writeFileSync(join(dir, "chief-target.json"), JSON.stringify({ v: 1, chiefs: entries, epochs: {} }));
  return dir;
};
const neon = { nwo: "acme/widgets", mode: "t3", state: "active", doc: null, manifest: null, epoch: 1, registered_at: "2026-12-09T08:00:00Z", press: "chief", primary: true, threadId: "root-thread" };

test("12527: the active chief is read from chief-target.json: the primary active entry, its thread and its registration time", () => {
  const read = (shiftMod as any).readActiveChief as (env: Record<string, string | undefined>) => unknown;
  const cp = cpRegistry({
    "chief-old": { ...neon, primary: false, registered_at: "2026-12-01T00:00:00Z", threadId: "old-thread" },
    "chief-pending": { ...neon, state: "pending", primary: true, threadId: "p" },
    "chief-neon": neon,
  });
  expect(read({ CP_STATE_DIR: cp })).toEqual({ id: "chief-neon", threadId: "root-thread", doc: null, registeredAt: T("2026-12-09T08:00:00Z") });
  expect(read({ CP_STATE_DIR: join(cp, "missing") })).toBeNull();
  writeFileSync(join(cp, "chief-target.json"), "{not json");
  expect(read({ CP_STATE_DIR: cp })).toBeNull();
  const home = tmp();
  mkdirSync(join(home, ".himmel", "state", "cp"), { recursive: true });
  writeFileSync(join(home, ".himmel", "state", "cp", "chief-target.json"), JSON.stringify({ v: 1, chiefs: { "chief-neon": neon } }));
  expect((read({ HOME: home }) as { id: string }).id).toBe("chief-neon");
});

test("12527: a retired chief whose doc never wrapped is credited only up to the active chief's registration; later PRs go to the active chief", async () => {
  const d = tmp();
  const legacy = `${KP}-nextleg-2026-12-03IS-recovery-chief`;
  mkdirSync(join(d, "himmel"), { recursive: true });
  const docPath = join(d, "himmel", `${legacy}.md`);
  writeFileSync(docPath, doc("x", ["- 08:00 LIVE — started"]));
  const lock = join(d, ".locks", "queue", `himmel__${legacy}.lock`);
  mkdirSync(lock, { recursive: true });
  writeFileSync(join(lock, "owner.json"), JSON.stringify({ session: "s", handover: docPath, heartbeat: "2026-12-09T18:00:00Z" }));
  const now = T("2026-12-09T20:00+01:00");
  const chief = { id: "chief-neon", threadId: "root-thread", doc: null, registeredAt: T("2026-12-09T09:00+01:00") };
  const snap = await tick({ root: d, file: join(d, "shifts.jsonl"), now, readOnly: true, chief, merged: async () => [] } as any);
  const prs = [{ number: 1, mergedAt: "2026-12-09T07:00:00Z" }, { number: 2, mergedAt: "2026-12-09T15:00:00Z" }];
  const c = chiefsOf(snap.spans, prs, T("2026-12-09T08:00+01:00"), null, now, OFF);
  expect(Object.fromEntries(c.chiefs.map((x) => [x.name, x.prs]))).toEqual({ [legacy]: [1], "chief-neon": [2] });
  const v = viewOf({ now, rows: [], snap: { ...snap, state: { open: { opened: T("2026-12-09T08:00+01:00"), lastHeld: now, buckets: [], offsetMin: OFF }, closedAt: null } }, id: null, merged: prs.map((p) => ({ ...p, title: "t" })), boards: [] });
  expect(v.shipped.map((p) => [p.number, p.chief])).toEqual([[2, "chief-neon"], [1, legacy]]);
});

test("12527: without a registered chief, or when the chief's own doc names the span, attribution is unchanged", () => {
  const apply = (shiftMod as any).applyActiveChief as (s: Span[], c: unknown) => Span[];
  const open: Span = { name: `${KP}-x-2026-12-03IS-recovery-chief`, bucket: "himmel", start: T("2026-12-03T08:00+01:00"), end: null, approx: false };
  expect(apply([open], null)).toEqual([open]);
  const own = { id: "chief-a", threadId: null, doc: open.name, registeredAt: T("2026-12-09T09:00+01:00") };
  expect(apply([open], own)).toEqual([open]);
});

test("12527: a registered chief whose own doc span has a finite end still covers a PR merged after that end", () => {
  const apply = (shiftMod as any).applyActiveChief as (s: Span[], c: unknown) => Span[];
  const own: Span = { name: "chief-doc", bucket: "himmel", start: T("2026-12-09T08:30+01:00"), end: T("2026-12-09T10:00+01:00"), approx: false };
  const chief = { id: "chief-a", threadId: null, doc: "chief-doc", registeredAt: T("2026-12-09T09:00+01:00") };
  const a = attribute(apply([own], chief), [{ number: 1, mergedAt: "2026-12-09T11:00+01:00" }], T("2026-12-09T20:00+01:00"));
  expect(a.perChief["chief-doc"]).toEqual([1]);
});

test("12527: a registered chief's document that closed before registration does not claim the time between, but covers registration onward", () => {
  const apply = (shiftMod as any).applyActiveChief as (s: Span[], c: unknown) => Span[];
  const own: Span = { name: "chief-doc", bucket: "himmel", start: T("2026-12-09T06:00+01:00"), end: T("2026-12-09T07:00+01:00"), approx: false };
  const other: Span = { name: "other-doc", bucket: "himmel", start: T("2026-12-09T07:00+01:00"), end: T("2026-12-09T09:00+01:00"), approx: false };
  const chief = { id: "chief-a", threadId: null, doc: "chief-doc", registeredAt: T("2026-12-09T09:00+01:00") };
  const prs = [{ number: 1, mergedAt: "2026-12-09T08:00+01:00" }, { number: 2, mergedAt: "2026-12-09T11:00+01:00" }];
  const a = attribute(apply([own, other], chief), prs, T("2026-12-09T20:00+01:00"));
  expect(Object.fromEntries(Object.entries(a.perChief).filter(([, v]) => v.length))).toEqual({ "other-doc": [1], "chief-a": [2] });
});

test("12527: a registered chief's document that closed within a minute before registration is not credited twice for a PR in that minute", () => {
  const apply = (shiftMod as any).applyActiveChief as (s: Span[], c: unknown) => Span[];
  const own: Span = { name: "chief-doc", bucket: "himmel", start: T("2026-12-09T07:00+01:00"), end: T("2026-12-09T08:59:10+01:00"), approx: false };
  const chief = { id: "chief-a", threadId: null, doc: "chief-doc", registeredAt: T("2026-12-09T08:59:30+01:00") };
  const prs = [{ number: 1, mergedAt: "2026-12-09T08:59:20+01:00" }, { number: 2, mergedAt: "2026-12-09T08:59:45+01:00" }];
  const a = attribute(apply([own], chief), prs, T("2026-12-09T20:00+01:00"));
  expect(Object.fromEntries(Object.entries(a.perChief).filter(([, v]) => v.length))).toEqual({ "chief-doc": [1], "chief-a": [2] });
});

test("12527: a retired span that ended within a minute before registration does not share a PR merged after it", () => {
  const apply = (shiftMod as any).applyActiveChief as (s: Span[], c: unknown) => Span[];
  const retired: Span = { name: "retired-doc", bucket: "himmel", start: T("2026-12-09T07:00+01:00"), end: T("2026-12-09T08:59+01:00"), approx: false };
  const chief = { id: "chief-a", threadId: null, doc: null, registeredAt: T("2026-12-09T08:59:30+01:00") };
  const a = attribute(apply([retired], chief), [{ number: 1, mergedAt: "2026-12-09T08:59:45+01:00" }], T("2026-12-09T20:00+01:00"));
  expect(Object.fromEntries(Object.entries(a.perChief).filter(([, v]) => v.length))).toEqual({ "chief-a": [1] });
});

test("12527: a registered chief whose document starts after registration is credited from registration", () => {
  const apply = (shiftMod as any).applyActiveChief as (s: Span[], c: unknown) => Span[];
  const own: Span = { name: "chief-doc", bucket: "himmel", start: T("2026-12-09T10:00+01:00"), end: null, approx: false };
  const chief = { id: "chief-a", threadId: null, doc: "chief-doc", registeredAt: T("2026-12-09T09:00+01:00") };
  const a = attribute(apply([own], chief), [{ number: 1, mergedAt: "2026-12-09T09:30+01:00" }], T("2026-12-09T20:00+01:00"));
  expect(a.perChief["chief-doc"]).toEqual([1]);
});

test("12527: a chief document that starts after the registration is not credited beside the active chief", () => {
  const apply = (shiftMod as any).applyActiveChief as (s: Span[], c: unknown) => Span[];
  const retired: Span = { name: "retired-doc", bucket: "himmel", start: T("2026-12-09T07:00+01:00"), end: null, approx: false };
  const later: Span = { name: "later-doc", bucket: "himmel", start: T("2026-12-09T10:00+01:00"), end: null, approx: false };
  const chief = { id: "chief-a", threadId: null, doc: null, registeredAt: T("2026-12-09T09:00+01:00") };
  const a = attribute(apply([retired, later], chief), [{ number: 1, mergedAt: "2026-12-09T11:00+01:00" }], T("2026-12-09T20:00+01:00"));
  expect(Object.fromEntries(Object.entries(a.perChief).filter(([, v]) => v.length))).toEqual({ "chief-a": [1] });
});

test("12527: a PR merged seconds after the registration goes to the active chief only, not to the retired span", () => {
  const apply = (shiftMod as any).applyActiveChief as (s: Span[], c: unknown) => Span[];
  const retired: Span = { name: "retired-doc", bucket: "himmel", start: T("2026-12-09T07:00+01:00"), end: null, approx: false };
  const chief = { id: "chief-a", threadId: null, doc: null, registeredAt: T("2026-12-09T09:00+01:00") };
  const a = attribute(apply([retired], chief), [{ number: 1, mergedAt: "2026-12-09T09:00:30+01:00" }], T("2026-12-09T20:00+01:00"));
  expect(Object.fromEntries(Object.entries(a.perChief).filter(([, v]) => v.length))).toEqual({ "chief-a": [1] });
});

const LEGACY_OPENED_MIN_AGO = 50;
const legacyChief = (root: string) => {
  const at = new Date(Date.now() - LEGACY_OPENED_MIN_AGO * MIN_MS), p2 = (n: number) => String(n).padStart(2, "0");
  const name = `${KP}-nextleg-${at.getFullYear()}-${p2(at.getMonth() + 1)}-${p2(at.getDate())}IS-recovery-chief`, dir = join(root, "yotamleo", "himmel");
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, `${name}.md`), doc("x", [`- ${p2(at.getHours())}:${p2(at.getMinutes())} LIVE — up`]));
  const lock = join(root, ".locks", "queue", `yotamleo__himmel__${name}.lock`);
  mkdirSync(lock, { recursive: true });
  writeFileSync(join(lock, "owner.json"), JSON.stringify({ session: "s", handover: join(dir, `${name}.md`), heartbeat: new Date().toISOString() }));
  return name;
};
const minutesAgo = (m: number) => new Date(Date.now() - m * MIN_MS).toISOString();
const chiefsByName = (v: View) => Object.fromEntries(v.chiefs.map((c) => [c.name, c.prs]));

const creditsScenario = async () => {
  const prs = [{ number: 11, title: "a", mergedAt: minutesAgo(30), headRefName: "a" }, { number: 12, title: "b", mergedAt: minutesAgo(2), headRefName: "b" }];
  const cp = cpRegistry({ "chief-neon": { ...neon, registered_at: minutesAgo(10) } });
  const wired = boot({ prs, cp });
  const legacy = legacyChief(wired.root);
  const v = await (await getShift(wired.s.port)).json();
  expect(v.state).toBe("open");
  expect(chiefsByName(v)).toEqual({ [legacy]: [11], "chief-neon": [12] });
  expect(v.shipped.map((p: { number: number; chief: string }) => [p.number, p.chief])).toEqual([[12, "chief-neon"], [11, legacy]]);
  const bare = boot({ prs, cp: join(tmp(), "no-registry") });
  const bareLegacy = legacyChief(bare.root);
  expect(chiefsByName(await (await getShift(bare.s.port)).json())).toEqual({ [bareLegacy]: [11, 12] });
};

test("12527: GET /api/shift credits PRs merged after the registered chief's registration to it, and a retired chief that never wrapped keeps only the earlier ones", creditsScenario);

test("12527: the attribution holds with the clock frozen just after a 20:00 cut", async () => {
  const t = new Date(); t.setHours(20, 15, 0, 0);
  setSystemTime(t);
  try { await creditsScenario(); } finally { setSystemTime(); }
});

test("12527: the CLI poll writes the closed shift's attribution from the registered chief, not the retired chief's open span", async () => {
  const d = tmp(), root = join(d, "root"), cp = cpRegistry({ "chief-neon": { ...neon, registered_at: "2026-10-27T14:00:00Z" } });
  const dir = join(root, "yotamleo", "himmel"), name = `${KP}-nextleg-2026-10-27A-roadmap-chief`;
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, `${name}.md`), doc("x", ["- 12:00 LIVE — up", "- 20:00 PARKED — idle"]));
  const gh = join(d, "gh.sh"), file = join(d, "shifts.jsonl");
  writeFileSync(join(d, "prs.json"), JSON.stringify([{ number: 21, title: "a", mergedAt: "2026-10-27T13:00:00Z", headRefName: "a" }, { number: 22, title: "b", mergedAt: "2026-10-27T15:00:00Z", headRefName: "b" }]));
  writeFileSync(gh, `#!/bin/sh\ncat ${join(d, "prs.json")}\n`, { mode: 0o755 });
  writeFileSync(`${file}.state.json`, JSON.stringify({ open: { opened: T("2026-10-27T08:00:00Z"), lastHeld: T("2026-10-27T16:00:00Z"), buckets: ["himmel"], offsetMin: 0 }, closedAt: null }));
  const p = Bun.spawn([process.execPath, join(import.meta.dir, "..", "shift-cli.ts")], { env: { PATH: process.env.PATH, HOME: d, TZ: "UTC", HANDOVER_DIR: root, SHIFTS_FILE: file, GH_CMD: gh, CP_STATE_DIR: cp }, stdout: "pipe", stderr: "pipe" });
  expect(await p.exited).toBe(0);
  const [closed] = readShifts(file);
  expect(Object.fromEntries(closed.chiefs.map((c) => [c.name, c.prs]))).toEqual({ [name]: [21], "chief-neon": [22] });
});

const sectionOf = (html: string, id: string) => { const from = html.indexOf(`id="${id}"`); return html.slice(from, html.indexOf("</section>", from)); };

test("13210 H1: a merge time is shown in the shift's own zone, across midnight and in a negative offset", () => {
  const at = (mergedAt: string, zone: string) => {
    const v = pageView({ shipped: [{ number: 9, title: "x", mergedAt, chief: null }] });
    return /merged (\d\d:\d\d)/.exec(renderShift({ ...v, shift: { ...v.shift!, zone } }, {}))?.[1];
  };
  expect(at("2026-10-27T18:46:00Z", "+01:00")).toBe("19:46");
  expect(at("2026-10-27T23:30:00Z", "+01:00")).toBe("00:30");
  expect(at("2026-10-27T02:15:00Z", "-03:30")).toBe("22:45");
  expect(at("2026-10-27T18:46:00Z", "+00:00")).toBe("18:46");
});

const PR_URL = "https://github.com/acme/widgets/pull/";
const FLEET_HREF = "/agui/#t=feedbeef";

test("13210 H2: every ticket link opens that ticket on Status, and nothing on the page links to the Board", () => {
  const live = pageView({ shipped: [{ number: 9, title: `fix: [${KP}-9] x`, mergedAt: "2026-10-27T09:00:00Z", chief: null }], waiting: [{ kind: "spec", ticket: `${KP}-5`, title: "t", detail: "t", action: "Sign it", since: null, pr: null, chief: "" }] });
  const html = renderShift(live, { fleet: FLEET_HREF });
  for (const n of [3, 4, 5, 9]) expect(html).toContain(`<a href="#/status?t=${KP}-${n}">${KP}-${n}</a>`);
  const closed = viewOf({ now: T("2026-10-29T00:00+01:00"), rows: [row("2026-10-27T08:00+01:00", { carried: [{ ticket: `${KP}-7`, title: "left over", stage: "in review", pr: 30, url: `${PR_URL}30` }] })], snap: snap(null), id: "2026-10-27T08:00+01:00", merged: [], boards: [] });
  const closedHtml = renderShift(closed, { fleet: FLEET_HREF });
  expect(closedHtml).toContain(`<a href="#/status?t=${KP}-7">`);
  expect(closedHtml).toContain(`href="${PR_URL}30"`);
  for (const h of [html, closedHtml]) {
    expect(h).not.toMatch(/href="#\/(?:roadmap|board)/);
    expect(h).toContain('See also <a href="#/status">Status</a>');
  }
  expect(sectionOf(html, "sh-waiting")).toContain('Answer these where they live: <a href="#/status?view=needs">');
});

test("13210 H3: a PR link is the pull request on GitHub and carries no session token; without a usable URL the number is plain text", () => {
  const legs = { workers: [{ worker: "L4", ticket: `${KP}-4`, goal: "four", state: "working", stage: "pr", pr: { number: 14, url: `${PR_URL}14` } }] };
  const v = viewOf({ now: NOW, rows: [], snap: snap(open), id: null, merged: [{ number: 20, title: "feat: a", mergedAt: "2026-10-27T09:00:00Z", url: `${PR_URL}20` }], boards: [legs] });
  const html = renderShift(v, { fleet: FLEET_HREF });
  expect(sectionOf(html, "sh-shipped")).toContain(`<a class="ro" href="${PR_URL}20" target="_blank" rel="noopener noreferrer">PR #20</a>`);
  expect(sectionOf(html, "sh-running")).toContain(`href="${PR_URL}14"`);
  for (const id of ["sh-waiting", "sh-running", "sh-shipped"]) expect(sectionOf(html, id)).not.toContain("feedbeef");
  for (const url of [undefined, "javascript:alert(1)", `${PR_URL}20?t=feedbeef`, "https://github.com.evil.test/a/b/pull/20"]) {
    const bare = sectionOf(renderShift(pageView({ shipped: [{ number: 20, title: "x", mergedAt: "2026-10-27T09:00:00Z", chief: null, url }] }), { fleet: FLEET_HREF }), "sh-shipped");
    expect(bare).toContain("PR #20");
    expect(bare).not.toContain("href=");
  }
});

test("13210 H3: the merged-PR read asks gh for the PR's URL and the route returns it unredacted", async () => {
  const url = "https://github.com/yotamleo-org/Himmel/pull/77";
  const { s } = boot({ chief: true, prs: [{ number: 77, title: "feat: x", mergedAt: new Date().toISOString(), headRefName: "b", url }] });
  expect((await (await getShift(s.port)).json()).shipped[0].url).toBe(url);
  const dir = tmp(), gh = join(dir, "gh.sh");
  writeFileSync(gh, `#!/bin/sh\nprintf '%s\\n' "$@" > "${dir}/args"\necho '[]'\n`, { mode: 0o755 });
  await readMerged({ PATH: process.env.PATH, GH_CMD: gh }, dir, 0, 60_000);
  expect(readFileSync(join(dir, "args"), "utf8").split("\n").find((a) => a.startsWith("number,"))!.split(",")).toContain("url");
});

type TNode = NonNullable<Parameters<typeof rowsOf>[2]>["nodes"][number];
const tnode = (threadId: string, over: Partial<TNode>): TNode => ({ threadId, parent: "root", title: threadId, instance: null, model: null, role: "builder", state: "running", createdAt: NOW - 60_000, updatedAt: NOW, ticket: null, prs: [], ...over });

test("13210 H4: running T3 agents are Running now with no chief board at all; the chief and the agents that are not running are not", () => {
  const t3 = { chief: null, nodes: [
    tnode("root", { parent: null, role: "chief" }),
    tnode("b1", { title: `${KP}-31: build the page`, ticket: `${KP}-31` }),
    tnode("b2", { title: `[${KP}-32] fix findings`, ticket: `${KP}-32`, prs: [{ number: 40, url: `${PR_URL}40`, open: false }, { number: 41, url: `${PR_URL}41`, open: true }] }),
    tnode("j1", { title: `Critic ${KP}-33`, ticket: `${KP}-33`, role: "judge" }),
    tnode("m1", { title: "Doctor sweep", role: "maintainer" }),
    tnode("w1", { title: `${KP}-34 idle`, ticket: `${KP}-34`, state: "waiting" }),
    tnode("x1", { title: `${KP}-35 failed`, ticket: `${KP}-35`, state: "blocked" }),
  ] };
  const v = viewOf({ now: NOW, rows: [], snap: snap(open), id: null, merged: [], boards: [], t3 });
  expect(v.running.map((r) => [r.ticket, r.title, r.stage, r.pr])).toEqual([
    [`${KP}-31`, "build the page", "building", null], [`${KP}-32`, "fix findings", "in review", 41], [`${KP}-33`, "Critic", "in review", null], [null, "Doctor sweep", "running", null],
  ]);
  const html = renderShift(v, {});
  expect(html).toContain('<h2 id="h-sh-running">Running now <b>4</b></h2>');
  expect(html).toContain(`href="${PR_URL}41"`);
});

test("13210 H4: a ticket a chief board already lists is one Running row, not two", () => {
  const r = rowsOf([board], [], { chief: null, nodes: [tnode("b3", { title: `${KP}-3 three`, ticket: `${KP}-3` }), tnode("b9", { title: `${KP}-90 new`, ticket: `${KP}-90` })] }).running;
  expect(r.map((x) => x.ticket).sort()).toEqual([`${KP}-3`, `${KP}-4`, `${KP}-90`]);
});

test("13210 H4: no T3 store leaves the board rows alone, a store that cannot be read is said so", () => {
  const base = { now: NOW, rows: [], snap: snap(open), id: null, merged: [], boards: [] };
  const absent = renderShift(viewOf(base), {}), unread = renderShift(viewOf({ ...base, t3: null }), {});
  expect(absent).toContain("Nothing is running.");
  expect(absent).not.toContain("running agents could not be read");
  expect(unread).toContain("The running agents could not be read");
  expect(unread).not.toContain("Nothing is running.");
});

function t3StoreIn(dir: string) {
  const userdata = join(dir, "home", ".t3", "userdata");
  mkdirSync(userdata, { recursive: true });
  const db = new Database(join(userdata, "statev2.sqlite"));
  db.exec(`CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, project_id TEXT, title TEXT, active_provider_thread_id TEXT, created_at TEXT, updated_at TEXT, archived_at TEXT, deleted_at TEXT, payload_json TEXT NOT NULL, provider_instance_id TEXT);
    CREATE TABLE orchestration_v2_projection_runs (run_id TEXT PRIMARY KEY, thread_id TEXT, ordinal INTEGER, status TEXT);`);
  const at = new Date().toISOString();
  for (const [id, title, parent, status] of [["root", "Chief", null, "running"], ["b1", `${KP}-51 live worker`, "root", "running"], ["b2", `${KP}-52 done worker`, "root", "completed"]] as const) {
    db.query("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?,?,?,?,?,?,?)").run(id, "p", title, null, at, at, null, null, JSON.stringify({ lineage: parent ? { parentThreadId: parent } : undefined }), "claudeAgent_worker-impl");
    db.query("INSERT INTO orchestration_v2_projection_runs VALUES (?,?,?,?)").run(`${id}-r`, id, 1, status);
  }
  db.close();
}

test("13210 H4: GET /api/shift reads the running agents from the T3 store Fleet reads, with no board file", async () => {
  const { s, dir } = boot({ chief: true });
  t3StoreIn(dir);
  const v = await (await getShift(s.port)).json();
  expect(v.running.map((r: { ticket: string; title: string }) => [r.ticket, r.title])).toEqual([[`${KP}-51`, "live worker"]]);
  expect(v.t3Unread).toBe(false);
});

async function cutWithT3(poll: (o: { d: string; root: string; file: string; gh: string }) => Promise<void>) {
  const d = tmp(), root = join(d, "root"), file = join(d, "shifts.jsonl"), gh = join(d, "gh.sh");
  const opened = new Date(Date.now() - 30 * 3_600_000);
  mkdirSync(root, { recursive: true });
  t3StoreIn(d);
  writeFileSync(gh, "#!/bin/sh\necho '[]'\n", { mode: 0o755 });
  const lock = join(root, ".locks", "queue", `yotamleo__himmel__${KP}-9-w.lock`);
  mkdirSync(lock, { recursive: true });
  writeFileSync(join(lock, "owner.json"), JSON.stringify({ session: "s", handover: join(root, "yotamleo", "himmel", `${KP}-9-w.md`), heartbeat: new Date().toISOString() }));
  writeState(file, { opened: opened.getTime(), lastHeld: Date.now() });
  await poll({ d, root, file, gh });
  const cut = readShifts(file).filter((r) => r.why === "cut");
  expect(cut.length).toBeGreaterThan(0);
  expect(cut.at(-1)!.carried?.map((c) => [c.ticket, c.title, c.stage])).toEqual([[`${KP}-51`, "live worker", "building"]]);
}

test("13210 H4: a cut from GET /api/shift carries the running T3 agent that no chief board lists", () => cutWithT3(async ({ d, root, file, gh }) => {
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, env: { PATH: process.env.PATH, CONFIG_UI_HIMMELCTL: STUB, CONFIG_UI_IDLE_MS: "60000", HOME: join(d, "home"), HANDOVER_DIR: root, SHIFTS_FILE: file, GH_CMD: gh } });
  cleanups.push(() => s.stop());
  expect((await getShift(s.port)).status).toBe(200);
}));

test("13210 H4: a cut from the CLI poll carries the running T3 agent that no chief board lists", () => cutWithT3(async ({ d, root, file, gh }) => {
  const p = Bun.spawn([process.execPath, join(import.meta.dir, "..", "shift-cli.ts")], { env: { PATH: process.env.PATH, HOME: join(d, "home"), HANDOVER_DIR: root, SHIFTS_FILE: file, GH_CMD: gh }, stdout: "pipe", stderr: "pipe" });
  expect(await p.exited).toBe(0);
}));

test("13210 H4: GET /api/shift with a damaged T3 store still answers and says the agents were not read", async () => {
  const { s, dir } = boot({ chief: true });
  mkdirSync(join(dir, "home", ".t3", "userdata"), { recursive: true });
  writeFileSync(join(dir, "home", ".t3", "userdata", "statev2.sqlite"), "not a database");
  const v = await (await getShift(s.port)).json();
  expect(v.state).toBe("open");
  expect(v.t3Unread).toBe(true);
});

test("13210 H8: a Waiting row is a title, its age and one plain action, with no critic file, ledger id or ledger file", () => {
  const items = [
    { actor: "operator" as const, source: "operator-critical finding" as const, key: `${KP}-61`, title: "Shift page redesign", ctx: `c1 (terms) in spec round 2, critic-spec-${KP}-61-r2.md`, act: "rule on each finding; the chief records the ruling with chief-route.ts round-critical" },
    { actor: "operator" as const, source: "owed ledger" as const, key: null, title: "pick the v1.1.3 cut?", ctx: "o41 (ask) in owed.jsonl", act: "do what the row names", since: (NOW - 3 * 3_600_000) / 1000 },
    { actor: "operator" as const, source: "handoff" as const, key: null, title: "approve the spend (see `specs/critic-r3.md`)", ctx: "x-HANDOFF.md", act: "answer the open item" },
    { actor: "operator" as const, source: "chief doc" as const, key: `${KP}-62`, title: "ticket title", ctx: `${KP}-62 operator decides the paid seat`, act: "the operator acts on what the line names" },
  ];
  const v = viewOf({ now: NOW, rows: [], snap: snap(open), id: null, merged: [], boards: [], owed: { state: "ok", unread: [], items } });
  const waiting = sectionOf(renderShift(v, {}), "sh-waiting");
  for (const raw of ["critic", "round 2", "o41", ".jsonl", ".md", ".ts", "owed ledger", "action:"]) expect(waiting).not.toContain(raw);
  const text = [...waiting.matchAll(/<li>(.*?)<\/li>/g)].map((m) => m[1].replace(/<[^>]+>/g, "").replace(/\s+/g, " ").trim());
  expect(text.sort()).toEqual([
    `Needs you: finding ${KP}-61 Shift page redesign Rule on each open finding.`,
    `Needs you: note ${KP}-62 operator decides the paid seat Act on what it names.`,
    "Needs you: question approve the spend Answer it.",
    "Needs you: to do pick the v1.1.3 cut? waiting 3 h 00 min Do what it asks.",
  ].sort());
});

test("13210 H3: a board row with no PR URL takes it from the T3 agent of the same ticket, and only for the same PR", () => {
  const legs = { workers: [
    { worker: "L4", ticket: `${KP}-4`, goal: "four", state: "working", stage: "pr", pr: { number: 14 } },
    { worker: "L5", ticket: `${KP}-5`, goal: "five", state: "working", stage: "pr", pr: { number: 15 } },
    { worker: "L7", ticket: `${KP}-7`, goal: "seven", state: "working", stage: "live" },
  ] };
  const t3 = { chief: null, nodes: [
    tnode("b4", { ticket: `${KP}-4`, prs: [{ number: 14, url: `${PR_URL}14`, open: true }] }),
    tnode("b5", { ticket: `${KP}-5`, prs: [{ number: 99, url: `${PR_URL}99`, open: true }] }),
    tnode("b7", { ticket: `${KP}-7`, prs: [{ number: 77, url: `${PR_URL}77`, open: true }] }),
  ] };
  expect(rowsOf([legs], [], t3).running.map((r) => [r.ticket, r.pr, r.url])).toEqual([[`${KP}-4`, 14, `${PR_URL}14`], [`${KP}-5`, 15, null], [`${KP}-7`, null, null]]);
});

test("13210 H8: asks folded into one ticket row keep the earliest known age", () => {
  const ask = (title: string, since?: number) => ({ actor: "operator" as const, source: "owed ledger" as const, key: `${KP}-6`, title, ctx: "", act: "", since });
  expect(rowsOf([], [ask("a"), ask("b", 2000), ask("c", 1000)]).waiting[0].since).toBe(new Date(1_000_000).toISOString());
});

test("9361: a chief span with no end mark says so, one that only outlived the shift does not", () => {
  const spans: Span[] = [
    { name: "running", bucket: "himmel", start: T("2026-12-09T09:00+01:00"), end: null, approx: false },
    { name: "outlived", bucket: "himmel", start: T("2026-12-09T09:00+01:00"), end: T("2026-12-09T21:00+01:00"), approx: false },
    { name: "marked", bucket: "himmel", start: T("2026-12-09T09:00+01:00"), end: T("2026-12-09T11:00+01:00"), approx: false },
  ];
  const c = chiefsOf(spans, [], T("2026-12-09T08:00+01:00"), T("2026-12-09T20:00+01:00"), T("2026-12-10T08:00+01:00"), OFF);
  expect(c.chiefs.map((x) => [x.name, x.span.open ?? false])).toEqual([["running", true], ["outlived", false], ["marked", false]]);
});

test("the last progress stamp limits credit but only a dated end mark closes the report span", () => {
  const spans = chiefSpans([
    { name: "A-chief-2026-10-27", bucket: "himmel", text: doc("x", ["- 09:00 LIVE", "- 11:00 progress"]) },
    { name: "B-chief-2026-10-27", bucket: "himmel", text: doc("x", ["- 10:00 LIVE", "- 12:00 WRAPPED"]) },
  ], OFF, new Set());
  const close = T("2026-10-27T20:00+01:00");
  const { chiefs } = chiefsOf(spans, [], T("2026-10-27T08:00+01:00"), close, close, OFF);
  expect(chiefs.map(({ span }) => [span.end, span.open ?? false])).toEqual([
    ["2026-10-27T11:00+01:00", true],
    ["2026-10-27T12:00+01:00", false],
  ]);
});

const CUT_ID = "2026-10-27T08:00+01:00";
const closedPage = (rows: Row[], id = CUT_ID) => renderShift(viewOf({ now: T("2026-10-29T00:00+01:00"), rows, snap: snap(null), id, merged: [], boards: [] }), {});
function cutPoll(over: { now?: string; boards?: shiftMod.Board[]; t3?: () => Promise<Parameters<typeof rowsOf>[2] | undefined> }) {
  const d = tmp(), file = join(d, "shifts.jsonl"), now = T(over.now ?? "2026-10-27T20:05+01:00");
  const lock = join(d, ".locks", "queue", `acme__himmel__${KP}-9-w.lock`);
  mkdirSync(lock, { recursive: true });
  writeFileSync(join(lock, "owner.json"), JSON.stringify({ session: "s", handover: join(d, "acme", "himmel", `${KP}-9-w.md`), heartbeat: new Date(now).toISOString() }));
  const state = () => writeFileSync(`${file}.state.json`, JSON.stringify({ open: { opened: T(CUT_ID), lastHeld: now, buckets: ["himmel"], offsetMin: OFF }, closedAt: null }));
  const poll = (merged: () => Promise<never[] | null> = async () => []) => tick({ root: d, file, now, merged, boards: async () => ({ boards: over.boards ?? [], missing: [], error: [] }), t3: over.t3 });
  return { file, state, poll };
}

test("13225: a cut carries the board row and the running agents with their pull request, once per ticket, and no chief or stopped agent", async () => {
  const chiefBoard = { workers: [{ worker: "L4", ticket: `${KP}-4`, goal: "four", state: "working", stage: "live" }] };
  const t3 = { chief: null, nodes: [
    tnode("root", { parent: null, role: "chief", ticket: `${KP}-1` }),
    tnode("b4", { title: `${KP}-4 four`, ticket: `${KP}-4` }),
    tnode("b5", { title: `${KP}-5 five`, ticket: `${KP}-5`, prs: [{ number: 15, url: `${PR_URL}15`, open: true }] }),
    tnode("w6", { title: `${KP}-6 idle`, ticket: `${KP}-6`, state: "waiting" }),
    tnode("x7", { title: `${KP}-7 failed`, ticket: `${KP}-7`, state: "blocked" }),
  ] };
  const c = cutPoll({ boards: [chiefBoard], t3: async () => t3 });
  c.state();
  await c.poll();
  const [closed] = readShifts(c.file);
  expect(closed.carried?.map((r) => [r.ticket, r.title, r.stage, r.pr, r.url ?? null]).sort()).toEqual([
    [`${KP}-4`, "four", "building", null, null], [`${KP}-5`, "five", "in review", 15, `${PR_URL}15`],
  ]);
  expect("carriedUnread" in closed).toBe(false);
  const carried = sectionOf(closedPage([closed]), "sh-carried");
  for (const s of [`${KP}-4`, `${KP}-5`, "five", "in review", `href="${PR_URL}15"`]) expect(carried).toContain(s);
  expect(carried).not.toContain("could not be read");
});

test("13225: a cut with an unreadable T3 store is recorded as unread, and the page never says nothing was carried", async () => {
  const c = cutPoll({ t3: async () => null });
  c.state();
  await c.poll();
  const [closed] = readShifts(c.file);
  const html = closedPage([closed]);
  expect(html).not.toContain("Nothing carried over");
  expect(html).toContain("The running agents could not be read at the cut");
  expect(html).toContain('<h2 id="h-sh-carried">Carried to the next shift</h2>');
  expect(html).toMatch(/Carried<\/span><span class="num">\?<\/span>/);
  const short = sectionOf(closedPage([{ ...closed, carried: [{ ticket: `${KP}-4`, title: "four", stage: "building", pr: null }] }]), "sh-carried");
  expect(short).toContain("could not be read at the cut");
  expect(short).toContain(`${KP}-4`);
});

test("13225: a closed shift recorded without the unread flag still opens", () => {
  expect(closedPage([row(CUT_ID)])).toContain("Nothing carried over.");
  expect(closedPage([row(CUT_ID, { carried: [{ ticket: `${KP}-7`, title: "left over", stage: "building", pr: null }] })])).toContain("left over");
});

test("13225: the agent tree is read only by a poll that closes a shift at the cut", async () => {
  let reads = 0;
  const t3 = async () => { reads++; return { chief: null, nodes: [] }; };
  const early = cutPoll({ now: "2026-10-27T12:00+01:00", t3 });
  early.state();
  await early.poll();
  expect(reads).toBe(0);
  const due = cutPoll({ t3 });
  due.state();
  await due.poll();
  expect(reads).toBe(1);
  const blind = cutPoll({ t3 });
  blind.state();
  await blind.poll(async () => null);
  expect(reads).toBe(1);
});

test("13225: a cut that only falls due while the poll runs is left to the next poll, which reads the agents", async () => {
  const c = cutPoll({ t3: async () => ({ chief: null, nodes: [tnode("b5", { title: `${KP}-5 five`, ticket: `${KP}-5` })] }) });
  await c.poll(async () => { c.state(); return []; });
  expect(readShifts(c.file)).toEqual([]);
  await c.poll();
  expect(readShifts(c.file)[0].carried?.map((r) => r.ticket)).toEqual([`${KP}-5`]);
});

async function cutStore(store: "damaged" | "absent" | "shut", how: "route" | "cli") {
  const d = tmp(), root = join(d, "root"), home = join(d, "home"), file = join(d, "shifts.jsonl"), gh = join(d, "gh.sh");
  mkdirSync(root, { recursive: true });
  mkdirSync(join(home, ".t3", "userdata"), { recursive: true });
  if (store !== "absent") writeFileSync(join(home, ".t3", "userdata", "statev2.sqlite"), "not a database");
  if (store === "shut") {
    chmodSync(join(home, ".t3", "userdata"), 0o000);
    cleanups.push(() => chmodSync(join(home, ".t3", "userdata"), 0o700));
  }
  writeFileSync(gh, "#!/bin/sh\necho '[]'\n", { mode: 0o755 });
  const lock = join(root, ".locks", "queue", `acme__himmel__${KP}-9-w.lock`);
  mkdirSync(lock, { recursive: true });
  writeFileSync(join(lock, "owner.json"), JSON.stringify({ session: "s", handover: join(root, "acme", "himmel", `${KP}-9-w.md`), heartbeat: new Date().toISOString() }));
  writeFileSync(`${file}.state.json`, JSON.stringify({ open: { opened: Date.now() - 30 * 3_600_000, lastHeld: Date.now(), buckets: ["himmel"], offsetMin: 0 }, closedAt: null }));
  const env = { PATH: process.env.PATH, HOME: home, HANDOVER_DIR: root, SHIFTS_FILE: file, GH_CMD: gh };
  if (how === "cli") {
    const p = Bun.spawn([process.execPath, join(import.meta.dir, "..", "shift-cli.ts")], { env, stdout: "pipe", stderr: "pipe" });
    expect(await p.exited).toBe(0);
  } else {
    const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, env: { ...env, CONFIG_UI_HIMMELCTL: STUB, CONFIG_UI_IDLE_MS: "60000" } });
    cleanups.push(() => s.stop());
    expect((await getShift(s.port)).status).toBe(200);
  }
  const cut = readShifts(file).filter((r) => r.why === "cut");
  expect(cut.length).toBeGreaterThan(0);
  return cut.at(-1)!;
}

test("13225: a cut from GET /api/shift over a damaged T3 store records the agents as unread", async () => {
  expect((await cutStore("damaged", "route")).carriedUnread).toBe(true);
});

test("13225: a cut from the CLI poll over a damaged T3 store records the agents as unread", async () => {
  expect((await cutStore("damaged", "cli")).carriedUnread).toBe(true);
});

for (const how of ["route", "cli"] as const) {
  test(`13225: a cut (${how}) over a shut T3 folder records the agents as unread`, async () => {
    expect((await cutStore("shut", how)).carriedUnread).toBe(true);
  });
}

test("13225: a cut from the CLI poll with no T3 store records nothing as unread", async () => {
  expect("carriedUnread" in (await cutStore("absent", "cli"))).toBe(false);
});
