// Pure formatting/parsing helpers for scripts/lanes/usage-status.ts and /lanes.

// The remedy every fail-closed codex reason names: the ONLY way
// to refresh the codex bank reading is to run the bounded probe — bank-status
// itself never spawns it.
export const CODEX_USAGE_PROBE_REMEDY = 'run: bun scripts/lanes/codex-usage-probe.ts';

import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { accessSync, constants, readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

/** @param {unknown} v */
export function parseResetsAtMs(v) {
  if (typeof v === 'number' && Number.isFinite(v) && v > 0) return v * 1000;
  if (typeof v === 'string') {
    const s = v.trim();
    if (/^[0-9]+$/.test(s)) return Number(s) * 1000;
    const ms = Date.parse(s);
    if (Number.isFinite(ms)) return ms;
  }
  return null;
}

/** @param {unknown} v @returns {v is number} */
export function validPct(v) {
  return typeof v === 'number' && Number.isFinite(v) && v >= 0 && v <= 100;
}

/** @param {Record<string, string | undefined>} env @param {string} [_platform] */
export function defaultClaudeCachePath(env, _platform) {
  const override = env.CLAUDE_USAGE_CACHE?.trim();
  if (override) return override;
  return '/tmp/claude/statusline-usage-cache.json';
}

/** @param {Record<string, string | undefined>} env */
export function currentAccountHash(env) {
  let configPath = env.CLAUDE_ACCOUNT_CONFIG?.trim();
  if (!configPath && env.CLAUDE_CONFIG_DIR) {
    const scoped = join(env.CLAUDE_CONFIG_DIR, '.claude.json');
    try {
      accessSync(scoped, constants.R_OK);
      configPath = scoped;
    } catch {
      configPath = undefined;
    }
  }
  try {
    const config = JSON.parse(readFileSync(configPath || join(env.HOME ?? homedir(), '.claude.json'), 'utf8'));
    const uuid = config?.oauthAccount?.accountUuid;
    if (typeof uuid !== 'string' || !uuid) return null;
    return createHash('sha256').update(uuid).digest('hex').slice(0, 16);
  } catch {
    return null;
  }
}

/** @param {Record<string, unknown>} parsed @param {number} nowMs @param {Record<string, string | undefined>} env */
function idleFiveHour(parsed, nowMs, env) {
  const win = parsed.five_hour;
  if (!win || typeof win !== 'object' || Array.isArray(win) || Object.keys(win).length > 0) return false;
  const stamp = parsed.primaries_refreshed_at;
  if (typeof stamp !== 'number') return false;
  const age = Math.floor(nowMs / 1000) - stamp;
  if (!(age >= 0 && age <= Number(env.CADENCE_USAGE_MAX_AGE || 600))) return false;
  const account = currentAccountHash(env);
  return account !== null && parsed.account === account;
}

/** @param {Record<string, unknown>} parsed @param {number} nowMs @param {Record<string, string | undefined>} [env] */
export function claudeCacheReadings(parsed, nowMs, env = process.env) {
  const readings = [];
  const windows = [['five_hour', '5h'], ['seven_day', 'weekly']];
  for (const [key, label] of windows) {
    const win = parsed[key];
    if (!win || typeof win !== 'object') continue;
    const { utilization, resets_at } = /** @type {Record<string, unknown>} */ (win);
    const resetsMs = parseResetsAtMs(resets_at);
    if (!validPct(utilization) || resetsMs === null || resetsMs <= nowMs) continue;
    readings.push({ window: label, usedPct: utilization });
  }
  if (readings.some((r) => r.window === 'weekly') && idleFiveHour(parsed, nowMs, env)) {
    readings.unshift({ window: '5h', usedPct: 0 });
  }
  return { readings, omitReason: readings.length ? null : 'no live window in statusline cache' };
}

const USAGE_LIFT = fileURLToPath(new URL('../lib/usage-lift.sh', import.meta.url));

function launcherBash() {
  try { return createRequire(import.meta.url)('../hooks/run-hook-with-bash.js').resolveBash(); } catch { return null; }
}

/**
 * The Claude lanes' state while the user's standing opt-out holds, else null: 'spent' only when the
 * last reading of the current account is at 100 percent and its reset is not known to have passed.
 * It reads the same file as the launch pre-check.
 * @param {Record<string, string | undefined>} env @param {number} nowMs
 * @returns {'spent' | 'funded' | null}
 */
export function claudeOptOutState(env, nowMs) {
  const bash = launcherBash();
  if (!bash || spawnSync(bash, [USAGE_LIFT, 'opted-out'], { env, stdio: 'ignore', timeout: 5000 }).status !== 0) return null;
  let cache;
  try { cache = JSON.parse(readFileSync(env.CADENCE_USAGE_CACHE || defaultClaudeCachePath(env), 'utf8')); } catch { return 'funded'; }
  const account = currentAccountHash(env);
  if (!account || cache?.account !== account) return 'funded';
  const usedUp = [cache.five_hour, cache.seven_day].some((win) => {
    const resetsMs = parseResetsAtMs(win?.resets_at);
    const used = win?.utilization;
    return (typeof used === 'number' || typeof used === 'string') && Number(used) >= 100 && (resetsMs === null || resetsMs > nowMs);
  });
  return usedUp ? 'spent' : 'funded';
}

/** @param {number} limit @returns {string} the line to print while the opt-out holds, or '' */
export function optOutWinsLine(limit) {
  return limit === 100 ? '' : `the user's usage opt-out wins over LANE_FUNDED_MAX_PCT=${limit} for Claude — only 100% of the current account refuses\n`;
}

export function codexWindowLabel(minutes) {
  if (minutes === 300) return '5h';
  if (minutes === 10080) return 'weekly';
  if (minutes === 43200) return 'monthly';
  return `${minutes}m`;
}

function parseCacheTimestampMs(v) {
  if (typeof v === 'number' && Number.isFinite(v) && v > 0) return v > 1e12 ? v : v * 1000;
  if (typeof v === 'string') {
    const ms = Date.parse(v);
    if (Number.isFinite(ms)) return ms;
  }
  return null;
}

/**
 * @typedef {{ window: string, usedPct: number, resetsAt: number }} CodexBankReading
 * @typedef {{ kind: 'measured', readings: CodexBankReading[] }
 *          | { kind: 'unmeasurable', reason: string }} CodexBankCacheResult
 */
/**
 * The `kind` literals above are load-bearing: TS consumers (usage-status.ts,
 * the dispatch preflight) discriminate on them. A widened `kind: string` gives
 * nothing to narrow on, and `.reason` / `.readings` then silently read as
 * `undefined` — in the dispatch preflight that is exactly how a fail-closed
 * guard starts passing quietly.
 * @param {unknown} text
 * @param {number} nowMs
 * @param {number} ttlSeconds
 * @returns {CodexBankCacheResult}
 */
export function readCodexBankCache(text, nowMs, ttlSeconds) {
  /** @type {(reason: string) => CodexBankCacheResult} */
  const unmeasurable = (reason) => ({ kind: 'unmeasurable', reason: `${reason} — ${CODEX_USAGE_PROBE_REMEDY}` });
  let parsed;
  try { parsed = JSON.parse(String(text)); } catch { return unmeasurable('codex bank cache unparseable'); }
  if (!parsed || typeof parsed !== 'object' || !Array.isArray(parsed.limits)) {
    return unmeasurable('codex bank cache malformed (no limits array)');
  }
  const capturedMs = parseCacheTimestampMs(parsed.capturedAt);
  if (capturedMs === null) return unmeasurable('codex bank cache has no usable capturedAt');
  const ageSec = (nowMs - capturedMs) / 1000;
  if (ageSec > ttlSeconds) {
    return unmeasurable(`codex bank cache stale (age ${Math.max(0, Math.floor(ageSec / 60))}min > TTL ${Math.floor(ttlSeconds / 60)}min)`);
  }
  /** @type {Map<string, CodexBankReading>} */
  const byWindow = new Map();
  for (const limit of parsed.limits) {
    if (!limit || typeof limit !== 'object') continue;
    const { usedPercent, windowDurationMins, resetsAt } = limit;
    if (typeof usedPercent !== 'number' || !Number.isFinite(usedPercent) || usedPercent < 0 || usedPercent > 100) continue;
    if (typeof windowDurationMins !== 'number' || !Number.isFinite(windowDurationMins) || windowDurationMins <= 0) continue;
    const resetsMs = parseCacheTimestampMs(resetsAt);
    if (resetsMs === null || resetsMs <= nowMs) continue;
    const window = codexWindowLabel(windowDurationMins);
    const prev = byWindow.get(window);
    if (prev && prev.usedPct >= usedPercent) continue; // fail-open-ok: prev.usedPct is only ever set below from a usedPercent already Number.isFinite-checked above (line 82)
    byWindow.set(window, { window, usedPct: usedPercent, resetsAt: resetsMs });
  }
  const readings = [...byWindow.values()];
  if (readings.length === 0) return unmeasurable('codex bank cache holds no live limit window');
  return { kind: 'measured', readings };
}

function pct(value) {
  return Number.isInteger(value) ? String(value) : String(Number(value.toFixed(2)));
}

export function formatMeasured(readings) {
  return `measured ${readings.map(({ window, usedPct, resetsAt }) => {
    const used = pct(usedPct);
    const free = pct(100 - usedPct);
    const resets = Number.isFinite(resetsAt) ? ` resets=${new Date(resetsAt).toISOString()}` : '';
    return `${window} used=${used}% free=${free}%${resets}`;
  }).join('; ')}`;
}

export function formatUnmeasurable(reason) {
  return `unmeasurable reason=${JSON.stringify(reason)}`;
}

export function parseBankStatusOutput(output) {
  const byLane = new Map();
  for (const line of String(output).split(/\r?\n/)) {
    const match = line.match(/^(\S+)\s+(funded|spent|unknown)\s+(.+)$/);
    if (match) byLane.set(match[1], { guardState: match[2], detail: match[3] });
  }
  return byLane;
}

export function formatBankAnnotation(status) {
  if (!status) return '[bank: unmeasurable — no status returned]';
  if (status.detail === 'flat-rate') return '[bank: flat-rate / n/a]';
  if (status.detail.startsWith('measured ')) {
    const usage = status.detail.slice('measured '.length)
      .replace(/(\S+) used=(\S+) free=([^\s;]+)/g, '$1 $2 used / $3 free')
      .replace(/;/g, ',');
    return `[bank: ${usage}]`;
  }
  if (status.detail.startsWith('unmeasurable reason=')) {
    const raw = status.detail.slice('unmeasurable reason='.length);
    let reason = raw;
    try { reason = JSON.parse(raw); } catch {}
    return `[bank: unmeasurable — ${reason}]`;
  }
  return `[bank: unmeasurable — unrecognised status]`;
}

export function spentNote(detail, maxPct, windows) {
  const used = [...String(detail).matchAll(/(\S+) used=([\d.]+)%/g)]
    .filter((m) => !Array.isArray(windows) || windows.includes(m[1]))
    .map((m) => Number(m[2]))
    .filter((n) => n >= maxPct);
  return used.length ? ` (${Math.max(...used)}% used, limit ${maxPct}%)` : '';
}

export function guardState(result, active, maxPct) {
  if (!active.ok) return 'unknown';
  const windows = (Array.isArray(active.path.windows) ? active.path.windows : [])
    .filter((w) => typeof w === 'string');
  if (windows.length === 0) {
    return active.path.kind === 'metered-api-key' ? 'funded' : 'unknown';
  }
  if (result.kind === 'unmeasurable') return 'unknown';
  for (const window of windows) {
    const evidence = result.readings.filter((reading) => reading.window === window);
    if (evidence.length === 0) return 'unknown';
    if (evidence.some((reading) => !Number.isFinite(reading.usedPct))) return 'unknown';
    if (evidence.some((reading) => reading.usedPct >= maxPct)) return 'spent';
  }
  return 'funded';
}
