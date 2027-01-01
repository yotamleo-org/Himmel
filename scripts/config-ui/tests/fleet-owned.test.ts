// Promise: the fleet board stalls the station with two shell readers per poll, and offers "close: kill <pid>" for live Codex, ACP and re-parented T3 workers
import { afterEach, expect, test } from "bun:test";
import { Database } from "bun:sqlite";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, renameSync, rmSync, statSync, symlinkSync, writeFileSync } from "node:fs";
import { createHash } from "node:crypto";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { closeT3Stores, ownedPids, runCmd, procRootOf, readFleet, realFs, t3StoreStats, type FsLike, type OwnedDeps } from "../agui/fleet";
import { baseWorld, CHIEF, writeHost, writeStore, type Host, type World } from "./fixtures/fleet-owned/world";

const cleanups: (() => void)[] = [];
afterEach(() => { closeT3Stores(); while (cleanups.length) cleanups.pop()!(); });

const scratch = () => {
  const d = mkdtempSync(join(tmpdir(), "fleet-owned-"));
  cleanups.push(() => rmSync(d, { recursive: true, force: true }));
  return d;
};
const host = (mutate?: (w: World) => void): Host & { w: World } => {
  const w = baseWorld();
  mutate?.(w);
  return { w, ...writeHost(scratch(), w) };
};
const deps = (h: Host, over: Partial<OwnedDeps> = {}): OwnedDeps => ({ platform: "linux", fs: realFs, run: async () => null, proc: h.proc, userdata: h.userdata, appSlice: h.appSlice, ...over });
const live = (w: World) => w.threads.filter((t) => !t.settled).map((t) => ({ id: t.id, worktree: t.worktree ?? null }));
const pairs = (r: { pid: number; thread: string | null }[]) => r.map((o) => [o.pid, o.thread]).sort((a, b) => (a[0] as number) - (b[0] as number));
const BASE_OWNED = [[200, "thr-a"], [201, "thr-a"], [300, "thr-b"], [301, "thr-b"], [400, CHIEF], [401, CHIEF], [500, "thr-a"]];
const statLine = (pid: number, ppid: number, start: number) => `${pid} (comm) S ${ppid} ${"0 ".repeat(17)}${start} 0 0\n`;
const REAL = (p: string) => join(import.meta.dir, "../..", p);

function reader(h: Host, orphans: string[] = [], extra: Record<string, string | undefined> = {}) {
  const ui = join(h.dir, "ui"), marks = join(h.dir, "spawned.log");
  mkdirSync(ui);
  mkdirSync(join(h.dir, "lanes"));
  symlinkSync(REAL("lanes/plugin-profiles.json"), join(h.dir, "lanes", "plugin-profiles.json"));
  const stub = (name: string, body: string) => { const f = join(h.dir, name); writeFileSync(f, `#!/bin/sh\n${body}\n`); chmodSync(f, 0o755); return f; };
  writeFileSync(join(ui, "fleet.sh"), `#!/bin/sh\necho '{"census":"ok","sessions":[]}'\n`);
  const env = {
    PATH: process.env.PATH, ...h.env, HIMMEL_FLEET_T3_DB_TTL_MS: "0", CLAUDE_SESSIONS_PROC: h.proc,
    CONFIG_UI_T3_THREADS: stub("t3-threads.sh", `echo threads >> "${marks}"\necho '{"threads":[{"threadId":"shell-1","title":"from the shell","state":"running"}],"owned":[]}'`),
    CONFIG_UI_T3_COUNTS: stub("t3-counts.sh", `echo counts >> "${marks}"\nexit 2`),
    CONFIG_UI_ORPHAN_LOOPS: stub("orphans.sh", orphans.map((l) => `echo '${l}'`).join("\n") || "true"),
    ...extra,
  };
  return {
    spawned: () => (existsSync(marks) ? readFileSync(marks, "utf8").split("\n").filter(Boolean) : []),
    read: (seams: Record<string, unknown> = {}) => readFleet({ script: join(ui, "fleet.sh"), env, home: h.dir, now: Date.now(), redact: (s) => s, ...seams }),
  };
}

test("12586: with a readable store a poll spawns neither thread reader; threads, counts and owned pids come from the store", async () => {
  const h = host();
  const r = reader(h, ["pid=201 owner=orphan age=12m", "pid=9999 owner=orphan age=3m"]);
  const f = await r.read();
  expect(r.spawned()).toEqual([]);
  expect(f.t3Tree!.nodes.map((n) => n.threadId).sort()).toEqual(["thr-a", "thr-b", CHIEF].sort());
  expect(f.t3Counts).toEqual({ total: 3, byProvider: { claudeAgent: 3 }, byRole: { claude_worker: 2, chief: 1 }, byProviderRole: { claudeAgent: { claude_worker: 2, chief: 1 } } });
  expect(Object.fromEntries(f.t3Threads!.map((t) => [t.threadId, [...t.pids].sort()]))).toEqual({ "thr-a": [200, 201, 500], "thr-b": [300, 301], [CHIEF]: [400, 401] });
  expect(f.processOrphans).toMatchObject([{ pid: 201, kind: "t3", thread: "thr-a" }, { pid: 9999, kind: "orphan" }]);
});

test.skipIf(process.platform !== "linux")("reading a store with thousands of old sessions writes no temporary file to the drive", async () => {
  const h = host((w) => {
    w.logs = {};
    w.procs.find((p) => p.pid === 400)!.argv = ["claude", "--resume=sess-chief-1"];
  });
  const db = new Database(h.db);
  const add = db.query("INSERT INTO orchestration_v2_projection_provider_threads (provider_thread_id, thread_id, driver, payload_json) VALUES (?,?,?,?)");
  db.transaction(() => {
    for (let i = 0; i < 12_000; i++) add.run(`old-${i}`, `gone-${i}`, "claudeAgent", JSON.stringify({ nativeThreadRef: { nativeId: `sess-old-${i}` }, pad: "x".repeat(1_000) }));
  })();
  db.query("UPDATE orchestration_v2_projection_provider_threads SET payload_json=? WHERE thread_id=?")
    .run(JSON.stringify({ nativeThreadRef: { nativeId: "sess-chief-1" } }), CHIEF);
  db.close();
  const written = () => Number(/^wchar: (\d+)$/m.exec(readFileSync("/proc/self/io", "utf8"))![1]);
  const r = reader(h), before = written();
  const f = await r.read();
  expect(f.t3Tree!.nodes.length).toBe(3);
  expect(f.t3Threads!.find((t) => t.threadId === CHIEF)!.pids).toContain(400);
  expect(written() - before).toBeLessThan(1_000_000);
});

test("Fleet lists a resumed worktree-less session and its child from the provider database without logs",async () => {
  const h = host((w) => {
    w.logs = {};
    w.procs.find((p) => p.pid === 400)!.argv = ["claude", "--resume=sess-chief-1"];
    w.procs.find((p) => p.pid === 401)!.argv = ["tool", "--resume", "unrelated"];
  });
  const db = new Database(h.db);
  db.query("UPDATE orchestration_v2_projection_provider_threads SET payload_json=? WHERE thread_id=?")
    .run(JSON.stringify({ nativeThreadRef: { nativeId: "sess-chief-1" } }), CHIEF);
  db.close();
  const r = reader(h);
  const f = await r.read();
  expect(r.spawned()).toEqual([]);
  expect(f.t3Threads!.find((t) => t.threadId === CHIEF)!.pids).toEqual([400, 401]);
});

test("Fleet accepts split session flags in the log fallback and prefers an explicit session over its resume source", async () => {
  for (const flags of [["--resume", "sess-chief-1"], ["--resume=source", "--session-id", "sess-chief-1"]]) {
    const h = host((w) => { w.procs.find((p) => p.pid === 400)!.argv = ["claude", ...flags]; });
    expect(pairs(await ownedPids(deps(h), live(h.w)))).toEqual(BASE_OWNED);
  }
});

test("Fleet leaves a resumed session unassigned when two threads claim its native id", async () => {
  const h = host((w) => {
    w.threads.push({ id: "another", title: "Another session" });
    w.procs.find((p) => p.pid === 400)!.argv = ["claude", "--resume=sess-chief-1"];
  });
  const db = new Database(h.db);
  db.query("UPDATE orchestration_v2_projection_provider_threads SET payload_json=? WHERE thread_id IN (?,?)")
    .run(JSON.stringify({ nativeThreadRef: { nativeId: "sess-chief-1" } }), CHIEF, "another");
  db.close();
  const f = await reader(h).read();
  expect(f.t3Threads!.flatMap((t) => t.pids)).not.toContain(400);
});

test("14535:a T3 wrapper under a live session is a wait that keeps its thread and shows the thread's title", async () => {
  const f = await reader(host(), ["pid=201 owner=ACME-1_build_a age=40m session=4999"]).read();
  expect(f.processOrphans).toMatchObject([{ pid: 201, kind: "wait", owner: "ACME-1 build a", thread: "thr-a" }]);
});

test("12586: a project root T3 has no record of is not read as every project's threads", async () => {
  const h = host();
  const r = reader(h, [], { T3_SEND_PROJECT: "/work/not-a-project" });
  const f = await r.read();
  expect(r.spawned().sort()).toEqual(["counts", "threads"]);
  expect(f.t3Tree).toBeNull();
  expect(f.t3Threads!.map((t) => t.threadId)).toEqual(["shell-1"]);
});

test("12586: the shell readers run only when the database cannot be read", async () => {
  const h = host();
  writeFileSync(h.db, "this is not a database");
  const r = reader(h);
  const f = await r.read();
  expect(r.spawned().sort()).toEqual(["counts", "threads"]);
  expect(f.t3Tree).toBeNull();
  expect(f.t3Threads!.map((t) => t.threadId)).toEqual(["shell-1"]);
});

test("12586: a re-parented process and an ACP scope process are owned, never an orphan with a kill hint", async () => {
  const h = host((w) => {
    w.procs.push({ pid: 310, ppid: 1, start: 5210, cwd: "/work/wt-b" }, { pid: 311, ppid: 1, start: 5211, cwd: "/nowhere" }, { pid: 510, ppid: 1, start: 5410, cwd: "/work/else" });
    w.scopes["t3code-claude-bbbb.scope"].push(310, 311);
    w.scopes["t3code-acp-eeee.scope"] = [510];
  });
  const f = await reader(h, ["pid=310 owner=orphan age=40m", "pid=510 owner=orphan age=40m", "pid=600 owner=orphan age=40m"]).read();
  expect(f.processOrphans!.map((o) => [o.pid, o.kind])).toEqual([[310, "t3"], [510, "t3"], [600, "orphan"]]);
  expect(pairs(await ownedPids(deps(h), live(h.w)))).toEqual([...BASE_OWNED, [310, "thr-b"], [311, "thr-b"], [510, null]].sort((a, b) => (a[0] as number) - (b[0] as number)));
});

test("12586: a registry root outside every scope brings its descendants, found through the process table", async () => {
  const h = host((w) => {
    w.procs.push({ pid: 520, ppid: 100, start: 5420, cwd: "/work/wt-b" }, { pid: 521, ppid: 520, start: 5421, cwd: "/work/wt-b" });
    w.registry["live.json"].processes.push({ pid: 520, startTime: `${w.boot}:5420` });
  });
  expect(pairs(await ownedPids(deps(h), live(h.w)))).toEqual([...BASE_OWNED, [520, "thr-b"], [521, "thr-b"]].sort((a, b) => (a[0] as number) - (b[0] as number)));
});

test("13327: a worker and its child share one search for a session outside the provider log tail", async () => {
  const h = host((w) => {
    w.logs["events.chief.log"] += '{"sessionId":"other","key":"x:thread:other:y"}\n'.repeat(4_001);
  });
  let reads = 0;
  const fs = { ...realFs, read: async (path: string) => {
    if (path.endsWith("/events.chief.log")) reads++;
    return realFs.read(path);
  } };
  expect(pairs(await ownedPids(deps(h, { fs }), live(h.w)))).toEqual(BASE_OWNED);
  expect(reads).toBe(1);
});

test("13327: a session named only at the end of a long provider log finds its thread at the first look", async () => {
  const h = host((w) => {
    const [name, line] = Object.entries(w.logs)[0], late = "sess-late-1";
    w.procs.find((p) => p.pid === 400)!.argv = ["claude", `--session-id=${late}`];
    w.logs[name] = `${"x".repeat(1023)}\n`.repeat(9 * 1024) + line.replace("sess-chief-1", late);
  });
  expect(pairs(await ownedPids(deps(h), live(h.w)))).toEqual(BASE_OWNED);
});

test("12586: a pid reused since the registry wrote it is not owned, and a registry file whose owner died is skipped", async () => {
  const h = host();
  const owned = async () => (await ownedPids(deps(h), live(h.w))).map((o) => o.pid);
  expect(await owned()).not.toContain(700);
  expect(await owned()).not.toContain(800);
  writeFileSync(join(h.proc, "700", "stat"), statLine(700, 1, 7777));
  expect(await owned()).toContain(700);
  mkdirSync(join(h.proc, "999"));
  writeFileSync(join(h.proc, "999", "stat"), statLine(999, 1, 1));
  expect(await owned()).toContain(800);
  writeFileSync(join(h.proc, "sys/kernel/random/boot_id"), "rebooted\n");
  expect(await owned()).not.toContain(800);
});

const hasJq = Bun.which("jq") !== null;
test.skipIf(!hasJq)("12586: the TypeScript owned set equals thread-list.sh's owned set on one snapshot", async () => {
  const h = host();
  const sh = Bun.spawnSync(["bash", REAL("t3/thread-list.sh")], { env: { PATH: process.env.PATH!, ...h.env }, stdout: "pipe", stderr: "pipe" });
  expect(sh.exitCode, sh.stderr.toString()).toBe(0);
  const bash = JSON.parse(sh.stdout.toString()).owned as { pid: number; thread: string | null }[];
  const ts = await ownedPids(deps(h), live(h.w));
  expect(pairs(bash)).toEqual(BASE_OWNED);
  expect(pairs(ts)).toEqual(pairs(bash));
});

const PS = ["1 0 /sbin/launchd", "100 1 t3-server", "200 100 claude", "201 200 node helper", "300 100 claude", "301 300 node helper", "400 100 claude --session-id=sess-chief-1", "401 400 node helper", "500 100 acp-agent", "600 1 other"].join("\n");
const LSOF = ["p200", "n/work/wt-a", "p201", "n/work/wt-a", "p300", "n/work/wt-b", "p301", "n/work/wt-b", "p400", "n/work/main", "p401", "n/work/main", "p500", "n/work/wt-a"].join("\n");
const mac = async (cmd: string) => (cmd === "ps" ? PS : cmd === "lsof" ? LSOF : null);
const recording = (): FsLike & { seen: string[] } => {
  const seen: string[] = [];
  const guard = (p: string) => { seen.push(p); if (p.startsWith("/proc") || p.startsWith("/sys/fs/cgroup")) throw Object.assign(new Error("ENOENT"), { code: "ENOENT" }); };
  return {
    seen,
    read: async (p) => { guard(p); return realFs.read(p); }, list: async (p) => { guard(p); return realFs.list(p); },
    link: async (p) => { guard(p); return realFs.link(p); }, mtime: async (p) => { guard(p); return realFs.mtime(p); },
  };
};
const sysPaths = (seen: string[]) => seen.filter((p) => p.startsWith("/proc") || p.startsWith("/sys/fs/cgroup"));

test("12586: on darwin owned pids come from the registry with ps and lsof, and no /proc or cgroup path is read", async () => {
  const h = host();
  const fs = recording();
  const calls: string[] = [];
  const got = await ownedPids(deps(h, { platform: "darwin", fs, proc: "/proc", appSlice: "/sys/fs/cgroup/user.slice/app.slice", run: async (c, a) => { calls.push(c); return mac(c); } }), live(h.w));
  expect(pairs(got)).toEqual(BASE_OWNED);
  expect(sysPaths(fs.seen)).toEqual([]);
  expect(calls.sort()).toEqual(["lsof", "ps"]);
  const control = recording();
  await ownedPids(deps(h, { fs: control, proc: "/proc", appSlice: "/sys/fs/cgroup/user.slice/app.slice" }), live(h.w));
  expect(sysPaths(control.seen).length).toBeGreaterThan(0);
});

test("12586: a darwin fleet poll classifies owned pids from the registry and never builds a /proc or cgroup path", async () => {
  const h = host();
  const fs = recording();
  const r = reader(h, ["pid=201 owner=orphan age=12m"], { T3_PROC: undefined, T3_CGROUP_APP_SLICE: undefined, CLAUDE_SESSIONS_PROC: undefined });
  const f = await r.read({ platform: "darwin", fsx: fs, run: mac });
  expect(r.spawned()).toEqual([]);
  expect(sysPaths(fs.seen)).toEqual([]);
  expect(f.processOrphans).toMatchObject([{ pid: 201, kind: "t3", thread: "thr-a" }]);
  expect(Object.fromEntries(f.t3Threads!.map((t) => [t.threadId, [...t.pids].sort()]))["thr-a"]).toEqual([200, 201, 500]);
});

test("12586: a failed ps on darwin keeps the last known owned pids instead of showing live workers as orphans", async () => {
  const h = host();
  const r = reader(h, ["pid=201 owner=orphan age=12m"], { T3_PROC: undefined, T3_CGROUP_APP_SLICE: undefined, CLAUDE_SESSIONS_PROC: undefined });
  const first = await r.read({ platform: "darwin", fsx: realFs, run: mac });
  expect(first.processOrphans).toMatchObject([{ pid: 201, kind: "t3" }]);
  const second = await r.read({ platform: "darwin", fsx: realFs, run: async () => null });
  expect(second.processOrphans).toMatchObject([{ pid: 201, kind: "t3", thread: "thr-a" }]);
});

test("12586: a statev2.sqlite replaced under the same path is reopened, not read from the old inode", async () => {
  const h = host();
  const r = reader(h);
  expect((await r.read()).t3Tree!.nodes.length).toBe(3);
  const w = baseWorld();
  w.threads.push({ id: "thr-new", title: "ACME-3 new", worktree: "/work/wt-new", instance: "claudeAgent_worker-impl", driver: "claudeAgent" });
  writeStore(`${h.db}.next`, w).close();
  renameSync(`${h.db}.next`, h.db);
  expect((await r.read()).t3Tree!.nodes.map((n) => n.threadId)).toContain("thr-new");
});

test("12586: the process root is /proc on Linux, none on darwin, and an explicit seam wins on both", () => {
  expect(procRootOf({}, "linux")).toBe("/proc");
  expect(procRootOf({}, "darwin")).toBeNull();
  expect(procRootOf({ CLAUDE_SESSIONS_PROC: "/fake" }, "darwin")).toBe("/fake");
});

test("12586: the read transaction closes, the version gate skips unchanged reads, and the WAL shrinks after a checkpoint", async () => {
  const h = host();
  const writer = new Database(h.db);
  writer.exec("PRAGMA journal_mode = WAL");
  writer.exec("PRAGMA wal_autocheckpoint = 0");
  writer.exec("PRAGMA busy_timeout = 0");
  const r = reader(h);
  const add = (n: number) => {
    for (let i = 0; i < n; i++) {
      writer.query("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?,?,?,?,?,?,?)")
        .run(`bulk-${Date.now()}-${i}`, "proj-1", "x".repeat(2000), "2026-01-01T00:00:00Z", "2026-01-01T00:00:00Z", null, null, "{}", "claudeAgent", null);
    }
  };
  await r.read();
  expect(t3StoreStats(h.db)).toMatchObject({ inTransaction: false, reads: 1 });
  await r.read();
  expect(t3StoreStats(h.db)).toMatchObject({ inTransaction: false, reads: 1 });
  add(40);
  expect(statSync(`${h.db}-wal`).size).toBeGreaterThan(0);
  const f = await r.read();
  expect(f.t3Tree!.nodes.length).toBe(43);
  expect(t3StoreStats(h.db)).toMatchObject({ inTransaction: false, reads: 2 });

  const pinned = new Database(h.db, { readonly: true });
  pinned.exec("BEGIN");
  pinned.query("SELECT count(*) FROM orchestration_v2_projection_threads").get();
  add(1);
  expect((writer.query("PRAGMA wal_checkpoint(TRUNCATE)").get() as { busy: number }).busy).toBe(1);
  pinned.exec("COMMIT");
  pinned.close();

  expect((writer.query("PRAGMA wal_checkpoint(TRUNCATE)").get() as { busy: number }).busy).toBe(0);
  expect(statSync(`${h.db}-wal`).size).toBe(0);
  writer.close();
});

const hasCounts = Bun.which("sqlite3") !== null && Bun.which("python3") !== null;
test.skipIf(!hasCounts)("12586: the store's counts equal thread-context-table.sh --counts on the same database", async () => {
  const h = host();
  const sh = Bun.spawnSync(["bash", REAL("t3/thread-context-table.sh"), "--counts"], {
    env: { PATH: process.env.PATH!, HOME: h.env.HOME, T3CODE_HOME: h.home, T3_CTX_DB: h.db, T3_SEND_PROJECT: h.w.project, XDG_STATE_HOME: join(h.dir, "state"), T3_CTX_CACHE: join(h.dir, "ctx-cache.json") },
    stdout: "pipe", stderr: "pipe",
  });
  expect(sh.exitCode, sh.stderr.toString()).toBe(0);
  const f = await reader(h).read();
  expect(f.t3Counts).toEqual(JSON.parse(sh.stdout.toString()));
});

test("12586: a command killed at its output limit is a failure, not a partial table", async () => {
  expect(await runCmd("head", ["-c", "9000000", "/dev/zero"])).toBeNull();
  expect(await runCmd("printf", ["a b"])).toBe("a b");
  expect(await runCmd("sh", ["-c", "printf x; exit 1"])).toBe("x");
  expect(await runCmd("sh", ["-c", "printf x; kill -TERM $$"])).toBeNull();
});

type Linked = { scopes: Record<string, number[]>; acp?: Record<number, string>; codex?: Record<number, string[]>; bound?: [string, string][]; natives?: [string, string, string?][] };
const NATIVE = (n: number) => `01a20000-0000-7000-8000-${String(n).padStart(12, "0")}`;
function linked(l: Linked) {
  const h = host((w) => {
    for (const pids of Object.values(l.scopes)) for (const pid of pids) {
      const inst = l.acp?.[pid];
      w.procs.push({ pid, ppid: 100, start: 9000 + pid, cwd: "/work/wt-a", argv: inst ? ["agy", "acp", "--gemini-dir", join("/u", createHash("sha256").update(inst).digest("hex"))] : undefined });
    }
    Object.assign(w.scopes, l.scopes);
  });
  for (const [pid, ids] of Object.entries(l.codex ?? {})) {
    mkdirSync(join(h.proc, pid, "fd"));
    ids.forEach((id, i) => symlinkSync(`/u/codex/thread-writer-locks/${id}.lock`, join(h.proc, pid, "fd", String(10 + i))));
  }
  const db = new Database(h.db);
  db.exec(`CREATE TABLE orchestration_v2_projection_provider_sessions (provider_session_id TEXT PRIMARY KEY, status TEXT, provider_instance_id TEXT);
    CREATE TABLE orchestration_v2_projection_provider_session_bindings (provider_session_id TEXT, thread_id TEXT);`);
  const bind = (id: string, status: string, inst: string, thread: string) => {
    db.query("INSERT INTO orchestration_v2_projection_provider_sessions VALUES (?,?,?)").run(id, status, inst);
    db.query("INSERT INTO orchestration_v2_projection_provider_session_bindings VALUES (?,?)").run(id, thread);
  };
  (l.bound ?? []).forEach(([inst, thread], i) => bind(`s${i}`, "ready", inst, thread));
  bind("gone", "stopped", "antigravity_chief", "thr-b");
  for (const [native, thread, forkedFrom] of l.natives ?? []) {
    db.query("INSERT INTO orchestration_v2_projection_provider_threads (provider_thread_id, thread_id, driver, payload_json) VALUES (?,?,?,?)")
      .run(`pt-${native}`, thread, "codex", JSON.stringify({ nativeThreadRef: { nativeId: native }, forkedFrom: forkedFrom ? { providerThreadId: `pt-${forkedFrom}` } : null }));
  }
  db.close();
  return h;
}
const threadsOf = async (h: Host) => Object.fromEntries((await reader(h).read()).t3Threads!.map((t) => [t.threadId, { pids: t.pids.filter((p) => p >= 1000).sort((a, b) => a - b), shared: [...(t.sharedPids ?? [])].sort((a, b) => a - b) }]));

test("12722: an ACP scope is attributed to the thread its instance's live session is bound to", async () => {
  const t = await threadsOf(linked({ scopes: { "t3code-acp-chief.scope": [1000, 1001] }, acp: { 1000: "antigravity_chief" }, bound: [["antigravity_chief", CHIEF]] }));
  expect(t[CHIEF]).toEqual({ pids: [1000, 1001], shared: [] });
  expect([t["thr-a"].pids, t["thr-b"].pids]).toEqual([[], []]);
});

test("12722: an ACP instance serving two threads lists its pids under both and marks them shared", async () => {
  const t = await threadsOf(linked({ scopes: { "t3code-acp-x.scope": [1000] }, acp: { 1000: "antigravity" }, bound: [["antigravity", CHIEF], ["antigravity", "thr-b"]] }));
  expect(t[CHIEF]).toEqual({ pids: [1000], shared: [1000] });
  expect(t["thr-b"]).toEqual({ pids: [1000], shared: [1000] });
});

test("12722: two ACP scopes of one instance are not attributed through its bindings", async () => {
  const t = await threadsOf(linked({ scopes: { "t3code-acp-x.scope": [1000], "t3code-acp-y.scope": [1002] }, acp: { 1000: "antigravity", 1002: "antigravity" }, bound: [["antigravity", CHIEF]] }));
  expect(t[CHIEF].pids).toEqual([]);
});

test("12722: a Codex scope is attributed to the thread whose writer lock it holds, a native subagent to its parent", async () => {
  const t = await threadsOf(linked({ scopes: { "t3code-codex-w.scope": [1000, 1001] }, codex: { 1000: [NATIVE(1), NATIVE(2)] }, natives: [[NATIVE(1), "thr-b"], [NATIVE(2), "thread:subagent:x", NATIVE(1)]] }));
  expect(t["thr-b"]).toEqual({ pids: [1000, 1001], shared: [] });
  expect(t["thr-a"].pids).toEqual([]);
});

test("12722: a Codex app-server with two loaded threads is shared, also when the second one is not listed", async () => {
  for (const second of ["thr-a", "thr-old", null]) {
    const t = await threadsOf(linked({ scopes: { "t3code-codex-s.scope": [1000] }, codex: { 1000: [NATIVE(1), NATIVE(2)] }, natives: [[NATIVE(1), "thr-b"], ...(second ? [[NATIVE(2), second] as [string, string]] : [])] }));
    expect(t["thr-b"]).toEqual({ pids: [1000], shared: [1000] });
  }
});

test("12722: a child reading another thread's rollout file does not make a Codex scope shared", async () => {
  const h = linked({ scopes: { "t3code-codex-r.scope": [1000, 1001] }, codex: { 1000: [NATIVE(1)], 1001: [] }, natives: [[NATIVE(1), "thr-b"], [NATIVE(2), "thr-a"]] });
  symlinkSync(`/u/codex/sessions/2026/01/01/rollout-2026-01-01T00-00-00-${NATIVE(2)}.jsonl`, join(h.proc, "1001", "fd", "3"));
  const t = await threadsOf(h);
  expect(t["thr-b"]).toEqual({ pids: [1000, 1001], shared: [] });
});

test("12722: a Codex scope with no loaded thread is not attributed by a child's working directory", async () => {
  const t = await threadsOf(linked({ scopes: { "t3code-codex-i.scope": [1000] } }));
  expect(t["thr-a"].pids).toEqual([]);
});

test("an older ownership match across a chunk boundary needs no whole provider log", async () => {
  const h = host((w) => {
    const name = "events.chief.log";
    const filler = '{"sessionId":"other","key":"x:thread:other:y","text":"' + "漢".repeat(80) + '"}\n';
    w.logs[name] = "x".repeat(256 * 1024 - 20) + "\n" + w.logs[name] + filler.repeat(4100);
  });
  let whole = 0;
  const fs = { ...realFs, read: async (path: string) => {
    if (path.endsWith("events.chief.log")) whole++;
    return realFs.read(path);
  } };
  expect(pairs(await ownedPids(deps(h, { fs }), live(h.w)))).toEqual(BASE_OWNED);
  expect(whole).toBe(0);
});
