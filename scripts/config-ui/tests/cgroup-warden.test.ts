import { describe, expect, spyOn, test } from "bun:test";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import cgroup from "../../himmelctl/lib/cgroup.js";
import { homeGrants, keptFleet, main, sliceCaps, tick, type Options } from "../../station-ops/cgroup-warden";
import { closeT3Stores, t3Owners } from "../agui/fleet";
import { baseWorld, CHIEF, writeHost } from "./fixtures/fleet-owned/world";

const G = 1024 ** 3;
const M = 1024 ** 2;
const FLEET = JSON.parse(readFileSync(join(import.meta.dir, "fixtures", "agui", "cgroup-warden-fleet.json"), "utf8"));

const SCOPES: Record<string, number[]> = {
  "t3code-claude-c1.scope": [1101, 1102],
  "t3code-claude-s1.scope": [1201],
  "t3code-claude-b1.scope": [1301, 1302],
  "t3code-claude-j1.scope": [1401],
  "t3code-claude-o1.scope": [1501],
  "t3code-claude-m1.scope": [1601],
  "t3code-claude-r1.scope": [1701],
  "t3code-codex-sh.scope": [1801, 1802],
  "t3code-claude-big.scope": [1901],
  "t3code-acp-1.scope": [2001],
  "t3code-claude-none.scope": [9999],
};

type BoxOpts = { batch?: boolean; homes?: Record<string, string[]>; observe?: boolean; chiefs?: unknown; usage?: Record<string, [number, number]> };

function box(opts: BoxOpts = {}) {
  const dir = mkdtempSync(join(tmpdir(), "warden-"));
  const root = join(dir, "cg");
  const agents = join(root, "app.slice", "app-t3code.slice", "app-t3code-agents.slice");
  const homes = opts.homes ?? { aa: Object.keys(SCOPES) };
  const where: Record<string, string> = { "app-t3code.slice": join(root, "app.slice", "app-t3code.slice") };
  for (const [h, units] of Object.entries(homes)) {
    const slice = join(agents, `app-t3code-agents-${h}.slice`);
    mkdirSync(slice, { recursive: true });
    writeFileSync(join(slice, "memory.low"), "0\n");
    where[`app-t3code-agents-${h}.slice`] = slice;
    for (const u of units) {
      const d = join(slice, u);
      mkdirSync(d, { recursive: true });
      const [cur, swap] = opts.usage?.[u] ?? [G, 0];
      for (const [f, v] of [["memory.current", cur], ["memory.swap.current", swap], ["memory.max", "max"], ["memory.low", 0]] as const) writeFileSync(join(d, f), `${v}\n`);
      writeFileSync(join(d, "cgroup.procs"), `${SCOPES[u].join("\n")}\n`);
      where[u] = d;
    }
  }
  if (opts.batch) {
    where["himmel-batch.slice"] = join(root, "himmel.slice", "himmel-batch.slice");
    mkdirSync(where["himmel-batch.slice"], { recursive: true });
  }
  mkdirSync(join(dir, ".himmel", "state", "cp"), { recursive: true });
  const chiefs = opts.chiefs === undefined ? { v: 1, chiefs: { x: { threadId: "fx-registry", state: "active" } }, epochs: {} } : opts.chiefs;
  if (chiefs !== null) writeFileSync(join(dir, ".himmel", "state", "cp", "chief-target.json"), typeof chiefs === "string" ? chiefs : JSON.stringify(chiefs));
  if (opts.observe) writeFileSync(join(dir, ".himmel", "state", "cgroup-warden.observe"), "");
  const calls: string[][] = [];
  const adj: Record<number, string> = {};
  const o: Options = {
    env: { HOME: dir },
    cgroupRoot: root,
    host: { mem: 46 * G },
    fleet: async () => FLEET,
    systemctl: (args) => {
      calls.push(args);
      const [unit, ...props] = args.slice(args.indexOf("--runtime") + 1);
      for (const p of props) {
        const [k, v] = p.split("=");
        if (k === "MemoryMax") writeFileSync(join(where[unit], "memory.max"), `${v === "infinity" ? "max" : v}\n`);
        if (k === "MemoryHigh" && unit.endsWith(".slice")) writeFileSync(join(where[unit], "memory.high"), `${v}\n`);
        if (k === "CPUWeight" && unit.endsWith(".slice")) writeFileSync(join(where[unit], "cpu.weight"), `${v === "idle" ? 0 : v}\n`);
        if (v === "idle") writeFileSync(join(where[unit], "cpu.idle"), "1\n");
        if (k === "IOWeight") writeFileSync(join(where[unit], "io.weight"), `default ${v}\n`);
        if (k === "CPUQuota") writeFileSync(join(where[unit], "cpu.max"), `${v ? Number(v.slice(0, -1)) * 1000 : "max"} 100000\n`);
        if (k === "MemoryLow") writeFileSync(join(where[unit], "memory.low"), `${v}\n`);
      }
      return true;
    },
    setOomAdj: (pid, v) => { adj[pid] = v; },
    journal: () => [],
  };
  const read = (f: string) => readFileSync(join(dir, ".himmel", f), "utf8");
  const rows = (f: string) => read(f).trim().split("\n").map((l) => JSON.parse(l));
  return { dir, calls, adj, o, read, rows, at: (u: string) => where[u] };
}

const propsOf = (b: ReturnType<typeof box>, unit: string) => {
  const out: Record<string, string> = {};
  for (const c of b.calls) if (c.includes(unit)) for (const p of c.slice(c.indexOf(unit) + 1)) out[p.split("=")[0]] = p.split("=")[1];
  return out;
};
const CAPPED = ["t3code-claude-b1.scope", "t3code-claude-j1.scope", "t3code-claude-big.scope", "t3code-claude-o1.scope"];
const CHIEFS = ["t3code-claude-c1.scope", "t3code-claude-s1.scope", "t3code-claude-r1.scope"];
const UNTOUCHED = ["t3code-claude-m1.scope", "t3code-codex-sh.scope", "t3code-acp-1.scope", "t3code-claude-none.scope"];
const WORKER = { MemoryHigh: `${12 * G}`, MemoryMax: `${16 * G}`, MemorySwapMax: `${2 * G}`, CPUWeight: "30" };

describe("cgroup warden", () => {
  test("observe mode applies no caps, protects chiefs and writes classes.json", async () => {
    const b = box({ observe: true });
    await tick(b.o);
    expect(b.calls.flat().filter((a) => /^Memory(Max|High|SwapMax)=|^CPUWeight=/.test(a))).toEqual([]);
    expect(b.adj).toEqual({});
    for (const u of CHIEFS) expect(Number(propsOf(b, u).MemoryLow)).toBeGreaterThan(0);
    const classes = JSON.parse(b.read("state/cgroup-warden/classes.json"));
    expect(classes["t3code-claude-b1.scope"]).toBe("worker");
    expect(classes["t3code-claude-c1.scope"]).toBe("chief");
    expect(classes["t3code-claude-o1.scope"]).toBe("worker");
    expect(b.read("state/cgroup-warden/classes.json")).toContain('\n  "t3code-claude-b1.scope": "worker"');
  });

  test("14719: owners.json names the threads of every scope, several for a shared one and none for a scope nobody claims", async () => {
    const b = box();
    const nodes = FLEET.t3Tree.nodes.map((n: { threadId: string }) => ({ ...n, title: `title of ${n.threadId}` }));
    await tick({ ...b.o, fleet: async () => ({ ...FLEET, t3Tree: { ...FLEET.t3Tree, nodes } }) });
    const owners = JSON.parse(b.read("state/cgroup-warden/owners.json"));
    expect(owners["t3code-claude-b1.scope"]).toEqual([{ id: "fx-builder", title: "title of fx-builder" }]);
    expect(owners["t3code-codex-sh.scope"].length).toBeGreaterThan(0);
    expect(owners["t3code-claude-none.scope"]).toEqual([]);
  });

  test("enforce caps builder and judge children and protects chief, sub-chief and registry chiefs", async () => {
    const b = box();
    await tick(b.o);
    for (const u of CAPPED) expect(propsOf(b, u)).toEqual(WORKER);
    for (const u of CHIEFS) expect(Object.keys(propsOf(b, u))).toEqual(["MemoryLow"]);
    for (const u of UNTOUCHED) expect(propsOf(b, u)).toEqual({});
    expect(b.adj).toEqual({ 1301: "700", 1302: "700", 1401: "700", 1501: "700", 1901: "700" });
    const touched = b.rows("state/cgroup-warden/touched.jsonl").find((t) => t.unit === CAPPED[0]);
    expect(touched).toMatchObject({ oom_adj: true, dir: b.at(CAPPED[0]), class: "worker" });
  });

  test("top-level builder and judge threads with no parent are capped, and every protected class stays uncapped", async () => {
    const b = box();
    const top = new Map([["fx-builder", "builder"], ["fx-judge", "judge"]]);
    const nodes = FLEET.t3Tree.nodes.map((n: { threadId: string }) => (top.has(n.threadId) ? { ...n, parent: null, role: top.get(n.threadId), title: `mcp:launch:${n.threadId}` } : n));
    await tick({ ...b.o, fleet: async () => ({ ...FLEET, t3Tree: { ...FLEET.t3Tree, nodes } }) });
    for (const u of ["t3code-claude-b1.scope", "t3code-claude-j1.scope"]) expect(propsOf(b, u)).toEqual(WORKER);
    for (const u of CHIEFS) expect(Object.keys(propsOf(b, u))).toEqual(["MemoryLow"]);
    for (const u of ["t3code-claude-m1.scope", "t3code-codex-sh.scope", "t3code-acp-1.scope", "t3code-claude-none.scope"]) expect(propsOf(b, u)).toEqual({});
  });

  test("a cap is never set below usage + 1G or swap + 512M, and the raise is ledgered", async () => {
    const b = box({ usage: { "t3code-claude-big.scope": [13 * G, 2 * G], "t3code-claude-b1.scope": [5 * G, 0] } });
    await tick(b.o);
    expect(propsOf(b, "t3code-claude-big.scope")).toEqual({ MemoryHigh: `${14 * G}`, MemoryMax: `${18 * G}`, MemorySwapMax: `${2 * G + 512 * M}`, CPUWeight: "30" });
    expect(propsOf(b, "t3code-claude-b1.scope").MemoryHigh).toBe(`${12 * G}`);
    expect(b.rows("cgroup-events.jsonl").map((r) => [r.unit, r.cause, r.threadId])).toEqual([["t3code-claude-big.scope", "late-classified", "fx-big"]]);
  });

  test("a scope whose usage cannot be read is never capped", async () => {
    const b = box();
    writeFileSync(join(b.at("t3code-claude-b1.scope"), "memory.current"), "nonsense\n");
    await tick(b.o);
    expect(propsOf(b, "t3code-claude-b1.scope")).toEqual({});
  });

  const mib = (f: number) => `${Math.floor((46 * G * f) / M) * M}`;
  const AGENT_SLICE = { CPUWeight: "15", CPUQuota: "", IOWeight: "20", MemoryHigh: mib(0.55), MemoryMax: mib(0.7) };
  const BATCH_SLICE = { CPUWeight: "10", CPUQuota: "", IOWeight: "15", MemoryHigh: mib(0.26), MemoryMax: mib(0.35) };

  test("agent home slices and himmel-batch.slice get host-scaled parent caps, applied once, and no scope gets them", async () => {
    const b = box({ batch: true, homes: { aa: ["t3code-claude-c1.scope", "t3code-claude-b1.scope"], bb: ["t3code-claude-j1.scope"] } });
    await tick(b.o);
    for (const u of ["app-t3code-agents-aa.slice", "app-t3code-agents-bb.slice"]) expect(propsOf(b, u)).toMatchObject(AGENT_SLICE);
    expect(propsOf(b, "himmel-batch.slice")).toEqual(BATCH_SLICE);
    for (const u of ["t3code-claude-c1.scope", "t3code-claude-b1.scope", "t3code-claude-j1.scope"]) expect(propsOf(b, u)).not.toHaveProperty("CPUQuota");
    const slices = b.rows("state/cgroup-warden/touched.jsonl").filter((r) => r.class === "slice");
    expect(slices.map((r) => r.unit).sort()).toEqual(["app-t3code-agents-aa.slice", "app-t3code-agents-bb.slice", "himmel-batch.slice"]);
    expect(slices[0].props).toContain("CPUQuota=");
    expect(Object.keys(propsOf(b, "t3code-claude-c1.scope"))).toEqual(["MemoryLow"]);
    const n = b.calls.length;
    await tick(b.o);
    expect(b.calls.length).toBe(n);
  });

  test("a slice whose live values drift is capped again, an observe-mode warden caps no slice", async () => {
    const b = box({ batch: true });
    await tick(b.o);
    writeFileSync(join(b.at("himmel-batch.slice"), "cpu.max"), "1600000 100000\n");
    b.calls.length = 0;
    await tick(b.o);
    expect(b.calls.map((c) => c[3])).toEqual(["himmel-batch.slice"]);
    const o = box({ batch: true, observe: true });
    await tick(o.o);
    expect(o.calls.flat().some((a) => a.startsWith("CPUQuota=") || a === "CPUWeight=idle")).toBe(false);
  });

  test("all agents give way to every other program, set once and again when it was changed", async () => {
    const b = box();
    await tick(b.o);
    const idle = () => b.calls.filter((c) => c[3] === "app-t3code.slice").map((c) => c.slice(4));
    expect(idle()).toEqual([["CPUWeight=idle"]]);
    await tick(b.o);
    expect(idle().length).toBe(1);
    writeFileSync(join(b.at("app-t3code.slice"), "cpu.idle"), "0\n");
    writeFileSync(join(b.at("app-t3code.slice"), "cpu.weight"), "10\n");
    await tick(b.o);
    expect(idle().length).toBe(2);
    expect(b.rows("state/cgroup-warden/touched.jsonl").filter((r) => r.class === "idle").map((r) => r.unit)).toEqual(["app-t3code.slice", "app-t3code.slice"]);
  });

  test("where systemd knows no idle class the agents get the smallest weight, and their memory limits all the same", async () => {
    const b = box();
    const set = b.o.systemctl!;
    b.o.systemctl = (args) => !args.includes("CPUWeight=idle") && set(args);
    await tick(b.o);
    expect(b.calls.filter((c) => c[3] === "app-t3code.slice").map((c) => c.slice(4))).toEqual([["CPUWeight=1"]]);
    expect(propsOf(b, "app-t3code-agents-aa.slice")).toMatchObject(AGENT_SLICE);
    const n = b.calls.length;
    await tick(b.o);
    expect(b.calls.length).toBe(n);
  });

  test("where the kernel knows no idle class the agents get the smallest weight, once", async () => {
    const b = box();
    const set = b.o.systemctl!;
    b.o.systemctl = (args) => { const done = set(args); rmSync(join(b.at("app-t3code.slice"), "cpu.idle"), { force: true }); return done; };
    await tick(b.o);
    const weights = () => b.calls.filter((c) => c[3] === "app-t3code.slice").map((c) => c.slice(4));
    expect(weights()).toEqual([["CPUWeight=idle"], ["CPUWeight=1"]]);
    await tick(b.o);
    expect(weights().length).toBe(2);
  });

  test("a host without the io controller does not get its slice re-capped every pass", async () => {
    const b = box({ batch: true });
    await tick(b.o);
    rmSync(join(b.at("himmel-batch.slice"), "io.weight"));
    rmSync(join(b.at("app-t3code-agents-aa.slice"), "io.weight"));
    b.calls.length = 0;
    await tick(b.o);
    expect(b.calls).toEqual([]);
  });

  test("a slice with no readable cpu files is re-capped when a readable limit drifts, and left alone otherwise", async () => {
    const b = box({ batch: true });
    await tick(b.o);
    rmSync(join(b.at("himmel-batch.slice"), "cpu.max"));
    b.calls.length = 0;
    await tick(b.o);
    expect(b.calls).toEqual([]);
    writeFileSync(join(b.at("himmel-batch.slice"), "memory.max"), "max\n");
    await tick(b.o);
    expect(b.calls.map((c) => c[3])).toEqual(["himmel-batch.slice"]);
  });

  test("parent caps scale to the host's memory and keep real RAM headroom", () => {
    expect(sliceCaps("agents", { mem: 46 * G })).toMatchObject({ CPUWeight: 15, IOWeight: 20 });
    expect(sliceCaps("batch", { mem: 46 * G })).toMatchObject({ CPUWeight: 10, IOWeight: 15 });
    const big = sliceCaps("agents", { mem: 128 * G });
    expect(big.MemoryMax).toBeLessThan(128 * G * 0.71);
    expect(big.MemoryHigh).toBeLessThan(big.MemoryMax);
  });

  test("a second pass over applied scopes changes nothing", async () => {
    const b = box();
    await tick(b.o);
    const n = b.calls.length;
    await tick(b.o);
    expect(b.calls.length).toBe(n);
  });

  for (const [name, chiefs] of [["unparsable", "{"], ["the wrong shape", { v: 2 }]] as const) {
    test(`a registry that is ${name} pauses classification`, async () => {
      const b = box({ chiefs });
      await tick(b.o);
      expect(b.calls).toEqual([]);
      expect(existsSync(join(b.dir, ".himmel", "state", "cgroup-warden", "classes.json"))).toBe(false);
    });
  }

  for (const [name, fleet] of [["does not answer", null], ["has no tree", { t3Tree: null, t3Threads: [] }], ["has no threads", { t3Tree: { nodes: [] }, t3Threads: null }]] as const) {
    test(`a fleet API that ${name} pauses classification`, async () => {
      const b = box();
      await tick({ ...b.o, fleet: async () => fleet });
      expect(b.calls).toEqual([]);
    });
  }

  const asking = (b: ReturnType<typeof box>, answer: () => unknown = () => FLEET) => {
    const t = { now: 0, asked: 0 };
    const fleet = keptFleet(async () => { t.asked++; return answer(); }, join(b.dir, "cg"), () => t.now);
    const at = async (now: number) => {
      t.now = now;
      await tick({ ...b.o, fleet });
      return t.asked;
    };
    return { at };
  };
  const scopes = (...units: string[]) => ({ homes: { aa: units } });

  test("14316: an hour of five-second checks asks for a stable fleet sixty times", async () => {
    const { at } = asking(box(scopes("t3code-claude-b1.scope", "t3code-claude-c1.scope")));
    let asks = 0;
    for (let ms = 0; ms < 3_600_000; ms += 5_000) asks = await at(ms);
    expect(asks).toBe(60);
  });

  test("the fleet answer is kept for a minute at most while every scope is known", async () => {
    const { at } = asking(box(scopes("t3code-claude-b1.scope", "t3code-claude-c1.scope")));
    expect([await at(0), await at(5_000), await at(55_000), await at(60_000), await at(65_000)]).toEqual([1, 1, 1, 2, 2]);
  });

  for (const [name, answer] of [["a failed answer", null], ["an empty answer", { t3Tree: { nodes: [] }, t3Threads: [] }]] as const) {
    test(`${name} is never kept`, async () => {
      const { at } = asking(box(scopes("t3code-claude-b1.scope")), () => answer);
      expect([await at(0), await at(5_000), await at(10_000)]).toEqual([1, 2, 3]);
    });
  }

  test("a new heavy process in a new scope is asked about, classed and capped on the first pass that sees it", async () => {
    const b = box(scopes("t3code-claude-c1.scope"));
    let answer: unknown = { ...FLEET, t3Threads: FLEET.t3Threads.filter((t: { pids: number[] }) => !t.pids.includes(1301)) };
    const { at } = asking(b, () => answer);
    await at(0);
    const dir = join(b.dir, "cg", "app.slice", "app-t3code.slice", "app-t3code-agents.slice", "app-t3code-agents-aa.slice", "t3code-claude-b1.scope");
    mkdirSync(dir);
    for (const [f, v] of [["memory.current", G], ["memory.swap.current", 0], ["memory.max", "max"], ["memory.low", 0]] as const) writeFileSync(join(dir, f), `${v}\n`);
    writeFileSync(join(dir, "cgroup.procs"), "1301\n1302\n");
    b.o.systemctl = (args) => { b.calls.push(args); return true; };
    b.calls.length = 0;
    answer = FLEET;
    expect(await at(5_000)).toBe(2);
    expect(propsOf(b, "t3code-claude-b1.scope")).toEqual(WORKER);
  });

  test("a scope the answer does not know is asked about every pass while it is new, then once a minute", async () => {
    const { at } = asking(box(scopes("t3code-claude-b1.scope", "t3code-claude-none.scope")));
    expect([await at(0), await at(5_000), await at(30_000), await at(35_000), await at(40_000), await at(95_000)]).toEqual([1, 2, 3, 3, 3, 4]);
  });

  test("a process the kept answer knows as shared, moved into a worker's scope, lifts the cap without a new ask", async () => {
    const b = box(scopes("t3code-claude-b1.scope", "t3code-codex-sh.scope"));
    const { at } = asking(b);
    await at(0);
    const agents = join(b.dir, "cg", "app.slice", "app-t3code.slice", "app-t3code-agents.slice", "app-t3code-agents-aa.slice");
    writeFileSync(join(agents, "t3code-claude-b1.scope", "cgroup.procs"), "1301\n1302\n1801\n");
    b.calls.length = 0;
    expect(await at(5_000)).toBe(1);
    expect(propsOf(b, "t3code-claude-b1.scope").MemoryMax).toBe("infinity");
  });

  test("a new process in a scope that can hold several threads is asked about at once, in any other known scope it is not", async () => {
    const b = box(scopes("t3code-claude-b1.scope", "t3code-codex-sh.scope"));
    const t3Threads = [{ threadId: "fx-builder", pids: [1301, 1302] }, { threadId: "fx-shared-a", pids: [1801, 1802] }];
    const { at } = asking(b, () => ({ t3Tree: FLEET.t3Tree, t3Threads }));
    const agents = join(b.dir, "cg", "app.slice", "app-t3code.slice", "app-t3code-agents.slice", "app-t3code-agents-aa.slice");
    await at(0);
    writeFileSync(join(agents, "t3code-claude-b1.scope", "cgroup.procs"), "1301\n1302\n1303\n");
    expect(await at(5_000)).toBe(1);
    writeFileSync(join(agents, "t3code-codex-sh.scope", "cgroup.procs"), "1801\n1802\n1803\n");
    expect(await at(10_000)).toBe(2);
  });

  test("an absent registry is an empty one", async () => {
    const b = box({ chiefs: null });
    await tick(b.o);
    expect(propsOf(b, "t3code-claude-r1.scope")).toEqual(WORKER);
    expect(Number(propsOf(b, "t3code-claude-c1.scope").MemoryLow)).toBeGreaterThan(0);
  });

  test("a capped worker that turns out to be a chief is uncapped and protected", async () => {
    const b = box({ chiefs: null });
    await tick(b.o);
    writeFileSync(join(b.dir, ".himmel", "state", "cp", "chief-target.json"), JSON.stringify({ v: 1, chiefs: { x: { threadId: "fx-builder" } } }));
    b.calls.length = 0;
    await tick(b.o);
    const p = propsOf(b, "t3code-claude-b1.scope");
    expect([p.MemoryMax, p.MemoryHigh, p.MemorySwapMax, p.CPUWeight]).toEqual(["infinity", "infinity", "infinity", "100"]);
    expect(Number(p.MemoryLow)).toBeGreaterThan(0);
    expect(b.adj[1301]).toBe("300");
  });

  test("per-home grants: two homes with one, two and four chiefs clamp at 3G", () => {
    expect(homeGrants({ a: 1, b: 1 })).toEqual({ a: { share: 1.5 * G, low: 1.5 * G }, b: { share: 1.5 * G, low: 1.5 * G } });
    expect(homeGrants({ a: 1, b: 2 })).toEqual({ a: { share: G, low: G }, b: { share: 2 * G, low: G } });
    const four = homeGrants({ a: 1, b: 4 });
    expect(four.a.share + four.b.share).toBeLessThanOrEqual(3 * G);
    expect(four.b.share).toBe(Math.floor((3 * G * 4) / 5 / M) * M);
    expect(four.a.low).toBeLessThan(3 * G);
    expect(homeGrants({ a: 4 })).toEqual({ a: { share: 3 * G, low: (3 * G) / 4 } });
  });

  test("each home slice holds its chiefs' claim, and a home without chiefs holds none", async () => {
    const b = box({ homes: { aa: ["t3code-claude-c1.scope", "t3code-claude-s1.scope"], bb: ["t3code-claude-b1.scope"] } });
    writeFileSync(join(b.at("app-t3code-agents-bb.slice"), "memory.low"), `${G}\n`);
    await tick(b.o);
    expect(propsOf(b, "app-t3code-agents-aa.slice").MemoryLow).toBe(`${3 * G}`);
    expect(propsOf(b, "app-t3code-agents-bb.slice").MemoryLow).toBe("0");
  });

  test("an OOM-killed worker gives one journal-sourced row", async () => {
    const b = box();
    const o: Options = { ...b.o, state: {}, journal: () => [{ unit: "t3code-claude-b1.scope", ts: Date.parse("2026-12-14T10:00:00Z") }] };
    await tick(o);
    await tick(o);
    const rows = b.rows("cgroup-events.jsonl").filter((r) => r.cause === "cgroup-oom");
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({ unit: "t3code-claude-b1.scope", source: "journal", class: "worker", threadId: "fx-builder", ticket: "FIXTURE-1", ts: "2026-12-14T10:00:00.000Z" });
  });

  for (const [name, answer] of [["slow", async () => FLEET], ["failed", async () => null]] as const) {
    test(`a kill shortly before the start is recorded once, also after a ${name} Fleet answer and a journal that failed first`, async () => {
      const b = box();
      const realNow = Date.now;
      let wall = Date.parse("2026-12-24T10:00:00Z"), journalUp = false;
      const kill = { unit: "t3code-claude-b1.scope", ts: wall - 8_000 };
      const o: Options = {
        ...b.o, state: {},
        fleet: async () => { wall += 4_000; return answer(); },
        journal: (since) => (journalUp ? [kill].filter((e) => e.ts >= since) : null),
      };
      try {
        Date.now = () => wall;
        await tick(o);
        journalUp = true;
        for (let i = 0; i < 3; i++) { wall += 5_000; await tick(o); }
      } finally {
        Date.now = realNow;
      }
      expect(b.rows("cgroup-events.jsonl").filter((r) => r.cause === "cgroup-oom").map((r) => r.ts)).toEqual(["2026-12-24T09:59:52.000Z"]);
    });

    test(`a kill shortly before the start is recorded in the first pass, also after a ${name} Fleet answer`, async () => {
      const b = box();
      const realNow = Date.now;
      let wall = Date.parse("2026-12-24T10:00:00Z");
      const kill = { unit: "t3code-claude-b1.scope", ts: wall - 8_000 };
      try {
        Date.now = () => wall;
        await tick({ ...b.o, state: {}, fleet: async () => { wall += 4_000; return answer(); }, journal: (since) => [kill].filter((e) => e.ts >= since) });
      } finally {
        Date.now = realNow;
      }
      expect(b.rows("cgroup-events.jsonl").filter((r) => r.cause === "cgroup-oom").map((r) => r.ts)).toEqual(["2026-12-24T09:59:52.000Z"]);
    });
  }

  test("after a system log answer that is too large the next kill is recorded again", async () => {
    const b = box();
    const realNow = Date.now, realPath = process.env.PATH;
    let wall = Date.parse("2026-12-24T10:00:00Z");
    const row = (ts: number) => JSON.stringify({ USER_UNIT: "t3code-claude-b1.scope", MESSAGE: "A process of this unit has been killed by the OOM killer.", __REALTIME_TIMESTAMP: `${ts * 1000}` });
    const first = join(b.dir, "first-since");
    writeFileSync(join(b.dir, "journalctl"), `#!/bin/sh
[ -e '${first}' ] || echo "$3" > '${first}'
if [ "$3" = "$(cat '${first}')" ]; then echo '${row(wall - 1_000)}'; head -c 9000000 /dev/zero | tr '\\0' x; else echo '${row(wall + 4_000)}'; fi
`, { mode: 0o755 });
    const o: Options = { ...b.o, state: {}, journal: undefined };
    try {
      process.env.PATH = `${b.dir}:${realPath}`;
      Date.now = () => wall;
      for (let i = 0; i < 3; i++) { await tick(o); wall += 5_000; }
    } finally {
      Date.now = realNow;
      process.env.PATH = realPath;
    }
    expect(b.rows("cgroup-events.jsonl").filter((r) => r.cause === "cgroup-oom").map((r) => r.ts)).toEqual(["2026-12-24T09:59:59.000Z", "2026-12-24T10:00:04.000Z"]);
  });

  test("a capped worker scope that becomes shared is uncapped, one whose threads are not seen keeps its caps", async () => {
    const b = box();
    await tick(b.o);
    b.calls.length = 0;
    await tick({ ...b.o, fleet: async () => ({ t3Tree: FLEET.t3Tree, t3Threads: [] }) });
    expect(propsOf(b, "t3code-claude-b1.scope")).toEqual({});
    writeFileSync(join(b.at("t3code-claude-b1.scope"), "cgroup.procs"), "1301\n1302\n1801\n");
    await tick(b.o);
    expect(propsOf(b, "t3code-claude-b1.scope")).toEqual({ MemoryHigh: "infinity", MemoryMax: "infinity", MemorySwapMax: "infinity", CPUWeight: "100" });
    expect(b.adj[1301]).toBe("300");
  });

  test("an OOM kill that takes its scope with it still names the thread and ticket", async () => {
    const b = box();
    const ooms: { unit: string; ts: number }[] = [];
    const o: Options = { ...b.o, state: {}, journal: () => ooms };
    await tick(o);
    rmSync(b.at("t3code-claude-b1.scope"), { recursive: true });
    ooms.push({ unit: "t3code-claude-b1.scope", ts: Date.parse("2026-12-14T10:00:00Z") });
    await tick(o);
    const rows = b.rows("cgroup-events.jsonl").filter((r) => r.cause === "cgroup-oom");
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({ class: "worker", threadId: "fx-builder", ticket: "FIXTURE-1" });
  });

  test("an OOM kill in a scope that became shared is not charged to its former worker", async () => {
    const b = box();
    const ooms: { unit: string; ts: number }[] = [];
    const o: Options = { ...b.o, state: {}, journal: () => ooms };
    await tick(o);
    writeFileSync(join(b.at("t3code-claude-b1.scope"), "cgroup.procs"), "1301\n1302\n1801\n");
    ooms.push({ unit: "t3code-claude-b1.scope", ts: Date.parse("2026-12-14T10:00:00Z") });
    await tick(o);
    const row = b.rows("cgroup-events.jsonl").find((r) => r.cause === "cgroup-oom");
    expect([row.class, row.threadId, row.ticket]).toEqual(["unknown", undefined, undefined]);
  });

  test("an ACP scope holding the chief is protected in observe mode, a shared non-chief one is left alone", async () => {
    const b = box({ observe: true, homes: { aa: ["t3code-acp-1.scope"] } });
    await tick({ ...b.o, fleet: async () => ({ t3Tree: FLEET.t3Tree, t3Threads: [{ threadId: "fx-registry", pids: [2001] }] }) });
    expect(propsOf(b, "t3code-acp-1.scope")).toEqual({ MemoryLow: `${3 * G}` });
    const s = box({ homes: { aa: ["t3code-acp-1.scope"] } });
    await tick({ ...s.o, fleet: async () => ({ t3Tree: FLEET.t3Tree, t3Threads: [{ threadId: "fx-shared-a", pids: [2001], sharedPids: [2001] }, { threadId: "fx-shared-b", pids: [2001], sharedPids: [2001] }] }) });
    expect(propsOf(s, "t3code-acp-1.scope")).toEqual({});
  });

  test("a Codex scope of one builder is capped, and uncapped once it serves another thread", async () => {
    const b = box({ homes: { aa: ["t3code-codex-sh.scope"] } });
    const run = (t3Threads: unknown[]) => tick({ ...b.o, fleet: async () => ({ t3Tree: FLEET.t3Tree, t3Threads }) });
    const one = { threadId: "fx-builder", pids: [1801, 1802] };
    await run([one]);
    expect(propsOf(b, "t3code-codex-sh.scope")).toEqual(WORKER);
    await run([{ ...one, sharedPids: [1801, 1802] }]);
    expect(propsOf(b, "t3code-codex-sh.scope").MemoryMax).toBe("infinity");
    await run([one]);
    writeFileSync(join(b.at("t3code-codex-sh.scope"), "memory.max"), `${8 * G}\n`);
    b.calls.length = 0;
    await run([{ threadId: "fx-maintainer", pids: [1801, 1802] }]);
    expect(propsOf(b, "t3code-codex-sh.scope").MemoryMax).toBe("infinity");
    await run([one]);
    writeFileSync(join(b.at("t3code-codex-sh.scope"), "memory.max"), `${8 * G}\n`);
    b.calls.length = 0;
    await run([]);
    expect(propsOf(b, "t3code-codex-sh.scope").MemoryMax).toBe("infinity");
  });

  test("a Codex app-server shared by two listed threads under the same pid stays uncapped", async () => {
    const b = box({ homes: { aa: ["t3code-codex-sh.scope"] } });
    await tick({ ...b.o, fleet: async () => ({ t3Tree: FLEET.t3Tree, t3Threads: [{ threadId: "fx-builder", pids: [1801] }, { threadId: "fx-judge", pids: [1801] }] }) });
    expect(propsOf(b, "t3code-codex-sh.scope")).toEqual({});
  });

  const APPS = ["app-com.google.Chrome.slice", "app-google\\x2dchrome@abc.service", "app-org.kde.konsole-1.scope"];
  const NOT_APPS = ["app-t3code.slice", "himmel-ui.service", "insta-macwarm1.service"];

  function desktop(b: ReturnType<typeof box>, units: string[], flag: boolean) {
    const app = join(b.o.cgroupRoot!, "app.slice");
    const dirs: Record<string, string> = {};
    const add = (names: string[]) => {
      for (const u of names) {
        dirs[u] = join(app, u);
        mkdirSync(dirs[u], { recursive: true });
        writeFileSync(join(dirs[u], "memory.low"), "0\n");
      }
    };
    add(units);
    if (flag) writeFileSync(join(b.dir, ".himmel", "state", "cgroup-warden.desktop-on"), "");
    const desk: string[][] = [];
    b.o.systemctl = (args) => {
      const [unit, ...props] = args.slice(args.indexOf("--runtime") + 1);
      if (!dirs[unit]) return true;
      if (props.some((p) => p.startsWith("MemoryLow="))) desk.push(args);
      for (const p of props) if (p.startsWith("MemoryLow=")) writeFileSync(join(dirs[unit], "memory.low"), `${p.split("=")[1]}\n`);
      return true;
    };
    return { desk, add, low: (u: string) => readFileSync(join(dirs[u], "memory.low"), "utf8").trim() };
  }

  test("with the desktop flag every desktop program gets MemoryLow=4G, one started later too, and the agents and side services do not", async () => {
    const b = box();
    const d = desktop(b, [...APPS.slice(0, 1), ...NOT_APPS], true);
    await tick(b.o);
    expect(d.low(APPS[0])).toBe(`${4 * G}`);
    expect(d.desk).toEqual([["--user", "set-property", "--runtime", APPS[0], `MemoryLow=${4 * G}`]]);
    d.add([APPS[1]]);
    await tick(b.o);
    expect(d.low(APPS[1])).toBe(`${4 * G}`);
    expect(d.desk.length).toBe(2);
    for (const u of NOT_APPS) expect(d.low(u)).toBe("0");
  });

  test("a protected program is left alone on later passes, and the touched row lets reset --class desktop undo it", async () => {
    const b = box();
    const d = desktop(b, APPS, true);
    await tick(b.o);
    await tick(b.o);
    expect(d.desk.length).toBe(3);
    const touched = readFileSync(join(b.dir, ".himmel", "state", "cgroup-warden", "touched.jsonl"), "utf8").trim().split("\n").map((l) => JSON.parse(l)).filter((r) => r.class === "desktop");
    expect(touched.map((r) => r.unit).sort()).toEqual(APPS);
    expect(touched[0]).toMatchObject({ dir: join(b.o.cgroupRoot!, "app.slice", touched[0].unit), props: [`MemoryLow=${4 * G}`], oom_adj: false });
  });

  test("without the desktop flag the warden sets nothing on a desktop program", async () => {
    const b = box();
    const d = desktop(b, APPS, false);
    await tick(b.o);
    expect(d.desk).toEqual([]);
    expect(d.low(APPS[0])).toBe("0");
    expect(existsSync(join(b.dir, ".himmel", "state", "cgroup-warden", "touched.jsonl"))).toBe(true);
    expect(readFileSync(join(b.dir, ".himmel", "state", "cgroup-warden", "touched.jsonl"), "utf8")).not.toContain('"desktop"');
  });

  test("a desktop program is protected while the fleet API is down, and observe mode does not stop it", async () => {
    const b = box({ observe: true });
    const d = desktop(b, APPS.slice(0, 1), true);
    await tick({ ...b.o, fleet: async () => null });
    expect(d.low(APPS[0])).toBe(`${4 * G}`);
  });

  test("a desktop program whose memory.low cannot be read is still protected", async () => {
    const b = box();
    const d = desktop(b, APPS.slice(0, 1), true);
    rmSync(join(b.o.cgroupRoot!, "app.slice", APPS[0], "memory.low"));
    await tick(b.o);
    expect(d.desk.length).toBe(1);
  });

  test("the agents are promised the chiefs' share of memory and no more, so the rest of app.slice is left to the desktop", () => {
    const { class_values: c, profiles } = cgroup.loadValues();
    const op2 = profiles.station.values["OP-2"];
    expect(c.chief.MemoryLow_total).toBe(3 * G);
    for (const u of ["app-t3code.slice", "app-t3code-agents.slice"]) expect(op2[u].MemoryLow).toBe("3G");
    expect(op2["app.slice"].MemoryLow).toBe("13G");
  });

  test("13824: an armed warden pass asks the page service for nothing", async () => {
    const b = box({ chiefs: "not json" });
    const units = join(b.dir, ".config", "systemd", "user");
    mkdirSync(units, { recursive: true });
    writeFileSync(join(units, "himmel-cgroup-warden.service"), "[Service]\n");
    writeFileSync(join(b.dir, ".himmel", "state", "ui-token"), "t0k\n", { mode: 0o600 });
    const asked = spyOn(globalThis, "fetch").mockImplementation((async () => new Response("{}")) as unknown as typeof fetch);
    try {
      expect(await main({ env: { HOME: b.dir, HIMMEL_CGROUP_ROOT: b.o.cgroupRoot }, once: true })).toBe(0);
      expect(asked).not.toHaveBeenCalled();
    } finally { asked.mockRestore(); }
  });

  test("13824: the threads the warden reads itself carry their nodes and process ids", async () => {
    const dir = mkdtempSync(join(tmpdir(), "warden-t3-"));
    try {
      const h = writeHost(dir, baseWorld());
      const got = await t3Owners({ script: join(import.meta.dir, "../fleet.sh"), env: h.env, platform: "linux" }, (title) => title);
      expect(got.t3Tree!.nodes.map((n) => n.threadId).sort()).toEqual(["thr-a", "thr-b", CHIEF].sort());
      const pids = Object.fromEntries(got.t3Threads!.map((t) => [t.threadId, t.pids]));
      expect(pids).toEqual({ "thr-a": [200, 201, 500], "thr-b": [300, 301], [CHIEF]: [400, 401] });
    } finally { closeT3Stores(); rmSync(dir, { recursive: true, force: true }); }
  });

  test("with no armed unit file the warden does nothing", async () => {
    const dir = mkdtempSync(join(tmpdir(), "warden-"));
    expect(await main({ env: { HOME: dir }, once: true })).toBe(0);
    expect(existsSync(join(dir, ".himmel"))).toBe(false);
  });
});
