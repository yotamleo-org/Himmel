// the fleet page's sections (needs attention, orphans, running per live chief, finished), their order,
// worker and chief chains, the filters, and the short names, over plain rows: the model is dependency-free, so this runs
// without an install.
import { expect, test } from "bun:test";
import * as nav from "../public/nav.js";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { chainKey, chiefCounts, chiefOf, cloudPhase, consoleGroups, filterCount, fleetSections, laneOf, NO_FILTERS, orphanReason, shortName, siblingOrder } from "../agui-web/src/fleet-model";

const row = (name: string, role: string, console: string | null, extra: any = {}) => ({
  name, role, console, parent: console, live: true, lock: "unknown", lane: "native",
  state: "idle", run: `run-${name}`, pid: 1, model: null, ticket: null, pr: null,
  activity: null, lastEventAt: null, agents: [], subagents: { total: 0, running: 0 },
  failures: 0, usage: null, runtime: null, cloud: null, predecessor: null, ...extra,
});
const at = (t: number) => ({ activity: { tool: "Bash", summary: "x", at: t } });
const fill = (f: number) => ({ usage: { calls: 1, input: 0, output: 0, cacheRead: 0, cacheCreate: 0, costEq: 0, resident: 0, ceiling: 200000, ceilingFrom: "autocompact", fill: f } });
const cloud = (phase: string, extra: any = {}) => ({ pid: null, run: null, lane: "cloud", cloud: { phase, url: null }, ...extra });

const BU = "HIMMEL-nextleg-2026-10-08BU-roadmap-chief";
const BT = "HIMMEL-nextleg-2026-10-08BT-roadmap-chief";
const BS = "HIMMEL-nextleg-2026-10-08BS-roadmap-chief";
const rows: any[] = [
  row(BU, "console", BU, { state: "running", predecessor: BT, ...at(50) }),
  row(BT, "console", BT, { state: "wrapped", live: false, lock: "released", predecessor: BS }),
  row(BS, "console", BS, { state: "unknown", live: false, pid: null, run: null }),
  row("idle-old", "worker", BU, { ...at(10) }),
  row("idle-new", "worker", BU, { ...at(40) }),
  row("waiting", "worker", BU, { state: "waiting for GO", ...at(5) }),
  row("running-old", "worker", BU, { state: "running", ...at(20) }),
  row("running-new", "worker", BU, { state: "running", ...at(30), ...fill(93) }),
  row("blocked", "worker", BU, { state: "idle", marker: "BLOCKED", ...at(1) }),
  row("cloud-ACME-1", "cloud", BU, cloud("done", { state: "idle", pr: 11 })),
  row("cloud-ACME-2", "cloud", BT, cloud("done", { state: "idle" })),
  row("cloud-ACME-3", "cloud", BU, cloud("unknown", { state: "unknown" })),
  row("cloud-ACME-4", "cloud", BU, cloud("working", { state: "running" })),
  row("wrapped-worker", "worker", BU, { state: "wrapped", live: false, marker: "WRAPPED", runtime: { startedAt: 0, endedAt: 100, elapsedMs: 100 } }),
  row("orphan-worker", "worker", "gone-chief", { state: "running", ...at(3) }),
  row("scratch-session", "interactive", null, { state: "idle", ...at(4) }),
];

test("running: one group per live console, siblings by state rank then recency; orphans are not running rows", () => {
  const s = fleetSections(rows);
  expect(s.running.map((g) => g.console?.name ?? null)).toEqual([BU, null]);
  expect(s.running[0].rows.map((r) => r.name)).toEqual([
    "running-new", "running-old", "cloud-ACME-4", "waiting", "idle-new", "idle-old", "blocked", "cloud-ACME-1", "cloud-ACME-3",
  ]);
  expect(s.running[1].rows.map((r) => r.name)).toEqual(["scratch-session"]);
});

test("orphans: live sessions no live console watches, with their reason; a cloud session never is one", () => {
  const s = fleetSections(rows);
  expect(s.orphans.map((o) => [o.row.name, o.why])).toEqual([["orphan-worker", "chief process gone"]]);
  expect(orphanReason(rows.find((r) => r.name === "cloud-ACME-1"), rows)).toBeNull();
  expect(orphanReason(rows.find((r) => r.name === "scratch-session"), rows)).toBeNull();
});

test("finished: wrapped and dead chiefs fold into one chain, wrapped workers, cloud rows under a finished console", () => {
  const s = fleetSections(rows);
  expect(s.finished.map((e) => [e.row.name, e.hops.map((h) => h.name)])).toEqual([
    ["wrapped-worker", []],
    ["cloud-ACME-2", []],
    [BT, [BS]],
  ]);
});

test("needs attention: BLOCKED/FINDING, then context at 85 % or more, then a CLOUD-DONE PR awaiting its shepherd", () => {
  const s = fleetSections(rows);
  expect(s.attention.chief.map((a) => [a.row.name, a.why])).toEqual([
    ["blocked", "BLOCKED"],
    ["running-new", "context 93%"],
    ["cloud-ACME-1", "CLOUD-DONE · awaiting shepherd · PR 11"],
  ]);
});

test("attention owners: a cloud question is operator-owned; context and an unshepherded PR are chief-owned exactly once", () => {
  const sessions = [
    row(BU, "console", BU),
    row("cloud-question", "cloud", BU, cloud("blocked", { ...fill(90), pr: 12 })),
    row("context-90", "worker", BU, fill(90)),
    row("cloud-done", "cloud", BU, cloud("done", { pr: 13 })),
  ];
  const s = fleetSections(sessions);
  expect(s.attention).toEqual({
    operator: [{ row: sessions[1], why: "CLOUD-BLOCKED · a question on the PR · PR 12" }],
    chief: [
      { row: sessions[2], why: "context 90%" },
      { row: sessions[3], why: "CLOUD-DONE · awaiting shepherd · PR 13" },
    ],
  });
  const attention = [...s.attention.operator, ...s.attention.chief];
  expect(new Set(attention.map((a) => a.row.name)).size).toBe(attention.length);
  expect(s.counts.attention).toBe(s.attention.operator.length + s.attention.chief.length);
  expect(fleetSections(sessions, null, { lanes: [], states: ["attention"], text: "" }).counts.shown).toBe(3);
});

test("a cloud session with a live shepherd is shepherded, not awaiting one; its shepherd sorts under it", () => {
  const withShepherd = [...rows, row("ACME-1-N1-shepherd-2026-10-08", "worker", BU, { parent: "cloud-ACME-1", ticket: "ACME-1", state: "running", ...at(2) })];
  const s = fleetSections(withShepherd);
  expect(s.attention.chief.map((a) => a.row.name)).not.toContain("cloud-ACME-1");
  expect(cloudPhase(withShepherd.find((r) => r.name === "cloud-ACME-1"), withShepherd)).toBe("shepherded");
  expect(cloudPhase(rows.find((r) => r.name === "cloud-ACME-1"), rows)).toBe("CLOUD-DONE");
  expect(cloudPhase(rows.find((r) => r.name === "cloud-ACME-4"), rows)).toBe("working");
  expect(s.running[0].rows.map((r) => r.name)).toContain("ACME-1-N1-shepherd-2026-10-08");
});

test("counts: running and waiting are by state; orphaned counts session and process orphans", () => {
  const s = fleetSections(rows, null, NO_FILTERS, [{ pid: 7, owner: "orphan", ageMin: 45 }]);
  expect(s.counts).toEqual({ running: 4, waiting: 1, attention: 3, orphaned: 2, finished: 3, shown: 16, live: 12, total: 16 });
  expect(s.processOrphans).toEqual([{ pid: 7, owner: "orphan", ageMin: 45 }]);
});

test("waits: a long-lived wait is its own list, never counted as an orphan; a stuck wrapper is an orphan row", () => {
  const procs = [{ pid: 7, owner: "idle-new", ageMin: 45, kind: "wait" as const }, { pid: 8, owner: "idle-new", ageMin: 90, kind: "stuck" as const }, { pid: 9, owner: "orphan", ageMin: 31, kind: "orphan" as const }];
  const s = fleetSections(rows, null, NO_FILTERS, procs);
  expect(s.waits.map((p) => p.pid)).toEqual([7]);
  expect(s.processOrphans.map((p) => p.pid)).toEqual([8, 9]);
  expect(s.counts.orphaned).toBe(s.orphans.length + 2);
  const orphaned = { lanes: [], states: ["orphaned"], text: "" };
  expect(fleetSections(rows, null, orphaned, procs).waits).toEqual([]);
  expect(filterCount(rows, orphaned, procs)).toBe(filterCount(rows, orphaned, []) + 2);
});

test("a wrapper a T3 thread owns is neither an orphan nor a wait: it is in no section's process list and never counted", () => {
  const procs = [{ pid: 7, owner: "orphan", ageMin: 45, kind: "t3" as const, thread: "t-run" }, { pid: 9, owner: "orphan", ageMin: 31, kind: "orphan" as const }];
  const s = fleetSections(rows, null, NO_FILTERS, procs);
  expect(s.processOrphans.map((p) => p.pid)).toEqual([9]);
  expect(s.waits).toEqual([]);
  expect(s.counts.orphaned).toBe(s.orphans.length + 1);
  const orphaned = { lanes: [], states: ["orphaned"], text: "" };
  expect(filterCount(rows, orphaned, procs)).toBe(filterCount(rows, orphaned, []) + 1);
});

test("a console filter scopes every section, and its process orphans, to that console", () => {
  const procs = [{ pid: 7, owner: "idle-new", ageMin: 45 }, { pid: 8, owner: "orphan", ageMin: 90 }, { pid: 9, owner: "elsewhere", ageMin: 31 }];
  const s = fleetSections(rows, BT, NO_FILTERS, procs);
  expect(s.running).toEqual([]);
  expect(s.attention).toEqual({ operator: [], chief: [] });
  expect(s.finished.map((e) => e.row.name)).toEqual(["cloud-ACME-2", BT]);
  expect(fleetSections(rows, BU, NO_FILTERS, procs).processOrphans.map((p) => p.pid)).toEqual([7, 8]);
});

test("a worker whose recorded chief wrapped sits under the live successor, never in Orphans or Other sessions", () => {
  const KA = "HIMMEL-nextleg-2026-10-30KA-roadmap-chief", KB = "HIMMEL-nextleg-2026-10-30KB-roadmap-chief";
  const inherited: any[] = [
    row(KA, "console", KA, { state: "wrapped", live: false, lock: "released" }),
    row(KB, "console", KB, { state: "running", predecessor: KA, ...at(9) }),
    row("N4102", "worker", KA, { state: "running", ...at(8) }),
  ];
  const s = fleetSections(inherited);
  expect(s.running.map((g) => [g.console?.name ?? null, g.rows.map((r) => r.name)])).toEqual([[KB, ["N4102"]]]);
  expect(s.orphans).toEqual([]);
  expect(orphanReason(inherited[2], inherited)).toBeNull();
  const alone = [inherited[0], inherited[2]];
  expect(fleetSections(alone).orphans.map((o) => o.row.name)).toEqual(["N4102"]);
  expect(fleetSections(inherited, KB).running[0].rows.map((r) => r.name)).toEqual(["N4102"]);
  const K1 = "k1-chief", K2 = "k2-chief", K3 = "k3-chief";
  const forked: any[] = [
    row(KA, "console", KA, { state: "wrapped", live: false, lock: "released" }),
    row(K1, "console", K1, { state: "wrapped", live: false, lock: "released", predecessor: KA }),
    row(K2, "console", K2, { state: "wrapped", live: false, lock: "released", predecessor: KA }),
    row(K3, "console", K3, { state: "running", predecessor: K2, ...at(9) }),
    row("N4103", "worker", KA, { state: "running", ...at(8) }),
  ];
  expect(chiefOf(forked[4], forked)).toBe(K3);
});

test("a cadence session is a Cadences row with its id, never in Other sessions", () => {
  const withCadence: any[] = [...rows, row("luna-fb", "interactive", null, { cadence: "luna-fb", state: "running", ...at(6) })];
  const s = fleetSections(withCadence);
  expect(s.cadences.map((r) => r.name)).toEqual(["luna-fb"]);
  expect(s.running.flatMap((g) => g.rows).map((r) => r.name)).not.toContain("luna-fb");
  expect(s.running[1].rows.map((r) => r.name)).toEqual(["scratch-session"]);
  expect(fleetSections(rows).cadences).toEqual([]);
  const KB = "HIMMEL-nextleg-2026-10-30KB-roadmap-chief";
  const underChief: any[] = [row(KB, "console", KB, { state: "running", ...at(9) }), row("qmd-cadence", "interactive", KB, { cadence: "qmd", state: "running", ...at(6) })];
  const u = fleetSections(underChief);
  expect(u.cadences.map((r) => r.name)).toEqual(["qmd-cadence"]);
  expect(u.running.flatMap((g) => g.rows)).toEqual([]);
  expect(u.counts.live).toBe(2);
  expect(consoleGroups(underChief)[0].rows).toEqual([]);
});

test("filters: lane, state and text narrow every section; the counts say how many are shown", () => {
  expect(fleetSections(rows, null, { lanes: ["cloud"], states: [], text: "" }).running[0].rows.map((r) => r.name))
    .toEqual(["cloud-ACME-4", "cloud-ACME-1", "cloud-ACME-3"]);
  const attention = fleetSections(rows, null, { lanes: [], states: ["attention"], text: "" });
  expect(attention.running.flatMap((g) => g.rows.map((r) => r.name)).sort()).toEqual(["blocked", "cloud-ACME-1", "running-new"]);
  expect(attention.finished).toEqual([]);
  const orphaned = fleetSections(rows, null, { lanes: [], states: ["orphaned"], text: "" });
  expect(orphaned.orphans.map((o) => o.row.name)).toEqual(["orphan-worker"]);
  expect(orphaned.running).toEqual([]);
  expect(fleetSections(rows, null, { lanes: [], states: [], text: "IDLE-N" }).running.flatMap((g) => g.rows.map((r) => r.name))).toEqual(["idle-new"]);
  expect(laneOf(rows.find((r) => r.name === "cloud-ACME-4"))).toBe("cloud");
});

test("worker chains: the live hop carries its finished hops, which leave the Finished list", () => {
  const chain = [
    row(BU, "console", BU, { state: "running" }),
    row("ACME-4904-N1494-api-lane-core-2026-10-08", "worker", BU, { state: "wrapped", live: false, runtime: { startedAt: 0, endedAt: 10, elapsedMs: 10 } }),
    row("ACME-4904-N1494b-api-lane-core-2026-10-08", "worker", BU, { state: "wrapped", live: false, runtime: { startedAt: 11, endedAt: 20, elapsedMs: 9 } }),
    row("ACME-4904-N1494b-api-lane-core-2026-10-08-RESUME", "worker", BU, { state: "running" }),
    row("ACME-4910-N1495-dotenv-allowlist-2026-10-08", "worker", BU, { state: "wrapped", live: false, runtime: { startedAt: 0, endedAt: 30, elapsedMs: 30 } }),
    row("ACME-4910-N1495b-dotenv-allowlist-2026-10-08", "worker", BU, { state: "wrapped", live: false, runtime: { startedAt: 31, endedAt: 40, elapsedMs: 9 } }),
  ];
  const s = fleetSections(chain);
  const live = "ACME-4904-N1494b-api-lane-core-2026-10-08-RESUME";
  expect(s.hops[live].map((r) => r.name)).toEqual(["ACME-4904-N1494-api-lane-core-2026-10-08", "ACME-4904-N1494b-api-lane-core-2026-10-08"]);
  expect(s.finished.map((e) => [e.row.name, e.hops.map((h) => h.name)])).toEqual([
    ["ACME-4910-N1495b-dotenv-allowlist-2026-10-08", ["ACME-4910-N1495-dotenv-allowlist-2026-10-08"]],
  ]);
  expect(chainKey(live)).toBe("ACME-4904-N1494");
  expect(chainKey("scratch-session")).toBeNull();
});

test("filters apply to every section alike: a hidden live hop leaves its finished hops in Finished; process orphans follow lane and text", () => {
  const chain = [
    row(BU, "console", BU, { state: "running" }),
    row("ACME-4904-N1494-api-lane-core-2026-10-08", "worker", BU, { state: "wrapped", live: false }),
    row("ACME-4904-N1494b-api-lane-core-2026-10-08-RESUME", "worker", BU, { state: "running" }),
  ];
  const s = fleetSections(chain, null, { lanes: [], states: [], text: "N1494-api" });
  expect(s.running).toEqual([]);
  expect(s.finished.map((e) => e.row.name)).toEqual(["ACME-4904-N1494-api-lane-core-2026-10-08"]);

  const procs = [{ pid: 7, owner: "running-old", ageMin: 45 }, { pid: 8, owner: "orphan", ageMin: 90 }, { pid: 9, owner: "idle-new", ageMin: 31 }];
  expect(fleetSections(rows, null, { lanes: ["native"], states: [], text: "" }, procs).processOrphans.map((p) => p.pid)).toEqual([7, 9]);
  expect(fleetSections(rows, null, { lanes: [], states: [], text: "idle-n" }, procs).processOrphans.map((p) => p.pid)).toEqual([9]);
  expect(fleetSections(rows, null, { lanes: [], states: [], text: "8" }, procs).processOrphans.map((p) => p.pid)).toEqual([8]);
});

test("an orphan's own alarm (BLOCKED, high context) still reaches Needs attention, beside its Orphans row", () => {
  const withAlarm = rows.map((r) => (r.name === "orphan-worker" ? { ...r, marker: "BLOCKED" } : r));
  const s = fleetSections(withAlarm);
  expect(s.attention.chief.map((a) => [a.row.name, a.why])).toContainEqual(["orphan-worker", "BLOCKED"]);
  expect(s.orphans.map((o) => o.row.name)).toEqual(["orphan-worker"]);
});

test("a filter chip's badge counts exactly what that filter shows: idle chiefs and idle orphans included", () => {
  const idle = rows.map((r) => (r.name === BU ? { ...r, state: "idle" } : r.name === "orphan-worker" ? { ...r, state: "idle" } : r));
  const shownBy = (states: string[]) => fleetSections(idle, null, { lanes: [], states, text: "" });
  expect(filterCount(idle, { lanes: [], states: ["idle"], text: "" })).toBe(shownBy(["idle"]).counts.shown);
  expect(filterCount(idle, { lanes: [], states: ["idle"], text: "" })).toBe(8);
  expect(filterCount(rows, { lanes: [], states: ["orphaned"], text: "" }, [{ pid: 7, owner: "orphan", ageMin: 45 }])).toBe(2);
});

test("a lane chip counts the live sessions it shows, never the finished ones folded under Finished", () => {
  const done = [BT, BS].flatMap((c) => [1, 2].map((i) => row(`cloud-${c}-${i}`, "cloud", c, cloud("done", { state: "idle" }))));
  const only = [row(BT, "console", BT, { state: "wrapped", live: false, lock: "released" }), row(BS, "console", BS, { state: "wrapped", live: false, lock: "released" }), ...done];
  const f = { lanes: ["cloud"], states: [], text: "" };
  const s = fleetSections(only, null, f);
  expect(s.running.flatMap((g) => g.rows)).toHaveLength(0);
  expect(filterCount(only, f)).toBe(0);
  const live = [...only, row(BU, "console", BU, { state: "running" }), row("cloud-live", "cloud", BU, cloud("working", { state: "running" }))];
  expect(filterCount(live, f)).toBe(fleetSections(live, null, f).running.flatMap((g) => g.rows).length);
  expect(filterCount(live, f)).toBe(1);
});

test("sibling order: running, waiting, idle, unknown; newest first; then name", () => {
  const order = [row("u", "worker", BU, { state: "unknown" }), row("b", "worker", BU), row("a", "worker", BU), row("w", "worker", BU, { state: "waiting for GO" })];
  expect(order.sort(siblingOrder as any).map((r) => r.name)).toEqual(["w", "a", "b", "u"]);
});

test("short names drop the ticket and date: a worker keeps its id and slug, a console its sequence", () => {
  expect(shortName("ACME-4912-N1497-sandbox-runner-2026-10-08")).toBe("N1497 sandbox-runner");
  expect(shortName("ACME-4904-N1494b-api-lane-core-2026-10-08-RESUME")).toBe("N1494b api-lane-core (resume)");
  expect(shortName("ACME-4643-N1466b-backend-tier-live-connector-RESUME")).toBe("N1466b backend-tier-live-connector (resume)");
  expect(shortName(BU)).toBe("BU-roadmap-chief");
  expect(shortName("cloud-ACME-4728")).toBe("cloud-ACME-4728");
  expect(shortName("scratch-session")).toBe("scratch-session");
});

test("a chief's header counts are fleetSections' counts for it: one running and one waiting for GO", () => {
  const C = "HIMMEL-nextleg-2026-11-04QM-roadmap-chief";
  const mine = [row(C, "console", C, { state: "idle" }), row("run-w", "worker", C, { state: "running" }), row("go-w", "worker", C, { state: "waiting for GO" })];
  const c = fleetSections(mine, C, NO_FILTERS, []).counts;
  expect(chiefCounts(mine, C, [])).toEqual({ running: c.running, go: c.waiting, attention: c.attention, orphaned: c.orphaned });
  expect(chiefCounts(mine, C, [])).toEqual({ running: 1, go: 1, attention: 0, orphaned: 0 });
});

test("a process orphan with no owner is in no chief's header count, one owned by a chief only in its own", () => {
  const A = "HIMMEL-nextleg-2026-11-04QM-roadmap-chief";
  const B = "HIMMEL-nextleg-2026-11-04QN-roadmap-chief";
  const rows = [row(A, "console", A, { state: "idle" }), row(B, "console", B, { state: "idle" }), row("a-w", "worker", A, { state: "running" })];
  const procs = [{ pid: 7, owner: "orphan", ageMin: 45 }, { pid: 8, owner: "a-w", ageMin: 31 }];
  expect(chiefCounts(rows, A, procs).orphaned).toBe(1);
  expect(chiefCounts(rows, B, procs).orphaned).toBe(0);
});

test("the AG-UI rail list hides Board with no readable tracker, exactly as navLinks does", () => {
  const ids = (sources?: string[]) => (nav as any).railItems("fleet", sources);
  expect(ids([])).not.toContain("board");
  expect(ids([])).toEqual((nav as any).navLinks({ here: "agui", token: "a".repeat(64), current: "fleet", run: null, sources: [] }).map((l: any) => l.id));
  expect(ids(["jira"])).toContain("board");
  expect(ids(undefined)).toContain("board");
});

test("the Running heading count is the number of running session rows, the same number the status line says", () => {
  const C = "HIMMEL-nextleg-2026-11-06TA-roadmap-chief";
  const mine = [row(C, "console", C, { state: "idle" }), row("run-a", "worker", C, { state: "running" }), row("run-b", "worker", C, { state: "running" })];
  const s = fleetSections(mine, null, NO_FILTERS, []);
  const src = readFileSync(join(import.meta.dir, "../agui-web/src/Fleet.tsx"), "utf8");
  const expr = src.match(/<Section id="running" title="Running" count=\{(.*?)\} initial/)![1];
  const heading = new Function("s", `return ${expr};`)(s);
  expect(s.counts.running).toBe(2);
  expect(heading).toBe(s.counts.running);
});

test("a saved fleet filter naming the retired claudex lane is dropped on load, a valid lane is kept", async () => {
  const { readFilters } = await import("../agui-web/src/Fleet");
  const g = globalThis as any;
  const real = g.localStorage;
  const load = (saved: unknown) => {
    g.localStorage = { getItem: () => JSON.stringify(saved) };
    return readFilters();
  };
  try {
    expect(load({ lanes: ["claudex"], states: [], text: "", finished: false }).lanes).toEqual([]);
    expect(load({ lanes: ["claudex", "native"], states: [], text: "", finished: false }).lanes).toEqual(["native"]);
    expect(load({ lanes: ["native"], states: [], text: "", finished: false }).lanes).toEqual(["native"]);
  } finally {
    g.localStorage = real;
  }
});
