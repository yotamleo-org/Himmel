import { spawn } from "bun";
import { mkdirSync, readFileSync, writeFileSync, unlinkSync } from "node:fs";
import { dirname, join } from "node:path";
import { botEnv, readBots, warnFirstBot } from "./bots";
import { bridgeRoot } from "./bus";
import { installTimestampedLogging } from "./log-timestamp";

export function breakerTrips(consecutiveImmediateFails: number, maxFails: number): boolean {
  return consecutiveImmediateFails >= maxFails;
}
export function nextBackoff(consecutiveFails: number): number {
  return Math.min(60000, 1000 * Math.pow(2, Math.max(0, consecutiveFails)));
}

const DEFAULT_MAX_FAILS = 5;
export function resolveMaxFails(raw: string | undefined = process.env.POLLER_MAX_FAILS): number {
  if (raw === undefined || raw.trim() === "") return DEFAULT_MAX_FAILS;
  const n = Number(raw);
  if (Number.isSafeInteger(n) && n > 0) return n;
  console.error(`[supervisor] POLLER_MAX_FAILS="${raw}" is not a positive integer — using the default ${DEFAULT_MAX_FAILS}`);
  return DEFAULT_MAX_FAILS;
}
export const MAX_FAILS = resolveMaxFails();
export const IMMEDIATE_MS = 5000;

export function nextFailCount(prev: number, ranMs: number): number {
  return ranMs < IMMEDIATE_MS ? prev + 1 : 0;
}

export type PidRec = { supervisor: number; poller: number | null; bots?: number[] };
export const pidfilePath = (): string => join(bridgeRoot(), "supervisor.pid");
export function formatPidfile(rec: PidRec): string { return JSON.stringify(rec); }
const validPid = (n: unknown): n is number => typeof n === "number" && Number.isInteger(n) && n > 0;
export function parsePidfile(s: string): PidRec | null {
  try {
    const o = JSON.parse(s);
    if (!validPid(o?.supervisor)) return null;
    const bots = Array.isArray(o.bots) ? o.bots.filter(validPid) : [];
    return { supervisor: o.supervisor, poller: validPid(o.poller) ? o.poller : null, ...(bots.length ? { bots } : {}) };
  } catch { return null; }
}

function writePidfile(rec: PidRec): void {
  const p = pidfilePath();
  try { mkdirSync(dirname(p), { recursive: true }); writeFileSync(p, formatPidfile(rec), "utf8"); }
  catch (e) { console.error(`[supervisor] could not write pidfile ${p} (${(e as any)?.code ?? e}); a later --kill may not find the bridge.`); }
}
function clearPidfile(): void { try { unlinkSync(pidfilePath()); } catch {} }

export function killBridge(killFn: (pid: number) => void = (pid) => process.kill(pid)): number {
  const p = pidfilePath();
  let raw: string;
  try { raw = readFileSync(p, "utf8"); }
  catch (e: any) {
    if (e?.code === "ENOENT") { console.error(`[supervisor] --kill: no pidfile at ${p}; bridge not running.`); return 1; }
    console.error(`[supervisor] --kill: cannot read pidfile ${p} (${e?.code ?? e}); bridge MAY be running — check the poller manually.`); return 2;
  }
  const rec = parsePidfile(raw);
  if (!rec) { console.error(`[supervisor] --kill: pidfile ${p} is corrupt; bridge MAY be running — check the poller pid manually.`); return 2; }
  let signalFailed = false;
  for (const [label, pid] of [["supervisor", rec.supervisor], ["poller", rec.poller], ...(rec.bots ?? []).map((pid) => ["poller", pid] as const)] as const) {
    if (pid == null) continue;
    try { killFn(pid); console.error(`[supervisor] --kill: signalled ${label} pid ${pid}`); }
    catch (e: any) {
      if (e?.code === "ESRCH") console.error(`[supervisor] --kill: ${label} pid ${pid} already gone`);
      else { signalFailed = true; console.error(`[supervisor] --kill: FAILED to signal ${label} pid ${pid} (${e?.code ?? e}) — may still be running`); }
    }
  }
  if (signalFailed) {
    console.error(`[supervisor] --kill: keeping pidfile ${p} — bridge MAY still be running; check manually.`);
    return 2;
  }
  clearPidfile();
  return 0;
}

export type BotProc = { pid: number; exited: Promise<number | null>; kill: () => void };
export type BotDeps = { on: () => string[] | null; start: (name: string) => BotProc; changed: () => void; warn: (name: string) => void; wait?: (ms: number) => Promise<void>; now?: () => number };
type LiveBot = { proc: BotProc | null; off: boolean };
/** Runs one poller for each further bot that is switched on. A bot that fails is tried again and never stops another one. */
export function makeBots(d: BotDeps) {
  const wait = d.wait ?? ((ms: number) => Bun.sleep(ms)), now = d.now ?? (() => performance.now());
  const live = new Map<string, LiveBot>();
  const run = async (name: string, me: LiveBot): Promise<void> => {
    for (let fails = 0; !me.off;) {
      const started = now();
      me.proc = d.start(name);
      d.changed();
      const code = await me.proc.exited;
      me.proc = null;
      d.changed();
      if (me.off) return;
      fails = nextFailCount(fails, now() - started);
      console.error(`[supervisor] bot ${name}: poller exited code=${code} consecutiveImmediateFails=${fails}`);
      if (fails === MAX_FAILS) d.warn(name);
      await wait(nextBackoff(fails));
    }
  };
  const stop = (names: string[]): void => {
    for (const name of names) {
      const bot = live.get(name);
      live.delete(name);
      if (bot) { bot.off = true; bot.proc?.kill(); }
    }
  };
  return {
    pids: (): number[] => [...live.values()].flatMap((b) => b.proc ? [b.proc.pid] : []),
    stopAll: (): void => stop([...live.keys()]),
    sync: (): void => {
      const on = d.on();
      if (!on) return;
      stop([...live.keys()].filter((name) => !on.includes(name)));
      for (const name of on) {
        if (live.has(name)) continue;
        const me: LiveBot = { proc: null, off: false };
        live.set(name, me);
        void run(name, me).catch((e) => { live.delete(name); console.error(`[supervisor] bot ${name}: ${e}`); });
      }
    },
  };
}

const BOTS_SYNC_MS = 5000;

async function main(): Promise<void> {
  installTimestampedLogging();
  if (process.argv.includes("--kill")) { process.exit(killBridge()); }
  let poller: number | null = null;
  const record = () => { const on = bots.pids(); writePidfile({ supervisor: process.pid, poller, ...(on.length ? { bots: on } : {}) }); };
  const bots = makeBots({
    on: readBots,
    start: (name) => spawn(["bun", "poller.ts"], { cwd: import.meta.dir, stdout: "inherit", stderr: "inherit", env: botEnv(name) }),
    changed: record,
    warn: (name) => void warnFirstBot(`⚠️ your bot ${name} does not start. It is tried again every minute. The log of the Telegram bridge says why.`).catch((e) => console.error(`[supervisor] warning not sent: ${e}`)),
  });
  record();
  bots.sync();
  setInterval(bots.sync, BOTS_SYNC_MS); // t13b-ok: in the supervisor that already runs, no new service
  let fails = 0;
  for (;;) {
    const started = performance.now();
    const p = spawn(["bun", "poller.ts"], { cwd: import.meta.dir, stdout: "inherit", stderr: "inherit" });
    poller = p.pid;
    record();
    const code = await p.exited;
    poller = null;
    record();
    const ranMs = performance.now() - started;
    fails = nextFailCount(fails, ranMs);
    console.error(`[supervisor] poller exited code=${code} ranMs=${Math.round(ranMs)} consecutiveImmediateFails=${fails}`);
    if (breakerTrips(fails, MAX_FAILS)) {
      console.error(`[supervisor] circuit breaker TRIPPED after ${fails} immediate crashes — halting. Investigate the poller (token/.env, network, bus perms).`);
      bots.stopAll();
      clearPidfile();
      process.exit(1);
    }
    await Bun.sleep(nextBackoff(fails));
  }
}
if (import.meta.main) await main();
