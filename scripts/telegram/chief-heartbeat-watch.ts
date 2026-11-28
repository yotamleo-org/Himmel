// scripts/telegram/chief-heartbeat-watch.ts
// Bridge-side alert for a chief's chief-wait.sh heartbeat
// (scripts/handover/chief-kit/chief-wait.sh)
// going stale while the
// chief session is still running. N383 measured that an external SIGKILL
// of the waiter re-invokes the chief (a task notification fires), not
// silent. The harness's own "low memory" kill of a background task
// (workers N129/N132 never woke) is unreproduced and may NOT
// re-invoke: the waiter dies, the session sits idle, and nothing tells the
// operator. This module is pure code (no model turn, no new always-on
// process), driven by a periodic timer already living in poller.ts's main().
//
// Heartbeat contract (owned by chief-wait.sh):
//   hb=<epoch> pid=<pid> key=<sha16> tick=<ok|fail|-> state=<waiting|exited> [exit=<reason>]
// rewritten on every poll (CHIEF_WAIT_POLL_SEC, default 1s), atomically
// (write-then-rename). A line that doesn't match the contract is read
// defensively and is NEVER an alert. The contract can change out from under
// this file (send a FINDING to the chief per the brief, don't guess).
import { readdir, readFile } from "node:fs/promises";
import { join } from "node:path";
import { BASH_BIN, REPO_ROOT } from "./run";
import { killTree, SPAWN_OWN_GROUP } from "../lib/kill-tree.mjs";

export type Heartbeat = {
  hb: number;
  pid: number;
  key: string;
  tick: "ok" | "fail" | "-";
  state: "waiting" | "exited";
  reason?: string;
};

const HEARTBEAT_RE = /^hb=(\d+) pid=(\d+) key=(\S+) tick=(ok|fail|-) state=(waiting|exited)(?: exit=(\S+))?$/;

export function parseHeartbeat(raw: string): Heartbeat | null {
  const m = HEARTBEAT_RE.exec(raw.trim());
  if (!m) return null;
  return { hb: Number(m[1]), pid: Number(m[2]), key: m[3], tick: m[4] as Heartbeat["tick"], state: m[5] as Heartbeat["state"], reason: m[6] };
}

export const DEFAULT_STALE_MS = 3 * 120_000;

export type SessionAliveFn = (consoleName: string) => Promise<boolean>;
export type AlertFn = (consoleName: string, ageSec: number) => Promise<void>;
export type AlertedState = Map<string, boolean>;

const WAIT_SUFFIX = ".md.wait";

export async function checkStaleHeartbeats(
  root: string,
  nowMs: number,
  staleMs: number,
  alerted: AlertedState,
  sessionAlive: SessionAliveFn,
  alert: AlertFn,
): Promise<void> {
  const dir = join(root, "consoles");
  let entries: string[] = [];
  try { entries = await readdir(dir); } catch { return; }
  for (const f of entries) {
    if (!f.endsWith(WAIT_SUFFIX)) continue;
    const name = f.slice(0, -WAIT_SUFFIX.length);
    let raw: string;
    try { raw = await readFile(join(dir, f), "utf8"); } catch { continue; }
    const hb = parseHeartbeat(raw);
    if (!hb) continue;
    if (hb.state === "exited") { alerted.set(name, false); continue; }
    const ageMs = nowMs - hb.hb * 1000;
    if (ageMs <= staleMs) { alerted.set(name, false); continue; }
    if (alerted.get(name)) continue;
    if (!(await sessionAlive(name))) continue;
    await alert(name, Math.round(ageMs / 1000));
    alerted.set(name, true);
  }
}

export const CENSUS_TIMEOUT_MS = 10_000;

export async function censusSessionAlive(
  consoleName: string,
  opts: { env?: Record<string, string | undefined>; timeoutMs?: number } = {},
): Promise<boolean> {
  const script = join(REPO_ROOT, "scripts", "telegram", "chief-census.sh");
  const p = Bun.spawn([BASH_BIN, script], { ...SPAWN_OWN_GROUP, env: opts.env ?? (process.env as Record<string, string>), stdout: "pipe", stderr: "pipe" });
  let timedOut = false;
  const timer = setTimeout(() => { timedOut = true; killTree(p.pid, (s: string) => p.kill(s as any)); }, opts.timeoutMs ?? CENSUS_TIMEOUT_MS);
  let stdout: string, exitCode: number;
  try {
    [stdout, , exitCode] = await Promise.all([new Response(p.stdout).text(), new Response(p.stderr).text(), p.exited]);
  } finally {
    clearTimeout(timer);
  }
  if (timedOut || exitCode !== 0) return false;
  return stdout.split("\n").some((line) => line.split("\t")[1] === consoleName);
}
