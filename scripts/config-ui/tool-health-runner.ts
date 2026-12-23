// tool-health-runner.ts — the server's side of GET /api/tool-health: one child process, one job at a time.
// Equal requests share a job. A request gives up after the wait (504) while its job runs on for the next request,
// and a job past the hard limit is killed with the child, which returns all of its memory to the station.
import { spawnSync } from "node:child_process";
import { join } from "node:path";
import type { Job } from "./tool-health-worker";

type Env = Record<string, string | undefined>;
export type ToolHealthReply = { status: 200; body: any } | { status: 503 | 504; body: { state: "error"; error: string; reason: string } };
type Built = { body: string } | { failed: string; killed?: boolean };
type Task = { key: string; job: Job; limitMs: number; done: Promise<Built>; settle: (b: Built) => void };

export const WAIT_MS = 25_000;
export const JOB_LIMIT_MS = 180_000;
export const MAX_JOBS = 4;
const CACHE_MS = 30_000, CACHE_MAX = 8, CACHE_BODY_MAX = 16 * 1024 * 1024, SLOW_MS = 2_000;
const PARAMS = ["days", "since", "model", "lane", "role", "profile", "team"];

const msOf = (v: string | undefined, fallback: number, max: number) => { const n = Number(v); return v && Number.isFinite(n) && n >= 1 ? Math.min(n, max) : fallback; };
const failure = (status: 503 | 504, error: string, reason: string): ToolHealthReply => ({ status, body: { state: "error", error, reason } });

export function createToolHealthRunner(entry = join(import.meta.dir, "tool-health-worker.ts")) {
  const tasks = new Map<string, Task>(), queue: Task[] = [], cache = new Map<string, { until: number; body: string }>();
  const envIds = new WeakMap<Env, number>();
  let child: ReturnType<typeof Bun.spawn> | null = null, running: { task: Task; timer: ReturnType<typeof setTimeout> } | null = null;
  let seq = 0, envs = 0, spawns = 0;

  const finish = (built: Built, ms = 0) => {
    if (!running) return;
    const { task, timer } = running;
    clearTimeout(timer); running = null; tasks.delete(task.key);
    if ("body" in built && ms >= SLOW_MS && built.body.length <= CACHE_BODY_MAX) {
      cache.delete(task.key); cache.set(task.key, { until: Date.now() + CACHE_MS, body: built.body });
      while (cache.size > CACHE_MAX) cache.delete(cache.keys().next().value!);
    }
    task.settle(built);
    pump();
  };
  const drop = () => { const c = child; child = null; if (!c) return; spawnSync("pkill", ["-KILL", "-P", String(c.pid)]); c.kill("SIGKILL"); };
  const start = () => {
    spawns++;
    const c = Bun.spawn([process.execPath, entry], {
      stdin: "ignore", stdout: "ignore", stderr: "inherit",
      ipc(m: { id: number; body?: string; error?: string; ms?: number }) {
        if (child !== c || m.id !== running?.task.job.id) return;
        finish(typeof m.body === "string" ? { body: m.body } : { failed: m.error || "no answer" }, m.ms);
      },
      onExit() { if (child !== c) return; child = null; finish({ failed: "the reader process ended early" }); },
    });
    c.unref();
    return c;
  };
  function pump() {
    if (running || !queue.length) return;
    const task = queue.shift()!;
    running = { task, timer: setTimeout(() => { drop(); finish({ failed: `the scan passed its ${Math.round(task.limitMs / 1000)} s limit and was stopped`, killed: true }); }, task.limitMs) };
    try { child ??= start(); child.send(task.job); } catch (e) { drop(); finish({ failed: String((e as Error)?.message || e) }); }
  }

  async function read(env: Env, repoRoot: string, search: URLSearchParams, now: number): Promise<ToolHealthReply> {
    if (!envIds.has(env)) envIds.set(env, ++envs);
    const query = new URLSearchParams(PARAMS.flatMap((k) => { const v = search.get(k); return v ? [[k, v.slice(0, 200)]] : []; })).toString();
    const key = `${envIds.get(env)}|${repoRoot}|${new Date(now).toISOString().slice(0, 10)}|${query}`;
    const hit = cache.get(key);
    if (hit && Date.now() < hit.until) return { status: 200, body: JSON.parse(hit.body) };
    cache.delete(key);
    let task = tasks.get(key);
    if (!task) {
      if (tasks.size >= MAX_JOBS) return failure(503, "tool-health-busy", `Tool health is already building ${MAX_JOBS} other views. Try again in a moment.`);
      let settle!: Task["settle"];
      const done = new Promise<Built>((r) => { settle = r; });
      task = { key, job: { id: ++seq, env: { ...env }, repoRoot, query, now }, limitMs: msOf(env.HIMMEL_TOOL_HEALTH_LIMIT_MS, JOB_LIMIT_MS, JOB_LIMIT_MS), done, settle };
      tasks.set(key, task); queue.push(task); pump();
    }
    const waitMs = msOf(env.HIMMEL_TOOL_HEALTH_WAIT_MS, WAIT_MS, 120_000);
    let timer: ReturnType<typeof setTimeout> | undefined;
    const built = await Promise.race([task.done, new Promise<null>((r) => { timer = setTimeout(() => r(null), waitMs); })]);
    clearTimeout(timer);
    if (!built) return failure(504, "tool-health-timeout", `Tool health did not finish within ${Math.max(1, Math.round(waitMs / 1000))} s. The scan goes on in the background; try again in a moment.`);
    if ("body" in built) return { status: 200, body: JSON.parse(built.body) };
    return built.killed ? failure(504, "tool-health-timeout", `Tool health could not be built: ${built.failed}.`) : failure(503, "tool-health-failed", `Tool health could not be built: ${built.failed}.`);
  }
  return { read, stop: () => { queue.splice(0).forEach((t) => { tasks.delete(t.key); t.settle({ failed: "the reader was stopped" }); }); drop(); finish({ failed: "the reader was stopped" }); }, stats: () => ({ spawns, jobs: tasks.size, cached: cache.size, pid: child?.pid ?? null }) };
}

export const toolHealthRunner = createToolHealthRunner();
