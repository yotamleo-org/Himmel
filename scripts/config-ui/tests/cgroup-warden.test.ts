import { describe, expect, test } from "bun:test";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { homeGrants, main, sliceCaps, tick, type Options } from "../../station-ops/cgroup-warden";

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
  const where: Record<string, string> = {};
  const add = (h: string, u: string) => {
    const d = join(agents, `app-t3code-agents-${h}.slice`, u);
    mkdirSync(d, { recursive: true });
    const [cur, swap] = opts.usage?.[u] ?? [G, 0];
    for (const [f, v] of [["memory.current", cur], ["memory.swap.current", swap], ["memory.max", "max"], ["memory.low", 0]] as const) writeFileSync(join(d, f), `${v}\n`);
    writeFileSync(join(d, "cgroup.procs"), `${SCOPES[u].join("\n")}\n`);
    where[u] = d;
  };
  for (const [h, units] of Object.entries(homes)) {
    const slice = join(agents, `app-t3code-agents-${h}.slice`);
    mkdirSync(slice, { recursive: true });
    writeFileSync(join(slice, "memory.low"), "0\n");
    where[`app-t3code-agents-${h}.slice`] = slice;
    for (const u of units) add(h, u);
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
    host: { cpus: 32, mem: 46 * G },
    fleet: async () => FLEET,
    systemctl: (args) => {
      calls.push(args);
      const [unit, ...props] = args.slice(args.indexOf("--runtime") + 1);
      for (const p of props) {
        const [k, v] = p.split("=");
        if (k === "MemoryMax") writeFileSync(join(where[unit], "memory.max"), `${v === "infinity" ? "max" : v}\n`);
        if (k === "MemoryHigh" && unit.endsWith(".slice")) writeFileSync(join(where[unit], "memory.high"), `${v}\n`);
        if (k === "CPUWeight" && unit.endsWith(".slice")) writeFileSync(join(where[unit], "cpu.weight"), `${v}\n`);
        if (k === "IOWeight") writeFileSync(join(where[unit], "io.weight"), `default ${v}\n`);
        if (k === "CPUQuota") writeFileSync(join(where[unit], "cpu.max"), `${Number(v.slice(0, -1)) * 1000} 100000\n`);
        if (k === "MemoryLow") writeFileSync(join(where[unit], "memory.low"), `${v}\n`);
      }
      return true;
    },
    setOomAdj: (pid, v) => { adj[pid] = v; },
    journal: () => [],
  };
  const read = (f: string) => readFileSync(join(dir, ".himmel", f), "utf8");
  const rows = (f: string) => read(f).trim().split("\n").map((l) => JSON.parse(l));
  return { dir, calls, adj, o, read, rows, add, where, at: (u: string) => where[u] };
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
  const AGENT_SLICE = { CPUWeight: "15", CPUQuota: "2400%", IOWeight: "20", MemoryHigh: mib(0.55), MemoryMax: mib(0.7) };
  const BATCH_SLICE = { CPUWeight: "10", CPUQuota: "1600%", IOWeight: "15", MemoryHigh: mib(0.26), MemoryMax: mib(0.35) };

  test("agent home slices and himmel-batch.slice get host-scaled parent caps, applied once, and no scope gets them", async () => {
    const b = box({ batch: true, homes: { aa: ["t3code-claude-c1.scope", "t3code-claude-b1.scope"], bb: ["t3code-claude-j1.scope"] } });
    await tick(b.o);
    for (const u of ["app-t3code-agents-aa.slice", "app-t3code-agents-bb.slice"]) expect(propsOf(b, u)).toMatchObject(AGENT_SLICE);
    expect(propsOf(b, "himmel-batch.slice")).toEqual(BATCH_SLICE);
    for (const u of ["t3code-claude-c1.scope", "t3code-claude-b1.scope", "t3code-claude-j1.scope"]) expect(propsOf(b, u)).not.toHaveProperty("CPUQuota");
    const slices = b.rows("state/cgroup-warden/touched.jsonl").filter((r) => r.class === "slice");
    expect(slices.map((r) => r.unit).sort()).toEqual(["app-t3code-agents-aa.slice", "app-t3code-agents-bb.slice", "himmel-batch.slice"]);
    expect(slices[0].props).toContain("CPUQuota=2400%");
    expect(Object.keys(propsOf(b, "t3code-claude-c1.scope"))).toEqual(["MemoryLow"]);
    const n = b.calls.length;
    await tick(b.o);
    expect(b.calls.length).toBe(n);
  });

  test("a slice whose live values drift is capped again, an observe-mode warden caps no slice", async () => {
    const b = box({ batch: true });
    await tick(b.o);
    writeFileSync(join(b.at("himmel-batch.slice"), "cpu.max"), "max 100000\n");
    b.calls.length = 0;
    await tick(b.o);
    expect(b.calls.map((c) => c[3])).toEqual(["himmel-batch.slice"]);
    const o = box({ batch: true, observe: true });
    await tick(o.o);
    expect(o.calls.flat().some((a) => a.startsWith("CPUQuota="))).toBe(false);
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

  test("parent caps scale to the host and keep at least two cores and real RAM headroom", () => {
    expect(sliceCaps("agents", { cpus: 32, mem: 46 * G })).toMatchObject({ CPUQuota: 2400, CPUWeight: 15, IOWeight: 20 });
    expect(sliceCaps("batch", { cpus: 32, mem: 46 * G })).toMatchObject({ CPUQuota: 1600, CPUWeight: 10, IOWeight: 15 });
    expect(sliceCaps("agents", { cpus: 4, mem: 8 * G }).CPUQuota).toBe(200);
    expect(sliceCaps("agents", { cpus: 2, mem: 4 * G }).CPUQuota).toBe(100);
    expect(sliceCaps("agents", { cpus: 1, mem: 2 * G }).CPUQuota).toBe(100);
    const big = sliceCaps("agents", { cpus: 64, mem: 128 * G });
    expect(big.CPUQuota).toBe(4800);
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

  test("per-home grants: two homes with one, two and four chiefs clamp at 9G", () => {
    expect(homeGrants({ a: 1, b: 1 })).toEqual({ a: { share: 3 * G, low: 3 * G }, b: { share: 3 * G, low: 3 * G } });
    expect(homeGrants({ a: 1, b: 2 })).toEqual({ a: { share: 3 * G, low: 3 * G }, b: { share: 6 * G, low: 3 * G } });
    const four = homeGrants({ a: 1, b: 4 });
    expect(four.a.share + four.b.share).toBeLessThanOrEqual(9 * G);
    expect(four.b.share).toBe(Math.floor((9 * G * 4) / 5 / M) * M);
    expect(four.a.low).toBeLessThan(3 * G);
    expect(homeGrants({ a: 4 })).toEqual({ a: { share: 9 * G, low: (9 * G) / 4 } });
  });

  test("each home slice holds its chiefs' claim, and a home without chiefs holds none", async () => {
    const b = box({ homes: { aa: ["t3code-claude-c1.scope", "t3code-claude-s1.scope"], bb: ["t3code-claude-b1.scope"] } });
    writeFileSync(join(b.at("app-t3code-agents-bb.slice"), "memory.low"), `${G}\n`);
    await tick(b.o);
    expect(propsOf(b, "app-t3code-agents-aa.slice").MemoryLow).toBe(`${6 * G}`);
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

  const CHROME = ["app-com.google.Chrome-1234.scope", "app-com.google.Chrome-5678.scope"];
  const NOT_CHROME = ["app-google\\x2dchrome@abc.service", "app-com.google.Chrome-9.service", "app-org.kde.konsole-1.scope"];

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
      desk.push(args);
      for (const p of props) if (p.startsWith("MemoryLow=")) writeFileSync(join(dirs[unit], "memory.low"), `${p.split("=")[1]}\n`);
      return true;
    };
    return { desk, add, low: (u: string) => readFileSync(join(dirs[u], "memory.low"), "utf8").trim() };
  }

  test("with the desktop flag a Chrome scope gets MemoryLow=4G on the next pass, and a scope started later too", async () => {
    const b = box();
    const d = desktop(b, [...CHROME.slice(0, 1), ...NOT_CHROME], true);
    await tick(b.o);
    expect(d.low(CHROME[0])).toBe(`${4 * G}`);
    expect(d.desk).toEqual([["--user", "set-property", "--runtime", CHROME[0], `MemoryLow=${4 * G}`]]);
    d.add([CHROME[1]]);
    await tick(b.o);
    expect(d.low(CHROME[1])).toBe(`${4 * G}`);
    expect(d.desk.length).toBe(2);
    for (const u of NOT_CHROME) expect(d.low(u)).toBe("0");
  });

  test("a protected Chrome scope is left alone on later passes, and the touched row lets reset --class desktop undo it", async () => {
    const b = box();
    const d = desktop(b, CHROME, true);
    await tick(b.o);
    await tick(b.o);
    expect(d.desk.length).toBe(2);
    const touched = readFileSync(join(b.dir, ".himmel", "state", "cgroup-warden", "touched.jsonl"), "utf8").trim().split("\n").map((l) => JSON.parse(l)).filter((r) => r.class === "desktop");
    expect(touched.map((r) => r.unit).sort()).toEqual(CHROME);
    expect(touched[0]).toMatchObject({ dir: join(b.o.cgroupRoot!, "app.slice", touched[0].unit), props: [`MemoryLow=${4 * G}`], oom_adj: false });
  });

  test("without the desktop flag the warden sets nothing on Chrome", async () => {
    const b = box();
    const d = desktop(b, CHROME, false);
    await tick(b.o);
    expect(d.desk).toEqual([]);
    expect(d.low(CHROME[0])).toBe("0");
    expect(existsSync(join(b.dir, ".himmel", "state", "cgroup-warden", "touched.jsonl"))).toBe(true);
    expect(readFileSync(join(b.dir, ".himmel", "state", "cgroup-warden", "touched.jsonl"), "utf8")).not.toContain('"desktop"');
  });

  test("Chrome is protected while the fleet API is down, and observe mode does not stop it", async () => {
    const b = box({ observe: true });
    const d = desktop(b, CHROME.slice(0, 1), true);
    await tick({ ...b.o, fleet: async () => null });
    expect(d.low(CHROME[0])).toBe(`${4 * G}`);
  });

  test("a Chrome scope whose memory.low cannot be read is still protected", async () => {
    const b = box();
    const d = desktop(b, CHROME.slice(0, 1), true);
    rmSync(join(b.o.cgroupRoot!, "app.slice", CHROME[0], "memory.low"));
    await tick(b.o);
    expect(d.desk.length).toBe(1);
  });

  test("with no armed unit file the warden does nothing", async () => {
    const dir = mkdtempSync(join(tmpdir(), "warden-"));
    expect(await main({ env: { HOME: dir }, once: true })).toBe(0);
    expect(existsSync(join(dir, ".himmel"))).toBe(false);
  });
});

describe("cgroup warden asks for the Fleet view only when it needs it", () => {
  const CHIEF = "t3code-claude-c1.scope", WORKER_UNIT = "t3code-claude-b1.scope", JUDGE = "t3code-claude-j1.scope", HOME_SLICE = "app-t3code-agents-aa.slice";
  const withRole = (threadId: string, role: string) => ({ ...FLEET, t3Tree: { ...FLEET.t3Tree, nodes: FLEET.t3Tree.nodes.map((n: { threadId: string }) => (n.threadId === threadId ? { ...n, role } : n)) } });
  const withoutThread = (threadId: string) => ({ ...FLEET, t3Threads: FLEET.t3Threads.filter((t: { threadId: string }) => t.threadId !== threadId) });

  function run(units = [CHIEF, WORKER_UNIT, JUDGE]) {
    const b = box({ batch: true, homes: { aa: units } });
    const r = {
      b, view: FLEET as unknown, asked: 0, clock: Date.parse("2026-12-24T06:00:00Z"),
      async pass(after = 5_000) {
        r.clock += after;
        r.asked = 0;
        b.calls.length = 0;
        for (const pid of Object.keys(b.adj)) delete b.adj[Number(pid)];
        await tick(b.o);
        return r.asked;
      },
      async passes(n: number) {
        const asked: number[] = [];
        for (let i = 0; i < n; i++) asked.push(await r.pass());
        return asked;
      },
      reset: (unit: string, file: string, value: string) => writeFileSync(join(b.at(unit), file), `${value}\n`),
      classes: () => JSON.parse(b.read("state/cgroup-warden/classes.json")),
    };
    b.o.now = () => r.clock;
    b.o.fleet = async () => { r.asked++; return r.view; };
    return r;
  }
  const times = (n: number, v: number) => Array<number>(n).fill(v);

  test("a settled station is asked about once in 60 seconds, and again at 60 seconds", async () => {
    const r = run();
    expect(await r.passes(13)).toEqual([1, ...times(11, 0), 1]);
    expect(r.b.calls).toEqual([]);
  });

  test("a system clock that was set back does not stretch the life of a kept answer", async () => {
    const r = run();
    delete r.b.o.now;
    const realNow = Date.now, realElapsed = performance.now;
    let wall = realNow(), elapsed = 1_000;
    try {
      Date.now = () => wall;
      performance.now = () => elapsed;
      const asked = [await r.pass()];
      wall -= 30_000;
      for (let i = 0; i < 12; i++) {
        wall += 5_000;
        elapsed += 5_000;
        asked.push(await r.pass());
      }
      expect(asked).toEqual([1, ...times(11, 0), 1]);
    } finally {
      Date.now = realNow;
      performance.now = realElapsed;
    }
  });

  test("an answer that seems to come from later than now is not used again", async () => {
    const r = run();
    expect(await r.passes(2)).toEqual([1, 0]);
    expect(await r.pass(-3_600_000)).toBe(1);
  });

  test("a worker that is registered as a chief loses its limit in the next pass", async () => {
    const r = run();
    expect(await r.passes(2)).toEqual([1, 0]);
    writeFileSync(join(r.b.dir, ".himmel", "state", "cp", "chief-target.json"), JSON.stringify({ v: 1, chiefs: { x: { threadId: "fx-builder" } } }));
    expect(await r.pass()).toBe(1);
    expect(propsOf(r.b, WORKER_UNIT)).toEqual({ MemoryHigh: "infinity", MemoryMax: "infinity", MemorySwapMax: "infinity", CPUWeight: "100", MemoryLow: `${3 * G}` });
  });

  test("a new worker group is asked about and limited in the pass that first sees it", async () => {
    const r = run([CHIEF, JUDGE]);
    expect(await r.passes(3)).toEqual([1, 0, 0]);
    r.b.add("aa", WORKER_UNIT);
    expect(await r.pass()).toBe(1);
    expect(propsOf(r.b, WORKER_UNIT)).toEqual(WORKER);
    expect(await r.pass()).toBe(0);
  });

  test("a group that went is asked about in the pass that misses it", async () => {
    const r = run();
    expect(await r.passes(3)).toEqual([1, 0, 0]);
    rmSync(r.b.at(JUDGE), { recursive: true });
    expect(await r.passes(2)).toEqual([1, 0]);
    expect(Object.keys(r.classes()).sort()).toEqual([WORKER_UNIT, CHIEF]);
  });

  test("a new group the view does not know yet is limited in the pass where the view first knows it", async () => {
    const r = run([CHIEF, JUDGE]);
    r.view = withoutThread("fx-builder");
    expect(await r.passes(2)).toEqual([1, 0]);
    r.b.add("aa", WORKER_UNIT);
    expect(await r.passes(2)).toEqual([1, 1]);
    expect(propsOf(r.b, WORKER_UNIT)).toEqual({});
    r.view = FLEET;
    expect(await r.pass()).toBe(1);
    expect(propsOf(r.b, WORKER_UNIT)).toEqual(WORKER);
    expect(await r.pass()).toBe(0);
  });

  test("a worker that starts again under the same group name is asked about and limited in the pass that first sees it", async () => {
    const r = run();
    expect((await r.passes(14)).slice(-2)).toEqual([1, 0]);
    r.reset(WORKER_UNIT, "memory.max", "max");
    r.reset(WORKER_UNIT, "cgroup.procs", "9001");
    r.view = { ...FLEET, t3Threads: FLEET.t3Threads.map((t: { threadId: string }) => (t.threadId === "fx-builder" ? { ...t, pids: [9001] } : t)) };
    expect(await r.pass()).toBe(1);
    expect(propsOf(r.b, WORKER_UNIT)).toEqual(WORKER);
  });

  test("a group that was empty for one pass counts as new once it has processes again", async () => {
    const r = run();
    expect((await r.passes(14)).slice(-2)).toEqual([1, 0]);
    writeFileSync(join(r.b.at(WORKER_UNIT), "cgroup.procs"), "");
    expect(await r.pass()).toBe(0);
    writeFileSync(join(r.b.at(WORKER_UNIT), "cgroup.procs"), "9001\n");
    expect(await r.pass()).toBe(1);
  });

  test("a new group that stays unknown stops causing calls after 60 seconds", async () => {
    const r = run([CHIEF, JUDGE]);
    expect(await r.passes(2)).toEqual([1, 0]);
    r.b.add("aa", "t3code-claude-none.scope");
    expect(await r.passes(24)).toEqual([...times(12, 1), ...times(11, 0), 1]);
  });

  test("a limit due for a worker that is a chief by now protects it instead", async () => {
    const r = run();
    expect(await r.passes(2)).toEqual([1, 0]);
    r.view = withRole("fx-builder", "chief");
    r.reset(WORKER_UNIT, "memory.max", "max");
    expect(await r.pass()).toBe(1);
    expect(propsOf(r.b, WORKER_UNIT)).toEqual({ MemoryLow: `${3 * G}` });
    expect(r.b.adj).toEqual({});
    expect(await r.pass()).toBe(0);
  });

  test("a change due elsewhere lifts the limit of a worker that is a chief by now", async () => {
    const r = run();
    expect(await r.passes(2)).toEqual([1, 0]);
    r.view = withRole("fx-builder", "chief");
    r.reset("himmel-batch.slice", "memory.max", "max");
    expect(await r.pass()).toBe(1);
    expect(propsOf(r.b, WORKER_UNIT)).toEqual({ MemoryHigh: "infinity", MemoryMax: "infinity", MemorySwapMax: "infinity", CPUWeight: "100", MemoryLow: `${3 * G}` });
    expect(r.b.adj).toEqual({ 1301: "300", 1302: "300" });
  });

  test("protection due for a chief that is a worker by now limits it instead", async () => {
    const r = run();
    expect(await r.passes(2)).toEqual([1, 0]);
    r.view = withRole("fx-chief", "builder");
    r.reset(CHIEF, "memory.low", "0");
    expect(await r.pass()).toBe(1);
    expect(propsOf(r.b, CHIEF)).toEqual(WORKER);
    expect(propsOf(r.b, HOME_SLICE)).toEqual({ MemoryLow: "0" });
    expect(r.b.adj).toEqual({ 1101: "700", 1102: "700" });
  });

  test("when the call right before an action fails, only the kill and Chrome are handled, and the next pass acts", async () => {
    const r = run();
    const { b } = r;
    const chrome = "app-com.google.Chrome-1234.scope";
    const ooms: { unit: string; ts: number }[] = [];
    let journalReads = 0;
    b.o.journal = () => { journalReads++; return ooms; };
    const kills = () => b.rows("cgroup-events.jsonl").filter((e) => e.cause === "cgroup-oom");
    expect(await r.passes(2)).toEqual([1, 0]);

    b.where[chrome] = join(b.o.cgroupRoot!, "app.slice", chrome);
    mkdirSync(b.at(chrome));
    r.reset(chrome, "memory.low", "0");
    writeFileSync(join(b.dir, ".himmel", "state", "cgroup-warden.desktop-on"), "");
    const classes = join(b.dir, ".himmel", "state", "cgroup-warden", "classes.json");
    writeFileSync(classes, '{ "old": "chief" }');
    ooms.push({ unit: WORKER_UNIT, ts: r.clock });
    r.reset(WORKER_UNIT, "memory.max", "max");
    r.view = null;
    journalReads = 0;
    expect(await r.pass()).toBe(1);
    expect(b.calls).toEqual([["--user", "set-property", "--runtime", chrome, `MemoryLow=${4 * G}`]]);
    expect(b.adj).toEqual({});
    expect(readFileSync(classes, "utf8")).toBe('{ "old": "chief" }');
    expect(journalReads).toBe(1);
    expect(kills()).toHaveLength(1);
    expect(kills()[0]).toMatchObject({ unit: WORKER_UNIT, class: "worker", threadId: "fx-builder" });

    r.reset(WORKER_UNIT, "memory.max", `${16 * G}`);
    expect(await r.pass()).toBe(1);
    r.view = FLEET;
    r.reset(WORKER_UNIT, "memory.max", "max");
    expect(await r.pass()).toBe(1);
    expect(propsOf(b, WORKER_UNIT)).toEqual(WORKER);
    expect(r.classes()[WORKER_UNIT]).toBe("worker");
    expect(kills()).toHaveLength(1);
  });

  test("a role change where nothing is due is seen after 60 seconds at the latest", async () => {
    const r = run();
    expect(await r.pass()).toBe(1);
    r.view = withRole("fx-builder", "maintainer");
    expect(await r.passes(11)).toEqual(times(11, 0));
    expect(r.classes()[WORKER_UNIT]).toBe("worker");
    expect(await r.pass()).toBe(1);
    expect(r.classes()[WORKER_UNIT]).toBe("unknown");
    expect(r.b.calls).toEqual([]);
  });
});
