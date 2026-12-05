#!/usr/bin/env bun
// scripts/telegram/codex-reset-alert.ts
// One operator Telegram per Codex weekly reset window once the measured bank
// reaches the threshold, so the operator knows when to trigger the manual reset.
//
// The reading is codex-bank-value.mjs's, never re-parsed here, and is never
// refreshed from here (the tick's usage-status read just did that). The send is
// merge-block-alert.sh's _mba_send, so the operator lookup and the test seams
// (MERGE_BLOCK_ALERT_CMD, TELEGRAM_ACCESS_PATH) are the shared ones.
//
// Dedupe: the last alerted resets_at is kept in
// ${CODEX_RESET_ALERT_STATE:-~/.himmel/state/codex-reset-alert.json}; a failed or
// refused send records nothing, so the next run retries. Always exits 0.
import { spawnSync } from "node:child_process";
import { mkdirSync, readFileSync, renameSync, rmSync, statSync, unlinkSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
// @ts-expect-error codex-bank-value.mjs ships no type declarations
import { readCodexBankValue } from "../lanes/codex-bank-value.mjs";

export type BankValue = { state: string; used_percent: number | null; resets_at: string | null };
export type Outcome = "below" | "sent" | "suppressed" | "busy" | "unreadable" | "send-failed";
type Env = Record<string, string | undefined>;

const DEFAULT_PCT = 100;
const KIND = "codex-reset-ready";
const LOCK_STALE_MS = 90_000;
const SEND_TIMEOUT_SECS = "10";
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

function drop(path: string): void {
  try {
    rmSync(path, { recursive: true, force: true });
  } catch {
    return;
  }
}

function dropFile(path: string): void {
  try {
    unlinkSync(path);
  } catch {
    return;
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

type Lock = "held" | "open" | "busy";

const isFresh = (path: string): boolean => Date.now() - statSync(path).mtimeMs < LOCK_STALE_MS;

function takeLock(lock: string): Lock {
  try {
    mkdirSync(dirname(lock), { recursive: true });
    mkdirSync(lock);
    return "held";
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== "EEXIST") return "open";
  }
  const aside = `${lock}.stale.${process.pid}`;
  try {
    if (isFresh(lock)) return "busy";
    renameSync(lock, aside);
    if (isFresh(aside)) {
      renameSync(aside, lock);
      return "busy";
    }
    drop(aside);
    mkdirSync(lock);
    return "held";
  } catch {
    return "busy";
  }
}

function sendViaSharedSender(env: Env): (text: string) => boolean {
  return (text) => {
    const script = '. "$1" && chat="$(_mba_operator_chat)" && [ -n "$chat" ] && _mba_send "$chat" "$2" "$3" && [ "${_MBA_REFUSED:-0}" != 1 ]';
    const r = spawnSync("bash", ["-c", script, "_", join(HERE, "..", "lib", "merge-block-alert.sh"), text, KIND], {
      env: { ...env, MERGE_BLOCK_ALERT_TIMEOUT_SECS: env.MERGE_BLOCK_ALERT_TIMEOUT_SECS ?? SEND_TIMEOUT_SECS } as NodeJS.ProcessEnv,
      stdio: "ignore",
      timeout: 15_000,
    });
    return r.status === 0;
  };
}

export function runCodexResetAlert({
  env = process.env,
  readBank = () => readCodexBankValue({ env, refresh: () => {} }),
  send = sendViaSharedSender(env),
}: { env?: Env; readBank?: () => BankValue; send?: (text: string) => boolean } = {}): Outcome {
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
  const lock = `${path}.lock`;
  const held = takeLock(lock);
  if (held === "busy") return "busy";
  try {
    if (alertedWindow(path) === resetsAt) return "suppressed";
    let delivered = false;
    try {
      delivered = send(alertText(used, resetsAt));
    } catch {
      delivered = false;
    }
    if (!delivered) return "send-failed";
    recordWindow(path, resetsAt);
    return "sent";
  } finally {
    if (held === "held") drop(lock);
  }
}

if (import.meta.main) {
  runCodexResetAlert();
  process.exit(0);
}
