// A fake T3 host laid out where fleet.ts and thread-list.sh both read it: /proc, the agent cgroup scopes, the provider
// registry, T3's provider event logs, a stub `t3` CLI and a statev2.sqlite. Nothing here touches the live ~/.t3.
import { Database } from "bun:sqlite";
import { chmodSync, mkdirSync, symlinkSync, writeFileSync } from "node:fs";
import { join } from "node:path";

export type FakeProc = { pid: number; ppid: number; start: number; cwd: string; argv?: string[] };
export type FakeThread = { id: string; title: string; worktree?: string; settled?: boolean; instance?: string; driver?: string };
export type FakeRegistry = { owner: { pid: number; startTime: string }; processes: { pid: number; startTime: string; threadId?: string }[] };
export type World = {
  boot: string; procs: FakeProc[]; scopes: Record<string, number[]>; registry: Record<string, FakeRegistry>;
  threads: FakeThread[]; logs: Record<string, string>; project: string;
};

export const CHIEF = "thread:chief";
export const PROJECT = "/work/project";

export function baseWorld(): World {
  const boot = "bootfx";
  return {
    boot, project: PROJECT,
    threads: [
      { id: "thr-a", title: "ACME-1 build a", worktree: "/work/wt-a", instance: "claudeAgent_worker-impl", driver: "claudeAgent" },
      { id: "thr-b", title: "ACME-2 build b", worktree: "/work/wt-b", instance: "claudeAgent_worker-impl", driver: "claudeAgent" },
      { id: CHIEF, title: "Fleet chief", instance: "claudeAgent_chief", driver: "claudeAgent" },
      { id: "thr-old", title: "ACME-0 done", worktree: "/work/wt-old", settled: true, instance: "claudeAgent_worker-impl", driver: "claudeAgent" },
    ],
    procs: [
      { pid: 100, ppid: 1, start: 5000, cwd: "/work/main" },
      { pid: 200, ppid: 100, start: 5100, cwd: "/work/wt-a" },
      { pid: 201, ppid: 200, start: 5101, cwd: "/work/wt-a" },
      { pid: 300, ppid: 100, start: 5200, cwd: "/work/wt-b" },
      { pid: 301, ppid: 300, start: 5201, cwd: "/work/wt-b" },
      { pid: 400, ppid: 100, start: 5300, cwd: "/work/main", argv: ["claude", "--session-id=sess-chief-1"] },
      { pid: 401, ppid: 400, start: 5301, cwd: "/work/main" },
      { pid: 500, ppid: 100, start: 5400, cwd: "/work/wt-a" },
      { pid: 600, ppid: 1, start: 5500, cwd: "/work/wt-a" },
      { pid: 700, ppid: 1, start: 7778, cwd: "/work/wt-b" },
      { pid: 800, ppid: 1, start: 8000, cwd: "/work/wt-b" },
    ],
    scopes: {
      "t3code-claude-aaaa.scope": [200, 201], "t3code-claude-bbbb.scope": [300, 301],
      "t3code-claude-cccc.scope": [400, 401], "t3code-acp-dddd.scope": [500],
    },
    registry: {
      "live.json": {
        owner: { pid: 100, startTime: `${boot}:5000` },
        processes: [200, 300, 400, 500].map((pid, i) => ({ pid, startTime: `${boot}:${5100 + i * 100}` })).concat([{ pid: 700, startTime: `${boot}:7777` }]),
      },
      "dead-owner.json": { owner: { pid: 999, startTime: `${boot}:1` }, processes: [{ pid: 800, startTime: `${boot}:8000` }] },
    },
    logs: { "events.chief.log": `{"sessionId":"sess-chief-1","key":"x:thread:${encodeURIComponent(CHIEF)}:y"}\n` },
  };
}

export type Host = {
  dir: string; proc: string; home: string; userdata: string; appSlice: string; bin: string; db: string;
  env: Record<string, string>;
};

export function writeHost(dir: string, w: World): Host {
  const proc = join(dir, "proc"), home = join(dir, "t3home"), userdata = join(home, "userdata"), appSlice = join(dir, "cgroup", "app.slice");
  mkdirSync(join(proc, "sys/kernel/random"), { recursive: true });
  writeFileSync(join(proc, "sys/kernel/random/boot_id"), `${w.boot}\n`);
  for (const p of w.procs) {
    const d = join(proc, String(p.pid));
    mkdirSync(d, { recursive: true });
    writeFileSync(join(d, "stat"), `${p.pid} (comm) S ${p.ppid} ${"0 ".repeat(17)}${p.start} 0 0\n`);
    writeFileSync(join(d, "cmdline"), `${(p.argv ?? ["proc"]).join("\0")}\0`);
    symlinkSync(p.cwd, join(d, "cwd"));
  }
  const slice = join(appSlice, "app-t3code.slice", "app-t3code-agents.slice", "app-t3code-agents-feed.slice");
  for (const [name, pids] of Object.entries(w.scopes)) {
    mkdirSync(join(slice, name), { recursive: true });
    writeFileSync(join(slice, name, "cgroup.procs"), pids.map((p) => `${p}\n`).join(""));
  }
  mkdirSync(join(userdata, "provider-processes"), { recursive: true });
  for (const [name, r] of Object.entries(w.registry)) writeFileSync(join(userdata, "provider-processes", name), JSON.stringify({ version: 1, ...r }));
  mkdirSync(join(userdata, "logs", "provider"), { recursive: true });
  for (const [name, text] of Object.entries(w.logs)) writeFileSync(join(userdata, "logs", "provider", name), text);

  const bin = join(dir, "bin", "t3"), cli = join(dir, "cli");
  mkdirSync(join(dir, "bin"), { recursive: true });
  mkdirSync(cli, { recursive: true });
  writeFileSync(join(cli, "list.json"), JSON.stringify(w.threads.map((t) => ({ threadId: t.id, title: t.title, settled: t.settled === true, status: "idle" }))));
  for (const t of w.threads) writeFileSync(join(cli, `show-${t.id.replace(/\W/g, "_")}.json`), JSON.stringify({ thread: { worktreePath: t.worktree ?? null } }));
  writeFileSync(bin, `#!/bin/sh\ncase "$2" in\n  list) cat "${cli}/list.json" ;;\n  show) cat "${cli}/show-$(printf '%s' "$3" | tr -c 'A-Za-z0-9\\n' _).json" ;;\nesac\n`);
  chmodSync(bin, 0o755);

  const db = join(userdata, "statev2.sqlite");
  writeStore(db, w).close();
  return {
    dir, proc, home, userdata, appSlice, bin, db,
    env: { T3CODE_HOME: home, T3_USERDATA: userdata, T3_PROC: proc, T3_CGROUP_APP_SLICE: appSlice, T3_SEND_PROJECT: w.project, T3_SEND_BIN: bin, HOME: join(dir, "nohome") },
  };
}

export function writeStore(file: string, w: World, wal = false): Database {
  const db = new Database(file);
  if (wal) db.exec("PRAGMA journal_mode = WAL");
  db.exec(`CREATE TABLE IF NOT EXISTS projection_projects (project_id TEXT PRIMARY KEY, workspace_root TEXT NOT NULL, deleted_at TEXT);
    CREATE TABLE IF NOT EXISTS orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, project_id TEXT NOT NULL, title TEXT NOT NULL, created_at TEXT NOT NULL, updated_at TEXT NOT NULL,
      archived_at TEXT, deleted_at TEXT, payload_json TEXT NOT NULL, provider_instance_id TEXT, active_provider_thread_id TEXT);
    CREATE TABLE IF NOT EXISTS orchestration_v2_projection_runs (run_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, ordinal INTEGER NOT NULL, status TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS orchestration_v2_projection_provider_threads (provider_thread_id TEXT PRIMARY KEY, thread_id TEXT, driver TEXT, provider TEXT, provider_instance_id TEXT, updated_at TEXT, payload_json TEXT);
    CREATE TABLE IF NOT EXISTS orchestration_v2_projection_provider_turns (provider_turn_id TEXT PRIMARY KEY, provider_thread_id TEXT NOT NULL, ordinal INTEGER NOT NULL, payload_json TEXT NOT NULL);
    CREATE TABLE IF NOT EXISTS orchestration_events (stream_id TEXT, aggregate_kind TEXT, application_event_version INTEGER, event_type TEXT, sequence INTEGER);`);
  db.query("INSERT OR REPLACE INTO projection_projects VALUES (?,?,NULL)").run("proj-1", w.project);
  db.query("INSERT OR REPLACE INTO projection_projects VALUES (?,?,NULL)").run("proj-2", "/work/other");
  const stamp = new Date().toISOString();
  for (const t of w.threads) {
    const payload = { worktreePath: t.worktree ?? null, settledAt: t.settled ? stamp : undefined, modelSelection: { model: "claude-sonnet-5-5" } };
    db.query("INSERT OR REPLACE INTO orchestration_v2_projection_threads VALUES (?,?,?,?,?,?,?,?,?,?)")
      .run(t.id, "proj-1", t.title, stamp, stamp, null, null, JSON.stringify(payload), t.instance ?? "claudeAgent", `p-${t.id}`);
    db.query("INSERT OR REPLACE INTO orchestration_v2_projection_provider_threads VALUES (?,?,?,?,?,?,?)").run(`p-${t.id}`, t.id, t.driver ?? "claudeAgent", t.driver ?? "claudeAgent", t.instance ?? "claudeAgent", stamp, "{}");
    db.query("INSERT OR REPLACE INTO orchestration_v2_projection_runs VALUES (?,?,?,?)").run(`r-${t.id}`, t.id, 1, "running");
  }
  db.query("INSERT OR REPLACE INTO orchestration_v2_projection_threads VALUES (?,?,?,?,?,?,?,?,?,?)")
    .run("elsewhere", "proj-2", "Other project thread", stamp, stamp, null, null, JSON.stringify({ worktreePath: "/work/wt-a" }), "claudeAgent", null);
  return db;
}
