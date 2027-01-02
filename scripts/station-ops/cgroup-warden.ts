#!/usr/bin/env bun
import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { homedir, hostname, totalmem } from "node:os";
import { join } from "node:path";

import cgroup from "../himmelctl/lib/cgroup.js";
import { t3Owners } from "../config-ui/agui/fleet";
import { append, DESKTOP_APP } from "./cgroup-sampler";

type Env = Record<string, string | undefined>;
export type Class = "chief" | "worker" | "unknown";
type Node = { threadId: string; parent: string | null; role: string; ticket?: string | null; title?: string };
type Scope = { unit: string; dir: string; home: string; pids: number[] };
type Info = { cls: Class; threadId?: string; ticket?: string; shared?: boolean; threads?: string[] };
export type Oom = { unit: string; ts: number };
export type State = { since?: number; seen?: Set<string>; last?: Map<string, Info>; slices?: Map<string, string> };
export type Options = {
  env: Env;
  cgroupRoot?: string;
  fleet: () => Promise<unknown>;
  systemctl?: (args: string[]) => boolean;
  setOomAdj?: (pid: number, value: string) => void;
  journal?: (since: number) => Oom[] | null;
  state?: State;
  host?: { mem: number };
};

const INTERVAL_MS = 5_000;
const M = 1024 ** 2;

export type SliceCaps = { CPUWeight: number; IOWeight: number; MemoryHigh: number; MemoryMax: number };
const SLICE_SHAPE = {
  agents: { weight: 15, io: 20, high: 0.55, max: 0.7 },
  batch: { weight: 10, io: 15, high: 0.26, max: 0.35 },
};

export function sliceCaps(kind: "agents" | "batch", host: { mem: number }): SliceCaps {
  const k = SLICE_SHAPE[kind];
  const mib = (f: number) => Math.floor((host.mem * f) / M) * M;
  return { CPUWeight: k.weight, IOWeight: k.io, MemoryHigh: mib(k.high), MemoryMax: mib(k.max) };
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

function scan(root: string): { homes: { name: string; dir: string }[]; scopes: Scope[]; batch: string | null } {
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
  const of = (cls: Class, id?: string): Info => ({ cls, threadId: id, ticket: (id && nodes.get(id)?.ticket) || undefined, threads });
  const chief = threads.find((id) => chiefs.has(id) || ["chief", "sub-chief"].includes(nodes.get(id)?.role ?? ""));
  if (chief) return of("chief", chief);
  if (shared || threads.length !== 1 || scope.unit.startsWith("t3code-acp-")) return { ...of("unknown"), shared };
  const node = nodes.get(threads[0]);
  return of(node && ["builder", "judge"].includes(node.role) ? "worker" : "unknown", threads[0]);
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

function capWorker(o: Options, s: Scope, info: Info) {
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
  touch(o.env, { unit: s.unit, dir: s.dir, class: "worker", props, oom_adj: true });
  if (!setProps(o, s.unit, props)) return;
  setAdj(o, s.pids, String(w.oom_score_adj));
  if (high > w.MemoryHigh || swapMax > w.MemorySwapMax) event(o.env, Date.now(), "sampler", s.unit, "late-classified", info, `capped above the class value: usage ${current}, swap ${swap}`);
}

function uncapProps(o: Options, s: Scope): string[] {
  setAdj(o, s.pids, "300");
  return ["MemoryHigh=infinity", "MemoryMax=infinity", "MemorySwapMax=infinity", "CPUWeight=100"];
}

function uncapShared(o: Options, s: Scope) {
  const props = uncapProps(o, s);
  touch(o.env, { unit: s.unit, dir: s.dir, class: "worker", props, oom_adj: false });
  setProps(o, s.unit, props);
}

function protect(o: Options, unit: string, dir: string, low: number, undoCap: Scope | null) {
  const props: string[] = undoCap ? uncapProps(o, undoCap) : [];
  if (bytes(join(dir, "memory.low")) !== low) props.push(`MemoryLow=${low}`);
  if (!props.length) return;
  touch(o.env, { unit, dir, class: "chief", props, oom_adj: false });
  setProps(o, unit, props);
}

const limit = (file: string): number | null => (read(file) === "max" ? Infinity : bytes(file));

function sliceMatches(dir: string, c: SliceCaps): boolean | null {
  const quota = read(join(dir, "cpu.max"));
  const io = /^default (\d+)/.exec(read(join(dir, "io.weight")) ?? "")?.[1];
  const seen = [quota === null ? null : Number(quota.startsWith("max")), bytes(join(dir, "cpu.weight")), io ? Number(io) : null, limit(join(dir, "memory.high")), limit(join(dir, "memory.max"))];
  const want = [1, c.CPUWeight, c.IOWeight, c.MemoryHigh, c.MemoryMax];
  if (seen.some((v, i) => v !== null && v !== want[i])) return false;
  return seen.some((v, i) => v === null && i !== 2) ? null : true;
}

function capSlice(o: Options, unit: string, dir: string, c: SliceCaps) {
  const props = [`CPUWeight=${c.CPUWeight}`, "CPUQuota=", `IOWeight=${c.IOWeight}`, `MemoryHigh=${c.MemoryHigh}`, `MemoryMax=${c.MemoryMax}`];
  const key = props.join(" ");
  const cache = ((o.state ??= {}).slices ??= new Map());
  const matches = sliceMatches(dir, c);
  if (matches === true || (matches === null && cache.get(unit) === key)) return;
  touch(o.env, { unit, dir, class: "slice", props, oom_adj: false });
  if (setProps(o, unit, props)) cache.set(unit, key);
}

function giveWay(o: Options) {
  const unit = "app-t3code.slice";
  const dir = join(o.cgroupRoot ?? userRoot(o.env), "app.slice", unit);
  const cache = ((o.state ??= {}).slices ??= new Map());
  const weight = read(join(dir, "cpu.weight"));
  if (read(join(dir, "cpu.idle")) === "1" || weight === "1" || (weight === null && cache.has(unit))) return;
  touch(o.env, { unit, dir, class: "idle", props: ["CPUWeight=idle"], oom_adj: false });
  const smallest = ["CPUWeight=1"];
  const kernelHasIdle = () => !existsSync(join(dir, "cpu.weight")) || existsSync(join(dir, "cpu.idle"));
  if ((setProps(o, unit, ["CPUWeight=idle"]) && kernelHasIdle()) || setProps(o, unit, smallest)) cache.set(unit, "idle");
}

function protectDesktop(o: Options) {
  if (!existsSync(join(stateDir(o.env), "cgroup-warden.desktop-on"))) return;
  const app = join(o.cgroupRoot ?? userRoot(o.env), "app.slice");
  const low = cgroup.loadValues().class_values.desktop.app_MemoryLow;
  for (const unit of list(app)) {
    if (!DESKTOP_APP.test(unit)) continue;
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

function recordOoms(o: Options, state: State, infos: Map<string, Info>, now: number) {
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

export async function tick(o: Options): Promise<void> {
  const state = (o.state ??= {});
  state.since ??= Date.now() - INTERVAL_MS * 2;
  const fleet =(await o.fleet()) as { t3Tree?: { nodes?: Node[] } | null; t3Threads?: { threadId: string; pids: number[]; sharedPids?: number[] }[] | null } | null;
  const chiefs = readChiefs(o.env);
  const nodeList = fleet?.t3Tree?.nodes;
  const threadList = fleet?.t3Threads;
  const usable = chiefs !== null && Array.isArray(nodeList) && Array.isArray(threadList);
  const { homes, scopes, batch } = scan(o.cgroupRoot ?? userRoot(o.env));
  let known: Record<string, Class> = {};
  try { known = JSON.parse(readFileSync(join(wardenDir(o.env), "classes.json"), "utf8")); } catch { }
  const titles = new Map<string, string>();
  const infos = new Map<string, Info>(scopes.map((s) => [s.unit, { cls: known[s.unit] ?? "unknown" }]));
  if (usable) {
    const nodes = new Map(nodeList.map((n) => [n.threadId, n]));
    for (const n of nodeList) titles.set(n.threadId, n.title ?? "");
    const threadOf = new Map<number, string[]>();
    for (const t of threadList) for (const p of t.pids ?? []) threadOf.set(p, [...(threadOf.get(p) ?? []), t.threadId]);
    const sharedPids = new Set(threadList.flatMap((t) => t.sharedPids ?? []));
    for (const s of scopes) infos.set(s.unit, classify(s, nodes, threadOf, sharedPids, chiefs));
  }
  const last = (state.last ??= new Map());
  for (const [unit, info] of infos) if (info.threadId || info.shared) last.set(unit, info);
  recordOoms(o, state, infos, Date.now());
  protectDesktop(o);
  if (!usable) return;

  mkdirSync(wardenDir(o.env), { recursive: true, mode: 0o700 });
  writeFileSync(join(wardenDir(o.env), "classes.json"), `${JSON.stringify(Object.fromEntries([...infos].map(([u, i]) => [u, i.cls])), null, 2)}\n`);
  const owners = Object.fromEntries([...infos].map(([u, i]) => [u, (i.threads ?? []).map((id) => ({ id, title: titles.get(id) ?? "" }))]));
  writeFileSync(join(wardenDir(o.env), "owners.json"), `${JSON.stringify(owners)}\n`, { mode: 0o600 });

  const grants = homeGrants(Object.fromEntries(homes.map((h) => [h.name, scopes.filter((s) => s.home === h.name && infos.get(s.unit)!.cls === "chief").length])));
  for (const h of homes) protect(o, h.name, h.dir, grants[h.name].share, null);

  const observe = existsSync(join(stateDir(o.env), "cgroup-warden.observe"));
  if (!observe) {
    const host = o.host ?? { mem: totalmem() };
    if (homes.length) giveWay(o);
    for (const h of homes) capSlice(o, h.name, h.dir, sliceCaps("agents", host));
    if (batch) capSlice(o, "himmel-batch.slice", batch, sliceCaps("batch", host));
  }
  const capped = cappedByUs(o.env);
  for (const s of scopes) {
    const info = infos.get(s.unit)!;
    if (info.cls === "chief") {
      const undo = capped.has(s.dir) && read(join(s.dir, "memory.max")) !== "max";
      protect(o, s.unit, s.dir, grants[s.home].low, undo ? s : null);
    } else if (info.cls === "worker" && !observe) {
      capWorker(o, s, info);
    } else if ((info.shared || (info.cls === "unknown" && s.unit.startsWith("t3code-codex-"))) && capped.has(s.dir) && read(join(s.dir, "memory.max")) !== "max") {
      uncapShared(o, s);
    }
  }
}

function readJournal(since: number): Oom[] | null {
  const r = spawnSync("journalctl", ["--user", "--identifier=systemd", `--since=@${Math.floor(since / 1000)}`, "--output=json", "--no-pager"], { encoding: "utf8", timeout: 4_000, maxBuffer: 8 * M });
  if ((r.error as NodeJS.ErrnoException | undefined)?.code === "ENOBUFS") console.error("cgroup-warden: the system log's answer is too large; kills after its first part are not recorded");
  else if (r.status !== 0) return null;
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

const KEEP_MS = 60_000;
const NEW_SCOPE_MS = 35_000;

const SHARES_THREADS = /^t3code-(codex|acp)-/;

export function keptFleet(ask: () => Promise<unknown>, root: string, now: () => number = () => performance.now()): () => Promise<unknown> {
  let kept: { at: number; fleet: unknown; known: Set<number> } | null = null;
  let unknownSince = new Map<string, number>();
  return async () => {
    const at = now();
    const unknown = scan(root).scopes.flatMap((s) => {
      const strangers = s.pids.filter((p) => !kept?.known.has(p));
      if (SHARES_THREADS.test(s.unit)) return strangers.map((p) => `${s.unit}:${p}`);
      return strangers.length === s.pids.length ? [s.unit] : [];
    });
    unknownSince = new Map(unknown.map((k) => [k, unknownSince.get(k) ?? at]));
    const fresh = [...unknownSince.values()].some((since) => at - since < NEW_SCOPE_MS);
    if (kept && !fresh && at - kept.at < KEEP_MS) return kept.fleet;
    kept = null;
    const fleet = await ask();
    const f = fleet as { t3Tree?: { nodes?: unknown[] } | null; t3Threads?: { pids?: number[]; sharedPids?: number[] }[] | null } | null;
    if (f?.t3Tree?.nodes?.length && f.t3Threads?.length) kept = { at, fleet, known: new Set(f.t3Threads.flatMap((t) => [...(t.pids ?? []), ...(t.sharedPids ?? [])])) };
    return fleet;
  };
}

export async function main(o: { env: Env; once?: boolean }): Promise<number> {
  if (!existsSync(unitFile(o.env))) {
    console.error(`cgroup-warden: not armed (${unitFile(o.env)} is missing): nothing classified`);
    return 0;
  }
  const state: State = {};
  const fleet = keptFleet(() => t3Owners({ script: join(import.meta.dir, "../config-ui/fleet.sh"), env: o.env }, (title) => title), userRoot(o.env));
  for (;;) {
    try {
      await tick({ env: o.env, fleet, state });
    } catch (e) {
      console.error(`cgroup-warden: pass failed: ${e instanceof Error ? e.message : e}`);
    }
    if (o.once) return 0;
    await Bun.sleep(INTERVAL_MS);
  }
}

if (import.meta.main) process.exit(await main({ env: process.env, once: process.argv.includes("--once") }));
