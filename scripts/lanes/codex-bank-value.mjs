import { readFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { CODEX_USAGE_PROBE_REMEDY, readCodexBankCache } from './bank-status-core.mjs';
import { resolveFundedMaxPct } from './funded-max-pct.mjs';
import { laneOfInstance } from './route.mjs';

const HERE = dirname(fileURLToPath(import.meta.url));
const DEFAULT_TTL_SECONDS = 6 * 60 * 60;
const REFRESH_TIMEOUT_MS = 40_000;

function positiveNumber(raw) {
  const n = Number(raw);
  return Number.isFinite(n) && n > 0 ? n : null;
}

function unknown(reason) {
  return { bank: 'codex', window: 'weekly', state: 'unknown', used_percent: null, resets_at: null, reason };
}

function readFileReason(path, nowMs, ttlSeconds) {
  let text;
  try {
    text = readFileSync(path, 'utf8');
  } catch (error) {
    const code = error && typeof error === 'object' && 'code' in error ? String(error.code) : 'I/O error';
    return code === 'ENOENT'
      ? { kind: 'unmeasurable', reason: `codex bank cache missing — ${CODEX_USAGE_PROBE_REMEDY}` }
      : { kind: 'unmeasurable', reason: `codex bank cache unreadable (${code}) — ${CODEX_USAGE_PROBE_REMEDY}` };
  }
  return readCodexBankCache(text, nowMs, ttlSeconds);
}

function runRefresh(env) {
  spawnSync('bun', [join(HERE, 'usage-status.ts')], { stdio: 'ignore', timeout: REFRESH_TIMEOUT_MS, env });
}

export function readCodexBankValue({ env = process.env, nowMs = Date.now(), refresh = runRefresh, forceRefresh = false } = {}) {
  const path = env.CODEX_USAGE_CACHE || join(env.HOME ?? homedir(), '.himmel', 'cache', 'codex-bank.json');
  const ttlSeconds = positiveNumber(env.CODEX_USAGE_CACHE_TTL_SECONDS) ?? DEFAULT_TTL_SECONDS;
  let result = readFileReason(path, nowMs, ttlSeconds);
  const seamed = Boolean(env.CODEX_USAGE_CACHE) && !env.CODEX_USAGE_PROBE_CMD;
  if (result.kind === 'unmeasurable' && /cache (missing|stale)/.test(result.reason) && (forceRefresh || !seamed)) {
    refresh(env);
    result = readFileReason(path, nowMs, ttlSeconds);
  }
  if (result.kind === 'unmeasurable') return unknown(result.reason);
  const weekly = result.readings.find((reading) => reading.window === 'weekly');
  if (!weekly) return unknown(`codex bank cache holds no live weekly window — ${CODEX_USAGE_PROBE_REMEDY}`);
  return {
    bank: 'codex',
    window: 'weekly',
    state: 'measured',
    used_percent: weekly.usedPct,
    resets_at: new Date(weekly.resetsAt).toISOString(),
  };
}

function main(argv) {
  if (argv[0] === '--lane-of') {
    const lane = laneOfInstance(argv[1]);
    if (lane) process.stdout.write(`${lane}\n`);
    return 0;
  }
  if (argv[0] === '--threshold') {
    process.stdout.write(`${resolveFundedMaxPct(process.env)}\n`);
    return 0;
  }
  process.stdout.write(`${JSON.stringify(readCodexBankValue())}\n`);
  return 0;
}

if (process.argv[1] && basename(process.argv[1]) === 'codex-bank-value.mjs') process.exit(main(process.argv.slice(2)));
