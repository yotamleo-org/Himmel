// The Fleet page's board model: the join of himmel.board/1 workers to /api/agui/fleet rows, the drawer's keyboard
// reducer, the deep-link fragment, and the stage segments the drill-in strip draws.
import { test, expect } from "bun:test";
import { join } from "node:path";
import { applyKey, briefNext, BRIEF_IDLE, ciCount, failKind, incomingView, joinBoard, needsShown, normalizeBoard, openAt, parseView, STAGES, stageSegments, viewHash, type Board, type BoardWorker, type Drawer } from "../agui-web/src/board-model";
import type { Row } from "../agui-web/src/fleet-model";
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
  const j = joinBoard([], board([worker("a")], [{ worker: "a", verb: "go", action: "judge and GO PR #1", detail: "", command: "bash go.sh 1 abc", since: null }]));
  expect(j[0].need).toMatchObject({ verb: "go", command: "bash go.sh 1 abc" });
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
  const h = viewHash("tok", "chief-x", "trends", { worker: `${KP}-5-N1-x-2026-10-16`, stage: "ready" });
  expect(parseView(h)).toEqual({ tab: "trends", k: { worker: `${KP}-5-N1-x-2026-10-16`, stage: "ready" } });
  expect(parseView("#t=tok")).toEqual({ tab: "fleet", k: null });
  expect(parseView("#t=tok&k=s.a.nonsense")).toEqual({ tab: "fleet", k: null });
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
  const hop = (name: string, startedAt: number) => ({ ...row(name), runtime: { startedAt, endedAt: null, elapsedMs: 0 } }) as Row;
  const newer = hop(`${KP}-1-N7b-x-RESUME`, 2000), older = hop(`${KP}-1-N7-x`, 1000);
  expect(joinBoard([newer, older], board([worker("N7")]))[0].row?.name).toBe(newer.name);
  expect(joinBoard([older, newer], board([worker("N7")]))[0].row?.name).toBe(newer.name);
  const dead = { ...hop(`${PFX_H}-1-N7c-x-RESUME`, 3000), live: false } as Row;
  expect(joinBoard([older, dead], board([worker("N7")]))[0].row?.name).toBe(older.name);
});

test("needsShown: the needs-you list honours the rail's filters; with none every needing worker stays", () => {
  const need = (l: string) => ({ worker: l, verb: "go", action: "GO", detail: "", command: null, since: null });
  const rows = [{ ...row(`${KP}-1-N1-a`), lane: "claudex" } as Row, row(`${KP}-2-N2-b`)];
  const j = joinBoard(rows, board([worker("N1"), worker("N2"), worker("N3")], [need("N1"), need("N2"), need("N3")]));
  const none = { lanes: [], states: [], text: "" };
  expect(needsShown(j, rows, none).map((x) => x.worker.worker)).toEqual(["N1", "N2", "N3"]);
  expect(needsShown(j, rows, { ...none, lanes: ["native"] }).map((x) => x.worker.worker)).toEqual(["N2"]);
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

const inc = (n: number, key: string, priority: string, title: string) => ({ n, key, priority, title });
const queue = (o: Record<string, unknown> = {}) => ({ version: "v1.2", total: 3, doc: "chief-doc", pline: "", state: "ok", reason: "", incoming_total: 3, incoming: [], ...o });

test("incomingView: rows follow queue.incoming order, never the key order", () => {
  const v = incomingView(queue({ incoming: [inc(1, "ACME-9", "High", "nine"), inc(2, "ACME-2", "Low", "two"), inc(3, "ACME-5", "Medium", "five")] }));
  expect(v!.rows).toEqual(["#1 of 3 · ACME-9 · High · nine", "#2 of 3 · ACME-2 · Low · two", "#3 of 3 · ACME-5 · Medium · five"]);
  expect(v!.heading).toBe("Incoming, in queue order — v1.2 (3) · order of chief-doc");
});

test("incomingView: an empty or missing priority reads `no priority`, never blank", () => {
  const v = incomingView(queue({ incoming_total: 3, incoming: [inc(1, "A-1", "", "t"), { n: 2, key: "A-2", title: "u" }, inc(3, "A-3", "  ", "w")] }));
  expect(v!.rows).toEqual(["#1 of 3 · A-1 · no priority · t", "#2 of 3 · A-2 · no priority · u", "#3 of 3 · A-3 · no priority · w"]);
});

test("incomingView: row denominator is the full queue total; heading and +N use incoming_total", () => {
  const rows = Array.from({ length: 60 }, (_, i) => inc(i + 10, `A-${i}`, "High", "t"));
  const v = incomingView(queue({ total: 70, incoming_total: 60, incoming: rows }));
  expect(v!.rows[0]).toBe("#10 of 70 · A-0 · High · t");
  expect(v!.heading).toContain("(60)");
  expect(v!.more).toBe("+10 more incoming");
  expect(incomingView(queue({ total: 10, incoming_total: 2, incoming: [inc(10, "A-1", "High", "t")] }))!.rows).toEqual(["#10 of 10 · A-1 · High · t"]);
});

test("incomingView: unknown owners show a notice and no rows; unavailable names its reason", () => {
  expect(incomingView(queue({ state: "unknown", incoming: [inc(1, "A-1", "High", "t")] }))).toMatchObject({ notice: "incoming unknown: a worker or open-PR read failed", rows: [] });
  expect(incomingView(queue({ state: "unavailable", reason: "tick", incoming: [] }))).toMatchObject({ notice: "queue unavailable — tick", rows: [] });
});

test("incomingView: at most 50 rows, then `+N more incoming`; no queue draws nothing", () => {
  const rows = Array.from({ length: 60 }, (_, i) => inc(i + 1, `A-${i + 1}`, "High", "t"));
  const v = incomingView(queue({ incoming_total: 60, incoming: rows }));
  expect(v!.rows).toHaveLength(50);
  expect(v!.more).toBe("+10 more incoming");
  expect(incomingView(queue({ incoming_total: 60, incoming: rows.slice(0, 50) }))!.more).toBe("+10 more incoming");
  expect(incomingView(queue({ incoming_total: 0, incoming: [] }))).toMatchObject({ rows: [], more: null, notice: null });
  expect(incomingView(undefined)).toBeNull();
  expect(incomingView("junk")).toBeNull();
});

test("normalizeBoard: queue passes through unchanged, in file order", () => {
  const q = queue({ incoming: [inc(2, "Z-2", "High", "b"), inc(1, "A-1", "Low", "a")], incoming_total: 2 });
  expect(normalizeBoard({ workers: [], needs_you: [], trends: {}, queue: q }).queue).toEqual(q as any);
});

test("IncomingQueue: rendered markup escapes title, priority, reason and doc; no HTML sink", () => {
  const r = Bun.spawnSync(["bun", "-e", `
    import { createElement } from "react";
    import { renderToStaticMarkup } from "react-dom/server";
    import { IncomingQueue } from "./src/Board";
    const q = (o) => ({ version: "v1", total: 1, doc: "<i>d</i>", pline: "", state: "ok", reason: "", incoming_total: 1, incoming: [], ...o });
    const h = (queue) => renderToStaticMarkup(createElement(IncomingQueue, { queue }));
    console.log(JSON.stringify([
      h(q({ incoming: [{ n: 1, key: "A-1", priority: "<b>P</b>", title: "<img src=x onerror=1>" }] })),
      h(q({ state: "unavailable", reason: "<script>x</script>" })),
      h(q({ state: "unknown" })),
      h(undefined),
    ]));
  `], { cwd: join(import.meta.dir, "../agui-web") });
  expect(r.exitCode, r.stderr.toString()).toBe(0);
  const [rows, unavail, unknown, none] = JSON.parse(r.stdout.toString());
  expect(rows).not.toContain("<img");
  expect(rows).not.toContain("<b>P");
  expect(rows).not.toContain("<i>d");
  expect(rows).toContain("&lt;img src=x onerror=1&gt;");
  expect(rows).toContain("#1 of 1 · A-1 · &lt;b&gt;P&lt;/b&gt; · ");
  expect(unavail).not.toContain("<script>");
  expect(unavail).toContain("queue unavailable — &lt;script&gt;x&lt;/script&gt;");
  expect(unknown).toContain("incoming unknown: a worker or open-PR read failed");
  expect(none).toBe("");
});
