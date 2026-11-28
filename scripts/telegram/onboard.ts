// scripts/telegram/onboard.ts. Bridge onboarding mode.
//
// A dedicated, BOUNDED entry point (`bun scripts/telegram/onboard.ts`) that helps
// an adopter discover the chat.id / from.id values they will hand-author into
// access.json (spec A11). Deliberately NOT a poller flag: the poller's
// single-consumer `getUpdates` invariant must stay untangled from onboarding, so
// this refuses to run at all while the bridge is armed (see checkBridgeArmed)
// rather than becoming a second consumer.
//
// It never writes access.json. That file is trust-bearing and human-authored
// (spec A8.1). Onboarding REPORTS; the human edits.

import { randomBytes, createHash } from "node:crypto";
import { existsSync, readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import { loadBridgeEnv } from "./poller";
import { pidfilePath, parsePidfile, type PidRec } from "./supervisor";
import { getUpdates } from "./telegram-api";

function envOrDefault(v: string | undefined, fallback: string): string {
  return v === undefined || v === "" ? fallback : v;
}

export function lockPathForToken(token: string): string {
  const root = envOrDefault(process.env.BRIDGE_ROOT, join(homedir(), ".claude", "handover", "bridge"));
  const dir = envOrDefault(process.env.BRIDGE_LOCK_DIR, root);
  const hash = createHash("sha256").update(token, "utf8").digest("hex").slice(0, 16);
  return join(dir, `bridge-${hash}.lock`);
}

export const STOP_COMMAND_POSIX = "bash scripts/telegram/restart-bridge.sh stop";

export function refusalMessage(reason: string): string {
  return `[onboard] refusing to start — ${reason}. Stop the bridge first, then re-run onboarding:\n`
    + `  POSIX:   ${STOP_COMMAND_POSIX}`;
}

export type ArmedCheckDeps = {
  pidfileRec: () => PidRec | null;
  isAlive: (pid: number) => boolean;
  bridgeProcessRunning: () => boolean;
  lockPath: string;
  fileExists: (p: string) => boolean;
};

export function checkBridgeArmed(deps: ArmedCheckDeps): string | null {
  const rec = deps.pidfileRec();
  if (rec && (deps.isAlive(rec.supervisor) || (rec.poller != null && deps.isAlive(rec.poller)))) {
    return "the bridge supervisor is running (supervisor.pid names a live pid)";
  }
  if (deps.bridgeProcessRunning()) {
    return "a bridge process (poller.ts / supervisor.ts) is running";
  }
  if (deps.fileExists(deps.lockPath)) {
    return "the bridge launcher lock is held (another process owns getUpdates for this token)";
  }
  return null;
}

function defaultBridgeProcessRunning(): boolean {
  const CORE = /(?:^|[\\/\s])(?:supervisor|poller)\.ts(?:\s|$)/;
  try {
    const r = Bun.spawnSync(["ps", "-eo", "args"], { stdout: "pipe", stderr: "pipe" });
    return CORE.test(r.stdout?.toString() ?? "");
  } catch { return false; }
}

export function generateNonce(): string {
  return `onboard-${randomBytes(4).toString("hex")}`;
}

export function matchesNonce(update: any, nonce: string): boolean {
  const m = update?.message ?? update?.channel_post;
  const text = typeof m?.text === "string" ? m.text : typeof m?.caption === "string" ? m.caption : null;
  return typeof text === "string" && text.includes(nonce);
}

export type Identity = { chatId: number; chatType: string; fromId: number | null; label: string };

export function extractIdentity(update: any): Identity | null {
  const m = update?.message ?? update?.channel_post;
  const chat = m?.chat;
  if (!chat || typeof chat.id !== "number") return null;
  const from = m.from;
  const fromId = typeof from?.id === "number" ? from.id : null;
  let label: string;
  if (chat.type === "private") {
    label = from?.username ? `@${from.username}`
      : [from?.first_name, from?.last_name].filter(Boolean).join(" ") || `user ${fromId ?? chat.id}`;
  } else {
    label = typeof chat.title === "string" && chat.title ? chat.title : `${chat.type} ${chat.id}`;
  }
  return { chatId: chat.id, chatType: chat.type, fromId, label };
}

export function formatOffer(id: Identity): string {
  return `[onboard] chat.id=${id.chatId} chat.type=${id.chatType} from.id=${id.fromId ?? "n/a"} label=${id.label}`;
}

export function collectOffers(updates: any[], nonce: string, alreadyConsumed: boolean): { offers: Identity[]; consumed: boolean } {
  if (alreadyConsumed) return { offers: [], consumed: true };
  const offers: Identity[] = [];
  for (const u of updates) {
    if (!matchesNonce(u, nonce)) continue;
    const id = extractIdentity(u);
    if (id) offers.push(id);
  }
  return { offers, consumed: offers.length > 0 };
}

export function redactToken(text: string, token: string): string {
  if (!token) return text;
  return text.split(token).join("[REDACTED]");
}

export async function safeGetUpdates(token: string, offset: number, timeoutSec: number, f: typeof fetch = fetch): Promise<{ updates: any[]; error: string | null }> {
  try {
    return { updates: await getUpdates(token, offset, timeoutSec, f), error: null };
  } catch (e) {
    const msg = e instanceof Error ? e.message : String(e);
    return { updates: [], error: redactToken(msg, token) };
  }
}

const DEFAULT_TIMEOUT_SEC = 300;
const POLL_TIMEOUT_SEC = 30;
const ERROR_BACKOFF_MS = 2000;

const HELP_TEXT = `usage: bun scripts/telegram/onboard.ts [--timeout <seconds>]

Bounded onboarding run: prints a one-time nonce, waits for it to come back in a
Telegram message, then reports the chat.id / chat.type / from.id it arrived on.
It NEVER writes access.json — copy the reported ids into it yourself.

Refuses to start while the bridge is armed/running (single-getUpdates-consumer
invariant) — stop it first:
  POSIX:   ${STOP_COMMAND_POSIX}

Options:
  --timeout <seconds>   how long to wait for the nonce (default ${DEFAULT_TIMEOUT_SEC})
  --help, -h            print this message and exit
`;

export function resolveTimeoutSec(raw: string | undefined, warn: (s: string) => void = (s) => console.error(s)): number {
  if (raw === undefined || raw.trim() === "") return DEFAULT_TIMEOUT_SEC;
  const n = Number(raw);
  if (Number.isFinite(n) && n > 0) return n;
  warn(`[onboard] ONBOARD_TIMEOUT_SEC="${raw}" is not a positive number — using the default ${DEFAULT_TIMEOUT_SEC}s`);
  return DEFAULT_TIMEOUT_SEC;
}

function parseArgs(argv: string[], warn: (s: string) => void = (s) => console.error(s)): { help: boolean; timeoutSec: number | null } {
  let timeoutSec: number | null = null;
  let help = false;
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--help" || a === "-h") help = true;
    else if (a === "--timeout") {
      const raw = argv[++i];
      const v = Number(raw);
      if (Number.isFinite(v) && v > 0) timeoutSec = v;
      else warn(`[onboard] --timeout ${raw ?? ""} is not a positive number — using the default ${DEFAULT_TIMEOUT_SEC}s`);
    }
  }
  return { help, timeoutSec };
}

export type RunDeps = {
  argv?: string[];
  loadToken?: () => Promise<string>;
  isAlive?: (pid: number) => boolean;
  bridgeProcessRunning?: () => boolean;
  fileExists?: (p: string) => boolean;
  fetchFn?: typeof fetch;
  now?: () => number;
  sleep?: (ms: number) => Promise<void>;
  log?: (s: string) => void;
  error?: (s: string) => void;
};

export async function run(deps: RunDeps = {}): Promise<number> {
  const argv = deps.argv ?? process.argv.slice(2);
  const log = deps.log ?? ((s: string) => console.log(s));
  const error = deps.error ?? ((s: string) => console.error(s));
  const { help, timeoutSec: argTimeout } = parseArgs(argv, error);
  if (help) { log(HELP_TEXT); return 0; }

  const loadToken = deps.loadToken ?? (async () => {
    const env = await loadBridgeEnv();
    return env.TELEGRAM_BOT_TOKEN!;
  });
  let token: string;
  try { token = await loadToken(); }
  catch (e) { error(`[onboard] could not load TELEGRAM_BOT_TOKEN: ${e instanceof Error ? e.message : String(e)}`); return 1; }

  const isAlive = deps.isAlive ?? ((pid: number) => { try { process.kill(pid, 0); return true; } catch { return false; } });
  const bridgeProcessRunning = deps.bridgeProcessRunning ?? defaultBridgeProcessRunning;
  const fileExists = deps.fileExists ?? existsSync;
  const armedReason = checkBridgeArmed({
    pidfileRec: () => { try { return parsePidfile(readFileSync(pidfilePath(), "utf8")); } catch { return null; } },
    isAlive,
    bridgeProcessRunning,
    lockPath: lockPathForToken(token),
    fileExists,
  });
  if (armedReason) { error(refusalMessage(armedReason)); return 1; }

  const nonce = generateNonce();
  log(`[onboard] send this exact text to the bot (DM or an allowed group) to onboard: ${nonce}`);
  log(`[onboard] this only REPORTS chat/user ids — access.json is NOT written automatically; hand-author it yourself.`);

  const timeoutSec = argTimeout ?? resolveTimeoutSec(process.env.ONBOARD_TIMEOUT_SEC, error);
  const now = deps.now ?? Date.now;
  const deadline = now() + timeoutSec * 1000;
  const fetchFn = deps.fetchFn ?? fetch;
  const sleep = deps.sleep ?? ((ms: number) => new Promise<void>((resolve) => setTimeout(resolve, ms)));

  let offset = 0;
  let consumed = false;
  while (now() < deadline) {
    const remainingSec = Math.max(1, Math.floor((deadline - now()) / 1000));
    const pollSec = Math.min(POLL_TIMEOUT_SEC, remainingSec);
    const { updates, error: fetchErr } = await safeGetUpdates(token, offset, pollSec, fetchFn);
    if (fetchErr) {
      error(`[onboard] getUpdates failed: ${fetchErr}`);
      const remainingMs = deadline - now();
      if (remainingMs > 0) await sleep(Math.min(ERROR_BACKOFF_MS, remainingMs));
    }
    for (const u of updates) if (typeof u?.update_id === "number") offset = Math.max(offset, u.update_id + 1);
    const { offers, consumed: newlyConsumed } = collectOffers(updates, nonce, consumed);
    if (!consumed && newlyConsumed) {
      consumed = true;
      for (const o of offers) log(formatOffer(o));
      log(`[onboard] done — copy the id(s) above into access.json yourself; nothing was written automatically.`);
      return 0;
    }
  }
  log(`[onboard] timed out after ${timeoutSec}s with no matching message — try again: bun scripts/telegram/onboard.ts`);
  return 0;
}

if (import.meta.main) process.exit(await run());
