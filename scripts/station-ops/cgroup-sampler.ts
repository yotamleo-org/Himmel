#!/usr/bin/env bun
import { spawn, spawnSync } from "node:child_process";
import { appendFileSync, chmodSync, closeSync, existsSync, fchmodSync, fstatSync, fsyncSync, mkdirSync, openSync, readFileSync, readSync, renameSync, writeFileSync, writeSync } from "node:fs";
import { cpus, homedir, hostname } from "node:os";
import { basename, dirname, join } from "node:path";

import cgroup from "../himmelctl/lib/cgroup.js";
import { CHROME_UNIT, defaultProbes, parsePsi, readGroupDetail, readSampleHistory, userServiceRoot, type GroupDetail, type Probes } from "../config-ui/station-pressure";
import { readPrivateFile } from "../config-ui/token-file";
import { redact } from "../handover/chief-kit/redact.mjs";

type Env = Record<string, string | undefined>;
export type Class = "chief" | "worker" | "unknown";
export type Group = Partial<GroupDetail> & { class?: Class; cpu_usec?: number | null };
export type Row = { ts: string; boot_id: string | null; psi: { memory?: { full?: number | null }; io?: unknown; cpu?: unknown }; groups: Record<string, Group>; [k: string]: unknown };
export type Event = { ts: string; cause: string; unit: string; class?: string; command?: string };
export type Abort = { unit: string; class: string; reason: string };
export type Cron = { state: string; restarts: number | null; oom_policy: string | null };
export type Peak = (dir: string, cgroupId: number | null) => number | null;
export type Proc = { pid: number; ppid: number; name: string; kind: string | null; ticks: number; active: boolean; ageS?: number };
export type Procs = Record<string, Proc[]>;
type Owners = Record<string, { id: string; title: string }[]>;
export type Starts = { unit: string; name: string; share: number }[];
export type Alert = { cause: "overload" | "scans" | "machine" | "starts"; command?: string; unit: string; text: string };
export type Options = { cpus?: number; procs?: Procs; starts?: Starts; tellChief?: (text: string) => void; lagMs?: number | null; env: Env; probes?: Probes; notify?: (argv: string[]) => void; stopped?: string[]; journal?: (unit: string, since: string) => string | null; kernelLog?: (since: string) => string | null; ownersBefore?: Owners; fleet?: boolean | null; peak?: Peak };

const SOURCE = "sampler";
const UI_UNIT = "himmel-ui.service";
const CRON_HISTORY_ROWS = 30;
const FLEET_SILENT_MS = 5 * 60_000;
const DEFAULT_PORT = 47391;
const INTERVAL_MS = 60_000;
const STOP_WINDOW_MS = 5_000;
const PRUNE_EVERY = 60;
const RUN_GAP_MS = 3 * INTERVAL_MS;
const DEDUP_MS = 10 * INTERVAL_MS;
const KEEP_DAYS = { samples: 14, events: 90 };
const PRUNE_SLACK_MS = 23 * 3_600_000;
const CHUNK_BYTES = 64 * 1024;
const LOCK_WAIT_S = 30;
const TS_KEY = Buffer.from('"ts":"');
const SIGNAL_CAUSES = ['"cgroup-oom"', '"abort"', '"overload"', '"scans"', '"starts"'];
const COPIES: Record<string, number> = { scan: 4, lint: 3 };
const DESKTOP_WAIT_SHARE = 0.05;
const STARTS_LOOK = 300;
const STARTS_MANY = 1000;
const STARTS_MINUTES = 5;
const STARTS_AGAIN_MS = 60 * INTERVAL_MS;
const MS_BACK_PER_MB = 1.15;
const MACHINE_AGE_S = 600;
const CLOCK_TICKS = 100;
const SEND_TRIES = 3;
const SEND_AGAIN_MS = 20_000;

const home = (env: Env) => env.HOME || homedir();
const samplesFile = (env: Env) => env.HIMMEL_CGROUP_SAMPLES || join(home(env), ".himmel", "cgroup-samples.jsonl");
const eventsFile = (env: Env) => env.HIMMEL_CGROUP_EVENTS_LEDGER || join(home(env), ".himmel", "cgroup-events.jsonl");
const newsFile = (env: Env) => join(home(env), ".himmel", "state", "chief-news.tsv");
const unitFile = (env: Env) => join(env.XDG_CONFIG_HOME || join(home(env), ".config"), "systemd", "user", "himmel-cgroup-sampler.service");

const wardenFile = (env: Env, name: string) => join(env.HIMMEL_CGROUP_STATE_DIR || join(home(env), ".himmel", "state"), "cgroup-warden", name);

function readClasses(env: Env): Record<string, Class> {
  try {
    return JSON.parse(readFileSync(wardenFile(env, "classes.json"), "utf8"));
  } catch {
    return {};
  }
}

function readOwners(env: Env): Owners {
  try {
    const all = Object.entries(JSON.parse(readFileSync(wardenFile(env, "owners.json"), "utf8")));
    return Object.fromEntries(all.filter((e): e is [string, Owners[string]] => Array.isArray(e[1]) && e[1].every((t) => typeof t?.id === "string" && typeof t.title === "string")));
  } catch {
    return {};
  }
}

const ownerOf = (owners: Owners, unit: string): string => {
  const own = owners[unit] ?? [];
  return own.length ? own.slice(0, 3).map((t) => `"${/^[A-Z]?[a-z0-9-]{1,23}(?![\w.#-])/.exec(redact(t.title))?.[0] ?? "no short name"}" (${t.id})`).join(" or ") : `an agent without a known thread (${unit})`;
};

function layout(p: Probes) {
  const root = userServiceRoot(p);
  const app = `${root}/app.slice`;
  const agents = `${app}/app-t3code.slice/app-t3code-agents.slice`;
  const scopes: Array<{ unit: string; dir: string }> = [];
  for (const slice of p.listDir(agents) ?? []) {
    if (!/^app-t3code-agents-[\w-]+\.slice$/.test(slice)) continue;
    for (const unit of p.listDir(`${agents}/${slice}`) ?? []) if (/^t3code-[\w.-]+\.scope$/.test(unit)) scopes.push({ unit, dir: `${agents}/${slice}/${unit}` });
  }
  const chrome = (p.listDir(app) ?? []).filter((n) => CHROME_UNIT.test(n)).map((unit) => ({ unit, dir: `${app}/${unit}` }));
  const batch = `${root}/himmel.slice/himmel-batch.slice`;
  const fixed = [
    ...["plasma-kwin_wayland.service", "plasma-kwin_x11.service"].map((unit) => ({ unit, dir: `${root}/session.slice/${unit}` })),
    { unit: "app-t3code.slice", dir: `${app}/app-t3code.slice` },
    { unit: "app-t3code-agents.slice", dir: agents },
    { unit: "himmel-batch.slice", dir: batch },
    { unit: "himmel-ui.service", dir: `${app}/himmel-ui.service` },
    { unit: "cronie.service", dir: "/sys/fs/cgroup/system.slice/cronie.service" },
  ];
  return { fixed: fixed.concat(chrome), scopes, batch };
}

const SHELL = /^((ba|z|da)?sh|node|bun|python[\d.]*)$/;
const FLAG_ALONE = /^-[BIux]+$/;
const GIT_VALUE = /^(-C|-c|--(git-dir|work-tree|namespace|super-prefix|config-env|attr-source))$/;
const program = (word: string): string => basename(word.split(/\s/)[0]);

export function nameOf(argv: string[]): { name: string; kind: string | null } {
  let words = argv;
  while (SHELL.test(program(words[0]))) {
    const next = words.findIndex((w, i) => i > 0 && !FLAG_ALONE.test(w));
    if (next < 0 || !/^[\w./+][\w./+-]*$/.test(words[next])) break;
    words = words.slice(next);
  }
  const prog = program(words[0]);
  if (/^(VBoxHeadless|VirtualBoxVM)$/.test(prog)) {
    const comment = words.indexOf("--comment");
    const machine = comment < 0 ? "" : (words[comment + 1] ?? "");
    return { name: `VirtualBox machine ${/^[\w.-]{1,40}$/.test(machine) ? machine : "without a plain name"}`, kind: "machine" };
  }
  const isTheProgram = words === argv;
  if (prog === "shellcheck") return { name: prog, kind: isTheProgram ? "lint" : null };
  if (prog === "pre-commit" && words.some((w) => w === "--all-files" || /^-v*av*$/.test(w))) return { name: prog, kind: "sweep" };
  if (prog === "git") {
    const verb = words.slice(1).find((w, i, all) => !w.startsWith("-") && !GIT_VALUE.test(all[i - 1] ?? ""));
    return /^[a-z-]+$/.test(verb ?? "") ? { name: `git ${verb}`, kind: verb === "status" ? "scan" : null } : { name: prog, kind: null };
  }
  return { name: prog, kind: ["du", "find", "fd", "bfs"].includes(prog) ? "scan" : null };
}

export function readProcs(p: Probes): Procs {
  const uptime = Number.parseFloat(p.readText("/proc/uptime") ?? "");
  return Object.fromEntries(layout(p).scopes.map(({ unit, dir }) => [unit, (p.readText(`${dir}/cgroup.procs`) ?? "").split("\n").filter(Boolean).flatMap((pid) => {
    const argv = (p.readText(`/proc/${pid}/cmdline`) ?? "").split("\0").filter(Boolean);
    if (!argv.length) return [];
    const stat = p.readText(`/proc/${pid}/stat`) ?? "";
    const f = stat.slice(stat.lastIndexOf(") ") + 2).split(" ");
    return [{ pid: Number(pid), ppid: Number(f[1]) || 0, ...nameOf(argv), ticks: (Number(f[11]) || 0) + (Number(f[12]) || 0), active: f[0] === "R" || f[0] === "D", ageS: uptime - Number(f[19]) / CLOCK_TICKS }];
  })]));
}

function startsSince(p: Probes, prev: Row | undefined, boot_id: string | null): { started_total: number | null; starts_per_s: number | null } {
  const now = /^processes (\d+)$/m.exec(p.readText("/proc/stat") ?? "")?.[1];
  if (!now) return { started_total: null, starts_per_s: null };
  const started_total = Number(now);
  const ms = prev && boot_id !== null && prev.boot_id === boot_id ? p.now() - Date.parse(prev.ts) : 0;
  return { started_total, starts_per_s: ms > 0 && typeof prev?.started_total === "number" ? Math.round(((started_total - prev.started_total) * 1000) / ms) : null };
}

const AGENT_UNIT = /^0::\/user\.slice\/user-\d+\.slice\/user@\d+\.service\/app\.slice\/app-t3code\.slice\/app-t3code-agents\.slice\/app-t3code-agents-[\w-]+\.slice\/(t3code-[\w.-]{1,80}\.scope)(?:\/|$)/m;
const SYSTEM_UNIT = /^0::\/system\.slice\/([\w@:.-]{1,80}\.service)(?:\/|$)/m;
const unitOf = (cgroupText: string): string => (AGENT_UNIT.exec(cgroupText) ?? SYSTEM_UNIT.exec(cgroupText))?.[1] ?? "another program";

export async function watchStarts(p: Probes, ms: number, rest: () => Promise<void> = () => Bun.sleep(1)): Promise<Starts> {
  const newest = () => Number((p.readText("/proc/loadavg") ?? "").trim().split(" ")[4]) || 0;
  const by = new Map<string, Map<string, number>>();
  let seen = 0;
  let at = newest();
  for (const end = p.now() + ms; p.now() < end; await rest()) {
    const to = newest();
    if (!to) continue;
    for (let pid = Math.min(at || to, to) + 1; pid <= to; pid++) {
      const stat = p.readText(`/proc/${pid}/stat`);
      const cgroupText = p.readText(`/proc/${pid}/cgroup`);
      if (!stat || !cgroupText) continue;
      const unit = unitOf(cgroupText);
      const argv = (p.readText(`/proc/${stat.slice(stat.lastIndexOf(") ") + 2).split(" ")[1]}/cmdline`) ?? "").split("\0").filter(Boolean);
      const name = argv.length ? nameOf(argv).name : "";
      const names = by.get(unit) ?? new Map<string, number>();
      names.set(name, (names.get(name) ?? 0) + 1);
      by.set(unit, names);
      seen++;
    }
    at = to;
  }
  return [...by].map(([unit, names]) => {
    const [most] = [...names].sort((a, b) => b[1] - a[1])[0];
    return { unit, name: /^[\w.-]{1,60}$/.test(most) ? most : "a command", share: [...names.values()].reduce((a, b) => a + b, 0) / seen };
  }).sort((a, b) => b.share - a.share).slice(0, 5);
}

const peakFds = new Map<string, { id: number | null; fd: number }>();

export function windowPeak(dir: string, cgroupId: number | null): number | null {
  const file = `${dir}/memory.peak`;
  let h = peakFds.get(file);
  try {
    if (h && h.id !== cgroupId) {
      closeSync(h.fd);
      peakFds.delete(file);
      h = undefined;
    }
    const first = !h;
    if (!h) {
      h = { id: cgroupId, fd: openSync(file, "r+") };
      peakFds.set(file, h);
    }
    let value: number | null = null;
    if (!first) {
      const buf = Buffer.alloc(32);
      const n = Number(buf.toString("utf8", 0, readSync(h.fd, buf, 0, buf.length, 0)).split("\n")[0]);
      value = Number.isFinite(n) ? n : null;
    }
    writeSync(h.fd, "0\n", 0);
    return value;
  } catch {
    if (h) {
      try { closeSync(h.fd); } catch {}
      peakFds.delete(file);
    }
    return null;
  }
}

function readCron(p: Probes): Cron | null {
  const text = p.run("systemctl", ["show", "cronie.service", "-p", "ActiveState", "-p", "NRestarts", "-p", "OOMPolicy"]);
  if (text === null) return null;
  const kv = Object.fromEntries(text.split("\n").filter((l) => l.includes("=")).map((l) => [l.slice(0, l.indexOf("=")), l.slice(l.indexOf("=") + 1)]));
  const restarts = /^\d+$/.test(kv.NRestarts ?? "") ? Number(kv.NRestarts) : null;
  return { state: kv.ActiveState ?? "unknown", restarts, oom_policy: kv.OOMPolicy ?? null };
}

const PSI_KINDS = ["cpu", "memory", "io"] as const;
type PsiTotals = Record<string, { some: number | null; full: number | null }>;
type Btrfs = { last_commit_ms: number; max_commit_ms: number };

function readBtrfs(p: Probes): Btrfs | null {
  let out: Btrfs | null = null;
  for (const fs of p.listDir("/sys/fs/btrfs") ?? []) {
    const kv = Object.fromEntries((p.readText(`/sys/fs/btrfs/${fs}/commit_stats`) ?? "").split("\n").map((l) => l.trim().split(/\s+/)));
    if (!/^\d+$/.test(kv.last_commit_ms ?? "") || !/^\d+$/.test(kv.max_commit_ms ?? "")) continue;
    out = { last_commit_ms: Math.max(out?.last_commit_ms ?? 0, Number(kv.last_commit_ms)), max_commit_ms: Math.max(out?.max_commit_ms ?? 0, Number(kv.max_commit_ms)) };
  }
  return out;
}

export function advanceDeadline(nextDue: number | null, wakeNow: number): { lagMs: number | null; nextDue: number } {
  const base = nextDue === null || wakeNow - nextDue >= INTERVAL_MS ? wakeNow : nextDue;
  return { lagMs: nextDue === null ? null : Math.max(0, wakeNow - nextDue), nextDue: base + INTERVAL_MS };
}

const cpuUsec = (p: Probes, dir: string): number | null => {
  const m = /^usage_usec (\d+)/m.exec(p.readText(`${dir}/cpu.stat`) ?? "");
  return m ? Number(m[1]) : null;
};

export const DESKTOP_APP = /^app-(?!t3code).+\.(slice|scope|service)$/;

function desktopDirs(p: Probes): string[] {
  const root = userServiceRoot(p);
  const programs = (p.listDir(`${root}/app.slice`) ?? []).filter((u) => DESKTOP_APP.test(u));
  return [`${root}/session.slice`, ...programs.map((u) => `${root}/app.slice/${u}`)];
}

function perUnit(dirs: string[], read: (dir: string) => number | null | undefined): Record<string, number> {
  return Object.fromEntries(dirs.flatMap((dir) => {
    const n = read(dir);
    return typeof n === "number" ? [[basename(dir), n]] : [];
  }));
}

const pidsBelow = (p: Probes, dir: string): string[] => [
  ...(p.readText(`${dir}/cgroup.procs`) ?? "").split("\n").filter(Boolean),
  ...(p.listDir(dir) ?? []).filter((n) => /\.(slice|scope|service)$/.test(n)).flatMap((n) => pidsBelow(p, `${dir}/${n}`)),
];

const programOf = (unit: string): string => {
  if (/google.*chrome/i.test(unit)) return "Chrome";
  const plain = unit.replace(/\\x([0-9a-f]{2})/g, (_, hex) => String.fromCharCode(Number.parseInt(hex, 16)));
  const words = plain.replace(/\.(slice|scope|service)$/, "").replace(/@.*$|-\d+$/, "").replace(/^app-(dbus-:[\d.]+-)?/, "").replace(/\.desktop$/, "").split(".");
  const name = words[words.length - 1];
  return /^[\w-]+$/.test(name) ? name : "a desktop program";
};

function pushedOut(p: Probes, dirs: string[]): { name: string; mb: number; back_ms: number } | null {
  const by = new Map<string, number>();
  for (const [unit, bytes] of Object.entries(perUnit(dirs, (dir) => readGroupDetail(p, dir)?.swap))) by.set(programOf(unit), (by.get(programOf(unit)) ?? 0) + bytes);
  const most = [...by].sort((a, b) => b[1] - a[1])[0];
  if (!most) return null;
  const mb = Math.round(most[1] / 1024 ** 2);
  return { name: most[0], mb, back_ms: Math.round(mb * MS_BACK_PER_MB) };
}

let desktopTicks = new Map<string, number>();

function desktopTop(p: Probes, dirs: string[], used: Record<string, number>, prev: Row | undefined, now: number): { name: string; threads: number } | null {
  const was = (prev?.desktop_cpu_us ?? {}) as Record<string, number>;
  const grew = (dir: string) => (used[basename(dir)] ?? 0) - (was[basename(dir)] ?? Infinity);
  const dir = [...dirs].sort((a, b) => grew(b) - grew(a))[0];
  const before = desktopTicks;
  const all = dirs.flatMap((d) => pidsBelow(p, d).map((pid) => {
    const stat = p.readText(`/proc/${pid}/stat`) ?? "";
    const f = stat.slice(stat.lastIndexOf(") ") + 2).split(" ");
    return { dir: d, pid, name: stat.slice(stat.indexOf("(") + 1, stat.lastIndexOf(")")), ticks: (Number(f[11]) || 0) + (Number(f[12]) || 0) };
  }));
  desktopTicks = new Map(all.map((x) => [x.pid, x.ticks]));
  if (!prev || !(grew(dir) > 0)) return null;
  const worked = (x: { pid: string; ticks: number }) => x.ticks - (before.get(x.pid) ?? 0);
  const most = all.filter((x) => x.dir === dir).sort((a, b) => worked(b) - worked(a))[0];
  return { name: /^[\w.-]+$/.test(most?.name ?? "") ? most.name : "a desktop program", threads: grew(dir) / 1000 / (now - Date.parse(prev.ts)) };
}

export function collectSample(p: Probes, classes: Record<string, Class>, before: string[], peak?: Peak, prev?: Row, procs: Procs = readProcs(p)): Row & { batch_capped: boolean; counts: Record<string, number> } {
  const { fixed, scopes, batch } = layout(p);
  const groups: Record<string, Group> = {};
  for (const { unit, dir } of fixed) {
    const g = readGroupDetail(p, dir);
    if (g) groups[unit] = g;
    if (g && peak && unit === UI_UNIT) g.peak = peak(dir, g.cgroup_id);
  }
  const counts = { capped: 0, protected: 0, unknown: 0, runner_scopes: 0, batch_suite_units: 0, stopped_workers: 0 };
  for (const { unit, dir } of scopes) {
    const g = readGroupDetail(p, dir);
    if (!g) continue;
    const cls: Class = classes[unit] === "chief" || classes[unit] === "worker" ? classes[unit] : "unknown";
    groups[unit] = { class: cls, ...g };
    if (g.capped) counts.capped++;
    if ((g.low ?? 0) > 0) counts.protected++;
    if (cls === "unknown") counts.unknown++;
    groups[unit].cpu_usec = cpuUsec(p, dir);
    if (procs[unit]?.some((x) => x.name === "run-shell-tests.sh")) counts.runner_scopes++;
  }
  counts.batch_suite_units = (p.listDir(batch) ?? []).filter((n) => n.startsWith("himmel-batch-suite-")).length;
  const live = new Set(scopes.map((s) => s.unit));
  counts.stopped_workers = before.filter((u) => !live.has(u) && classes[u] !== "chief").length;
  const totals: PsiTotals = {};
  const psi = (kind: string) => {
    const parsed = parsePsi(p.readText(`/proc/pressure/${kind}`));
    totals[kind] = { some: parsed?.some?.total ?? null, full: parsed?.full?.total ?? null };
    return { some: parsed?.some?.avg10 ?? null, full: parsed?.full?.avg10 ?? null };
  };
  const psiRow = { cpu: psi("cpu"), memory: psi("memory"), io: psi("io") };
  const boot_id = p.readText("/proc/sys/kernel/random/boot_id")?.trim() ?? null;
  const prevTotals = prev && boot_id !== null && prev.boot_id === boot_id ? (prev.psi_total_us as PsiTotals | undefined) : undefined;
  const delta = (kind: string, side: "some" | "full"): number | null => {
    const a = prevTotals?.[kind]?.[side];
    const b = totals[kind][side];
    return typeof a === "number" && b !== null && b >= a ? b - a : null;
  };
  const psi_total_delta_us = Object.fromEntries(PSI_KINDS.map((k) => [k, { some: delta(k, "some"), full: delta(k, "full") }]));
  const load1 = Number.parseFloat(p.readText("/proc/loadavg") ?? "");
  const desktop = desktopDirs(p);
  const desktop_cpu_us = perUnit(desktop, (dir) => cpuUsec(p, dir));
  return {
    v: 1,
    ts: new Date(p.now()).toISOString(),
    host: hostname(),
    source: SOURCE,
    kind: "cgroup-sample",
    boot_id,
    psi: psiRow,
    psi_total_us: totals,
    psi_total_delta_us,
    btrfs: readBtrfs(p),
    batch_capped: groups["himmel-batch.slice"]?.capped === true,
    load1: Number.isNaN(load1) ? null : load1,
    desktop_cpu_wait_us: perUnit(desktop, (dir) => parsePsi(p.readText(`${dir}/cpu.pressure`))?.some?.total),
    desktop_cpu_us,
    desktop_top: desktopTop(p, desktop, desktop_cpu_us, prev?.boot_id === boot_id ? prev : undefined, p.now()),
    desktop_out: pushedOut(p, desktop),
    ...startsSince(p, prev, boot_id),
    heavy: Object.fromEntries(running(procs).map((c) => [c.name, c.total])),
    groups,
    counts,
    cron: readCron(p),
  };
}

const KILL = /^(\d+\.\d+) \S+ kernel: oom-kill:.*,task_memcg=([^,]*),task=(.*),pid=\d+,uid=\d+$/;
const AGENT_SCOPE = /\/app-t3code-agents\.slice\/[^/]+\/(t3code-([a-z]+)-[0-9a-z]+\.scope)$/;
type Kills = { told: number; at: number; late?: boolean };
type Killed = { unit: string; text: string };

function killedLine([, at, group, task]: string[], owners: Owners): Killed {
  const when = `at ${new Date(Number(at) * 1000).toTimeString().slice(0, 8)} to get memory`;
  const [, unit, agent] = AGENT_SCOPE.exec(group) ?? [];
  if (!unit) return { unit: "station", text: `The kernel killed a program that belongs to no agent ${when}.` };
  if (task !== agent) return { unit, text: `The kernel killed a program of an agent ${when}: ${ownerOf(owners, unit)}. If its thread stands still, wake it with a message.` };
  return { unit, text: `The kernel killed an agent ${when}: ${ownerOf(owners, unit)}. Its turn and its background commands ended: wake it with a message to its thread.` };
}

/** The kills since the last ones told, oldest first. A kill the log does not hold yet is looked for once more at the next sample. */
function killed(p: Probes, prev: Row | undefined, cur: Row, owners: Owners, log: (since: string) => string | null): { kills: Kills | null; lines: Killed[] } {
  const was = prev?.boot_id === cur.boot_id ? (prev.kills as Kills | null | undefined) : undefined;
  const count = () => Number(/^oom_kill (\d+)$/m.exec(p.readText("/proc/vmstat") ?? "")?.[1] ?? NaN);
  let total = count();
  if (Number.isNaN(total)) return { kills: was ?? null, lines: [] };
  if (!was) return { kills: { told: total, at: Date.parse(cur.ts) / 1000 }, lines: [] };
  if (total <= was.told) return { kills: { told: total, at: Math.max(was.at, Date.parse(prev!.ts) / 1000) }, lines: [] };
  let text: string | null = null, settled = false;
  for (let reads = 0; reads < 4 && !settled; reads++) {
    text = log(new Date(was.at * 1000).toISOString());
    const after = count();
    settled = after === total;
    total = after;
  }
  if (!settled) return { kills: was, lines: [] };
  const n = total - was.told;
  const found = (text ?? "").split("\n").map((l) => KILL.exec(l)).filter((m): m is RegExpExecArray => m !== null && Number(m[1]) > was.at).slice(0, n);
  const lines = found.map((m) => killedLine(m, owners)), missing = n - found.length, at = Number(found.at(-1)?.[1] ?? was.at);
  if (!missing) return { kills: { told: total, at }, lines };
  if (text !== null && !was.late) return { kills: { told: was.told + found.length, at, late: true }, lines };
  lines.push({ unit: "station", text: `The kernel killed ${missing} ${missing === 1 ? "program" : "programs"} to get memory in the last minutes, and its log does not say which.` });
  return { kills: { told: total, at: Date.parse(cur.ts) / 1000 }, lines };
}

const LINTER = /^(shellcheck-pr-range\.sh|shell-lint(-batch\.py|\.sh))$/;
function lintOf(x: Proc, at: Map<number, Proc>): number | null {
  let root: number | null = null;
  for (let up = at.get(x.ppid), n = 0; up && n < at.size; up = at.get(up.ppid), n++) if (up.kind === "sweep" || LINTER.test(up.name)) root = up.pid;
  return root;
}

type Running = { name: string; kind: string; total: number; by: { unit: string; n: number }[] };
function running(procs: Procs): Running[] {
  const out = new Map<string, Running>();
  for (const [unit, list] of Object.entries(procs)) {
    const at = new Map(list.map((x) => [x.pid, x]));
    for (const name of new Set(list.filter((x) => x.kind && x.kind in COPIES).map((x) => x.name))) {
      const own = list.filter((x) => x.name === name);
      const kind = own[0].kind!;
      const n = kind === "lint" ? new Set(own.map((x) => lintOf(x, at)).filter((root) => root !== null)).size : own.filter((x) => !own.some((y) => y.pid === x.ppid)).length;
      if (!n) continue;
      const c = out.get(name) ?? { name, kind, total: 0, by: [] };
      c.total += n;
      c.by.push({ unit, n });
      out.set(name, c);
    }
  }
  for (const c of out.values()) c.by.sort((a, b) => b.n - a.n);
  return [...out.values()].sort((a, b) => b.total - a.total);
}

const watched = (unit: string, cls: string | undefined) => cls === "chief" || CHROME_UNIT.test(unit) || /^plasma-kwin_/.test(unit) || unit === "himmel-ui.service";

export function abortSignals(history: Row[], cur: Row, events: Event[], recent: Event[], journal: (unit: string, since: string) => string | null = () => ""): Abort[] {
  const prev = history[history.length - 1];
  const out = new Map<string, Abort>();
  const add = (a: Abort) => {
    if (!recent.some((r) => r.cause === "abort" && r.unit === a.unit && Date.parse(cur.ts) - Date.parse(r.ts) < DEDUP_MS)) out.set(a.unit, a);
  };
  for (const [unit, g] of Object.entries(cur.groups)) {
    if (watched(unit, g.class) && (cgroup.groupDelta(prev, cur, unit, "oom_kill") ?? 0) > 0) add({ unit, class: g.class ?? "unknown", reason: `oom_kill on ${unit}` });
  }
  for (const [unit, g] of prev && prev.boot_id === cur.boot_id ? Object.entries(prev.groups) : []) {
    if (!watched(unit, g.class) || cur.groups[unit]?.cgroup_id === g.cgroup_id) continue;
    const log = journal(unit, prev.ts);
    if (log === null) add({ unit, class: g.class ?? "unknown", reason: `${unit} is gone and its journal cannot be read` });
    else if (log.includes("killed by the OOM killer")) add({ unit, class: g.class ?? "unknown", reason: `oom_kill on ${unit}` });
  }
  const since = (prev ? Date.parse(prev.ts) : Date.parse(cur.ts) - INTERVAL_MS) - 1000;
  for (const e of events) {
    if (e.cause === "cgroup-oom" && Date.parse(e.ts) > since && watched(e.unit, e.class)) add({ unit: e.unit, class: e.class ?? "unknown", reason: `cgroup-oom for ${e.unit}` });
  }
  const { psi_full_avg10: limit, psi_samples: need } = cgroup.loadValues().class_values.gate;
  const rows = history.concat([cur]);
  let run = 0;
  for (let i = rows.length - 1; i >= 0; i--) {
    const newer = rows[i + 1];
    if ((rows[i].psi.memory?.full ?? 0) <= limit) break;
    if (newer && (newer.boot_id !== rows[i].boot_id || Date.parse(newer.ts) - Date.parse(rows[i].ts) > RUN_GAP_MS)) break;
    run++;
  }
  if (run === need) add({ unit: "station", class: "unknown", reason: `PSI memory full avg10 above ${limit}% for ${need} samples` });
  const crond = cur.cron as Cron | null | undefined;
  const sameBoot = history.filter((r) => r.boot_id === cur.boot_id);
  const lastKnown = <T,>(pick: (c: Cron | null | undefined) => T | null | undefined): T | null => {
    for (let i = sameBoot.length - 1; i >= 0; i--) {
      const v = pick(sameBoot[i].cron as Cron | null | undefined);
      if (v !== null && v !== undefined) return v;
    }
    return null;
  };
  if (crond?.oom_policy === "continue") {
    const was = lastKnown((c) => c?.restarts);
    if (crond.state !== "active") add({ unit: "cronie.service", class: "unknown", reason: `cronie.service is ${crond.state}` });
    else if (was !== null && typeof crond.restarts === "number" && crond.restarts > was) add({ unit: "cronie.service", class: "unknown", reason: `cronie.service NRestarts rose from ${was} to ${crond.restarts}` });
  } else if ((crond == null || crond.oom_policy === null) && lastKnown((c) => c?.oom_policy) === "continue") {
    add({ unit: "cronie.service", class: "unknown", reason: "cronie.service OOMPolicy is unreadable while the fence is on" });
  }
  if (fleetSilent(history, cur)) add({ unit: UI_UNIT, class: "unknown", reason: "/api/mode unanswered for 5 min" });
  return [...out.values()];
}

function fleetSilent(history: Row[], cur: Row): boolean {
  const unanswered = (r: Row) => r.fleet_ok === false || r.fleet_ok === null;
  if (cur.groups[UI_UNIT]?.capped !== true || !unanswered(cur)) return false;
  const rows = history.concat([cur]);
  let first = rows.length - 1;
  while (first > 0 && unanswered(rows[first - 1]) && rows[first - 1].groups[UI_UNIT]?.capped === true && rows[first - 1].boot_id === cur.boot_id && Date.parse(rows[first].ts) - Date.parse(rows[first - 1].ts) <= RUN_GAP_MS) first--;
  const span = (to: Row) => Date.parse(to.ts) - Date.parse(rows[first].ts);
  return span(cur) >= FLEET_SILENT_MS && span(rows[rows.length - 2]) < FLEET_SILENT_MS;
}

function busiest(before: Proc[], now: Proc[]): string {
  const old = new Map(before.map((x) => [x.pid, x.ticks]));
  const by = new Map<string, { ticks: number; active: number; copies: number }>();
  for (const x of now) {
    const g = by.get(x.name) ?? { ticks: 0, active: 0, copies: 0 };
    by.set(x.name, { ticks: g.ticks + Math.max(0, x.ticks - (old.get(x.pid) ?? 0)), active: g.active + Number(x.active), copies: g.copies + 1 });
  }
  const asks = (g: { ticks: number; active: number }) => Math.max(g.ticks / (STOP_WINDOW_MS / 10), g.active);
  const top = [...by].sort((a, b) => asks(b[1]) - asks(a[1]) || b[1].ticks - a[1].ticks || b[1].copies - a[1].copies)[0];
  return top ? `right now mostly ${top[0]}${top[1].copies > 1 ? ` (${top[1].copies} running)` : ""}` : "by a command that has ended";
}

function overload(prev: Row | undefined, cur: Row, before: Procs, now: Procs, owners: Owners, threads: number): Alert[] {
  const load = cur.load1;
  const span = prev && prev.boot_id === cur.boot_id ? (Date.parse(cur.ts) - Date.parse(prev.ts)) / 1000 : 0;
  if (!prev || span <= 0 || span * 1000 > RUN_GAP_MS || typeof load !== "number") return [];
  const was = (prev.desktop_cpu_wait_us ?? {}) as Record<string, number>;
  const waits = Object.entries((cur.desktop_cpu_wait_us ?? {}) as Record<string, number>).filter(([u]) => u in was).map(([u, t]) => Math.max(0, t - was[u]) / 1e6);
  if (waits.length ? Math.max(...waits) < DESKTOP_WAIT_SHARE * span : load <= threads) return [];
  const used = Object.entries(cur.groups).flatMap(([unit, g]) => {
    const old = prev.groups[unit];
    const from = old?.cgroup_id === g.cgroup_id ? old?.cpu_usec : 0;
    if (!g.class || typeof g.cpu_usec !== "number" || typeof from !== "number") return [];
    const seen = [before, now].map((p) => (p[unit] ?? []).filter((x) => x.active).length);
    const active = Math.max(...seen);
    const mine = (g.cpu_usec - from) / 1e6 / span;
    return mine > threads ? [] : [{ unit, threads: mine, active, wants: Math.max(mine, Math.min(...seen)) }];
  }).sort((a, b) => b.wants - a.wants);
  const sum = (pick: (u: (typeof used)[number]) => number) => used.reduce((n, u) => n + pick(u), 0);
  const wanted = sum((u) => u.wants);
  if (wanted < threads / 4 && (load <= threads || load - wanted > threads)) return [];
  const waited = waits.length ? `The desktop waited ${Math.max(...waits).toFixed(1)} of the last ${Math.round(span)} seconds.` : "How long the desktop waited is not known.";
  const most = cur.desktop_top as { name: string; threads: number } | null | undefined;
  const biggest = most && most.threads > Math.max(...used.map((u) => u.threads)) ? ` The biggest program of all is ${most.name} with ${most.threads.toFixed(1)} threads, not an agent.` : "";
  const top = used.slice(0, 3).filter((u, i) => i === 0 || u.wants >= 1).map((u) => `${ownerOf(owners, u.unit)} with ${u.threads.toFixed(1)} and ${u.active}, ${busiest(before[u.unit] ?? [], now[u.unit] ?? [])}`);
  return [{ cause: "overload", unit: used[0].unit, text: `This computer is overloaded: load ${Math.round(load)} on ${threads} threads. ${waited}${biggest} Agents use ${sum((u) => u.threads).toFixed(1)} threads and have ${sum((u) => u.active)} commands running or waiting for the disk, most of all ${top.join("; ")}.` }];
}

function copies(before: Procs, now: Procs, owners: Owners): Alert[] {
  const earlier = new Map(running(before).map((c) => [c.name, c.total]));
  return running(now).filter((c) => Math.min(c.total, earlier.get(c.name) ?? 0) >= COPIES[c.kind]).map((c) => ({
    cause: "scans", command: c.name, unit: c.by[0].unit,
    text: `${c.total} copies of ${c.name} run at once: ${c.by.slice(0, 3).map((x) => `${ownerOf(owners, x.unit)} runs ${x.n}`).join("; ")}.`,
  }));
}

function longMachines(prev: Row | undefined, cur: Row, now: Procs, owners: Owners): Alert[] {
  const since = prev ? (Date.parse(cur.ts) - Date.parse(prev.ts)) / 1000 : Infinity;
  return Object.entries(now).flatMap(([unit, list]) => list.filter((x) => x.kind === "machine" && x.ageS! >= MACHINE_AGE_S && x.ageS! - since < MACHINE_AGE_S).map((x): Alert => ({
    cause: "machine", command: x.name, unit, text: `The ${x.name} has been running on this computer for more than ${MACHINE_AGE_S / 60} minutes, started by ${ownerOf(owners, unit)}.`,
  })));
}

function manyStarts(history: Row[], cur: Row, owners: Owners): Alert[] {
  const rows = history.concat([cur]).slice(-STARTS_MINUTES);
  const steady = rows.length === STARTS_MINUTES && rows.every((r, i) => typeof r.starts_per_s === "number" && r.starts_per_s >= STARTS_MANY && (i === 0 || Date.parse(r.ts) - Date.parse(rows[i - 1].ts) <= RUN_GAP_MS));
  if (!steady) return [];
  const by = (cur.starts ?? []) as Starts;
  const top = by.slice(0, 3).map((s) => `${s.unit.startsWith("t3code-") ? ownerOf(owners, s.unit) : s.unit} with ${Math.round(s.share * 100)} %, mostly from ${s.name}`);
  return [{ cause: "starts", unit: by[0]?.unit ?? "station", text: `This computer starts ${cur.starts_per_s} programs and threads a second, for ${STARTS_MINUTES} minutes now; over ${STARTS_MANY} can make it slow while processor and memory look fine. Most of those seen: ${top.join("; ") || "not known"}.` }];
}

export const loadAlerts =(prev: Row | undefined, cur: Row, before: Procs, now: Procs, owners: Owners, threads: number): Alert[] =>
  [...overload(prev, cur, before, now, owners, threads), ...copies(before, now, owners), ...longMachines(prev, cur, now, owners)];

function sendChief(text: string, tries = SEND_TRIES) {
  const child = spawn("systemd-run", ["--user", "--collect", "--quiet", "--wait", "--slice=himmel.slice", "--", "bash", join(import.meta.dir, "..", "audits", "chief-alert.sh"), text], { stdio: ["ignore", "ignore", "inherit"] });
  const failed = (why: string) => {
    console.error(`cgroup-sampler: line to the chief not sent: ${why}`);
    if (tries > 1) setTimeout(sendChief, SEND_AGAIN_MS, text, tries - 1);
  };
  child.on("error", (e) => failed(e.message));
  child.on("exit", (code) => { if (code !== 0) failed(`systemd-run exit ${code}`); });
}

export const telegramArgv = (text: string): string[] => ["reply", "operator", text];

function sendTelegram(argv: string[]) {
  const child = spawn(process.execPath, [join(import.meta.dir, "..", "telegram", "chief-route.ts"), ...argv], { stdio: ["ignore", "ignore", "inherit"] });
  child.on("error", (e) => console.error(`cgroup-sampler: Telegram line not sent: ${e.message}`));
  child.on("exit", (code) => { if (code !== 0) console.error(`cgroup-sampler: Telegram line not sent: chief-route exit ${code}`); });
}

function withLock(path: string, fn: () => void) {
  if (mkdirSync(dirname(path), { recursive: true, mode: 0o700 })) chmodSync(dirname(path), 0o700);
  const flock = Bun.which("flock");
  if (!flock) throw new Error(`cannot lock ${path}.lock: flock not found on PATH`);
  const lockFd = openSync(`${path}.lock`, "a", 0o600);
  try {
    fchmodSync(lockFd, 0o600);
    const r = Bun.spawnSync([flock,"-x", "-w", String(LOCK_WAIT_S), "3"], { stdio: ["ignore", "ignore", "inherit", lockFd] });
    if (!r.success) throw new Error(`cannot lock ${path}.lock: flock exit ${r.exitCode}`);
    fn();
  } finally {
    closeSync(lockFd);
  }
}

export function append(path: string, row: unknown) {
  withLock(path, () => {
    const fd = openSync(path, "a+", 0o600);
    try {
      fchmodSync(fd, 0o600);
      const size = fstatSync(fd).size;
      const last = Buffer.alloc(1);
      const torn = size > 0 && readSync(fd, last, 0, 1, size - 1) === 1 && last[0] !== 10;
      writeFileSync(fd, `${torn ? "\n" : ""}${JSON.stringify(row)}\n`);
    } finally {
      closeSync(fd);
    }
  });
}

function eachBlock(path: string, visit: (buf: Buffer, end: number) => "stop" | void) {
  const fd = openSync(path, "r");
  try {
    let buf = Buffer.alloc(CHUNK_BYTES);
    let len = 0;
    for (;;) {
      if (len === buf.length) buf = Buffer.concat([buf], len * 2);
      const n = readSync(fd, buf, len, buf.length - len, null);
      len += n;
      if (!len) return;
      const end = n ? buf.lastIndexOf(10, len - 1) + 1 : len;
      if (end && visit(buf, end) === "stop") return;
      if (!n) return;
      buf.copyWithin(0, end, len);
      len -= end;
    }
  } finally {
    closeSync(fd);
  }
}

function eachExpired(buf: Buffer, end: number, cutoff: Buffer, visit: (from: number, to: number) => "stop" | void) {
  for (let from = 0, to; from < end; from = to) {
    const nl = buf.indexOf(10, from);
    to = nl < 0 || nl >= end ? end : nl + 1;
    const value = buf.indexOf(TS_KEY, from) + TS_KEY.length;
    let expired = false;
    if (value >= TS_KEY.length && value + cutoff.length <= to && buf[value + 4] === 45 && buf[value + 10] === 84) {
      expired = buf.compare(cutoff, 0, cutoff.length, value, value + cutoff.length) < 0;
    } else {
      try {
        expired = Date.parse(JSON.parse(buf.toString("utf8", from, to)).ts) < Date.parse(`${cutoff}Z`);
      } catch {}
    }
    if (expired && visit(from, to) === "stop") return;
  }
}

function signalEvents(path: string): Event[] {
  const out: Event[] = [];
  if (!existsSync(path)) return out;
  eachBlock(path, (buf, end) => {
    for (const cause of SIGNAL_CAUSES) {
      for (let at = buf.indexOf(cause); at >= 0 && at < end; ) {
        const next = buf.indexOf(10, at);
        const to = next < 0 || next >= end ? end : next;
        try {
          const e = JSON.parse(buf.toString("utf8", buf.lastIndexOf(10, at) + 1, to));
          if (!Number.isNaN(Date.parse(e.ts))) out.push(e);
        } catch {}
        at = buf.indexOf(cause, to);
      }
    }
  });
  return out;
}

export function prune(env: Env, now: number) {
  for (const [path, days] of [[samplesFile(env), KEEP_DAYS.samples], [eventsFile(env), KEEP_DAYS.events]] as const) {
    if (!existsSync(path)) continue;
    const second = (ms: number) => Buffer.from(new Date(ms).toISOString().slice(0, 19));
    const cutoff = second(now - days * 86_400_000);
    const overdue = second(now - days * 86_400_000 - PRUNE_SLACK_MS);
    withLock(path, () => {
      chmodSync(path, 0o600);
      let stale = false;
      eachBlock(path, (buf, end) => {
        eachExpired(buf, end, overdue, () => {
          stale = true;
          return "stop";
        });
        if (stale) return "stop";
      });
      if (!stale) return;
      const tmp = `${path}.tmp`;
      const out = openSync(tmp, "w", 0o600);
      try {
        fchmodSync(out, 0o600);
        let torn = false;
        eachBlock(path, (buf, end) => {
          let kept = 0;
          eachExpired(buf, end, cutoff, (from, to) => {
            if (from > kept) writeFileSync(out, buf.subarray(kept, from));
            kept = to;
          });
          if (end > kept) writeFileSync(out, buf.subarray(kept, end));
          torn = end > kept && buf[end - 1] !== 10;
        });
        if (torn) writeFileSync(out, "\n");
        fsyncSync(out);
      } finally {
        closeSync(out);
      }
      renameSync(tmp, path);
    });
  }
}

function readJournal(unit: string, since: string): string | null {
  const from = `@${Math.floor(Date.parse(since) / 1000)}`;
  const r = spawnSync("journalctl", ["--user", `--unit=${unit}`, `--since=${from}`, "--output=cat", "--no-pager"], { encoding: "utf8", timeout: 5000 });
  return r.status === 0 ? r.stdout : null;
}

function readKernelLog(since: string): string | null {
  const r = spawnSync("journalctl", ["--dmesg", `--since=@${Math.floor(Date.parse(since) / 1000)}`, "--grep=^oom-kill:", "--output=short-unix", "--no-pager"], { encoding: "utf8", timeout: 5000 });
  return r.status === 0 ? r.stdout : null;
}

function keptAsNews(env: Env, ts: string, text: string): boolean {
  if (!existsSync(newsFile(env))) return false;
  try {
    appendFileSync(newsFile(env), `${new Date(ts).toTimeString().slice(0, 5)}\tcomputer\t${text}\n`);
    return true;
  } catch (e) {
    console.error(`cgroup-sampler: news not written: ${(e as Error).message}`);
    return false;
  }
}

function noteKills(o: Options, p: Probes, prev: Row | undefined, row: Row, owners: Owners): string[] {
  const { kills, lines } = killed(p, prev, row, owners, o.kernelLog ?? readKernelLog);
  row.kills = kills;
  return lines.map(({ unit, text }) => {
    append(eventsFile(o.env), { v: 1, ts: row.ts, host: hostname(), source: SOURCE, kind: "cgroup-event", unit, class: prev?.groups[unit]?.class ?? "unknown", cause: "memory-kill", threads: owners[unit]?.map((t) => t.id) ?? [], reason: text });
    return text;
  });
}

export function tick(o: Options): Row {
  const p = o.probes ?? defaultProbes();
  const history = readSampleHistory<Row>(samplesFile(o.env), Math.max(cgroup.loadValues().class_values.gate.psi_samples, 2 * (FLEET_SILENT_MS / INTERVAL_MS) + 2, CRON_HISTORY_ROWS));
  const prev = history[history.length - 1];
  const procs = readProcs(p);
  const owners = readOwners(o.env);
  const row = collectSample(p, readClasses(o.env), o.stopped ?? [], o.peak ?? windowPeak, prev, procs);
  row.lag_ms = o.lagMs ?? null;
  row.fleet_ok = o.fleet ?? null;
  row.starts = o.starts ?? null;
  const events = signalEvents(eventsFile(o.env));
  const lines: string[] = [];
  for (const a of abortSignals(history, row, events, events.filter((e) => e.cause === "abort"), o.journal ?? readJournal)) {
    const top = a.unit === "station" ? Object.entries(row.groups).filter(([, g]) => g.class).sort((x, y) => (y[1].current ?? 0) - (x[1].current ?? 0))[0] : undefined;
    append(eventsFile(o.env), { v: 1, ts: row.ts, host: hostname(), source: SOURCE, kind: "cgroup-event", unit: a.unit, class: a.class, cause: "abort", threads: top && owners[top[0]]?.map((t) => t.id), reason: a.reason });
    (o.notify ?? sendTelegram)(telegramArgv(`cgroup ABORT: ${a.reason}. Run himmelctl cgroup status and the rollback block it prints.`));
    if (top) {
      lines.push(`Memory is short on this computer: ${a.reason}. The agent that holds most is ${ownerOf(owners, top[0])} with ${((top[1].current ?? 0) / 1024 ** 3).toFixed(1)} GB.`);
    }
  }
  lines.push(...noteKills(o, p, prev, row, { ...o.ownersBefore, ...Object.fromEntries(Object.entries(owners).filter(([, t]) => t.length)) }));
  const fresh = [...loadAlerts(prev, row, o.procs ?? {}, procs, owners, o.cpus ?? cpus().length), ...manyStarts(history, row, owners)].filter((a) =>
    !events.some((e) => e.cause === a.cause && e.command === a.command && Date.parse(row.ts) - Date.parse(e.ts) < (a.cause === "starts" ? STARTS_AGAIN_MS : DEDUP_MS)));
  for (const a of fresh) {
    append(eventsFile(o.env), { v: 1, ts: row.ts, host: hostname(), source: SOURCE, kind: "cgroup-event", unit: a.unit, class: row.groups[a.unit]?.class ?? "unknown", cause: a.cause, command: a.command, threads: owners[a.unit]?.map((t) => t.id) ?? [], reason: a.text });
  }
  const wakes = lines.length > 0 || fresh.some((a) => a.cause === "overload");
  lines.push(...fresh.map((a) => a.text));
  if (lines.length && (wakes || !keptAsNews(o.env, row.ts, lines.join(" ")))) (o.tellChief ?? sendChief)(lines.join(" "));
  append(samplesFile(o.env), row);
  return row;
}

export async function fleetAnswers(env: Env, doFetch: typeof fetch = fetch): Promise<boolean | null> {
  let token: string | undefined;
  try {
    token = readPrivateFile(join(home(env), ".himmel", "state", "ui-token"), "token file", "delete it")?.trim();
  } catch {
    return null;
  }
  if (!token) return null;
  let unit = "";
  try { unit = readFileSync(join(env.XDG_CONFIG_HOME || join(home(env), ".config"), "systemd", "user", UI_UNIT), "utf8"); } catch {}
  const port = Number(/--service --port (\d+)/.exec(unit)?.[1] ?? DEFAULT_PORT);
  try {
    return (await doFetch(`http://127.0.0.1:${port}/api/mode`, { headers: { "x-himmel-token": token }, signal: AbortSignal.timeout(4_000), redirect: "error" })).ok;
  } catch {
    return false;
  }
}

export async function main(o: { env: Env; once?: boolean }): Promise<number> {
  if (!existsSync(unitFile(o.env))) {
    console.error(`cgroup-sampler: not armed (${unitFile(o.env)} is missing): nothing sampled`);
    return 0;
  }
  let nextDue: number | null = null;
  let startsPerS = 0;
  let ownersBefore: Owners = {};
  for (let n = 0; ; n++) {
    const woke = advanceDeadline(nextDue, Math.trunc(performance.now()));
    nextDue = woke.nextDue;
    try {
      if (n % PRUNE_EVERY === 0) prune(o.env, Date.now());
      const procs = readProcs(defaultProbes());
      const window = o.once || n === 0 ? 0 : STOP_WINDOW_MS;
      const starts = startsPerS > STARTS_LOOK ? await watchStarts(defaultProbes(), window) : undefined;
      if (!starts) await Bun.sleep(window);
      const row = tick({ env: o.env, stopped: Object.keys(procs), procs, starts, ownersBefore, fleet: await fleetAnswers(o.env), lagMs: o.once ? null : woke.lagMs });
      startsPerS = Number(row.starts_per_s) || 0;
      ownersBefore = readOwners(o.env);
    } catch (e) {
      console.error(`cgroup-sampler: sample failed: ${e instanceof Error ? e.message : e}`);
    }
    if (o.once) return 0;
    await Bun.sleep(Math.max(0, nextDue - Math.trunc(performance.now())));
  }
}

if (import.meta.main) process.exit(await main({ env: process.env, once: process.argv.includes("--once") }));
