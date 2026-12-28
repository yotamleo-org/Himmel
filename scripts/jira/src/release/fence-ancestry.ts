import { existsSync, readFileSync, readlinkSync } from 'node:fs';
import { userInfo } from 'node:os';
import { basename, join } from 'node:path';

export const FENCE_MARKERS = ['HIMMEL_CONSOLE_LEG', 'HIMMEL_RELEASE_MANAGER', 'HIMMEL_BRIDGE_SESSION'] as const;
export const MAX_HOPS = 64;
export const AGENT_MARKERS = ['CLAUDECODE'] as const;
export const AGENT_COMMANDS = ['claude'] as const;

export function hostNsFile(): string {
  return join(passwdHome(), '.claude', 'handover', 'bridge', 'host-ns');
}

export function passwdHome(): string {
  if (!process.versions.bun) return userInfo().homedir;
  const uid = String(process.getuid?.());
  const row = read('/etc/passwd')?.split('\n').map((l) => l.split(':')).find((f) => f[2] === uid);
  if (!row?.[5]) throw new Error(`no /etc/passwd row for uid ${uid}, so bun cannot resolve host-ns without HOME; run this under node`);
  return row[5];
}

export const HOST_NS_REMEDY = 'restart the bridge, or run `bun scripts/telegram/poller.ts --write-host-ns` once on a station with no bridge';
const NS_LINE = /^pid:\[\d+\] user:\[\d+\]$/;

export function currentNs(procRoot = '/proc'): string {
  return `${readlinkSync(join(procRoot, 'self', 'ns', 'pid'))} ${readlinkSync(join(procRoot, 'self', 'ns', 'user'))}`;
}

export type FenceCheck = 'ns';

export interface WalkOpts {
  procRoot?: string;
  hostNsPath?: string;
  pid?: number;
  platform?: NodeJS.Platform;
  execArgv?: readonly string[];
  env?: Readonly<Record<string, string | undefined>>;
  markers?: readonly string[];
  commands?: readonly string[];
  disable?: FenceCheck[];
}

type WalkDefaults = Pick<WalkOpts, 'procRoot' | 'hostNsPath' | 'platform' | 'execArgv' | 'env'>;
const walkDefaults: WalkDefaults = {};

export function setWalkDefaultsForTests(d: WalkDefaults): void {
  Object.assign(walkDefaults, d);
}

export interface WalkResult {
  marker: string | null;
  stop: 'allow' | 'refuse';
  why?: string;
  farthest?: number;
}

export const AGY_CHIEF_HOME = '1a5045050284d6c5bb3f3e1d80827a0b8b7183357b6a28544549bb59804fdbae';
export const AGY_MARKER = 'ANTIGRAVITY_WORKER';
export type AgyRole = 'none' | 'worker' | 'chief';
type HopKind = 'agy' | 'claude' | 't3code' | 'other';

function exeOf(procRoot: string, pid: number): string | null {
  try {
    const link = readlinkSync(join(procRoot, String(pid), 'exe'));
    return link.endsWith(' (deleted)') ? link.slice(0, -' (deleted)'.length) : link;
  } catch {
    return null;
  }
}

function kindOf(procRoot: string, pid: number): HopKind {
  const exe = exeOf(procRoot, pid);
  const base = exe === null ? '' : basename(exe);
  if (base === 'agy') return 'agy';
  if (base === 'claude' || exe?.includes('/claude/versions/')) return 'claude';
  const comm = (read(join(procRoot, String(pid), 'comm')) ?? '').split('\n')[0];
  if (base === '' && comm === 'agy') return 'agy';
  if (comm === 'claude') return 'claude';
  return (base || comm) === 't3code' ? 't3code' : 'other';
}

const environHas = (raw: string | null, test: (kv: string) => boolean): boolean => raw !== null && raw.split('\0').some(test);

export function agyRole(procRoot: string, start: number): AgyRole {
  const pids: number[] = [];
  const kinds: HopKind[] = [];
  let pid = start;
  for (let n = 1; ; n++) {
    const status = read(join(procRoot, String(pid), 'status'));
    const ppidText = status === null ? null : field(status, 'PPid');
    if (ppidText === null || !/^\d+$/.test(ppidText)) return 'worker';
    const ppid = Number(ppidText);
    pids.push(pid);
    kinds.push(kindOf(procRoot, pid));
    if (pid === 1 || ppid === 0) break;
    if (n >= MAX_HOPS) return 'worker';
    pid = ppid;
  }
  const o = kinds.lastIndexOf('agy');
  if (o < 0) return 'none';
  if (o === kinds.length - 1 || kinds[o + 1] !== 't3code') return 'worker';
  const agyEnv = read(join(procRoot, String(pids[o]), 'environ'));
  const argv = (read(join(procRoot, String(pids[o]), 'cmdline')) ?? '').split('\0');
  if (!argv.some((tok, i) => argv[i - 1] === '--gemini-dir' && basename(tok) === AGY_CHIEF_HOME)) return 'worker';
  if (!environHas(agyEnv, (kv) => kv === 'HIMMEL_CONSOLE=1')) return 'worker';
  if (kinds.slice(o + 1).some((k) => k === 'agy' || k === 'claude')) return 'worker';
  for (let i = 0; i <= o; i++) {
    if (kinds[i] !== 'agy' && kinds[i] !== 'claude') continue;
    const raw = read(join(procRoot, String(pids[i]), 'environ'));
    if (raw === null || environHas(raw, (kv) => /^HIMMEL_CONSOLE_LEG=./.test(kv))) return 'worker';
  }
  return 'chief';
}

interface Proc { uid: number | null; ppid: number | null; nspid: number; env: Map<string, string> | null }

function read(path: string): string | null {
  try {
    return readFileSync(path, 'utf8');
  } catch {
    return null;
  }
}

function field(status: string, name: string): string | null {
  const m = new RegExp(`^${name}:\\s*(.*)$`, 'm').exec(status);
  return m ? m[1].trim() : null;
}

function proc(procRoot: string, pid: number): Proc | null {
  const status = read(join(procRoot, String(pid), 'status'));
  if (status === null) return null;
  const uid = Number(field(status, 'Uid')?.split(/\s+/)[0] ?? NaN);
  const ppid = Number(field(status, 'PPid') ?? NaN);
  const raw = read(join(procRoot, String(pid), 'environ'));
  const env = raw === null ? null : new Map(raw.split('\0').filter((kv) => kv.includes('=')).map((kv) => [kv.slice(0, kv.indexOf('=')), kv.slice(kv.indexOf('=') + 1)] as [string, string]));
  return {
    uid: Number.isInteger(uid) ? uid : null,
    ppid: field(status, 'PPid') !== null && Number.isInteger(ppid) ? ppid : null,
    nspid: (field(status, 'NSpid') ?? '').split(/\s+/).filter(Boolean).length,
    env,
  };
}

export const isMarked = (marker: string, value: string | undefined): boolean => value === '1' || (marker === 'HIMMEL_CONSOLE_LEG' && value === 't3');

const markedBy = (env: Map<string, string> | null, markers: readonly string[]) => markers.find((m) => isMarked(m, env?.get(m))) ?? null;

const userManagerHop = (p: Proc) => p.ppid === 1 && p.nspid === 1;

interface Trail { marker: string | null; farthest?: number; farthestEnv?: Map<string, string>; refuse?: string }

function climb(procRoot: string, start: number, markers: readonly string[] = FENCE_MARKERS, commands: readonly string[] = []): Trail {
  const t: Trail = { marker: null };
  const stop = (why: string): Trail => ({ ...t, refuse: why });
  let uid: number | null = null;
  let pid = start;
  for (let hop = 0; ; hop++) {
    if (hop >= MAX_HOPS) return stop(`${MAX_HOPS} hops without reaching pid 1`);
    const p = proc(procRoot, pid);
    if (p === null) return stop(`process ${pid} cannot be read (gone mid-walk, or another uid)`);
    if (hop === 0) uid = p.uid;
    if (commands.length) {
      const argv = read(join(procRoot, String(pid), 'cmdline'));
      if (argv === null) return stop(`the argv of ancestor ${pid} cannot be read`);
      const name = basename(argv.split('\0')[0]);
      if (commands.includes(name)) return stop(`ancestor ${pid} runs ${name}`);
      const agent = kindOf(procRoot, pid);
      if (agent === 'agy' || agent === 'claude') return stop(`ancestor ${pid} runs ${agent}`);
    }
    if (pid === 1) {
      const m = markedBy(p.env, markers);
      if (m) Object.assign(t, { marker: m, farthest: 1, farthestEnv: p.env ?? undefined });
      if (p.nspid > 1) return stop('pid 1 is the root of a pid namespace');
      return t;
    }
    if (p.uid === null || p.uid !== uid) return stop(`ancestor ${pid} runs as another uid (sudo, or a root process other than pid 1); run under tmux or systemd-run --user`);
    if (p.env === null && !userManagerHop(p)) return stop(`the start-up env of ancestor ${pid} cannot be read`);
    const m = markedBy(p.env, markers);
    if (m) Object.assign(t, { marker: m, farthest: pid, farthestEnv: p.env });
    if (p.ppid === null) return stop(`process ${pid} has no parseable PPid:`);
    if (p.ppid === 0) return stop(`the ancestry of ${start} ends at ${pid}, not at pid 1`);
    pid = p.ppid;
  }
}

function selfPid(procRoot: string): number {
  try {
    return Number(readlinkSync(join(procRoot, 'self')));
  } catch {
    return process.pid;
  }
}

const PRELOAD_FLAGS = ['--import', '--require', '-r', '--loader', '--experimental-loader', '--preload'];

const preloadFlag = (token: string): string | null => PRELOAD_FLAGS.find((f) => token === f || token.startsWith(`${f}=`)) ?? null;

const firstPreload = (tokens: readonly string[]): string | null => {
  for (const token of tokens) {
    const hit = preloadFlag(token);
    if (hit) return hit;
  }
  return null;
};

function preloadBeforeScript(argv: readonly string[]): string | null {
  let awaiting = false;
  for (const token of argv.slice(1)) {
    const hit = preloadFlag(token);
    if (hit) return hit;
    if (token.startsWith('-')) {
      awaiting = !token.includes('=');
      continue;
    }
    if (awaiting) {
      awaiting = false;
      continue;
    }
    return null;
  }
  return null;
}

const nodeOptionsOf = (environ: string | null): string => environ?.split('\0').find((kv) => kv.startsWith('NODE_OPTIONS='))?.slice('NODE_OPTIONS='.length) ?? '';

const words = (s: string | undefined): string[] => (s ?? '').split(/\s+/).filter(Boolean);

export function walk(opts: WalkOpts = {}): WalkResult {
  const procRoot = opts.procRoot ?? walkDefaults.procRoot ?? '/proc';
  const hostNsPath = opts.hostNsPath ?? walkDefaults.hostNsPath;
  const platform = opts.platform ?? walkDefaults.platform ?? process.platform;
  const refuse = (why: string): WalkResult => ({ marker: null, stop: 'refuse', why });
  if (platform !== 'darwin') {
    const environ = read(join(procRoot, 'self', 'environ'));
    const cmdline = read(join(procRoot, 'self', 'cmdline'));
    const hit = firstPreload(opts.execArgv ?? walkDefaults.execArgv ?? process.execArgv)
      ?? firstPreload(words((opts.env ?? walkDefaults.env ?? process.env).NODE_OPTIONS))
      ?? firstPreload(words(nodeOptionsOf(environ)))
      ?? (cmdline === null ? null : preloadBeforeScript(cmdline.split('\0')));
    if (hit) return refuse(`a preload (${hit}) is present on the fence path`);
    if (!existsSync(procRoot)) return refuse(`no ${procRoot} on ${platform}: the ancestry cannot be read, so the fence refuses`);
    if (environ === null || cmdline === null) return refuse('this process\'s own start-up env or argv cannot be read');
  } else if (!existsSync(procRoot)) {
    return { marker: null, stop: 'allow', why: `no ${procRoot}: the env check alone applies (named residual)` };
  }
  const startPid = opts.pid ?? selfPid(procRoot);
  const t = climb(procRoot, startPid, opts.markers, opts.commands);
  const res = (why: string): WalkResult => ({ marker: t.marker, stop: 'refuse', why, ...(t.farthest === undefined ? {} : { farthest: t.farthest }) });
  if (t.marker) return res(`${t.marker}=${t.farthestEnv?.get(t.marker)} in the start-up env of ancestor ${t.farthest}${t.refuse ? `; ${t.refuse}` : ''}`);
  if (agyRole(procRoot, startPid) === 'worker') return { marker: AGY_MARKER, stop: 'refuse', why: `an Antigravity worker thread is an ancestor${t.refuse ? `; ${t.refuse}` : ''}` };
  if (t.refuse) return res(t.refuse);
  if (opts.disable?.includes('ns')) return { marker: null, stop: 'allow' };
  const ref = read(hostNsPath ?? hostNsFile())?.trim() ?? null;
  if (ref === null) return res(`host-ns is missing or unreadable; ${HOST_NS_REMEDY}`);
  if (!NS_LINE.test(ref)) return res(`host-ns is malformed; ${HOST_NS_REMEDY}`);
  let own: string;
  try {
    own = currentNs(procRoot);
  } catch {
    return res('this process\'s own namespace ids cannot be read');
  }
  if (own !== ref) return res(`this process runs in other namespaces (${own}) than the host reference (${ref}): a sandbox, an unshare or a container`);
  return { marker: null, stop: 'allow' };
}

export function ancestorValue(name: string, opts: Omit<WalkOpts, 'hostNsPath' | 'disable'> = {}): string | null {
  const procRoot = opts.procRoot ?? '/proc';
  if (!existsSync(procRoot)) return null;
  return climb(procRoot, opts.pid ?? selfPid(procRoot), opts.markers).farthestEnv?.get(name) ?? null;
}
