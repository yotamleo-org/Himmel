// Promise: the Chief board loses its T3 grouping, Past chiefs and Shift chief attribution
import { test, expect, afterEach, beforeAll } from "bun:test";
import { Database } from "bun:sqlite";
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { rebuildAguiIfStale, startServer } from "../server";
import { readActiveChief } from "../agui/fleet";
import * as model from "../agui-web/src/fleet-model";
import { filterCount, fleetSections, NO_FILTERS, type Row, type T3Node, type T3Tree } from "../agui-web/src/fleet-model";
import { fleetFixture } from "./agui-fleet-fixture";

beforeAll(() => rebuildAguiIfStale(() => {}), 120_000);

const TOKEN = "t".repeat(64);
const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

const NOW = Date.now();
const iso = (minAgo: number) => new Date(NOW - minAgo * 60_000).toISOString();
type Seed = { id: string; title: string; instance: string; parent?: string; runs: string[]; settled?: boolean; settledAt?: boolean; archived?: boolean; prs?: { number: number; state: string; draft?: boolean; checks?: string | null }[]; model?: string; updated?: number; question?: boolean; task?: string; item?: string; tasks?: unknown; entries?: unknown[]; list?: unknown };
const SEEDS: Seed[] = [
  { id: "root-thread", title: "Resume Workflow Chief Operations", instance: "antigravity_chief", runs: ["running"] },
  { id: "sub-1", title: "Sub-Chief 6 · Docs & Catalog", instance: "claudeAgent_claude_chief", parent: "root-thread", runs: ["completed"] },
  { id: "b-1", title: "ACME-901 build", instance: "claudeAgent_worker-impl", parent: "sub-1", runs: ["completed", "running"], prs: [{ number: 7001, state: "open" }], model: "claude-sonnet-5-5" },
  { id: "b-2", title: "ACME-902 tool-health", instance: "claudeAgent_worker-impl", parent: "sub-1", runs: ["completed"], prs: [{ number: 7002, state: "open" }] },
  { id: "j-1", title: "Critic-spec e1 r5 ACME-903", instance: "claudeAgent_claude_chief", parent: "sub-1", runs: ["failed"] },
  { id: "m-1", title: "Doctor maintainer sweep", instance: "claudeAgent_maintainer", parent: "root-thread", runs: ["completed"] },
  { id: "s-1", title: "settled child", instance: "claudeAgent_worker-impl", parent: "sub-1", runs: ["completed"], settled: true },
  { id: "a-1", title: "archived child", instance: "claudeAgent_worker-impl", parent: "sub-1", runs: ["completed"], archived: true },
  { id: "old-root", title: "Old chief", instance: "antigravity_chief", runs: ["completed"] },
  { id: "lost-leaf", title: "ACME-9 stray", instance: "claudeAgent_worker-impl", parent: "gone-thread", runs: ["completed"] },
];

function t3Store(dir: string, seeds: Seed[] = SEEDS, waits = true): { home: string; cp: string } {
  const home = join(dir, "t3home"), cp = join(dir, "cp");
  mkdirSync(join(home, "userdata"), { recursive: true });
  mkdirSync(cp, { recursive: true });
  const db = new Database(join(home, "userdata", "statev2.sqlite"));
  db.exec(`CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, project_id TEXT NOT NULL, title TEXT NOT NULL, default_provider TEXT NOT NULL, runtime_mode TEXT NOT NULL,
    interaction_mode TEXT NOT NULL, active_provider_thread_id TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL, archived_at TEXT, deleted_at TEXT, payload_json TEXT NOT NULL, provider_instance_id TEXT, fork_run_ids_json TEXT);
    CREATE TABLE orchestration_v2_projection_runs (run_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, ordinal INTEGER NOT NULL, provider TEXT NOT NULL, provider_thread_id TEXT, status TEXT NOT NULL, requested_at TEXT NOT NULL,
    completed_at TEXT, payload_json TEXT NOT NULL, provider_instance_id TEXT);`);
  if (waits) db.exec(`CREATE TABLE orchestration_v2_projection_runtime_requests (runtime_request_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, node_id TEXT NOT NULL, kind TEXT NOT NULL, status TEXT NOT NULL, created_at TEXT NOT NULL);
    CREATE TABLE orchestration_v2_projection_turn_items (turn_item_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, run_id TEXT, type TEXT NOT NULL, status TEXT NOT NULL, payload_json TEXT NOT NULL);`);
  if (waits && seeds.some((s) => s.task || s.tasks !== undefined)) db.exec("CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT PRIMARY KEY, thread_id TEXT, payload_json TEXT NOT NULL)");
  for (const s of seeds) {
    if (waits && s.question) db.query("INSERT INTO orchestration_v2_projection_runtime_requests VALUES (?,?,?,?,?,?)").run(`q-${s.id}`, s.id, `n-${s.id}`, "user_input", "pending", iso(1));
    if (waits && (s.task || s.tasks !== undefined)) db.query("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?,?,?)").run(`p-${s.id}`, s.id, JSON.stringify({ pendingBackgroundTasks: s.tasks ?? [{ taskId: `k-${s.id}`, kind: s.task }] }));
    if (waits && s.item) db.query("INSERT INTO orchestration_v2_projection_turn_items VALUES (?,?,?,?,?,?)").run(`i-${s.id}`, s.id, `${s.id}-r0`, s.item, "running", "{}");
    const payload = {
      modelSelection: { instanceId: s.instance, model: s.model ?? "m" },
      lineage: s.parent ? { parentThreadId: s.parent, relationshipToParent: "subagent", rootThreadId: s.parent } : undefined,
      settledOverride: s.settled ? "settled" : null,
      settledAt: s.settledAt ? iso(30) : undefined,
      pullRequests: s.list ?? [...(s.entries ?? []), ...(s.prs ?? []).map((p) => ({ number: p.number, url: `https://github.com/acme/widgets/pull/${p.number}`, snapshot: { state: p.state, isDraft: p.draft, checksState: p.checks } }))],
    };
    db.query("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)")
      .run(s.id, "p", s.title, "claudeAgent", "full", "default", null, iso(120), iso(s.updated ?? 5), s.archived ? iso(1) : null, null, JSON.stringify(payload), s.instance, null);
    s.runs.forEach((status, i) => db.query("INSERT INTO orchestration_v2_projection_runs VALUES (?,?,?,?,?,?,?,?,?,?)").run(`${s.id}-r${i}`, s.id, i + 1, "claudeAgent", null, status, iso(100 - i), null, "{}", s.instance));
  }
  db.close();
  writeFileSync(join(cp, "chief-target.json"), JSON.stringify({ v: 1, epochs: {}, chiefs: { "chief-neon": { nwo: "acme/widgets", mode: "t3", state: "active", doc: null, manifest: null, epoch: 1, registered_at: iso(600), press: "chief", primary: true, threadId: "root-thread" } } }));
  return { home, cp };
}

function boot(extra: Record<string, string> = {}, seeds?: Seed[], waits?: boolean) {
  const dir = mkdtempSync(join(tmpdir(), "agui-fleet-t3-"));
  const fx = fleetFixture(dir);
  const store = t3Store(dir, seeds, waits);
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, env: { PATH: process.env.PATH, CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), CONFIG_UI_IDLE_MS: "60000", ...fx.env, T3CODE_HOME: store.home, CP_STATE_DIR: store.cp, ...extra } });
  cleanups.push(() => { s.stop(); rmSync(dir, { recursive: true, force: true }); });
  return { ...s, dir };
}
const reader = (dir: string, body: string) => { const f = join(dir, "t3-stub.sh"); writeFileSync(f, `#!/bin/sh\n${body}\n`); chmodSync(f, 0o755); return f; };
const fleet = async (port: number) => (await fetch(`http://127.0.0.1:${port}/api/agui/fleet`, { headers: { "X-Himmel-Token": TOKEN } })).json() as Promise<any>;
const scratch = () => { const d = mkdtempSync(join(tmpdir(), "agui-t3-stub-")); cleanups.push(() => rmSync(d, { recursive: true, force: true })); return d; };
test("12527: the active chief is read from chief-target.json: the primary active entry, its thread and its registration time", () => {
  const dir = scratch();
  const neon = { nwo: "acme/widgets", mode: "t3", state: "active", doc: null, manifest: null, epoch: 1, registered_at: "2026-12-09T08:00:00Z", press: "chief", primary: true, threadId: "root-thread" };
  const cp = join(dir, "cp");
  mkdirSync(cp, { recursive: true });
  writeFileSync(join(cp, "chief-target.json"), JSON.stringify({
    v: 1,
    chiefs: {
      "chief-old": { ...neon, primary: false, registered_at: "2026-12-01T00:00:00Z", threadId: "old-thread" },
      "chief-pending": { ...neon, state: "pending", primary: true, threadId: "p" },
      "chief-neon": neon,
    },
  }));
  expect(readActiveChief({ CP_STATE_DIR: cp })).toEqual({ id: "chief-neon", threadId: "root-thread", doc: null, registeredAt: Date.parse("2026-12-09T08:00:00Z") });
  expect(readActiveChief({ CP_STATE_DIR: join(cp, "missing") })).toBeNull();
  writeFileSync(join(cp, "chief-target.json"), "{not json");
  expect(readActiveChief({ CP_STATE_DIR: cp })).toBeNull();
  const home = join(dir, "home");
  mkdirSync(join(home, ".himmel", "state", "cp"), { recursive: true });
  writeFileSync(join(home, ".himmel", "state", "cp", "chief-target.json"), JSON.stringify({ v: 1, chiefs: { "chief-neon": neon } }));
  expect(readActiveChief({ HOME: home })?.id).toBe("chief-neon");
});

test("the queue counts only waiting runs and dates the oldest request", async () => {
  const { port } = boot({}, [{ ...SEEDS[0], runs: ["running", "queued", "completed", "queued"] }, SEEDS[1]]);
  const { t3Tree } = await fleet(port);
  const by = Object.fromEntries(t3Tree.nodes.map((n: T3Node) => [n.threadId, n]));
  expect(by["root-thread"].queue).toEqual({ count: 2, oldest: Date.parse(iso(99)) });
  expect(by["sub-1"].queue).toEqual({ count: 0, oldest: null });
});

const UNSETTLED = ["b-1", "b-2", "j-1", "lost-leaf", "m-1", "old-root", "root-thread", "sub-1"];

test("12527: the Fleet carries the active chief from chief-target.json and the unsettled lineage from T3's store, with display roles and states", async () => {
  const { port } = boot();
  const b = await fleet(port);
  expect(b.t3Tree.chief).toMatchObject({ id: "chief-neon", threadId: "root-thread" });
  const by = Object.fromEntries(b.t3Tree.nodes.map((n: any) => [n.threadId, n]));
  expect(Object.keys(by).sort()).toEqual(UNSETTLED);
  expect(Object.fromEntries(Object.values(by).map((n: any) => [n.threadId, n.role]))).toEqual({
    "root-thread": "chief", "sub-1": "sub-chief", "b-1": "builder", "b-2": "builder", "j-1": "judge", "m-1": "maintainer", "old-root": "chief", "lost-leaf": "builder" });
  expect(by["b-1"]).toMatchObject({ parent: "sub-1", state: "running", ticket: "ACME-901", prs: [{ number: 7001, open: true }] });
  expect(by["b-2"]).toMatchObject({ state: "waiting" });
  expect(by["j-1"]).toMatchObject({ state: "blocked" });
  expect(by["lost-leaf"].parent).toBeNull();
  expect(Date.now() - by["b-1"].createdAt).toBeGreaterThanOrEqual(119 * 60_000);
});

const DONE_SEEDS: Seed[] = [
  { id: "done", title: "ACME-911 build", instance: "claudeAgent_worker-impl", parent: "sub-1", runs: ["completed"] },
  { id: "ask", title: "ACME-912 build", instance: "claudeAgent_worker-impl", parent: "sub-1", runs: ["completed"], question: true },
  { id: "cmd", title: "ACME-913 build", instance: "claudeAgent_worker-impl", parent: "sub-1", runs: ["completed"], task: "command" },
  { id: "kid", title: "ACME-914 build", instance: "claudeAgent_worker-impl", parent: "sub-1", runs: ["completed"], item: "subagent" },
  { id: "quiet", title: "ACME-915 build", instance: "claudeAgent_worker-impl", parent: "sub-1", runs: ["completed"], prs: [{ number: 7015, state: "open", draft: false, checks: "passing" }], updated: 190 },
  { id: "odd", title: "ACME-916 build", instance: "claudeAgent_worker-impl", parent: "sub-1", runs: ["waiting"] },
];

test("13711: a finished agent is finished beside a waiting one, and each waiting one says what it waits for", async () => {
  const { port } = boot({}, [...SEEDS, ...DONE_SEEDS]);
  const by = Object.fromEntries((await fleet(port)).t3Tree.nodes.map((n: any) => [n.threadId, [n.state, n.waits ?? null]]));
  expect(Object.fromEntries(["done", "ask", "cmd", "kid", "quiet", "odd", "j-1", "b-1"].map((id) => [id, by[id]]))).toEqual({
    done: ["finished", null], ask: ["waiting", "answer"], cmd: ["waiting", "command"], kid: ["waiting", "subagent"],
    quiet: ["waiting", "GO"], odd: ["waiting", "unknown"], "j-1": ["blocked", null], "b-1": ["running", null],
  });
});

test("13711: when the page cannot read what an agent waits for, it does not call it finished", async () => {
  const { port } = boot({}, [...SEEDS, ...DONE_SEEDS.slice(0, 1)], false);
  const by = Object.fromEntries((await fleet(port)).t3Tree.nodes.map((n: any) => [n.threadId, [n.state, n.waits ?? null]]));
  expect(by.done).toEqual(["waiting", "unknown"]);
});

const builder = (id: string, o: Partial<Seed>): Seed => ({ id, title: `ACME-920 ${id}`, instance: "claudeAgent_worker-impl", parent: "sub-1", runs: ["completed"], ...o });
const statesOf = async (seeds: Seed[]) => {
  const { port } = boot({}, [...SEEDS, ...seeds]);
  const by = Object.fromEntries((await fleet(port)).t3Tree.nodes.map((n: any) => [n.threadId, n]));
  return Object.fromEntries(seeds.map((s) => [s.id, [by[s.id].state, by[s.id].waits ?? null]]));
};
const open = (draft?: boolean, checks?: string | null) => [{ number: 7020, state: "open", draft, checks }];

test("13711: waiting for the GO only when the open pull request is no draft and its checks are finished and not red", async () => {
  expect(await statesOf([
    builder("green", { prs: open(false, "passing") }), builder("running", { prs: open(false, "pending") }), builder("red", { prs: open(false, "failing") }),
    builder("draft", { prs: open(true, "passing") }), builder("untold", { prs: open(false) }), builder("nodraftword", { prs: open(undefined, "passing") }),
    builder("draftruns", { prs: open(true, "pending") }), builder("nonumber", { entries: [{ snapshot: { state: "open", isDraft: false, checksState: "passing" } }] }),
  ])).toEqual({ draftruns: ["waiting", "CI"], nonumber: ["waiting", "unknown"], green: ["waiting", "GO"], running: ["waiting", "CI"], red: ["waiting", "unknown"], draft: ["waiting", "unknown"], untold: ["waiting", "unknown"], nodraftword: ["waiting", "unknown"] });
});

test("13711: a question T3 holds open wins over any run, a running command does not, and a card is past once a later run has ended", async () => {
  expect(await statesOf([
    builder("asks", { runs: ["running"], question: true }), builder("busy", { runs: ["running"], item: "command_execution" }),
    builder("before", { runs: ["completed", "running"], question: true }), builder("ended", { runs: ["completed", "completed"], question: true }), builder("takenback", { runs: ["completed", "rolled_back"], question: true }),
    builder("card", { runs: ["running"], item: "link_request" }), builder("cardback", { runs: ["completed", "rolled_back"], item: "link_request" }), builder("cardpast", { runs: ["completed", "completed"], item: "link_request", tasks: [] }),
  ])).toEqual({ asks: ["waiting", "answer"], busy: ["running", null], before: ["waiting", "answer"], ended: ["waiting", "answer"], takenback: ["waiting", "answer"], card: ["waiting", "answer"], cardback: ["waiting", "answer"], cardpast: ["finished", null] });
});

test("13711: a background task list that is no list marks only its own agent as not known", async () => {
  expect(await statesOf([builder("broken", { tasks: { kind: "command" } }), builder("done", {})])).toEqual({ broken: ["waiting", "unknown"], done: ["finished", null] });
});

test("13711: a pull request list that is torn or no list marks only its own agent as not known", async () => {
  expect(await statesOf([builder("torn", { list: "[{" }), builder("nolist", { list: { number: 7020 } }), builder("empty", { list: "" }), builder("off", { list: false }), builder("done", { tasks: [] })])).toEqual({ torn: ["waiting", "unknown"], nolist: ["waiting", "unknown"], empty: ["waiting", "unknown"], off: ["waiting", "unknown"], done: ["finished", null] });
});

test("13711: an empty entry in a pull request list is skipped and the others stay", async () => {
  const { port } = boot({}, [...SEEDS, builder("holes", { entries: [null, 7], prs: open(false, "passing") })]);
  const n = (await fleet(port)).t3Tree.nodes.find((x: any) => x.threadId === "holes");
  expect([n.prs.map((p: any) => p.number), n.waits]).toEqual([[7020], "GO"]);
});

test("13711: a judge is counted by its state, and the four counts add up to the agents under the chief", () => {
  const n = (id: string, role: T3Node["role"], state: T3Node["state"]) => node(id, role, "root", { state });
  const b = (model as any).t3Board({ chief: { id: "c", threadId: "root" }, nodes: [node("root", "chief", null), n("a", "builder", "running"), n("j", "judge", "blocked"), n("k", "judge", "waiting")] }) as Board;
  const r = b.active[0].roll;
  expect([r.running, r.waiting, r.finished, r.failed, r.judges, r.total]).toEqual([1, 1, 0, 1, 2, 3]);
});

test("13711: the line of a chief counts working, waiting, finished and failed agents", () => {
  const n = (id: string, state: T3Node["state"], waits?: string) => node(id, "builder", "root", { state, ...(waits ? { waits } : {}) });
  const b = (model as any).t3Board({ chief: { id: "c", threadId: "root" }, nodes: [node("root", "chief", null), n("a", "running"), n("b", "waiting", "answer"), n("c", "waiting", "GO"), n("d", "finished"), n("e", "blocked")] }) as Board;
  expect(b.active[0].roll).toMatchObject({ running: 1, waiting: 2, finished: 1, failed: 1, waitingGo: 1, total: 5 });
});

test("12527: the active chief carries its registered document name, and a thread settled only by settledAt is not a live node", async () => {
  const { port, dir } = boot({}, [...SEEDS, { id: "sa-1", title: "settled by stamp", instance: "claudeAgent_worker-impl", parent: "sub-1", runs: ["completed"], settledAt: true }]);
  const cp = join(dir, "cp", "chief-target.json");
  const reg = JSON.parse(readFileSync(cp, "utf8"));
  reg.chiefs["chief-neon"].doc = "/somewhere/ACME-nextleg-chief.md";
  writeFileSync(cp, JSON.stringify(reg));
  const b = await fleet(port);
  expect(b.t3Tree.chief).toMatchObject({ id: "chief-neon", doc: "ACME-nextleg-chief" });
  expect(b.t3Tree.nodes.map((n: any) => n.threadId)).not.toContain("sa-1");
  expect(b.t3Tree.nodes.map((n: any) => n.threadId).sort()).toEqual(UNSETTLED);
});

test("12527: a registered chief that is itself a child thread is the chief and its own sub-chiefs keep the sub-chief role", async () => {
  const { port, dir } = boot({}, [...SEEDS,
    { id: "nest-chief", title: "Nested chief", instance: "claudeAgent_claude_chief", parent: "root-thread", runs: ["running"] },
    { id: "nest-sub", title: "Nested sub", instance: "claudeAgent_claude_chief", parent: "nest-chief", runs: ["completed"] },
    { id: "nest-leaf", title: "ACME-904 build", instance: "claudeAgent_worker-impl", parent: "nest-sub", runs: ["completed"] }]);
  const cp = join(dir, "cp", "chief-target.json");
  const reg = JSON.parse(readFileSync(cp, "utf8"));
  reg.chiefs["chief-neon"].threadId = "nest-chief";
  writeFileSync(cp, JSON.stringify(reg));
  const by = Object.fromEntries((await fleet(port)).t3Tree.nodes.map((n: any) => [n.threadId, n.role]));
  expect([by["nest-chief"], by["nest-sub"], by["nest-leaf"]]).toEqual(["chief", "sub-chief", "builder"]);
});

test("12527: the registered thread is the chief even when it has no children and no chief instance", async () => {
  const { port, dir } = boot({}, [...SEEDS, { id: "solo", title: "Solo registered", instance: "claudeAgent_worker-impl", runs: ["running"] }]);
  const cp = join(dir, "cp", "chief-target.json");
  const reg = JSON.parse(readFileSync(cp, "utf8"));
  reg.chiefs["chief-neon"].threadId = "solo";
  writeFileSync(cp, JSON.stringify(reg));
  const by = Object.fromEntries((await fleet(port)).t3Tree.nodes.map((n: any) => [n.threadId, n.role]));
  expect(by["solo"]).toBe("chief");
});

test("12527: t3Threads is the store's list, so delegated tasks appear and an unreadable `t3 thread list` no longer nulls it", async () => {
  const { port } = boot({ CONFIG_UI_T3_THREADS: reader(scratch(), "exit 2") });
  const b = await fleet(port);
  expect(b.t3Threads).not.toBeNull();
  expect(b.t3Threads.map((t: any) => t.threadId).sort()).toEqual(UNSETTLED);
  expect(b.t3Threads.find((t: any) => t.threadId === "b-1")).toMatchObject({ state: "running", pullRequests: 1 });
});

test("12527: the tree answers without waiting on a slow `t3 thread list`", async () => {
  const d = scratch();
  const quick = reader(join(d), 'echo \'{"total":0,"byProvider":{},"byRole":{},"byProviderRole":{}}\'');
  const slowDir = scratch();
  const { port } = boot({ CONFIG_UI_T3_THREADS: reader(slowDir, "sleep 4; exit 2"), CONFIG_UI_T3_COUNTS: quick });
  const t0 = Date.now();
  const b = await fleet(port);
  expect(Date.now() - t0).toBeLessThan(1500);
  expect(b.t3Tree.nodes.length).toBe(UNSETTLED.length);
});

test("12527: with no T3 store the tree is null, and with no chief-target.json it has no chief", async () => {
  const { port } = boot({ T3CODE_HOME: "/nonexistent-t3-home", CP_STATE_DIR: "/nonexistent-cp" });
  expect((await fleet(port)).t3Tree).toBeNull();
  const noChief = boot({ CP_STATE_DIR: "/nonexistent-cp" });
  expect((await fleet(noChief.port)).t3Tree.chief).toBeNull();
});

const node = (threadId: string, role: T3Node["role"], parent: string | null, o: Partial<T3Node> = {}): T3Node =>
  ({ threadId, parent, title: threadId, role, state: "waiting", instance: "claudeAgent_worker-impl", model: null, createdAt: 0, updatedAt: 0, ticket: null, prs: [], ...o });
const TREE: T3Tree = {
  chief: { id: "chief-neon", threadId: "root" },
  nodes: [
    node("root", "chief", null), node("old", "chief", null),
    node("s1", "sub-chief", "root"), node("s2", "sub-chief", "root"),
    node("b1", "builder", "s1", { state: "running", prs: [{ number: 1, url: null, open: true }] }),
    node("b2", "builder", "s1", { waits: "GO", prs: [{ number: 2, url: null, open: true }] }),
    node("b3", "builder", "s1"), node("j1", "judge", "s1"), node("deep", "builder", "b1", { state: "running" }),
    node("m1", "maintainer", "root"), node("stray", "builder", null),
  ],
};
type Board = ReturnType<typeof import("../agui-web/src/fleet-model").t3Board>;

test("12527: t3Board groups Chief -> Sub-Chiefs -> leaves with roll-up counts; the other chiefs are Past chiefs", () => {
  const b = (model as any).t3Board(TREE) as Board;
  expect(b.active.map((g) => g.node.threadId)).toEqual(["root"]);
  expect(b.past.map((g) => g.node.threadId)).toEqual(["old"]);
  const [g] = b.active;
  expect(g.subs.map((s) => s.node.threadId)).toEqual(["s1", "s2"]);
  expect(g.subs[0].leaves.map((l) => l.threadId).sort()).toEqual(["b1", "b2", "b3", "deep", "j1"]);
  expect(g.subs[0].roll).toEqual({ running: 2, waiting: 3, finished: 0, failed: 0, judges: 1, maintainers: 0, openPrs: 2, waitingGo: 1, total: 5 });
  expect(g.subs[1].roll.total).toBe(0);
  expect(g.direct.map((d) => d.threadId)).toEqual(["m1"]);
  expect(b.loose.map((n) => n.threadId)).toEqual(["stray"]);
  expect(g.roll).toMatchObject({ running: 2, judges: 1, maintainers: 1, openPrs: 2, waitingGo: 1 });
});

test("12527: t3Board with no registered chief treats every chief-role root as active and leaves nothing under Past chiefs", () => {
  const b = (model as any).t3Board({ ...TREE, chief: null }) as Board;
  expect(b.active.map((g) => g.node.threadId).sort()).toEqual(["old", "root"]);
  expect(b.past).toEqual([]);
  expect((model as any).t3Board(null)).toEqual({ active: [], past: [], loose: [], total: 0 });
});

const con = (name: string, o: Partial<Row> = {}): Row => ({ name, role: "console", state: "running", live: true, lock: "held", console: name, parent: null, predecessor: null, pid: 1, run: name, model: null, ticket: null, pr: null,
  activity: null, lastEventAt: null, subagents: { total: 0, running: 0 }, failures: 0, agents: [], usage: null, cloud: null, ...o } as Row);
const wk = (name: string, chief: string): Row => ({ ...con(name), role: "worker", console: chief, parent: chief, state: "running" } as Row);

test("12527: a retired console is a Past chief, not a primary one, once the active chief is known; selecting it brings it back", () => {
  const rows = [con("03IS-recovery"), con("08A"), wk("w1", "03IS-recovery"), wk("w2", "08A")];
  const s = (fleetSections as any)(rows, null, NO_FILTERS, [], "chief-neon");
  expect(s.running.filter((g: any) => g.console).map((g: any) => g.console.name)).toEqual([]);
  expect(s.pastChiefs.map((g: any) => g.console.name).sort()).toEqual(["03IS-recovery", "08A"]);
  expect(s.pastChiefs.find((g: any) => g.console.name === "08A").rows.map((r: Row) => r.name)).toEqual(["w2"]);
  expect(s.counts.running).toBe(4);
  const sel = (fleetSections as any)(rows, "08A", NO_FILTERS, [], "chief-neon");
  expect(sel.running.map((g: any) => g.console?.name)).toEqual(["08A"]);
  expect(sel.pastChiefs).toEqual([]);
  const none = (fleetSections as any)(rows, null, NO_FILTERS, [], null);
  expect(none.running.map((g: any) => g.console.name).sort()).toEqual(["03IS-recovery", "08A"]);
});

test("12527: a worker under a Past chief keeps its earlier hop beside it instead of the hop going to Finished", () => {
  const prev = { ...wk("ACME-901-N1a-impl", "08A"), live: false } as Row;
  const rows = [con("08A"), wk("ACME-901-N1-impl", "08A"), prev];
  const s = (fleetSections as any)(rows, null, NO_FILTERS, [], "chief-neon");
  expect(s.pastChiefs.map((g: any) => g.console.name)).toEqual(["08A"]);
  expect((s.hops["ACME-901-N1-impl"] ?? []).map((r: Row) => r.name)).toEqual(["ACME-901-N1a-impl"]);
});

test("12527: when an active and a past worker share a chain key, the earlier hop attaches to the active worker", () => {
  const prev = { ...wk("ACME-905-N1a-impl", "chief-neon"), live: false } as Row;
  const rows = [con("chief-neon"), con("08A"), wk("ACME-905-N1-active", "chief-neon"), wk("ACME-905-N1-past", "08A"), prev];
  const s = (fleetSections as any)(rows, null, NO_FILTERS, [], "chief-neon");
  expect(Object.keys(s.hops)).toEqual(["ACME-905-N1-active"]);
});

test("12527: a registered chief that still has a parent is the active group, and its subtree is not repeated under Past chiefs", () => {
  const tree: T3Tree = { chief: { id: "chief-neon", threadId: "sub" }, nodes: [
    node("top", "chief", null), node("sub", "sub-chief", "top"), node("w1", "builder", "sub"), node("w2", "builder", "top"),
  ] };
  const b = (model as any).t3Board(tree) as Board;
  expect(b.active.map((g) => g.node.threadId)).toEqual(["sub"]);
  expect(b.active[0].direct.map((n) => n.threadId)).toEqual(["w1"]);
  expect(b.past.map((g) => g.node.threadId)).toEqual(["top"]);
  expect(b.past[0].direct.map((n) => n.threadId)).toEqual(["w2"]);
  expect(b.past[0].subs).toEqual([]);
});

test("12527: the board request names the registered document, and falls back to the registry id when there is none", () => {
  const nameOf = (model as any).activeBoardName as (t: T3Tree | null) => string | null;
  expect(nameOf({ chief: { id: "chief-a", threadId: "t", doc: "ACME-nextleg-chief" }, nodes: [] } as T3Tree)).toBe("ACME-nextleg-chief");
  expect(nameOf({ chief: { id: "chief-a", threadId: "t", doc: null }, nodes: [] } as T3Tree)).toBe("chief-a");
  expect(nameOf({ chief: null, nodes: [] })).toBeNull();
  expect(nameOf(null)).toBeNull();
});

test("12527: a local console that is the active chief stays a primary chief", () => {
  const s = (fleetSections as any)([con("chief-neon"), con("03IS-recovery")], null, NO_FILTERS, [], "chief-neon");
  expect(s.running.map((g: any) => g.console.name)).toEqual(["chief-neon"]);
  expect(s.pastChiefs.map((g: any) => g.console.name)).toEqual(["03IS-recovery"]);
});

test("12527: the T3 lane filter keeps the T3 tree when T3 is picked and hides it when only other lanes are", () => {
  const visible = (model as any).t3Visible as (f: typeof NO_FILTERS) => boolean;
  expect(visible(NO_FILTERS)).toBe(true);
  expect(visible({ ...NO_FILTERS, lanes: ["t3"] })).toBe(true);
  expect(visible({ ...NO_FILTERS, lanes: ["native", "t3"] })).toBe(true);
  expect(visible({ ...NO_FILTERS, lanes: ["native"] })).toBe(false);
  expect((filterCount as any)([], { ...NO_FILTERS, lanes: ["t3"] }, [], 8)).toBe(8);
  expect((filterCount as any)([], { ...NO_FILTERS, lanes: ["native"] }, [], 8)).toBe(0);
});

test("12527: the rendered Fleet keeps Past chiefs and the past T3 chief when the local census is unavailable", () => {
  const r = Bun.spawnSync(["bun", "-e", `
    import { createElement } from "react";
    import { renderToStaticMarkup } from "react-dom/server";
    import { FleetPage } from "./src/Fleet";
    globalThis.location = { hash: "" };
    const n = (threadId, role, parent, title) => ({ threadId, parent, title, role, state: "waiting", instance: null, model: null, createdAt: 0, updatedAt: 0, ticket: null, prs: [] });
    const t3Tree = { chief: { id: "chief-neon", threadId: "root" }, nodes: [n("root", "chief", null, "Active chief thread"), n("old", "chief", null, "Retired chief thread"), n("leaf", "builder", "old", "Retired leaf worker")] };
    const html = renderToStaticMarkup(createElement(FleetPage, {
      token: "fixture", state: { fleet: { census: "unavailable", generatedAt: 0, sessions: [], t3Threads: null, t3Tree }, error: null }
    }));
    console.log(JSON.stringify({ section: html.includes('id="fleet-sec-past-chiefs"'), title: html.includes("Retired chief thread") }));
  `], { cwd: join(import.meta.dir, "../agui-web") });
  expect(r.exitCode, r.stderr.toString()).toBe(0);
  expect(JSON.parse(r.stdout.toString())).toEqual({ section: true, title: true });
});

test("12527: the T3 chip counts the fallback thread list when there is no T3 tree", () => {
  const r = Bun.spawnSync(["bun", "-e", `
    import { createElement } from "react";
    import { renderToStaticMarkup } from "react-dom/server";
    import { FleetPage } from "./src/Fleet";
    globalThis.location = { hash: "" };
    const t = (threadId, state) => ({ threadId, title: threadId, state, waitingOn: null, provider: null, model: null, createdAt: 0, updatedAt: 0, pullRequests: 0, backgroundTasks: 0, pids: [] });
    const html = renderToStaticMarkup(createElement(FleetPage, {
      token: "fixture", state: { fleet: { census: "ok", generatedAt: 0, sessions: [], t3Threads: [t("a", "running"), t("b", "waiting"), t("c", "settled")], t3Tree: null }, error: null }
    }));
    console.log(JSON.stringify({ chip: html.includes('t3<span class="fleet-count">2</span>') }));
  `], { cwd: join(import.meta.dir, "../agui-web") });
  expect(r.exitCode, r.stderr.toString()).toBe(0);
  expect(JSON.parse(r.stdout.toString())).toEqual({ chip: true });
});

test("12790: design instances count under their harness role, with no design bucket", async () => {
  const drivers = [["claudeAgent", "claudeAgent_design"], ["antigravity", "antigravity_design"], ["antigravity", "antigravity_creative"], ["codex", "codex_design"]];
  const s = boot({}, drivers.map(([, instance], i) => ({ id: `d-${i}`, title: `ACME-${i} ui`, instance, runs: ["completed"] })));
  const db = new Database(join(s.dir, "t3home", "userdata", "statev2.sqlite"));
  db.exec(`CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT PRIMARY KEY, driver TEXT, provider TEXT, provider_instance_id TEXT);
    CREATE TABLE orchestration_v2_projection_provider_turns (provider_thread_id TEXT, ordinal INTEGER, payload_json TEXT);`);
  drivers.forEach(([driver, instance], i) => {
    db.query("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?,?,?,?)").run(`p-${i}`, driver, driver, instance);
    db.query("UPDATE orchestration_v2_projection_threads SET active_provider_thread_id = ? WHERE thread_id = ?").run(`p-${i}`, `d-${i}`);
  });
  db.close();
  expect((await fleet(s.port)).t3Counts.byRole).toEqual({ claude_standard: 1, antigravity_worker: 2, codex_worker: 1 });
});
