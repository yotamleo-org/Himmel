#!/usr/bin/env bun
import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { cpus, homedir, hostname, totalmem } from "node:os";
import { join } from "node:path";

import cgroup from "../himmelctl/lib/cgroup.js";
import { CHROME_UNIT } from "../config-ui/station-pressure";
import { readPrivateFile } from "../config-ui/token-file";
import { append } from "./cgroup-sampler";

type Env = Record<string, string | undefined>;
export type Class = "chief" | "worker" | "unknown";
type Node = { threadId: string; parent: string | null; role: string; ticket?: string | null };
type Scope = { unit: string; dir: string; home: string; pids: number[] };
type Info = { cls: Class; threadId?: string; ticket?: string; shared?: boolean };
type Infos = Map<string, Info>;
type Changes = Generator<() => void, void>;
export type Oom = { unit: string; ts: number };
export type State = {
  since?: number; seen?: Set<string>; last?: Infos; slices?: Map<string, string>;
  groups?: Map<string, { at: number; pids: number[] }>; kept?: { at: number; groups: string; fleet: unknown };
};
export type Options = {
  env: Env;
  cgroupRoot?: string;
  fleet: () => Promise<unknown>;
  systemctl?: (args: string[]) => boolean;
  setOomAdj?: (pid: number, value: string) => void;
  journal?: (since: number) => Oom[] | null;
  state?: State;
  host?: { cpus: number; mem: number };
  now?: () => number;
};

const INTERVAL_MS = 5_000;
const KEEP_MS = 60_000;
const M = 1024 ** 2;
const DEFAULT_PORT = 47391;

export type SliceCaps = { CPUWeight: number; CPUQuota: number; IOWeight: number; MemoryHigh: number; MemoryMax: number };
const SLICE_SHAPE = {
  agents: { cores: 0.75, weight: 15, io: 20, high: 0.55, max: 0.7 },
  batch: { cores: 0.5, weight: 10, io: 15, high: 0.26, max: 0.35 },
};

export function sliceCaps(kind: "agents" | "batch", host: { cpus: number; mem: number }): SliceCaps {
  const k = SLICE_SHAPE[kind];
  const cores = Math.max(1, Math.min(host.cpus - 2, Math.floor(host.cpus * k.cores)));
  const mib = (f: number) => Math.floor((host.mem * f) / M) * M;
  return { CPUWeight: k.weight, CPUQuota: cores * 100, IOWeight: k.io, MemoryHigh: mib(k.high), MemoryMax: mib(k.max) };
}

const home = (env: Env) => env.HOME || homedir();
const stateDir = (env: Env) => env.HIMMEL_CGROUP_STATE_DIR || join(home(env), ".himmel", "state");
const wardenDir = (env: Env) => join(stateDir(env), "cgroup-warden");
const eventsFile = (env: Env) => env.HIMMEL_CGROUP_EVENTS_LEDGER || join(home(env), ".himmel", "cgroup-events.jsonl");
const unitFile = (env: Env) => join(env.XDG_CONFIG_HOME || join(home(env), ".config"), "systemd", "user", "himmel-cgroup-warden.service");

const read = (file: string): string | null => {
  try { return readFileSync(file, "utf8").trim(); } catch { return null; }
};
const bytes = (file: string): number | null => {
  const text = read(file);
  return text !== null && /^\d+$/.test(text) ? Number(text) : null;
};
const list = (dir: string): string[] => {
  try { return readdirSync(dir); } catch { return []; }
};

const userRoot = (env: Env) => {
  const uid = process.getuid?.() ?? 0;
  return env.HIMMEL_CGROUP_ROOT || `/sys/fs/cgroup/user.slice/user-${uid}.slice/user@${uid}.service`;
};

type Tree = { homes: { name: string; dir: string }[]; scopes: Scope[]; batch: string | null };

function scan(root: string): Tree {
  const agents = join(root, "app.slice", "app-t3code.slice", "app-t3code-agents.slice");
  const homes = list(agents).filter((n) => /^app-t3code-agents-[\w-]+\.slice$/.test(n)).map((name) => ({ name, dir: join(agents, name) }));
  const scopes: Scope[] = [];
  for (const h of homes) {
    for (const unit of list(h.dir)) {
      if (!/^t3code-[\w.-]+\.scope$/.test(unit)) continue;
      const dir = join(h.dir, unit);
      const pids = (read(join(dir, "cgroup.procs")) ?? "").split("\n").filter(Boolean).map(Number);
      scopes.push({ unit, dir, home: h.name, pids });
    }
  }
  const batch = join(root, "himmel.slice", "himmel-batch.slice");
  return { homes, scopes, batch: existsSync(batch) ? batch : null };
}

export function readChiefs(env: Env): Set<string> | null {
  const file = join(env.CP_STATE_DIR || join(home(env), ".himmel", "state", "cp"), "chief-target.json");
  let text: string;
  try { text = readFileSync(file, "utf8"); } catch (e) {
    return (e as NodeJS.ErrnoException).code === "ENOENT" ? new Set() : null;
  }
  try {
    const reg = JSON.parse(text);
    if (reg?.v !== 1 || !reg.chiefs || typeof reg.chiefs !== "object") return null;
    return new Set(Object.values(reg.chiefs as Record<string, { threadId?: unknown }>).flatMap((e) => (typeof e?.threadId === "string" && e.threadId ? [e.threadId] : [])));
  } catch {
    return null;
  }
}

function classify(scope: Scope, nodes: Map<string, Node>, threadOf: Map<number, string[]>, sharedPids: Set<number>, chiefs: Set<string>): Info {
  const threads = [...new Set(scope.pids.flatMap((p) => threadOf.get(p) ?? []))];
  const shared = threads.length > 1 || scope.pids.some((p) => sharedPids.has(p));
  const of = (cls: Class, id?: string): Info => ({ cls, threadId: id, ticket: (id && nodes.get(id)?.ticket) || undefined });
  const chief = threads.find((id) => chiefs.has(id) || ["chief", "sub-chief"].includes(nodes.get(id)?.role ?? ""));
  if (chief) return of("chief", chief);
  if (shared || threads.length !== 1 || scope.unit.startsWith("t3code-acp-")) return { ...of("unknown"), shared };
  const node = nodes.get(threads[0]);
  return of(node && ["builder", "judge"].includes(node.role) ? "worker" : "unknown", threads[0]);
}

function classifyAll(scopes: Scope[], answer: unknown, chiefs: Set<string> | null): Infos | null {
  const fleet = answer as { t3Tree?: { nodes?: Node[] } | null; t3Threads?: { threadId: string; pids: number[]; sharedPids?: number[] }[] | null } | null;
  const nodeList = fleet?.t3Tree?.nodes;
  const threadList = fleet?.t3Threads;
  if (chiefs === null || !Array.isArray(nodeList) || !Array.isArray(threadList)) return null;
  const nodes = new Map(nodeList.map((n) => [n.threadId, n]));
  const threadOf = new Map<number, string[]>();
  for (const t of threadList) for (const p of t.pids ?? []) threadOf.set(p, [...(threadOf.get(p) ?? []), t.threadId]);
  const sharedPids = new Set(threadList.flatMap((t) => t.sharedPids ?? []));
  return new Map(scopes.map((s) => [s.unit, classify(s, nodes, threadOf, sharedPids, chiefs)]));
}

export function homeGrants(chiefs: Record<string, number>): Record<string, { share: number; low: number }> {
  const { MemoryLow: each, MemoryLow_total: total } = cgroup.loadValues().class_values.chief;
  const claimed = Object.values(chiefs).reduce((a, n) => a + n, 0);
  return Object.fromEntries(Object.entries(chiefs).map(([name, n]) => {
    const share = claimed * each > total ? Math.floor((total * n) / claimed / M) * M : n * each;
    return [name, { share, low: n ? Math.min(each, Math.floor(share / n / M) * M) : 0 }];
  }));
}

function setProps(o: Options, unit: string, props: string[]): boolean {
  const args = ["--user", "set-property", "--runtime", unit, ...props];
  if (o.systemctl) return o.systemctl(args);
  const r = spawnSync("systemctl", args, { encoding: "utf8", timeout: 5_000 });
  if (r.status === 0) return true;
  console.error(`cgroup-warden: systemctl ${args.join(" ")} failed: ${r.error?.message ?? r.stderr}`);
  return false;
}

function setAdj(o: Options, pids: number[], value: string) {
  for (const pid of pids) {
    try {
      if (o.setOomAdj) o.setOomAdj(pid, value);
      else writeFileSync(`/proc/${pid}/oom_score_adj`, value);
    } catch (e) {
      if (!["ENOENT", "ESRCH"].includes((e as NodeJS.ErrnoException).code ?? "")) console.error(`cgroup-warden: oom_score_adj of ${pid} not set: ${(e as Error).message}`);
    }
  }
}

const touchedFile = (env: Env) => join(wardenDir(env), "touched.jsonl");

function touch(env: Env, row: Record<string, unknown>) {
  append(touchedFile(env), { ts: new Date().toISOString(), ...row });
}

function event(env: Env, ts: number, source: string, unit: string, cause: string, info: Info | undefined, reason: string) {
  append(eventsFile(env), {
    v: 1, ts: new Date(ts).toISOString(), host: hostname(), source, kind: "cgroup-event", unit, class: info?.cls ?? "unknown", cause,
    ...(info?.threadId ? { threadId: info.threadId } : {}), ...(info?.ticket ? { ticket: info.ticket } : {}), reason,
  });
}

function* capWorker(o: Options, s: Scope, info: Info): Changes {
  if (read(join(s.dir, "memory.max")) !== "max") return;
  const current = bytes(join(s.dir, "memory.current"));
  const swap = bytes(join(s.dir, "memory.swap.current"));
  if (current === null || swap === null) return;
  const values = cgroup.loadValues();
  const w = values.class_values.worker;
  const margin = values.profiles.station.precheck;
  const high = Math.max(w.MemoryHigh, current + margin.MemoryHigh);
  const swapMax = Math.max(w.MemorySwapMax, swap + margin.MemorySwapMax);
  const props = [`MemoryHigh=${high}`, `MemoryMax=${high + (w.MemoryMax - w.MemoryHigh)}`, `MemorySwapMax=${swapMax}`, `CPUWeight=${w.CPUWeight}`];
  yield () => {
    touch(o.env, { unit: s.unit, dir: s.dir, class: "worker", props, oom_adj: true });
    if (!setProps(o, s.unit, props)) return;
    setAdj(o, s.pids, String(w.oom_score_adj));
    if (high > w.MemoryHigh || swapMax > w.MemorySwapMax) event(o.env, Date.now(), "sampler", s.unit, "late-classified", info, `capped above the class value: usage ${current}, swap ${swap}`);
  };
}

const UNCAPPED = ["MemoryHigh=infinity", "MemoryMax=infinity", "MemorySwapMax=infinity", "CPUWeight=100"];

function uncapShared(o: Options, s: Scope) {
  setAdj(o, s.pids, "300");
  touch(o.env, { unit: s.unit, dir: s.dir, class: "worker", props: UNCAPPED, oom_adj: false });
  setProps(o, s.unit, UNCAPPED);
}

function* protect(o: Options, unit: string, dir: string, low: number, undoCap: Scope | null): Changes {
  const props = undoCap ? [...UNCAPPED] : [];
  if (bytes(join(dir, "memory.low")) !== low) props.push(`MemoryLow=${low}`);
  if (!props.length) return;
  yield () => {
    if (undoCap) setAdj(o, undoCap.pids, "300");
    touch(o.env, { unit, dir, class: "chief", props, oom_adj: false });
    setProps(o, unit, props);
  };
}

const limit = (file: string): number | null => (read(file) === "max" ? Infinity : bytes(file));

function sliceMatches(dir: string, c: SliceCaps): boolean | null {
  const cpu = read(join(dir, "cpu.max"))?.split(" ");
  const io = /^default (\d+)/.exec(read(join(dir, "io.weight")) ?? "")?.[1];
  const seen = [cpu ? Number(cpu[0]) / (Number(cpu[1]) / 100) : null, bytes(join(dir, "cpu.weight")), io ? Number(io) : null, limit(join(dir, "memory.high")), limit(join(dir, "memory.max"))];
  const want = [c.CPUQuota, c.CPUWeight, c.IOWeight, c.MemoryHigh, c.MemoryMax];
  if (seen.some((v, i) => v !== null && v !== want[i])) return false;
  return seen.some((v, i) => v === null && i !== 2) ? null : true;
}

function* capSlice(o: Options, unit: string, dir: string, c: SliceCaps): Changes {
  const props = [`CPUWeight=${c.CPUWeight}`, `CPUQuota=${c.CPUQuota}%`, `IOWeight=${c.IOWeight}`, `MemoryHigh=${c.MemoryHigh}`, `MemoryMax=${c.MemoryMax}`];
  const key = props.join(" ");
  const cache = ((o.state ??= {}).slices ??= new Map());
  const matches = sliceMatches(dir, c);
  if (matches === true || (matches === null && cache.get(unit) === key)) return;
  yield () => {
    touch(o.env, { unit, dir, class: "slice", props, oom_adj: false });
    if (setProps(o, unit, props)) cache.set(unit, key);
  };
}

function protectChrome(o: Options) {
  if (!existsSync(join(stateDir(o.env), "cgroup-warden.desktop-on"))) return;
  const app = join(o.cgroupRoot ?? userRoot(o.env), "app.slice");
  const low = cgroup.loadValues().class_values.desktop.chrome_MemoryLow;
  for (const unit of list(app)) {
    if (!unit.endsWith(".scope") || !CHROME_UNIT.test(unit)) continue;
    const dir = join(app, unit);
    if (bytes(join(dir, "memory.low")) === low) continue;
    const props = [`MemoryLow=${low}`];
    touch(o.env, { unit, dir, class: "desktop", props, oom_adj: false });
    setProps(o, unit, props);
  }
}

function cappedByUs(env: Env): Set<string> {
  const out = new Set<string>();
  for (const line of (read(touchedFile(env)) ?? "").split("\n")) {
    try {
      const r = JSON.parse(line);
      if (r.class === "worker") out.add(r.dir);
    } catch { }
  }
  return out;
}

function recordOoms(o: Options, state: State, infos: Infos, now: number) {
  const seen = (state.seen ??= new Set());
  const ooms = (o.journal ?? readJournal)(state.since!);
  if (ooms === null) return;
  state.since = now - INTERVAL_MS * 2;
  for (const e of ooms) {
    const key = `${e.unit}|${e.ts}`;
    if (seen.has(key)) continue;
    seen.add(key);
    event(o.env, e.ts, "journal", e.unit, "cgroup-oom", state.last?.get(e.unit) ?? infos.get(e.unit), "killed by the OOM killer");
  }
}

function* changes(o: Options, { homes, scopes, batch }: Tree, infos: Infos): Changes {
  const grants = homeGrants(Object.fromEntries(homes.map((h) => [h.name, scopes.filter((s) => s.home === h.name && infos.get(s.unit)!.cls === "chief").length])));
  for (const h of homes) yield* protect(o, h.name, h.dir, grants[h.name].share, null);

  const observe = existsSync(join(stateDir(o.env), "cgroup-warden.observe"));
  if (!observe) {
    const host = o.host ?? { cpus: cpus().length, mem: totalmem() };
    for (const h of homes) yield* capSlice(o, h.name, h.dir, sliceCaps("agents", host));
    if (batch) yield* capSlice(o, "himmel-batch.slice", batch, sliceCaps("batch", host));
  }
  const capped = cappedByUs(o.env);
  for (const s of scopes) {
    const info = infos.get(s.unit)!;
    if (info.cls === "chief") {
      const undo = capped.has(s.dir) && read(join(s.dir, "memory.max")) !== "max";
      yield* protect(o, s.unit, s.dir, grants[s.home].low, undo ? s : null);
    } else if (info.cls === "worker" && !observe) {
      yield* capWorker(o, s, info);
    } else if ((info.shared || (info.cls === "unknown" && s.unit.startsWith("t3code-codex-"))) && capped.has(s.dir) && read(join(s.dir, "memory.max")) !== "max") {
      yield () => uncapShared(o, s);
    }
  }
}

export async function tick(o: Options): Promise<void> {
  const state = (o.state ??= {});
  state.since ??= Date.now() - INTERVAL_MS * 2;
  const root = o.cgroupRoot ?? userRoot(o.env);
  const now = o.now ? o.now() : performance.now();
  const recent = (ts: number) => now >= ts && now - ts < KEEP_MS;
  let tree = scan(root);
  const seen = new Map(tree.scopes.map((s) => {
    const was = state.groups?.get(s.dir);
    const same = was && (!s.pids.length || s.pids.some((p) => was.pids.includes(p)));
    return [s.dir, { at: same ? was.at : now, pids: s.pids }];
  }));
  state.groups = seen;
  const groups = [...seen.keys()].sort().join("\n");

  const kept = state.kept;
  let infos = kept && recent(kept.at) && kept.groups === groups ? classifyAll(tree.scopes, kept.fleet, readChiefs(o.env)) : null;
  if (infos && tree.scopes.some((s) => infos!.get(s.unit)!.cls === "unknown" && recent(seen.get(s.dir)!.at))) infos = null;
  if (infos && !changes(o, tree, infos).next().done) infos = null;
  let due: Iterable<() => void> = [];
  if (!infos) {
    state.kept = undefined;
    const fleet = await o.fleet();
    tree = scan(root);
    infos = classifyAll(tree.scopes, fleet, readChiefs(o.env));
    if (infos) {
      state.kept = { at: now, groups, fleet };
      due = changes(o, tree, infos);
    }
  }

  let known: Record<string, Class> = {};
  try { known = JSON.parse(readFileSync(join(wardenDir(o.env), "classes.json"), "utf8")); } catch { }
  const labels: Infos = infos ?? new Map(tree.scopes.map((s) => [s.unit, { cls: known[s.unit] ?? "unknown" }]));
  const last = (state.last ??= new Map());
  for (const [unit, info] of labels) if (info.threadId || info.shared) last.set(unit, info);
  recordOoms(o, state, labels, Date.now());
  protectChrome(o);
  if (!infos) return;

  mkdirSync(wardenDir(o.env), { recursive: true, mode: 0o700 });
  writeFileSync(join(wardenDir(o.env), "classes.json"), `${JSON.stringify(Object.fromEntries([...infos].map(([u, i]) => [u, i.cls])), null, 2)}\n`);
  for (const change of due) change();
}

function readJournal(since: number): Oom[] | null {
  const r = spawnSync("journalctl", ["--user", "--identifier=systemd", `--since=@${Math.floor(since / 1000)}`, "--output=json", "--no-pager"], { encoding: "utf8", timeout: 4_000, maxBuffer: 8 * M });
  if (r.status !== 0) return null;
  return r.stdout.split("\n").flatMap((line) => {
    try {
      const j = JSON.parse(line);
      const unit = j.USER_UNIT ?? j.UNIT;
      if (!/^t3code-[\w.-]+\.scope$/.test(unit ?? "") || !String(j.MESSAGE).includes("killed by the OOM killer")) return [];
      return [{ unit, ts: Math.floor(Number(j.__REALTIME_TIMESTAMP) / 1000) }];
    } catch {
      return [];
    }
  });
}

async function fetchFleet(env: Env): Promise<unknown> {
  try {
    const unit = read(join(env.XDG_CONFIG_HOME || join(home(env), ".config"), "systemd", "user", "himmel-ui.service")) ?? "";
    const port = Number(/--service --port (\d+)/.exec(unit)?.[1] ?? DEFAULT_PORT);
    const token = readPrivateFile(join(home(env), ".himmel", "state", "ui-token"), "token file", "delete it")?.trim();
    if (!token) return null;
    const r = await fetch(`http://127.0.0.1:${port}/api/agui/fleet`, { headers: { "x-himmel-token": token }, signal: AbortSignal.timeout(4_000) });
    return r.ok ? await r.json() : null;
  } catch {
    return null;
  }
}

export async function main(o: { env: Env; once?: boolean }): Promise<number> {
  if (!existsSync(unitFile(o.env))) {
    console.error(`cgroup-warden: not armed (${unitFile(o.env)} is missing): nothing classified`);
    return 0;
  }
  const state: State = {};
  for (;;) {
    try {
      await tick({ env: o.env, fleet: () => fetchFleet(o.env), state });
    } catch (e) {
      console.error(`cgroup-warden: pass failed: ${e instanceof Error ? e.message : e}`);
    }
    if (o.once) return 0;
    await Bun.sleep(INTERVAL_MS);
  }
}

if (import.meta.main) process.exit(await main({ env: process.env, once: process.argv.includes("--once") }));
