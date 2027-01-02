// The Fleet page's board model: the join of himmel.board/1 workers to /api/agui/fleet rows, the drawer's keyboard
// reducer, the deep-link fragment, and the stage segments the drill-in strip draws.
import { test, expect, beforeAll } from "bun:test";
import { join } from "node:path";
import { applyKey, briefNext, BRIEF_IDLE, ciCount, failKind, incomingQueueView, joinBoard, needsShown, normalizeBoard, openAt, parseView, STAGES, stageSegments, viewHash, type Board, type BoardWorker, type Drawer } from "../agui-web/src/board-model";
import * as fleetModel from "../agui-web/src/fleet-model";
import type { Row } from "../agui-web/src/fleet-model";
import { rebuildAguiIfStale } from "../server";

beforeAll(() => rebuildAguiIfStale(() => {}), 120_000);

const KP = "HIMMEL";
const PFX_H = "HIMMEL";

const worker = (name: string, o: Partial<BoardWorker> = {}): BoardWorker => ({
  worker: name, ticket: `${KP}-1`, goal: "do it", state: "building", stage: "live",
  stages: { dispatch: null, live: "2026-10-16T10:00+02:00", pr: null, ready: null, go: null, merged: null },
  pr: null, links: { ticket: null, brief: null }, timeline: [], ...o,
});
const board = (workers: BoardWorker[], needs: Board["needs_you"] = []): Board => ({ schema: "himmel.board/1", generated_at: "2026-10-16T12:00+02:00", console: { name: "c" }, workers, needs_you: needs, legend: {}, cards: {}, trends: {} } as unknown as Board);
const row = (name: string): Row => ({ name, role: "worker", state: "running" } as Row);

test("joinBoard: a board worker meets the fleet row of the same label; unmatched workers and rows stay apart", () => {
  const j = joinBoard([row("a"), row("z")], board([worker("a"), worker("b")]));
  expect(j.find((x) => x.worker.worker === "a")!.row?.name).toBe("a");
  expect(j.find((x) => x.worker.worker === "b")!.row).toBeNull();
  expect(j).toHaveLength(2);
});

test("joinBoard: the board's short label (N2339) meets the fleet row whose doc name carries it, a resume hop included", () => {
  const rows = [row(`${KP}-5945-N2339-station-follows-main-2026-10-16`), row(`${KP}-5946-N2340-other-2026-10-16`)];
  expect(joinBoard(rows, board([worker("N2339")]))[0].row?.name).toBe(rows[0].name);
  expect(joinBoard(rows, board([worker("N23")]))[0].row).toBeNull();
  expect(joinBoard([row(`${KP}-5945-N2339b-station-RESUME`)], board([worker("N2339")]))[0].row?.name).toBe(`${KP}-5945-N2339b-station-RESUME`);
});

test("joinBoard: a worker needing you carries its verb and action", () => {
  const j = joinBoard([], board([worker("a")], [{ worker: "a", verb: "go", action: "judge and merge PR #1", detail: "", command: "bash ready-check.sh 1 abc", since: null }]));
  expect(j[0].need).toMatchObject({ verb: "go", command: "bash ready-check.sh 1 abc" });
});

test("applyKey: left/right move between stages, up/down between workers, Esc closes", () => {
  const workers = ["a", "b", "c"];
  const d: Drawer = { worker: "b", stage: "pr", back: [] };
  expect(applyKey(d, "ArrowRight", workers)).toMatchObject({ worker: "b", stage: "ready" });
  expect(applyKey(d, "ArrowLeft", workers)).toMatchObject({ worker: "b", stage: "live" });
  expect(applyKey(d, "ArrowDown", workers)).toMatchObject({ worker: "c", stage: "pr" });
  expect(applyKey(d, "ArrowUp", workers)).toMatchObject({ worker: "a", stage: "pr" });
  expect(applyKey(d, "Escape", workers)).toBeNull();
});

test("applyKey: stops at the ends instead of wrapping, and ignores other keys", () => {
  const workers = ["a", "b"];
  expect(applyKey({ worker: "a", stage: "dispatch", back: [] }, "ArrowLeft", workers)).toMatchObject({ stage: "dispatch" });
  expect(applyKey({ worker: "a", stage: "merged", back: [] }, "ArrowRight", workers)).toMatchObject({ stage: "merged" });
  expect(applyKey({ worker: "a", stage: "pr", back: [] }, "ArrowUp", workers)).toMatchObject({ worker: "a" });
  expect(applyKey({ worker: "b", stage: "pr", back: [] }, "ArrowDown", workers)).toMatchObject({ worker: "b" });
  const d: Drawer = { worker: "a", stage: "pr", back: [] };
  expect(applyKey(d, "x", workers)).toBe(d);
});

test("drawer history: a move pushes the place it left, Back pops it", () => {
  const workers = ["a", "b"];
  let d: Drawer | null = openAt(null, "a", "live");
  d = applyKey(d, "ArrowDown", workers)!;
  expect(d).toMatchObject({ worker: "b", back: [{ worker: "a", stage: "live" }] });
  d = applyKey(d, "Backspace", workers)!;
  expect(d).toMatchObject({ worker: "a", stage: "live", back: [] });
  expect(applyKey(d, "Backspace", workers)).toBe(d);
});

test("deep links: tab=trends and k=s.<worker>.<stage> round-trip through the fragment", () => {
  const h = viewHash("chief-x", "trends", { worker: `${KP}-5-N1-x-2026-10-16`, stage: "ready" });
  expect(parseView(h)).toEqual({ tab: "trends", k: { worker: `${KP}-5-N1-x-2026-10-16`, stage: "ready" } });
  expect(viewHash(null, "fleet", null)).toBe("");
  expect(parseView("")).toEqual({ tab: "fleet", k: null });
  expect(parseView("#k=s.a.nonsense")).toEqual({ tab: "fleet", k: null });
  expect(new URLSearchParams(h.slice(1)).get("console")).toBe("chief-x");
});

test("stageSegments: one band per stage reached, each ending where the next stage starts", () => {
  const l = worker("a", { stage: "ready", stages: { dispatch: null, live: "2026-10-16T10:00+02:00", pr: "2026-10-16T10:30+02:00", ready: "2026-10-16T11:00+02:00", go: null, merged: null } });
  const s = stageSegments(l, Date.parse("2026-10-16T11:30+02:00"));
  expect(s.map((x) => x.stage)).toEqual(["live", "pr", "ready"]);
  expect(s.map((x) => Math.round((x.to - x.from) / 60000))).toEqual([30, 30, 30]);
  expect(STAGES).toEqual(["dispatch", "live", "pr", "ready", "go", "merged"]);
});

test("joinBoard: of several live hops sharing a worker label the newest start wins, whatever the input order", () => {
  const hop = (name: string, startedAt: number) => ({ ...row(name), runtime: { startedAt, endedAt: null } }) as Row;
  const newer = hop(`${KP}-1-N7b-x-RESUME`, 2000), older = hop(`${KP}-1-N7-x`, 1000);
  expect(joinBoard([newer, older], board([worker("N7")]))[0].row?.name).toBe(newer.name);
  expect(joinBoard([older, newer], board([worker("N7")]))[0].row?.name).toBe(newer.name);
  const dead = { ...hop(`${PFX_H}-1-N7c-x-RESUME`, 3000), live: false } as Row;
  expect(joinBoard([older, dead], board([worker("N7")]))[0].row?.name).toBe(older.name);
});

test("needsShown: the needs-you list honours the rail's filters; with none every needing worker stays", () => {
  const need = (l: string) => ({ worker: l, verb: "go", action: "GO", detail: "", command: null, since: null });
  const rows = [row(`${KP}-1-N1-a`), row(`${KP}-2-N2-b`)];
  const j = joinBoard(rows, board([worker("N1"), worker("N2"), worker("N3")], [need("N1"), need("N2"), need("N3")]));
  const none = { lanes: [], states: [], text: "" };
  expect(needsShown(j, rows, none).map((x) => x.worker.worker)).toEqual(["N1", "N2", "N3"]);
  expect(needsShown(j, rows, { ...none, lanes: ["native"] }).map((x) => x.worker.worker)).toEqual(["N1", "N2"]);
  expect(needsShown(j, rows, { ...none, lanes: ["t3"] })).toEqual([]);
});

const sec = (id: string, o: Record<string, unknown> = {}) => ({ id, title: `T ${id}`, body: `body ${id}`, tone: "info", order: 0, ...o });
const withSections = (sections: unknown, extra: Record<string, unknown> = {}) => ({ ...board([worker("N1")]), sections, ...extra });

test("normalizeBoard: sections come back in the order given, whatever their ids or order numbers say", () => {
  const two = [sec("zeta", { order: 2 }), sec("alpha", { order: 1, tone: "warn" })];
  expect(normalizeBoard(withSections(two)).sections).toEqual(two);
});

test("normalizeBoard: an absent or non-array sections key is an empty list", () => {
  expect(normalizeBoard(board([worker("N1")])).sections).toEqual([]);
  expect(normalizeBoard(withSections("x")).sections).toEqual([]);
  expect(normalizeBoard(withSections({ 0: sec("a") })).sections).toEqual([]);
  expect(normalizeBoard(withSections(null)).sections).toEqual([]);
});

test("normalizeBoard: a section with a non-string id, title, body or tone is dropped, the rest stay", () => {
  const bad = [sec("a", { title: 5 }), sec("b", { body: null }), sec("c", { id: 7 }), sec("d", { tone: {} }), "text", null, sec("keep")];
  expect(normalizeBoard(withSections(bad)).sections).toEqual([sec("keep")]);
});

test("normalizeBoard: sections_error passes through as a string and is dropped otherwise", () => {
  expect(normalizeBoard(withSections([], { sections_error: "too big" })).sections_error).toBe("too big");
  expect(normalizeBoard(withSections([], { sections_error: 3 })).sections_error).toBeUndefined();
});

test("normalizeBoard: a board with no worker-time block still loads, with an empty one", () => {
  const b = board([worker("N1")], []);
  expect(normalizeBoard({ ...b, trends: {} }).trends.worker_time).toEqual({ unit: "min", today: [] });
});

test("normalizeBoard pass-through pin: a null ci and a null merged_today (a failed GitHub read) stay null", () => {
  const b = board([worker("N1")]);
  const out = normalizeBoard({ ...b, ci: null, headline: { live: 1, cap: null, merged_today: null, needs_you: 0, blocked: 0 }, trends: {} });
  expect(out.ci).toBeNull();
  expect(out.headline.merged_today).toBeNull();
});

test("ciCount: a null ci (a failed open-PR read) reads null instead of throwing, a real ci reads its count", () => {
  const b = board([worker("N1")]);
  expect(ciCount({ ...b, ci: null }, "green")).toBeNull();
  expect(ciCount({ ...b, ci: { open: 3, green: 2, pending: 1, no_checks: 0, red: 0 } }, "green")).toBe(2);
  expect(ciCount({ ...b, ci: { open: 3, green: 2, pending: 1, no_checks: 0, red: 0 } }, "red")).toBe(0);
});

test("failKind: the class prefix picks the kind; a trajectory class is not a tool error and run_error reads other", () => {
  expect(failKind("denied/block-egress")).toBe("denial");
  expect(failKind("error/Bash")).toBe("error");
  expect(failKind("traj/red-before-green")).toBe("traj");
  expect(failKind("suite/test-board.sh")).toBe("suite");
  expect(failKind("blocked/-")).toBe("blocked");
  expect(failKind("run_error/timeout")).toBe("other");
  expect(failKind("unprefixed")).toBe("other");
});

test("briefNext: a new request clears the previous text and error", () => {
  const withText = briefNext(BRIEF_IDLE, { kind: "text", text: "old" });
  expect(withText.text).toBe("old");
  expect(briefNext(withText, { kind: "start" })).toEqual(BRIEF_IDLE);
  const withErr = briefNext(withText, { kind: "error", err: "boom" });
  expect(briefNext(withErr, { kind: "start" })).toEqual(BRIEF_IDLE);
});

const INCOMPLETE = { version: "", total: 0, doc: "", pline: "", state: "unavailable", reason: "incomplete", incoming_total: 0, incoming: [] };
const NON_MONOTONIC_QUEUE = {
  version: "v9", total: 12, doc: "chief-alpha", pline: "59e73a8a", state: "ok", reason: "", incoming_total: 4,
  incoming: [
    { n: 7, key: "ACME-300", priority: "Low", title: "z first <alpha> & <b>literal</b>" },
    { n: 2, key: "ACME-101", priority: "Highest", title: "a second" },
    { n: 9, key: "ACME-205", priority: "", title: "m third" },
    { n: 4, key: "ACME-150", priority: "High", title: "b fourth" },
  ],
};
const UNAVAILABLE = { version: "", total: 0, doc: "", pline: "", state: "unavailable", reason: "snapshot-stale", incoming_total: 0, incoming: [] };
const UNKNOWN = { version: "v9", total: 12, doc: "chief-alpha", pline: "59e73a8a", state: "unknown", reason: "", incoming_total: 0, incoming: [] };
const EMPTY_OK = { version: "v9", total: 5, doc: "chief-alpha", pline: "", state: "ok", reason: "", incoming_total: 0, incoming: [] };
const items = (count: number, first = 1) => Array.from({ length: count }, (_, i) => ({ n: first + i, key: `A-${first + i}`, priority: "High", title: "t" }));
const model = (queue: unknown) => normalizeBoard({ workers: [], needs_you: [], trends: {}, queue }).queue;
const view = (queue: unknown, err: string | null = null) => incomingQueueView(model(queue), err);

test("queue: non-monotonic order, the full-queue denominator and inert literal text survive intact", () => {
  expect(model(NON_MONOTONIC_QUEUE)!.incoming.map((r) => [r.n, r.key])).toEqual([[7, "ACME-300"], [2, "ACME-101"], [9, "ACME-205"], [4, "ACME-150"]]);
  const v = view(NON_MONOTONIC_QUEUE)!;
  expect(v.kind).toBe("ok");
  expect(v.rows.map((r) => r.line)).toEqual([
    "#7 of 12 · ACME-300 · Low · z first <alpha> & <b>literal</b>",
    "#2 of 12 · ACME-101 · Highest · a second",
    "#9 of 12 · ACME-205 · no priority · m third",
    "#4 of 12 · ACME-150 · High · b fourth",
  ]);
  expect(v.heading).toBe("Incoming, in queue order — v9, 12 numbered (Epics and Sub-tasks unnumbered), order of chief-alpha");
});

test("queue: priority is kept verbatim in the model and only the view falls back to `no priority`", () => {
  for (const [priority, stored, shown] of [["High", "High", "High"], ["", "", "no priority"], ["   ", "   ", "no priority"], ["no priority", "no priority", "no priority"], [undefined, "", "no priority"], [null, "", "no priority"]] as const) {
    const q = { ...NON_MONOTONIC_QUEUE, total: 1, incoming_total: 1, incoming: [{ n: 1, key: "A-1", priority, title: "t" }] };
    expect(model(q)!.incoming[0].priority).toBe(stored);
    expect((view(q) as any).rows[0].displayPriority).toBe(shown);
  }
  for (const priority of [42, {}, [], true]) {
    expect(model({ ...NON_MONOTONIC_QUEUE, total: 1, incoming_total: 1, incoming: [{ n: 1, key: "A-1", priority, title: "t" }] })).toEqual(INCOMPLETE);
  }
});

test("queue: an absent queue stays absent, a malformed one fails closed, and the raw queue never leaks", () => {
  expect("queue" in normalizeBoard({ workers: [], needs_you: [], trends: {} })).toBe(false);
  expect(incomingQueueView(undefined, null)).toBeNull();
  for (const bad of [null, "bad", 123, [], { state: "bogus" }]) expect(model(bad)).toEqual(INCOMPLETE);
  expect(normalizeBoard({ workers: [], needs_you: [], trends: {}, queue: { state: "bogus", leak: 1 } }).queue).toEqual(INCOMPLETE);
});

test("queue: a genuine empty queue is told apart from invalid counts and arrays", () => {
  for (const q of [EMPTY_OK, { ...EMPTY_OK, total: 0 }]) {
    expect(view(q)).toMatchObject({ kind: "ok", rows: [], emptyNote: "No incoming tickets in queue.", moreLine: null });
  }
  const ok = (o: Record<string, unknown>) => ({ ...NON_MONOTONIC_QUEUE, ...o });
  const invalid = [
    ok({ total: undefined }), ok({ incoming_total: undefined }), ok({ incoming_total: "4" }), ok({ incoming_total: null }), ok({ incoming_total: NaN }),
    ok({ incoming_total: Infinity }), ok({ incoming_total: 1.5 }), ok({ incoming_total: -1 }), ok({ total: 3 }), ok({ incoming: undefined }),
    ok({ incoming: null }), ok({ incoming: {} }), ok({ incoming: "x" }), ok({ incoming_total: 4, incoming: NON_MONOTONIC_QUEUE.incoming.slice(0, 2) }),
    ok({ total: 10, incoming_total: 2, incoming: items(3) }), ok({ total: 70, incoming_total: 55, incoming: items(56) }),
    ok({ total: 70, incoming_total: 60, incoming: items(3) }),
  ];
  for (const q of invalid) expect(model(q)).toEqual(INCOMPLETE);
});

test("queue: every bad item rejects the whole queue, and each valid counterpart passes", () => {
  const one = (item: unknown) => ({ ...NON_MONOTONIC_QUEUE, total: 3, incoming_total: 1, incoming: [item] });
  expect(model(one({ n: 3, key: "A-1", priority: "High", title: "t" }))!.state).toBe("ok");
  for (const item of [null, 5, "x", { n: undefined, key: "A-1", title: "t" }, { n: "1", key: "A-1", title: "t" }, { n: 1.5, key: "A-1", title: "t" }, { n: 0, key: "A-1", title: "t" },
    { n: -1, key: "A-1", title: "t" }, { n: 4, key: "A-1", title: "t" }, { n: 1, title: "t" }, { n: 1, key: "  ", title: "t" }, { n: 1, key: 7, title: "t" },
    { n: 1, key: "A-1" }, { n: 1, key: "A-1", title: null }, { n: 1, key: "A-1", title: 42 }, { n: 1, key: "A-1", title: {} }]) {
    expect(model(one(item)), JSON.stringify(item)).toEqual(INCOMPLETE);
  }
  const two = (a: object, b: object) => ({ ...NON_MONOTONIC_QUEUE, total: 5, incoming_total: 2, incoming: [a, b] });
  expect(model(two({ n: 1, key: "A-1", title: "t" }, { n: 2, key: "A-2", title: "t" }))!.state).toBe("ok");
  expect(model(two({ n: 1, key: "A-1", title: "t" }, { n: 1, key: "A-2", title: "t" }))).toEqual(INCOMPLETE);
  expect(model(two({ n: 1, key: "A-1", title: "t" }, { n: 2, key: "A-1", title: "t" }))).toEqual(INCOMPLETE);
});

test("queue: each state accepts only its canonical metadata and reason", () => {
  expect(view(UNKNOWN)).toMatchObject({ kind: "unknown", message: "incoming unknown: a worker or open-PR read failed", rows: [] });
  expect(view(UNAVAILABLE)).toMatchObject({ kind: "unavailable", message: "queue unavailable — snapshot-stale", rows: [], heading: "Incoming, in queue order" });
  for (const bad of [{ reason: "err" }, { reason: undefined }, { reason: null }, { reason: 42 }, { version: 1 }, { doc: null }, { pline: 0 }]) {
    expect(model({ ...NON_MONOTONIC_QUEUE, ...bad }), JSON.stringify(bad)).toEqual(INCOMPLETE);
  }
  for (const bad of [{ reason: "x" }, { reason: undefined }, { reason: null }, { reason: 42 }, { reason: {} }, { incoming: undefined }, { incoming: null }, { incoming: {} }, { incoming: "x" },
    { incoming: items(1) }, { incoming_total: 1 }, { total: undefined }, { total: -1 }, { total: 1.5 }, { version: 7 }, { doc: null }]) {
    expect(model({ ...UNKNOWN, ...bad }), JSON.stringify(bad)).toEqual(INCOMPLETE);
  }
  for (const bad of [{ reason: undefined }, { reason: null }, { reason: 42 }, { reason: {} }, { reason: "  " }, { version: undefined }, { doc: undefined }, { pline: undefined }, { total: undefined },
    { version: null }, { version: 123 }, { doc: null }, { pline: 0 }, { total: "0" }, { total: null }, { version: "v1" }, { doc: "d" }, { pline: "p" }, { total: 1 }, { incoming_total: 1 },
    { incoming: undefined }, { incoming: null }, { incoming: {} }, { incoming: items(1) }]) {
    expect(model({ ...UNAVAILABLE, ...bad }), JSON.stringify(bad)).toEqual(INCOMPLETE);
  }
  expect(view(INCOMPLETE)).toMatchObject({ kind: "unavailable", message: "queue unavailable — incomplete", rows: [] });
});

test("queue: a wire-capped 50 and an oversized 60 both show 50 rows and `+10 more incoming`, with the queue total as the row denominator", () => {
  for (const n of [50, 60]) {
    const q = { version: "v1", total: 70, doc: "d", pline: "", state: "ok", reason: "", incoming_total: 60, incoming: items(n) };
    expect(model(q)!.incoming).toHaveLength(n);
    const v = view(q) as any;
    expect(v.rows).toHaveLength(50);
    expect(v.rows[0].line).toBe("#1 of 70 · A-1 · High · t");
    expect(v.more).toBe(10);
    expect(v.moreLine).toBe("+10 more incoming: the full order is on the tracker page");
  }
});

test("queue: a failed poll hides stale rows with the error and the rows return once it clears", () => {
  expect(view(NON_MONOTONIC_QUEUE, "the board answered 503")).toMatchObject({ kind: "unavailable", message: "queue unavailable — the board answered 503", rows: [], heading: "Incoming, in queue order" });
  expect(incomingQueueView(undefined, "no handover doc for c")).toMatchObject({ kind: "unavailable", rows: [] });
  expect(view(NON_MONOTONIC_QUEUE, null)).toMatchObject({ kind: "ok" });
  expect((view(NON_MONOTONIC_QUEUE, null) as any).rows).toHaveLength(4);
});

test("IncomingQueue: rendered markup escapes title, priority, reason and doc; no HTML sink", () => {
  const r = Bun.spawnSync(["bun", "-e", `
    import { createElement } from "react";
    import { renderToStaticMarkup } from "react-dom/server";
    import { IncomingQueue } from "./src/Board";
    import { normalizeBoard } from "./src/board-model";
    const q = (o) => normalizeBoard({ workers: [], needs_you: [], trends: {}, queue: { version: "v1", total: 1, doc: "<i>d</i>", pline: "", state: "ok", reason: "", incoming_total: 1, incoming: [], ...o } }).queue;
    const h = (queue, boardError) => renderToStaticMarkup(createElement(IncomingQueue, { queue, boardError }));
    console.log(JSON.stringify([
      h(q({ incoming: [{ n: 1, key: "A-1", priority: "<b>P</b>", title: "<img src=x onerror=1>" }] })),
      h(q({ version: "", total: 0, doc: "", state: "unavailable", reason: "<script>x</script>", incoming_total: 0 })),
      h(q({ state: "unknown", incoming_total: 0 })),
      h(undefined),
      h(undefined, "<u>down</u>"),
    ]));
  `], { cwd: join(import.meta.dir, "../agui-web") });
  expect(r.exitCode, r.stderr.toString()).toBe(0);
  const [rows, unavail, unknown, none, failed] = JSON.parse(r.stdout.toString());
  expect(rows).not.toContain("<img");
  expect(rows).not.toContain("<b>P");
  expect(rows).not.toContain("<i>d");
  expect(rows).toContain("&lt;img src=x onerror=1&gt;");
  expect(rows).toContain("#1 of 1 · A-1 · &lt;b&gt;P&lt;/b&gt; · ");
  expect(unavail).not.toContain("<script>");
  expect(unavail).toContain("queue unavailable — &lt;script&gt;x&lt;/script&gt;");
  expect(unknown).toContain("incoming unknown: a worker or open-PR read failed");
  expect(none).toBe("");
  expect(failed).toContain("queue unavailable — &lt;u&gt;down&lt;/u&gt;");
});

const consoleRow = (name: string, startedAt: number): Row => ({ name, role: "console", state: "running", live: true, runtime: { startedAt, endedAt: null } } as Row);

test("12527: the board's chief is the one the selection names, else the registered T3 chief, else the newest live local console", () => {
  const rows = [consoleRow("old", 1), consoleRow("new", 9)];
  expect((fleetModel as any).boardChiefOf(rows, "chief-neon", null)).toBe("chief-neon");
  expect((fleetModel as any).boardChiefOf(rows, "chief-neon", "old")).toBe("old");
  expect((fleetModel as any).boardChiefOf(rows, null, null)).toBe("new");
  expect((fleetModel as any).boardChiefOf([], null, null)).toBeNull();
});

test("SectionsStrip: renders sections_error as escaped text next to the strip and omits it when absent", () => {
  const r = Bun.spawnSync(["bun", "-e", `
    import { createElement } from "react";
    import { renderToStaticMarkup } from "react-dom/server";
    import { SectionsStrip } from "./src/Board";
    const s = [{ id: "n1", title: "Note", body: "body", tone: "info" }];
    const h = (sections, error) => renderToStaticMarkup(createElement(SectionsStrip, { sections, error }));
    console.log(JSON.stringify([
      h([], "<img src=x onerror=1> bad json"),
      h(s, "truncated"),
      h([], undefined),
      h(s, undefined),
    ]));
  `], { cwd: join(import.meta.dir, "../agui-web") });
  expect(r.exitCode, r.stderr.toString()).toBe(0);
  const [errOnly, withNotes, empty, notesOnly] = JSON.parse(r.stdout.toString());
  expect(errOnly).toContain('role="status"');
  expect(errOnly).not.toContain("<img");
  expect(errOnly).toContain("&lt;img src=x onerror=1&gt; bad json");
  expect(withNotes).toContain("Chief notes (1)");
  expect(withNotes).toContain("truncated");
  expect(empty).toBe("");
  expect(notesOnly).toContain("Chief notes (1)");
  expect(notesOnly).not.toContain("bd-notes-err");
});
