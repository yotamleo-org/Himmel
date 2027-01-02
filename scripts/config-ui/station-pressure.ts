import { execFileSync } from "node:child_process";
import { closeSync, fstatSync, openSync, readFileSync, readSync, readdirSync, realpathSync, statSync, statfsSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";

type Env = Record<string, string | undefined>;
export type Section = { state: "ok" | "absent" | "error"; reason?: string; [k: string]: unknown };
export type Probes = {
  platform: string;
  uid: number;
  home: string;
  now: () => number;
  readText: (path: string) => string | null;
  listDir: (path: string) => string[] | null;
  realPath: (path: string) => string | null;
  statFile: (path: string) => { size: number; mtimeMs: number; ino?: number } | null;
  statFs: (path: string) => { totalBytes: number; freeBytes: number } | null;
  run: (cmd: string, args: string[]) => string | null;
  cacheKey: string;
};
type Psi = { some?: PsiLine; full?: PsiLine };
type PsiLine = { avg10: number; avg60: number; avg300: number; total: number };

const CGROUP_ROOT = "/sys/fs/cgroup";
const MAC_TTL_MS = 10_000;
const TMP_REAP_MAX_BYTES = 64 * 1024;
const TMP_REAP_MAX_FIELDS = 20;
export const CHROME_UNIT = /^app-(com\.google\.Chrome|google(\\x2d|-)chrome|org\.chromium\.Chromium|chromium)/i;

export const defaultProbes = (): Probes => ({
  platform: process.platform,
  uid: typeof process.getuid === "function" ? process.getuid() : 0,
  home: homedir(),
  now: Date.now,
  readText: (p) => { try { return readFileSync(p, "utf8"); } catch { return null; } },
  listDir: (p) => { try { return readdirSync(p); } catch { return null; } },
  realPath: (p) => { try { return realpathSync.native(p); } catch { return null; } },
  statFile: (p) => { try { const s = statSync(p); return { size: s.size, mtimeMs: s.mtimeMs, ino: s.ino }; } catch { return null; } },
  statFs: (p) => { try { const s = statfsSync(p); return { totalBytes: s.blocks * s.bsize, freeBytes: s.bavail * s.bsize }; } catch { return null; } },
  run: (cmd, args) => { try { return execFileSync(cmd, args, { encoding: "utf8", timeout: 2000, stdio: ["ignore", "pipe", "ignore"] }); } catch { return null; } },
  cacheKey: "default",
});

const num = (s: string | undefined): number | null => {
  if (s === undefined) return null;
  const n = Number(s);
  return Number.isFinite(n) ? n : null;
};

function psiLine(rest: string): PsiLine | null {
  const kv: Record<string, string> = {};
  for (const part of rest.trim().split(/\s+/)) { const i = part.indexOf("="); if (i > 0) kv[part.slice(0, i)] = part.slice(i + 1); }
  const [avg10, avg60, avg300, total] = [num(kv.avg10), num(kv.avg60), num(kv.avg300), num(kv.total)];
  return avg10 === null || avg60 === null || avg300 === null || total === null ? null : { avg10, avg60, avg300, total };
}

export function parsePsi(text: string | null): Psi | null {
  if (!text) return null;
  const out: Psi = {};
  for (const line of text.split("\n")) {
    const m = /^(some|full)\s+(.*)$/.exec(line);
    if (!m) continue;
    const parsed = psiLine(m[2]);
    if (parsed) out[m[1] as "some" | "full"] = parsed;
  }
  return out.some || out.full ? out : null;
}

export function parseMeminfo(text: string | null) {
  if (!text) return null;
  const kb: Record<string, number> = {};
  for (const line of text.split("\n")) {
    const m = /^(\w+):\s+(\d+)\s*kB/.exec(line);
    if (m) kb[m[1]] = Number(m[2]) * 1024;
  }
  if (kb.MemTotal === undefined || kb.MemAvailable === undefined) return null;
  return { totalBytes: kb.MemTotal, availableBytes: kb.MemAvailable, swapTotalBytes: kb.SwapTotal ?? null, swapFreeBytes: kb.SwapFree ?? null, dirtyBytes: kb.Dirty ?? null, writebackBytes: kb.Writeback ?? null };
}

const kv = (text: string | null): Record<string, number> => {
  const out: Record<string, number> = {};
  for (const line of (text ?? "").split("\n")) {
    const [k, v] = line.trim().split(/\s+/);
    const n = num(v);
    if (k && n !== null) out[k] = n;
  }
  return out;
};

type Group = { members: number; currentBytes: number; peakBytes: number | null; swapBytes: number | null; oomKill: number | null; oomGroupKill: number | null };

function readGroup(p: Probes, dir: string): Omit<Group, "members"> | null {
  const real = p.realPath(dir);
  if (!real || (real !== CGROUP_ROOT && !real.startsWith(`${CGROUP_ROOT}/`))) return null;
  const current = num(p.readText(`${dir}/memory.current`)?.trim());
  if (current === null) return null;
  const eventsText = p.readText(`${dir}/memory.events`);
  const events = kv(eventsText);
  return {
    currentBytes: current,
    peakBytes: num(p.readText(`${dir}/memory.peak`)?.trim()),
    swapBytes: num(p.readText(`${dir}/memory.swap.current`)?.trim()),
    oomKill: eventsText === null ? null : events.oom_kill ?? 0,
    oomGroupKill: eventsText === null ? null : events.oom_group_kill ?? 0,
  };
}

export type GroupDetail = { cgroup_id: number | null; current: number; swap: number | null; peak: number | null; low: number | null; capped: boolean; high: number; max: number; oom: number; oom_kill: number; oom_group_kill: number };

export function readGroupDetail(p: Probes, dir: string): GroupDetail | null {
  const g = readGroup(p, dir);
  if (!g) return null;
  const events = kv(p.readText(`${dir}/memory.events`));
  const limit = p.readText(`${dir}/memory.max`)?.trim();
  return {
    cgroup_id: p.statFile(dir)?.ino ?? null,
    current: g.currentBytes,
    swap: g.swapBytes,
    peak: g.peakBytes,
    low: num(p.readText(`${dir}/memory.low`)?.trim()),
    capped: limit !== undefined && limit !== "max",
    high: events.high ?? 0,
    max: events.max ?? 0,
    oom: events.oom ?? 0,
    oom_kill: events.oom_kill ?? 0,
    oom_group_kill: events.oom_group_kill ?? 0,
  };
}

const HISTORY_TAIL_BYTES = 128 * 1024;

export function readSampleHistory<T = Record<string, unknown>>(path: string, rows: number): T[] {
  let text: string;
  try {
    const fd = openSync(path, "r");
    try {
      const size = fstatSync(fd).size;
      const buf = Buffer.alloc(Math.min(size, HISTORY_TAIL_BYTES));
      readSync(fd, buf, 0, buf.length, size - buf.length);
      text = buf.toString("utf8");
    } finally {
      closeSync(fd);
    }
  } catch {
    return [];
  }
  const out: T[] = [];
  const lines = text.split("\n");
  for (let i = lines.length - 1; i >= 0 && out.length < rows; i--) {
    try { out.push(JSON.parse(lines[i]) as T); } catch { }
  }
  return out.reverse();
}

function deskFigures(path: string) {
  const [row] = readSampleHistory(path, 1);
  return row ? { ts: row.ts, startsPerS: row.starts_per_s ?? null, starts: row.starts ?? null, pushedOut: row.desktop_out ?? null } : null;
}

function sumGroups(p: Probes, dirs: string[]): Group | null {
  const parts = dirs.map((d) => readGroup(p, d)).filter((g): g is Omit<Group, "members"> => g !== null);
  if (!parts.length) return null;
  const add = (a: number | null, b: number | null) => (a === null || b === null ? null : a + b);
  return parts.reduce<Group>((acc, g) => ({ members: acc.members + 1, currentBytes: acc.currentBytes + g.currentBytes, peakBytes: add(acc.peakBytes, g.peakBytes), swapBytes: add(acc.swapBytes, g.swapBytes), oomKill: add(acc.oomKill, g.oomKill), oomGroupKill: add(acc.oomGroupKill, g.oomGroupKill) }),
    { members: 0, currentBytes: 0, peakBytes: 0, swapBytes: 0, oomKill: 0, oomGroupKill: 0 });
}

export function userServiceRoot(p: Probes): string {
  const own = p.readText("/proc/self/cgroup");
  const m = own ? /(\/user\.slice\/[^\n]*?\/user@\d+\.service)(\/|\n|$)/.exec(own) : null;
  const rel = m && !m[1].includes("..") ? m[1] : `/user.slice/user-${p.uid}.slice/user@${p.uid}.service`;
  return `${CGROUP_ROOT}${rel}`;
}

function linuxCgroups(p: Probes) {
  const root = userServiceRoot(p);
  const app = `${root}/app.slice`;
  const chromeDirs = (p.listDir(app) ?? []).filter((n) => CHROME_UNIT.test(n) && !n.includes("/")).map((n) => `${app}/${n}`);
  const kwin = ["plasma-kwin_wayland.service", "plasma-kwin_x11.service"].map((n) => sumGroups(p, [`${root}/session.slice/${n}`])).find((g) => g !== null) ?? null;
  return { chrome: sumGroups(p, chromeDirs), kwin, t3Agents: sumGroups(p, [`${app}/app-t3code.slice/app-t3code-agents.slice`]) };
}

function fixedFiles(p: Probes) {
  const age = (mtimeMs: number) => Math.max(0, Math.round((p.now() - mtimeMs) / 1000));
  const sized = (path: string) => { const s = p.statFile(path); return s ? { sizeBytes: s.size, ageS: age(s.mtimeMs) } : null; };
  const reapPath = join(p.home, ".himmel", "state", "tmp-reap-last.json");
  const st = p.statFile(reapPath);
  let tmpReap: { ageS: number; data: Record<string, string | number | boolean> | null } | null = null;
  if (st) {
    tmpReap = { ageS: age(st.mtimeMs), data: null };
    const real = p.realPath(reapPath);
    const text = real && real.startsWith(`${p.home}/`) && st.size <= TMP_REAP_MAX_BYTES ? p.readText(reapPath) : null;
    if (text !== null && text.length <= TMP_REAP_MAX_BYTES) {
      try {
        const j = JSON.parse(text) as Record<string, unknown>;
        if (j && typeof j === "object" && !Array.isArray(j)) {
          const data: Record<string, string | number | boolean> = {};
          for (const [k, v] of Object.entries(j)) {
            if (Object.keys(data).length >= TMP_REAP_MAX_FIELDS) break;
            if (typeof v === "string" || typeof v === "number" || typeof v === "boolean") data[k] = v;
          }
          tmpReap.data = data;
        }
      } catch { }
    }
  }
  return {
    disk: { root: p.statFs("/"), home: p.statFs(p.home), himmelTmp: p.statFs(join(p.home, "himmel_tmp")) },
    files: { ledger: sized(join(p.home, ".himmel", "cadence-ledger.jsonl")), t3Db: sized(join(p.home, ".t3", "userdata", "statev2.sqlite")) },
    tmpReap,
  };
}

export function parseVmStat(text: string | null) {
  if (!text) return null;
  const page = Number(/page size of (\d+) bytes/.exec(text)?.[1]);
  if (!Number.isFinite(page)) return null;
  const pages = (label: string) => { const m = new RegExp(`^${label}:\\s+(\\d+)\\.`, "m").exec(text); return m ? Number(m[1]) * page : null; };
  const out = { freeBytes: pages("Pages free"), activeBytes: pages("Pages active"), inactiveBytes: pages("Pages inactive"), wiredBytes: pages("Pages wired down"), compressedBytes: pages("Pages occupied by compressor") };
  return Object.values(out).every((v) => v === null) ? null : out;
}

export function parseSwapUsage(text: string | null) {
  if (!text) return null;
  const unit: Record<string, number> = { K: 1024, M: 1048576, G: 1073741824, T: 1099511627776 };
  const field = (name: string) => { const m = new RegExp(`${name}\\s*=\\s*([\\d.]+)([KMGT])`).exec(text); return m ? Number(m[1]) * unit[m[2]] : null; };
  const [totalBytes, usedBytes, freeBytes] = [field("total"), field("used"), field("free")];
  return totalBytes === null || usedBytes === null || freeBytes === null ? null : { totalBytes, usedBytes, freeBytes };
}

const MAC_LEVEL: Record<string, string> = { "1": "normal", "2": "warn", "4": "critical" };
const macCache = new Map<string, { at: number; val: Record<string, unknown> }>();

function darwinMemory(p: Probes) {
  const hit = macCache.get(p.cacheKey);
  if (hit && p.now() - hit.at < MAC_TTL_MS && p.now() >= hit.at) return hit.val;
  const level = p.run("sysctl", ["-n", "kern.memorystatus_vm_pressure_level"])?.trim();
  const val = {
    pressureLevel: level ? MAC_LEVEL[level] ?? "unknown" : null,
    memTotalBytes: num(p.run("sysctl", ["-n", "hw.memsize"])?.trim()),
    vm: parseVmStat(p.run("vm_stat", [])),
    swap: parseSwapUsage(p.run("sysctl", ["-n", "vm.swapusage"])),
  };
  macCache.set(p.cacheKey, { at: p.now(), val });
  return val;
}

export function readStationPressure(env: Env = process.env, override: Partial<Probes> = {}): Section {
  const p: Probes = { ...defaultProbes(), ...override };
  const ts = p.now();
  if (p.platform === "linux") {
    const psi = { cpu: parsePsi(p.readText("/proc/pressure/cpu")), memory: parsePsi(p.readText("/proc/pressure/memory")), io: parsePsi(p.readText("/proc/pressure/io")) };
    const mem = parseMeminfo(p.readText("/proc/meminfo"));
    const cgroups = linuxCgroups(p);
    const rest = fixedFiles(p);
    const any = Object.values(psi).some(Boolean) || mem || Object.values(cgroups).some(Boolean) || rest.tmpReap || rest.files.ledger || rest.files.t3Db || rest.disk.root || rest.disk.home;
    if (!any) return { state: "absent", reason: "no pressure source readable" };
    const desk = deskFigures(env.HIMMEL_CGROUP_SAMPLES || join(p.home, ".himmel", "cgroup-samples.jsonl"));
    return { state: "ok", platform: "linux", ts, psi, mem, cgroups, desk, ...rest };
  }
  if (p.platform === "darwin") {
    const mac = darwinMemory(p);
    const rest = fixedFiles(p);
    const macAny = mac.pressureLevel || mac.vm || mac.swap || mac.memTotalBytes !== null;
    if (!macAny && !rest.tmpReap && !rest.files.ledger && !rest.files.t3Db && !rest.disk.root && !rest.disk.home && !rest.disk.himmelTmp) return { state: "absent", reason: "vm_stat and sysctl gave no answer" };
    return { state: "ok", platform: "darwin", ts, mac, ...rest };
  }
  return { state: "absent", reason: `no pressure source on ${p.platform}` };
}
