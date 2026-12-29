#!/usr/bin/env bun
import { spawnSync } from "node:child_process";
import { mkdirSync, readFileSync, renameSync, statSync, unlinkSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { readCodexBankValue } from "../lanes/codex-bank-value.mjs";
import { BASH_BIN } from "./run";

export type BankValue = { state: string; used_percent: number | null; resets_at: string | null };
export type Outcome = "below" | "sent" | "suppressed" | "unreadable" | "send-failed" | "state-unwritable";
type Env = Record<string, string | undefined>;

const DEFAULT_PCT = 100;
const KIND = "codex-reset-ready";
const SEND_TIMEOUT_SECS = "10";
const SAME_WINDOW_MS = 60_000;
const LOCKED_FLAG = "--locked";
const HERE = dirname(fileURLToPath(import.meta.url));

export function thresholdPct(env: Env): number {
  const n = Number(env.CODEX_EXHAUSTED_ALERT_PCT);
  return Number.isFinite(n) && n > 0 && n <= 100 ? n : DEFAULT_PCT;
}

export const alertText = (pct: number, resetsAt: string): string =>
  `Codex weekly bank reached ${pct}% (resets ${resetsAt}) — ready for manual reset. Blocks: nothing. Do: trigger the Codex weekly reset`;

function statePath(env: Env): string {
  return env.CODEX_RESET_ALERT_STATE || join(env.HOME || homedir(), ".himmel", "state", "codex-reset-alert.json");
}

function alertedWindow(path: string): string | null {
  try {
    const row = JSON.parse(readFileSync(path, "utf8"));
    return row && typeof row.resets_at === "string" ? row.resets_at : null;
  } catch {
    return null;
  }
}

function dropFile(path: string): void {
  try {
    unlinkSync(path);
  } catch {
    return;
  }
}

function stateWritable(path: string): boolean {
  const probe = `${path}.${process.pid}.probe`;
  try {
    if (statSync(path, { throwIfNoEntry: false })?.isDirectory()) return false;
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(probe, "");
    return true;
  } catch {
    return false;
  } finally {
    dropFile(probe);
  }
}

function recordWindow(path: string, resetsAt: string): void {
  const tmp = `${path}.${process.pid}`;
  try {
    mkdirSync(dirname(path), { recursive: true });
    writeFileSync(tmp, `${JSON.stringify({ resets_at: resetsAt })}\n`);
    renameSync(tmp, path);
  } catch {
    dropFile(tmp);
  }
}

function sendViaSharedSender(env: Env): (text: string) => boolean {
  return (text) => {
    const script = '. "$1" && chat="$(_mba_operator_chat)" && [ -n "$chat" ] && _mba_send "$chat" "$2" "$3" && [ "${_MBA_REFUSED:-0}" != 1 ]';
    const r = spawnSync(BASH_BIN, ["-c", script, "_", join(HERE, "..", "lib", "merge-block-alert.sh"), text, KIND], {
      env: { ...env, MERGE_BLOCK_ALERT_TIMEOUT_SECS: env.MERGE_BLOCK_ALERT_TIMEOUT_SECS ?? SEND_TIMEOUT_SECS } as NodeJS.ProcessEnv,
      stdio: "ignore",
      timeout: 15_000,
    });
    return r.status === 0;
  };
}

type Due = { used: number; resetsAt: string; path: string };

function dueWindow(env: Env, readBank: () => BankValue): Due | Outcome {
  let bank: BankValue;
  try {
    bank = readBank();
  } catch {
    return "unreadable";
  }
  const { used_percent: used, resets_at: resetsAt } = bank ?? ({} as BankValue);
  if (bank?.state !== "measured" || typeof used !== "number" || !Number.isFinite(used) || typeof resetsAt !== "string" || !resetsAt) {
    return "unreadable";
  }
  if (used < thresholdPct(env)) return "below";
  const path = statePath(env);
  const alerted = alertedWindow(path);
  if (alerted !== null && Math.abs(Date.parse(resetsAt) - Date.parse(alerted)) <= SAME_WINDOW_MS) return "suppressed";
  return { used, resetsAt, path };
}

const defaultBank = (env: Env) => () => readCodexBankValue({ env, refresh: () => {} });

export function runCodexResetAlert({
  env = process.env,
  readBank = defaultBank(env),
  send = sendViaSharedSender(env),
}: { env?: Env; readBank?: () => BankValue; send?: (text: string) => boolean } = {}): Outcome {
  const due = dueWindow(env, readBank);
  if (typeof due === "string") return due;
  const { used, resetsAt, path } = due;
  if (!stateWritable(path)) return "state-unwritable";
  let delivered = false;
  try {
    delivered = send(alertText(used, resetsAt));
  } catch {
    delivered = false;
  }
  if (!delivered) return "send-failed";
  recordWindow(path, resetsAt);
  return "sent";
}

function runUnderLock(env: Env, path: string): number {
  const lock = `${path}.lock`;
  try {
    mkdirSync(dirname(lock), { recursive: true });
  } catch {
    runCodexResetAlert({ env });
    return 0;
  }
  const r = spawnSync("flock", ["-n", "-F", lock, process.execPath, fileURLToPath(import.meta.url), LOCKED_FLAG], {
    env: { ...env, PATH: `${env.PATH || "/usr/bin:/bin"}:${fileURLToPath(new URL("../lib/flock-fallback", import.meta.url))}` } as NodeJS.ProcessEnv,
    stdio: "ignore",
    timeout: 20_000,
  });
  const code = (r.error as NodeJS.ErrnoException | undefined)?.code;
  if (code === "ENOENT") {
    runCodexResetAlert({ env });
    return 0;
  }
  if (!r.error && r.status !== null && r.status <= 1) return 0;
  const failure = code === "ETIMEDOUT" ? "timed out running under" : r.signal ? "interrupted running under" : "cannot take";
  console.error(`codex-reset-alert: ${failure} ${lock} (lock call ${code ?? r.signal ?? `exit ${r.status}`})`);
  return 1;
}

if (import.meta.main) {
  let code = 0;
  if (process.argv.includes(LOCKED_FLAG)) {
    runCodexResetAlert();
  } else {
    const due = dueWindow(process.env, defaultBank(process.env));
    if (typeof due !== "string") code = runUnderLock(process.env, due.path);
  }
  process.exit(code);
}
