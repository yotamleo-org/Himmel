import { createHash } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { closeSync, existsSync, openSync, readdirSync, readlinkSync, readFileSync, readSync, realpathSync, statSync } from 'node:fs';
import { homedir } from 'node:os';
import { basename, dirname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { estimateProfileListing } from './profile-listing.mjs';
import { chainLogPaths, chainWindow, memberOfGuardClass, readDenyRows, rollupChain } from './chain-incidents.mjs';
import { t3Evals } from './t3-tool-health.mjs';
import { readToolHealthTelemetry, uiReadsTelemetry } from '../../telemetry/read.mjs';

export const LANES = ['native', 'claudex', 'openrouter', 'cloud', 't3', 'unknown'];
const num = (n) => Number.isSafeInteger(n) && n >= 0;
const rate = (n, d) => d !== null && d > 0 ? n / d : null;
const dayOf = (t) => Number.isFinite(t) && Math.abs(t) <= 8640000000000000 ? new Date(t).toISOString().slice(0, 10) : null;
export const UNKNOWN_TOOL = '(unknown)';
const inferredTool = (cls) => cls.startsWith('error/') ? cls.slice(6).split(':')[0] : cls.startsWith('suite/') ? 'Bash' : cls.startsWith('denied/') ? UNKNOWN_TOOL : null;
const LINE_CHUNK = 1024 * 1024;
function linesOf(buf, take) {
  let at = 0;
  for (let end; (end = buf.indexOf(10, at)) >= 0; at = end + 1) if (end > at) take(buf.toString('utf8', at, end));
  return at;
}
export function eachLine(file, take) {
  const fd = openSync(file, 'r');
  try {
    const chunk = Buffer.allocUnsafe(LINE_CHUNK);
    let carry = [];
    for (let n; (n = readSync(fd, chunk, 0, LINE_CHUNK, null)) > 0;) {
      const part = chunk.subarray(0, n), first = part.indexOf(10);
      if (first < 0) { carry.push(Buffer.from(part)); continue; }
      if (carry.length) take(Buffer.concat([...carry, part.subarray(0, first)]).toString('utf8'));
      const from = carry.length ? first + 1 : 0, rest = part.subarray(from), used = linesOf(rest, take);
      carry = used < rest.length ? [Buffer.from(rest.subarray(used))] : [];
    }
    if (carry.length) take(Buffer.concat(carry).toString('utf8'));
  } finally { closeSync(fd); }
}
const parseRow = (line) => { try { const r = JSON.parse(line); return r && typeof r === 'object' ? r : null; } catch { return null; } };
function readRows(path) {
  const rows = [];
  try { eachLine(path, (line) => { const r = parseRow(line); if (r) rows.push(r); }); return rows; }
  catch { return []; }
}
function legRows({ firstDay, lastDay }) {
  const rows = [];
  const inWindow = (day) => !(day < firstDay || day > lastDay);
  const add = (line) => {
    if (!line.includes('leg-trajectory')) return;
    const r = parseRow(line), health = r?.meta?.tool_health;
    if (!r || r.eval !== 'leg-trajectory') return;
    rows.push(r);
    if (!Array.isArray(health) || !health.length) return;
    const day = dayOf(typeof r.meta.started_ts === 'number' ? r.meta.started_ts : Date.parse(r.ts));
    const kept = health.filter((h) => inWindow(h?.day || day));
    r.meta.tool_health = kept.length ? kept : health.slice(0, 1);
    if (!kept.length && Array.isArray(r.meta.tool_failures)) r.meta.tool_failures = [];
  };
  return { rows, add };
}
const observability = (name) => fileURLToPath(new URL(`../../observability/${name}`, import.meta.url));
function canonical(path) {
  let at = path;
  for (let hop = 0; hop < 40; hop++) {
    try { return realpathSync(at); } catch { try { at = resolve(dirname(at), readlinkSync(at)); } catch { break; } }
  }
  return at;
}
function hasArchives(path) {
  const real = canonical(path);
  const prefix = `${basename(real)}.`;
  const manifest = `${real}.manifest.json`;
  return (existsSync(manifest) && (existsSync(real) || JSON.parse(readFileSync(manifest, 'utf8')).generation > 0))
    || existsSync(`${real}.journal.json`)
    || (existsSync(dirname(real)) && readdirSync(dirname(real)).some((n) => n.startsWith(prefix) && n.endsWith('.jsonl.zst')));
}
function readEvalRows(path, env, window) {
  try {
    if (!hasArchives(path)) {
      const hot = legRows(window);
      try { eachLine(path, hot.add); } catch { hot.rows.length = 0; }
      if (!hasArchives(path)) return { rows: hot.rows };
    }
    const args = [observability('compact-ledgers.mjs'), '--registry', env.HIMMEL_LEDGER_REGISTRY || observability('ledgers.json'), '--id', 'eval-runs', '--read'];
    for (let attempt = 0; ; attempt++) {
      const out = spawnSync('node', args, { env: { ...env, HIMMEL_EVAL_RUNS_LEDGER: resolve(path) }, maxBuffer: 512 * 1024 * 1024, timeout: 60_000 });
      if (out.status === 0) {
        const all = legRows(window), used = linesOf(out.stdout, all.add);
        if (used < out.stdout.length) all.add(out.stdout.toString('utf8', used));
        return { rows: all.rows };
      }
      const why = String(out.stderr || out.error?.message || '').trim();
      if (attempt >= 20 || !why.includes('ledger lock busy')) return { error: `eval-runs archive unreadable: ${why}` };
      Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 250);
    }
  } catch (e) { return { error: `eval-runs archive unreadable: ${e.message}` }; }
}
const strOrNull = (v) => v === null || typeof v === 'string';
export const LAUNCH_OUTCOMES = ['attempt-started', 'refused', 'launched', 'already-running', 'indeterminate', 'postlaunch-error'];
const LAUNCH_PHASES = ['brief-validation', 'usage-preflight', 'bus-registration', 'handoff', 'manifest', 'unknown'];
const validLaunch = (r) => r && typeof r === 'object' && !Array.isArray(r) && typeof r.ts === 'string' && Number.isFinite(Date.parse(r.ts))
  && typeof r.cause === 'string' && strOrNull(r.name) && strOrNull(r.line)
  && ((r.v === 1 && Number.isSafeInteger(r.rc))
    || (r.v === 2 && typeof r.attempt_id === 'string' && /^[0-9A-Za-z-]{1,80}$/.test(r.attempt_id) && LAUNCH_OUTCOMES.includes(r.outcome)
      && LAUNCH_PHASES.includes(r.phase) && (r.rc === null || Number.isSafeInteger(r.rc))));
export function readLaunchRows(path) {
  let text;
  try { text = readFileSync(path, 'utf8'); } catch (e) { return e && e.code === 'ENOENT' ? { exists: false, rows: [], skipped: 0 } : null; }
  const rows = []; let skipped = 0;
  for (const l of text.split('\n')) {
    if (!l.trim()) continue;
    let r; try { r = JSON.parse(l); } catch { skipped++; continue; }
    if (validLaunch(r)) rows.push(r); else skipped++;
  }
  return { exists: true, rows, skipped };
}
const CAUSE_RE = /^[a-z][a-z0-9-]{0,40}$/;
function rollupLaunches(launches, firstDay, lastDay) {
  if (!launches) return { state: 'not-read' };
  if (!launches.exists) return { state: 'absent', total: 0, by_cause: [], recent: [], skipped: 0 };
  const inWindow = launches.rows.filter((r) => { const d = dayOf(Date.parse(r.ts)); return d !== null && d >= firstDay && d <= lastDay; });
  const attempts = new Map();
  for (const r of inWindow.filter((x) => x.v === 2)) {
    const a = attempts.get(r.attempt_id) ?? { terminal: null };
    if (r.outcome !== 'attempt-started') a.terminal = r;
    attempts.set(r.attempt_id, a);
  }
  const byOutcome = { launched: 0, 'already-running': 0, refused: 0, indeterminate: 0, 'postlaunch-error': 0, unknown: 0 };
  for (const a of attempts.values()) byOutcome[a.terminal ? a.terminal.outcome : 'unknown']++;
  const legacy = inWindow.filter((r) => r.v === 1);
  const refusals = [...legacy, ...[...attempts.values()].filter((a) => a.terminal?.outcome === 'refused').map((a) => a.terminal)];
  const causes = new Map();
  for (const r of refusals) {
    const cause = CAUSE_RE.test(r.cause) ? r.cause : 'other';
    const c = causes.get(cause) ?? { cause, count: 0, rc: {} };
    c.count++; c.rc[String(r.rc)] = (c.rc[String(r.rc)] ?? 0) + 1; causes.set(cause, c);
  }
  const recent = refusals.map((r, i) => ({ r, i })).sort((a, b) => Date.parse(b.r.ts) - Date.parse(a.r.ts) || b.i - a.i).slice(0, 20)
    .map(({ r }) => ({ ts: r.ts, name: r.name, cause: CAUSE_RE.test(r.cause) ? r.cause : 'other', rc: r.rc, line: r.line }));
  return { state: 'ok', total: refusals.length, attempts: { total: attempts.size, by_outcome: byOutcome }, legacy_rows: legacy.length, by_cause: [...causes.values()].sort((a, b) => b.count - a.count || a.cause.localeCompare(b.cause)), recent, skipped: launches.skipped };
}
function readListing(path) {
  try { const j = JSON.parse(readFileSync(path, 'utf8')); return j && typeof j === 'object' && !Array.isArray(j) ? j : {}; }
  catch { return {}; }
}
function readFailureRows(path) {
  const rows = readRows(path);
  const sidecar = readRows(`${path}.call-ids.jsonl`);
  if (!sidecar.length) return rows;
  const byKey = new Map();
  for (const s of sidecar) {
    if (s && typeof s.session === 'string' && typeof s.agent === 'string' && typeof s.class === 'string' && Array.isArray(s.tool_call_ids)) {
      byKey.set(`${s.session}\0${s.agent}\0${s.class}`, s.tool_call_ids);
    }
  }
  return rows.map((r) => {
    const full = r && typeof r.session === 'string' && typeof r.agent?.id === 'string' && typeof r.class === 'string'
      ? byKey.get(`${r.session}\0${r.agent.id}\0${r.class}`) : null;
    return full ? { ...r, all_tool_call_ids: full } : r;
  });
}
export function readToolHealth(env = process.env, query = new URLSearchParams(), now = Date.now(), { estimateListing = false, rtk, eligible, chain, t3, guardFp } = {}) {
  const home = env.HOME || homedir();
  const listing = env.HIMMEL_PROFILE_LISTING ? readListing(env.HIMMEL_PROFILE_LISTING)
    : estimateListing ? estimateProfileListing({ configDir: env.CLAUDE_CONFIG_DIR || join(home, '.claude') }) : {};
  const viaStore = uiReadsTelemetry(env);
  const snap = viaStore ? readToolHealthTelemetry(env, undefined, { now }) : null;
  const legacy = snap ? null : readEvalRows(env.HIMMEL_EVAL_RUNS_LEDGER || join(home, '.himmel', 'eval-runs.jsonl'), env, chainWindow(query, now));
  if (legacy?.error) return { ...rollupToolHealth([], [], query, now), state: 'incomplete', reason: legacy.error };
  const evals = snap ? snap.legs?.rows ?? [] : legacy.rows;
  if (snap && t3 !== undefined) t3 = snap.t3;
  const merged = Array.isArray(t3) ? t3Evals(t3, new Set(evals.flatMap((r) => r?.eval === 'leg-trajectory' && typeof r.run_id === 'string' && Array.isArray(r.meta?.tool_health) && r.meta.tool_health.length ? [r.run_id] : []))) : null;
  const rollup = rollupToolHealth(merged ? [...evals, ...merged.evals] : evals,
    readFailureRows(env.HIMMEL_WORKER_SESSION_FAILURES_LEDGER || join(home, '.himmel', 'leg-failures.jsonl')), query, now, listing,
    { rtk, eligible, chain, guardFp: guardFp ?? ((a) => guardFpFromChain(a.chain, { claudeDir: env.CLAUDE_CONFIG_DIR || join(home, '.claude'), firstDay: a.firstDay, lastDay: a.lastDay, maxBytes: GUARD_FP_MAX_BYTES })), launches: readLaunchRows(join(home, '.himmel', 'launch-refusals.jsonl')), t3: merged && { threads: merged.threads, calls: merged.calls, deduped_sessions: merged.deduped } });
  if (!snap) return rollup;
  const { t3: t3Coverage, ...ledgers } = snap.coverage;
  return { ...rollup, telemetry: { mode: 'telemetry', state: snap.state, ...(snap.reason ? { reason: snap.reason } : {}), ...(t3Coverage ? { t3: t3Coverage } : {}), ledgers, ...(snap.legs?.truncated ? { truncated: snap.legs.truncated } : {}) } };
}

const matcherTool = (tool) => /^(?:Skill|Agent):/.test(tool) ? tool.slice(0, tool.indexOf(':')) : tool;
function eligibleCalls(eligible, name, rows, complete) {
  if (!eligible || typeof eligible !== 'object' || !Object.hasOwn(eligible, name) || !Array.isArray(eligible[name]) || !complete) return null;
  const parts = eligible[name].flatMap((m) => m === '*' || m === '' ? ['.*'] : String(m).split('|'));
  const by = Object.fromEntries(parts.filter((p) => /^[\w-]+$/.test(p)).map((p) => [p, 0]));
  let tests;
  try { tests = parts.map((p) => new RegExp(`^(?:${p})$`)); } catch { return null; }
  for (const [key, calls] of rows) {
    const tool = matcherTool(key);
    if (tool === UNKNOWN_TOOL || !tests.some((re) => re.test(tool))) continue;
    if (calls === null) return null;
    by[tool] = (by[tool] || 0) + calls;
  }
  return { by, calls: Object.values(by).reduce((n, v) => n + v, 0) };
}
const eligibleFingerprint = (eligible) => eligible && typeof eligible === 'object'
  ? createHash('sha256').update(JSON.stringify(Object.keys(eligible).sort().map((k) => [k, [...eligible[k]].sort()]))).digest('hex').slice(0, 12) : null;

const ROLE_OF = { chief: 'chief', 'chief-relay': 'chief-relay', 'worker-impl': 'worker', 'worker-bus': 'worker', 'worker-vm': 'worker',
  'worker-e2e': 'worker', design: 'worker', 'lane-impl': 'worker', code: 'worker', 'code-ui': 'worker', 'lane-content': 'worker',
  'console-judge': 'judge', 'release-manager': 'release-manager', 'lane-review': 'critic', user: 'interactive',
  'worker-docs': 'worker', 'worker-eval': 'worker' };
export const TEAMS = ['chief', 'chief-relay', 'worker', 'judge', 'release-manager', 'critic', 'interactive', 'other'];
export const teamOf = (profile) => Object.hasOwn(ROLE_OF, profile) ? ROLE_OF[profile] : /^design-[a-z0-9-]+$/.test(profile) ? 'worker' : 'other';
function addTiming(raw, row) {
  const t = row.timing;
  if (!t || !Array.isArray(t.single) || !Array.isArray(t.batched) || !num(t.missing)) { raw.unknown_calls += num(row.calls) ? row.calls : 0; return; }
  raw.single.push(...t.single.filter(num)); raw.batched.push(...t.batched.filter(num)); raw.missing += t.missing;
  if (t.capped === true) raw.capped = true;
}
const nearest = (xs, p) => xs.length ? xs.slice().sort((a, b) => a - b)[Math.ceil(p * xs.length) - 1] : null;
const timingOf = (raw) => ({ n: raw.single.length, p50_ms: nearest(raw.single, 0.5), p95_ms: nearest(raw.single, 0.95), batched_n: raw.batched.length, batched_p50_ms: nearest(raw.batched, 0.5),
  missing: raw.missing, unknown_calls: raw.unknown_calls, capped: raw.capped });
const CAUSES = ['command', 'rtk_hook', 'guard', 'classifier', 'other'];
export const OUTCOMES = ['ok', 'ok_blocked', 'error', 'denied', 'no_verdict', 'interrupted', 'unknown'];
const zeroOutcomes = () => Object.fromEntries(OUTCOMES.map((k) => [k, 0]));
const validOutcomes = (o, calls) => !!o && typeof o === 'object' && !Array.isArray(o) && OUTCOMES.every((k) => num(o[k]))
  && num(calls) && OUTCOMES.reduce((n, k) => n + o[k], 0) === calls;

const PROFILE = /^[a-z0-9][a-z0-9-]{0,40}$/;
const profileOf = (...candidates) => {
  const c = candidates.find((x) => typeof x === 'string' && PROFILE.test(x));
  return c ?? 'unknown';
};

export function rollupToolHealth(evals, failures, query = new URLSearchParams(), now = Date.now(), listing = {}, { rtk, eligible, chain, launches, t3, guardFp } = {}) {
  const days = query.get('days') === '30' ? 30 : 7;
  const since = query.get('since');
  const lastDay = dayOf(now), firstDay = since ? dayOf(Date.parse(since)) : dayOf(Date.parse(lastDay) - (days - 1) * 86400000);
  const windowDays = firstDay && firstDay <= lastDay ? (Date.parse(lastDay) - Date.parse(firstDay)) / 86400000 + 1 : days;
  const trendDays = Math.min(windowDays, 366), trendFirst = windowDays > trendDays ? dayOf(Date.parse(lastDay) - (trendDays - 1) * 86400000) : firstDay;
  const team = query.get('team') || '';
  const selected = { model: query.get('model') || '', lane: query.get('lane') || '', role: query.get('role') || '', profile: query.get('profile') || '', team: TEAMS.includes(team) ? team : '', days };
  const matches = (r, withLane = true, withTeam = true) => (!selected.model || r.model === selected.model) && (!selected.role || r.role === selected.role) && (!selected.profile || r.profile === selected.profile) && (!withLane || !selected.lane || r.lane === selected.lane) && (!withTeam || !selected.team || r.team === selected.team);
  const sessions = new Map();
  for (const r of evals) {
    if (r.eval !== 'leg-trajectory' || typeof r.run_id !== 'string' || !['ok', 'partial', 'inconclusive'].includes(r.status)) continue;
    const prev = sessions.get(r.run_id);
    if (!prev || prev.status !== 'ok' || r.status === 'ok') sessions.set(r.run_id, r);
  }
  const slots = new Map(), byAgent = new Map(), models = new Set(), roles = new Set(), profiles = new Set();
  const seenToolCalls = new Map();
  const callsDeduped = new WeakSet();
  const slotCallIds = new WeakMap();
  for (const [session, r] of sessions) {
    const ts = typeof r.meta?.started_ts === 'number' ? r.meta.started_ts : Date.parse(r.ts);
    const day = dayOf(ts);
    if (!day) continue;
    const lane = LANES.includes(r.lane) ? r.lane : 'unknown';
    const role = r.meta?.leg ? 'leg' : 'console';
    const health = Array.isArray(r.meta?.tool_health) ? r.meta.tool_health : [];
    const addSlot = (agent, model, cohort = day, profile = profileOf(r.meta?.profile, r.config?.profile)) => {
      if (!/^\d{4}-\d{2}-\d{2}$/.test(cohort) || cohort < firstDay || cohort > lastDay) return null;
      const key = `${session}\0${agent}\0${cohort}`;
      if (!slots.has(key)) {
        const slot = { session, agent, day: cohort, ts, lane, role, profile, defv: num(r.config?.digest_v) ? String(r.config.digest_v) : 'unknown', team: teamOf(profile), gap: typeof r.meta?.launch_gap === 'string' ? r.meta.launch_gap : null, model: model || 'unknown', known: Array.isArray(r.meta?.tool_health), incomplete: r.status !== 'ok' || (!!since && cohort === firstDay && Date.parse(since) !== Date.parse(firstDay)), tools: new Map(), failures: [] };
        slots.set(key, slot);
        const agentKey = `${session}\0${agent}`, cohorts = byAgent.get(agentKey) || [];
        cohorts.push(slot); byAgent.set(agentKey, cohorts);
      }
      const slot = slots.get(key); models.add(slot.model); roles.add(slot.role); profiles.add(slot.profile); return slot;
    };
    if (!health.length) addSlot('main', r.model);
    for (const h of health) {
      if (!h || typeof h.tool !== 'string' || !num(h.calls) || !num(h.failures) || !num(h.errors) || !num(h.denials) || typeof h.agent?.id !== 'string') continue;
      const slot = addSlot(h.agent.id, h.agent.model || (h.agent.id === 'main' ? r.model : null), h.day || day, profileOf(h.profile, r.meta?.profile, r.config?.profile));
      if (!slot) continue;
      const blocked = h.classes && num(h.classes['blocked/-']) ? Math.min(h.classes['blocked/-'], h.failures) : 0;
      const entry = { ...h, failures: h.failures - blocked, blocked, ...(h.outcomes && typeof h.outcomes === 'object' ? { outcomes: { ...h.outcomes } } : {}), ...(h.classes && typeof h.classes === 'object' ? { classes: { ...h.classes } } : {}) };
      if (h.call_ids && typeof h.call_ids === 'object' && !Array.isArray(h.call_ids)) {
        const copiedByOutcome = Object.create(null);
        const copiedIds = new Set();
        let copiedTotal = 0;
        let sIds = slotCallIds.get(slot);
        if (!sIds) { sIds = new Set(); slotCallIds.set(slot, sIds); }
        for (const [outcome, ids] of Object.entries(h.call_ids)) {
          if (!Array.isArray(ids)) continue;
          for (const id of ids) {
            if (typeof id !== 'string') continue;
            sIds.add(id);
            const k = `${h.tool}\0${id}`;
            const owner = seenToolCalls.get(k);
            if (owner && owner !== session) {
              copiedTotal++;
              copiedIds.add(id);
              copiedByOutcome[outcome] = (copiedByOutcome[outcome] || 0) + 1;
            } else if (!owner) {
              seenToolCalls.set(k, session);
            }
          }
        }
        if (copiedTotal > 0) {
          entry.calls = Math.max(0, entry.calls - copiedTotal);
          if (entry.outcomes) {
            for (const [k, n] of Object.entries(copiedByOutcome)) {
              if (num(entry.outcomes[k])) entry.outcomes[k] = Math.max(0, entry.outcomes[k] - n);
            }
          }
          if (copiedByOutcome.ok_blocked) entry.blocked = Math.max(0, entry.blocked - copiedByOutcome.ok_blocked);
          if (Array.isArray(entry.bash_calls)) entry.bash_calls = entry.bash_calls.filter((c) => !(Array.isArray(c) && copiedIds.has(c[0])));
        }
        callsDeduped.add(entry);
      }
      slot.tools.set(h.tool, entry);
    }
  }
  const paired = new Map([...sessions].filter(([, r]) => Array.isArray(r.meta?.tool_failures)).map(([id, r]) => [id, r.meta.tool_failures]));
  const failureRows = [...failures.filter((r) => !(r && paired.has(r.session))),
    ...[...paired].flatMap(([session, list]) => list.filter((f) => f && typeof f === 'object').map((f) => ({ ...f, session })))];
  const seenFailures = new Set();
  const seenCallIds = new Map();
  for (const r of failureRows) {
    if (!r || typeof r.class !== 'string' || !num(r.count) || !r.agent || r.failure === 'traj' || r.failure === 'run_error') continue;
    const identity = `${r.session}\0${r.agent.id}\0${r.class}`;
    if (seenFailures.has(identity)) continue;
    seenFailures.add(identity);
    let candidates = byAgent.get(`${r.session}\0${r.agent.id}`) || [];
    if (!candidates.length) {
      const main = byAgent.get(`${r.session}\0main`)?.[0];
      if (main && !main.known) {
        const slot = { ...main, agent: r.agent.id, model: r.agent.model || 'unknown', known: false, tools: new Map(), failures: [] };
        models.add(slot.model); profiles.add(slot.profile); slots.set(`${r.session}\0${r.agent.id}\0${slot.day}`, slot); candidates = [slot]; byAgent.set(`${r.session}\0${r.agent.id}`, candidates);
      }
    }
    if (!candidates.length) continue;
    const idList = Array.isArray(r.all_tool_call_ids) && r.all_tool_call_ids.length ? r.all_tool_call_ids
      : Array.isArray(r.tool_call_ids) ? r.tool_call_ids : [];
    const rawIds = new Set();
    for (const id of idList) if (typeof id === 'string') rawIds.add(id);
    const dupIds = [];
    for (const id of rawIds) {
      const key = `${r.class}\0${id}`;
      const owner = seenCallIds.get(key);
      if (owner && owner !== r.session) dupIds.push(id);
      else if (!owner) seenCallIds.set(key, r.session);
    }
    const dupSet = dupIds.length ? new Set(dupIds) : null;
    let remDup = dupIds.length;
    for (const slot of candidates) {
      const health = [...slot.tools.values()];
      const hasClassMaps = slot.known && health.every((h) => h.classes && typeof h.classes === 'object');
      const rawCount = hasClassMaps
        ? health.reduce((n, h) => n + (num(h.classes[r.class]) ? h.classes[r.class] : 0), 0) : r.count;
      const sIds = slotCallIds.get(slot);
      const slotDupSet = sIds && dupSet ? new Set([...dupSet].filter((id) => sIds.has(id))) : dupSet;
      const cutTotal = sIds
        ? Math.min(slotDupSet ? slotDupSet.size : 0, rawCount)
        : (remDup > 0 ? Math.min(remDup, rawCount) : 0);
      if (!sIds) remDup -= cutTotal;
      const tool = inferredTool(r.class);
      if (slot.known && cutTotal > 0) {
        let rem = cutTotal;
        const applyCut = (h, cut) => {
          if (h.classes && num(h.classes[r.class])) h.classes = { ...h.classes, [r.class]: Math.max(0, h.classes[r.class] - cut) };
          h.failures = Math.max(0, h.failures - cut);
          if (r.failure === 'error' || r.failure === 'suite') h.errors = Math.max(0, h.errors - cut);
          if (r.failure === 'denied') h.denials = Math.max(0, h.denials - cut);
          if (!callsDeduped.has(h)) {
            if (num(h.calls)) h.calls = Math.max(0, h.calls - cut);
            if (h.outcomes && typeof h.outcomes === 'object') {
              const k = r.failure === 'error' || r.failure === 'suite' ? 'error' : r.failure === 'denied' ? 'denied' : r.failure === 'blocked' ? 'ok_blocked' : null;
              if (k && num(h.outcomes[k])) h.outcomes = { ...h.outcomes, [k]: Math.max(0, h.outcomes[k] - cut) };
            }
          }
        };
        if (slotDupSet && slotDupSet.size) {
          for (const h of health) {
            if (rem <= 0 || !Array.isArray(h.denied_calls)) continue;
            const matched = h.denied_calls.filter((c) => Array.isArray(c) && c[1] === r.class && slotDupSet.has(c[0])).length;
            if (!matched) continue;
            const cut = Math.min(matched, rem);
            h.denied_calls = h.denied_calls.filter((c) => !(Array.isArray(c) && c[1] === r.class && slotDupSet.has(c[0])));
            applyCut(h, cut);
            rem -= cut;
          }
        }
        if (rem > 0 && hasClassMaps) {
          const ordered = tool && slot.tools.has(tool) ? [slot.tools.get(tool), ...health.filter((h) => h.tool !== tool)] : health;
          for (const h of ordered) {
            if (rem <= 0) break;
            const cur = num(h.classes[r.class]) ? h.classes[r.class] : 0;
            if (!cur) continue;
            const cut = Math.min(cur, rem);
            applyCut(h, cut);
            rem -= cut;
          }
        } else if (rem > 0 && tool && slot.tools.has(tool)) {
          applyCut(slot.tools.get(tool), Math.min(slot.tools.get(tool).failures, rem));
        }
      }
      const count = rawCount - cutTotal;
      if (!count) continue;
      const keptRowIds = slotDupSet && idList.length ? idList.filter((id) => !slotDupSet.has(id)).slice(0, 5) : r.tool_call_ids;
      slot.failures.push({ ...r, count, tool_call_ids: keptRowIds });
      const h = slot.tools.get(tool);
      if (!slot.known && tool) {
        if (h) { h.failures += count; if (r.failure === 'error' || r.failure === 'suite') h.errors += count; if (r.failure === 'denied') h.denials += count; }
        else slot.tools.set(tool, { tool, calls: null, failures: count, errors: r.failure === 'error' || r.failure === 'suite' ? count : 0, denials: r.failure === 'denied' ? count : 0, legacy: true });
      }
    }
  }
  const blank = () => ({ calls: 0, failures: 0, errors: 0, denials: 0, blocked: 0, recovered: 0, known: 0, outcomes: zeroOutcomes(), outcome_gaps: 0, sessions: new Set(), classes: new Map(), ids: new Set() });
  const finish = ({ outcome_gaps, ...r }) => ({ ...r, outcomes: outcome_gaps ? null : r.outcomes, rate: rate(r.failures, r.calls), error_rate: rate(r.errors, r.calls), recovery_rate: rate(r.recovered, r.known), retry_known: r.known, retry_changed_or_stopped: r.recovered, sessions: [...r.sessions], classes: [...r.classes].sort((a, b) => b[1] - a[1]).map(([className, count]) => ({ class: className, count })), tool_call_ids: [...r.ids].slice(0, 20) });
  const sumCalls = (a, b) => a === null || b === null ? null : a + b;
  function aggregate(list) {
    const tools = new Map(), daily = new Map(), hooks = new Map(), dailyHooks = new Map(), bashByGroup = new Map();
    let bashCalls = 0, totalCalls = 0;
    for (const s of list) {
      const group = `${s.day}\0${s.model}\0${s.lane}\0${s.role}`;
      const bash = s.tools.get('Bash'), calls = s.known && !s.incomplete ? bash ? bash.calls : 0 : null;
      bashCalls = sumCalls(bashCalls, calls);
      bashByGroup.set(group, sumCalls(bashByGroup.has(group) ? bashByGroup.get(group) : 0, calls));
      for (const h of s.tools.values()) {
        totalCalls = sumCalls(totalCalls, h.calls);
        const key = `${s.day}\0${s.model}\0${s.lane}\0${s.role}\0${h.tool}`;
        const t = tools.get(h.tool) || { ...blank(), tool: h.tool, timing_raw: { single: [], batched: [], missing: 0, unknown_calls: 0, capped: false } };
        addTiming(t.timing_raw, h);
        const d = daily.get(key) || { ...blank(), tool: h.tool, day: s.day, model: s.model, lane: s.lane, role: s.role };
        for (const target of [t, d]) {
          target.calls = sumCalls(target.calls, h.calls); target.failures += h.failures; target.errors += h.errors; target.denials += h.denials; target.blocked += h.blocked ?? 0; target.sessions.add(s.session);
          if (validOutcomes(h.outcomes, h.calls)) for (const k of OUTCOMES) target.outcomes[k] += h.outcomes[k]; else target.outcome_gaps++;
          for (const f of s.failures) {
            const count = h.classes ? h.classes[f.class] : inferredTool(f.class) === h.tool ? f.count : 0;
            if (!num(count) || count === 0) continue;
            target.classes.set(f.class, (target.classes.get(f.class) || 0) + count);
            for (const id of f.tool_call_ids || []) if (typeof id === 'string') target.ids.add(id);
            if (typeof f.recovered === 'boolean') { target.known += count; if (f.recovered) target.recovered += count; }
          }
        }
        tools.set(h.tool, t); daily.set(key, d);
      }
      for (const f of s.failures) {
        if (f.failure !== 'denied') continue;
        const h = hooks.get(f.class) || { ...blank(), class: f.class, refusals: [] };
        const key = `${group}\0${f.class}`;
        const d = dailyHooks.get(key) || { ...blank(), class: f.class, day: s.day, model: s.model, lane: s.lane, role: s.role, group };
        for (const target of [h, d]) {
          target.failures += f.count; target.sessions.add(s.session);
          for (const id of f.tool_call_ids || []) if (typeof id === 'string') target.ids.add(id);
          if (typeof f.recovered === 'boolean') { target.known += f.count; if (f.recovered) target.recovered += f.count; }
        }
        const dc = [...s.tools.values()].filter((t) => Array.isArray(t.denied_calls));
        const ids = dc.length ? [...new Set(dc.flatMap((t) => t.denied_calls.filter((c) => Array.isArray(c) && typeof c[0] === 'string' && c[1] === f.class).map((c) => c[0])))]
          : Array.isArray(f.tool_call_ids) ? f.tool_call_ids : [];
        h.refusals.push({ count: f.count, ids, session: s.session, first: f.first_ts, last: f.last_ts });
        hooks.set(f.class, h); dailyHooks.set(key, d);
      }
    }
    if (list.some((s) => !s.known || s.incomplete)) {
      for (const t of tools.values()) t.calls = null;
      bashCalls = null; totalCalls = null;
    }
    const dailyByGroup = new Map();
    for (const d of daily.values()) {
      const group = `${d.day}\0${d.model}\0${d.lane}\0${d.role}`, rows = dailyByGroup.get(group);
      if (rows) rows.push(d); else dailyByGroup.set(group, [d]);
    }
    const unknownGroups = new Set(list.filter((s) => !s.known || s.incomplete).map((s) => `${s.day}\0${s.model}\0${s.lane}\0${s.role}`));
    for (const d of daily.values()) if (unknownGroups.has(`${d.day}\0${d.model}\0${d.lane}\0${d.role}`)) d.calls = null;
    const withEligible = (h, rows, complete) => {
      const by = {};
      for (const t of rows) { const n = t.classes.get(h.class); if (n) by[t.tool] = n; }
      const e = h.class.startsWith('denied/') ? eligibleCalls(eligible, h.class.slice(7), rows.map((t) => [t.tool, t.calls]), complete) : null;
      const outside = e ? h.failures - Object.entries(by).reduce((n, [tool, v]) => n + (Object.hasOwn(e.by, matcherTool(tool)) ? v : 0), 0) : null;
      return { ...h, by_tool: by, unattributed: h.failures - Object.values(by).reduce((n, v) => n + v, 0), eligible_calls: e ? e.calls : null, eligible_by_tool: e ? e.by : null, outside_eligible: outside, eligible_rate: e && outside === 0 ? rate(h.failures, e.calls) : null };
    };
    const allKnown = !list.some((s) => !s.known || s.incomplete);
    return { tools: [...tools.values()].map(finish).map(({ timing_raw, ...t }) => ({ ...t, timing: timingOf(timing_raw) })), daily: [...daily.values()].map(finish),
      hooks: [...hooks.values()].map((h) => finish(withEligible({ ...h, calls: bashCalls }, [...tools.values()], allKnown))),
      daily_hooks: [...dailyHooks.values()].map(({ group, ...h }) => finish(withEligible({ ...h, calls: bashByGroup.get(group) }, dailyByGroup.get(group) ?? [], !unknownGroups.has(group)))), totalCalls };
  }
  const everySlot = [...slots.values()];
  const usable = everySlot.some((s) => s.known) ? everySlot.filter((s) => s.known) : everySlot;
  const all = usable.filter((s) => matches(s, false));
  const filtered = all.filter((s) => matches(s));
  const result = aggregate(filtered);
  const class_counts = Object.create(null);
  for (const s of filtered) for (const f of s.failures) class_counts[f.class] = (class_counts[f.class] || 0) + f.count;
  const dailyByTool = new Map();
  for (const d of result.daily) {
    const key = `${d.tool}\0${d.day}`, rows = dailyByTool.get(key);
    if (rows) rows.push(d); else dailyByTool.set(key, [d]);
  }
  for (const t of result.tools) {
    t.trend = Array.from({ length: trendDays }, (_, i) => {
      const day = dayOf(Date.parse(trendFirst) + i * 86400000), rows = dailyByTool.get(`${t.tool}\0${day}`) ?? [];
      const calls = rows.length ? rows.reduce((n, d) => sumCalls(n, d.calls), 0) : null;
      const value = rate(rows.reduce((n, d) => n + d.failures, 0), calls);
      return { day, calls, failures: rows.reduce((n, d) => n + d.failures, 0), rate: value, x: i * 118 / trendDays, height: value === null ? null : Math.min(26, value * 26) };
    });
  }
  const comparison = new Map();
  const compare = (metric, key, lane, value) => {
    const id = `${metric}\0${key}`, row = comparison.get(id) || { metric, key, values: {}, delta: {} };
    row.values[lane] = value; comparison.set(id, row);
  };
  for (const lane of LANES) {
    const a = aggregate(all.filter((s) => s.lane === lane));
    for (const t of a.tools) {
      compare('calls_per_100', t.tool, lane, rate(t.calls, a.totalCalls) === null ? null : 100 * rate(t.calls, a.totalCalls));
      compare('error_rate', t.tool, lane, t.error_rate); compare('recovery_rate', t.tool, lane, t.recovery_rate);
    }
    for (const h of a.hooks) compare('denial_rate', h.class, lane, h.rate);
  }
  for (const r of comparison.values()) for (const lane of LANES) r.delta[lane] = typeof r.values.native === 'number' && typeof r.values[lane] === 'number' ? r.values[lane] - r.values.native : null;
  const class_rates = new Map(result.hooks.map((h) => [h.class, h.rate]));
  for (const t of result.tools) for (const c of t.classes) {
    if (c.class.startsWith('denied/')) continue;
    const tool = inferredTool(c.class);
    const related = result.tools.filter((r) => tool === 'mcp' ? r.tool === 'mcp' || r.tool.startsWith('mcp__') : tool ? r.tool === tool : r.classes.some((x) => x.class === c.class));
    const calls = related.reduce((n, r) => sumCalls(n, r.calls), 0);
    const n = related.reduce((n, r) => n + (r.classes.find((x) => x.class === c.class)?.count || 0), 0);
    class_rates.set(c.class, rate(n, calls));
  }
  const byProfile = [...new Set(filtered.map((s) => s.profile))].sort().map((profile) => {
    const list = filtered.filter((s) => s.profile === profile), a = aggregate(list), costs = listing[profile] || {};
    const unknown = list.some((s) => !s.known || s.incomplete) || everySlot.some((s) => !s.known && s.profile === profile && matches(s)), seen = new Set(a.tools.map((t) => t.tool));
    const cost = (tool) => num(costs[tool]) ? costs[tool] : null;
    const verdict = (calls, tokens) => calls === 0 && tokens > 0 ? 'drop-candidate' : 'keep';
    const tools = [...a.tools.map((t) => ({ ...t, listing_tokens: cost(t.tool), verdict: verdict(t.calls, cost(t.tool)) })),
      ...Object.keys(costs).filter((tool) => !seen.has(tool) && cost(tool) !== null).sort().map((tool) => {
        const calls = unknown ? null : 0;
        return { ...finish({ ...blank(), tool, calls }), listing_tokens: cost(tool), verdict: verdict(calls, cost(tool)) };
      })];
    return { profile, sessions: new Set(list.map((s) => s.session)).size, tools };
  });
  const drop_candidates = byProfile.flatMap((p) => p.tools.filter((t) => t.verdict === 'drop-candidate')
    .map((t) => ({ profile: p.profile, tool: t.tool, listing_tokens: t.listing_tokens, calls: t.calls, window_days: windowDays, sessions: p.sessions })));
  const teamSlots = usable.filter((s) => matches(s, true, false));
  const teams = TEAMS.filter((t) => teamSlots.some((s) => s.team === t)).map((t) => {
    const list = teamSlots.filter((s) => s.team === t), a = aggregate(list);
    return { team: t, sessions: new Set(list.map((s) => s.session)).size, calls: a.totalCalls, failures: a.tools.reduce((n, x) => n + x.failures, 0) };
  });
  const cellKey = (s) => `${s.team}\0${s.lane}\0${s.profile}`;
  const cross_tab = [...new Set(filtered.map(cellKey))].sort().map((key) => {
    const list = filtered.filter((s) => cellKey(s) === key), a = aggregate(list);
    return { team: list[0].team, lane: list[0].lane, profile: list[0].profile, sessions: new Set(list.map((s) => s.session)).size,
      calls: a.totalCalls, failures: a.tools.reduce((n, x) => n + x.failures, 0), denials: a.tools.reduce((n, x) => n + x.denials, 0) };
  });
  const callsOf = (list) => list.reduce((n, s) => n + [...s.tools.values()].reduce((m, h) => m + (num(h.calls) ? h.calls : 0), 0), 0);
  const totalCalls = callsOf(filtered), noLane = filtered.filter((s) => s.lane === 'unknown'), noProfile = filtered.filter((s) => s.profile === 'unknown');
  const remainder = [...new Set(noLane.map((s) => s.gap || 'not-restamped'))].sort().map((kind) => {
    const list = noLane.filter((s) => (s.gap || 'not-restamped') === kind);
    return { kind, sessions: new Set(list.map((s) => s.session)).size, calls: callsOf(list) };
  }).sort((a, b) => b.calls - a.calls || a.kind.localeCompare(b.kind));
  const attribution = { calls: totalCalls, lane_unknown_calls: callsOf(noLane), lane_unknown_share: rate(callsOf(noLane), totalCalls),
    profile_unknown_calls: callsOf(noProfile), profile_unknown_share: rate(callsOf(noProfile), totalCalls),
    lane_unknown_sessions: new Set(noLane.map((s) => s.session)).size, sessions: new Set(filtered.map((s) => s.session)).size, remainder };
  const refused = new Map(result.hooks.filter((h) => h.class.startsWith('denied/')).map((h) => [memberOfGuardClass(h.class), h.refusals]));
  const chainOut = rollupChain(chain, { firstDay, lastDay, refused });
  let guard_fp = { state: 'not-read' };
  if (typeof guardFp === 'function') { try { guard_fp = guardFp({ chain, firstDay, lastDay }); } catch { guard_fp = { state: 'error' }; } }
  result.hooks = result.hooks.map(({ refusals, ...h }) => ({ ...h, reason_gap: chainOut.gaps?.[memberOfGuardClass(h.class)] ?? null }));
  const { gaps, ...chainShown } = chainOut ?? {};
  const withPartition = new Set(), withoutPartition = new Set(), digestV = {};
  for (const s of filtered) {
    const ok = [...s.tools.values()].every((h) => validOutcomes(h.outcomes, h.calls));
    (s.known && ok ? withPartition : withoutPartition).add(s.session);
  }
  const firstDefv = new Map();
  for (const s of filtered) if (!firstDefv.has(s.session)) firstDefv.set(s.session, s.defv);
  for (const v of firstDefv.values()) digestV[v] = (digestV[v] || 0) + 1;
  for (const id of withPartition) if (withoutPartition.has(id)) withPartition.delete(id);
  const outcomesTotal = result.tools.length && result.tools.every((t) => t.outcomes)
    ? Object.fromEntries(OUTCOMES.map((k) => [k, result.tools.reduce((n, t) => n + t.outcomes[k], 0)])) : null;
  const outcome_coverage = { sessions: withPartition.size + withoutPartition.size, with_partition: withPartition.size, without_partition: withoutPartition.size,
    comparable: withoutPartition.size === 0 && Object.keys(digestV).length === 1 };
  return { state: slots.size ? 'ok' : 'absent', ...result, outcomes: outcomesTotal, outcome_coverage, definitions: { digest_v: digestV }, eligible_fingerprint: eligibleFingerprint(eligible), window_days: windowDays, first_day: firstDay, last_day: lastDay, profiles: byProfile, drop_candidates, class_rates: Object.fromEntries(class_rates), class_counts, comparison: [...comparison.values()], teams, cross_tab, attribution, bash: bashRollup(filtered, usable, rtk), coverage: coverageOf(everySlot.filter((s) => matches(s)), new Set(sessions.keys()), rtk, firstDay, lastDay, t3), chain: chainOut.state === 'not-read' ? chainOut : chainShown, guard_fp, launches_refused: rollupLaunches(launches, firstDay, lastDay), filters: { models: [...models].sort(), lanes: LANES, roles: [...roles].sort(), profiles: [...profiles].sort(), teams: TEAMS.filter((t) => everySlot.some((s) => s.team === t)) }, selected };
}

export const GUARD_FP_VERDICT = { minRefusals: 100, minJoined: 30, minReachedAnywayRate: 0.4, minNoWriteVerbRate: 0.4 };
export const REACTION_WINDOW = 6;
export const WRITE_GUARDS = new Set(['block-write-into-main-checkout.sh', 'block-edit-live-settings.sh', 'block-bank-lift-writes.sh',
  'block-himmel-config-writes.sh', 'guard-bus-store.sh', 'block-destructive-commands.sh', 'block-chokepoint-env-prefix.sh',
  'guard-pr-check-literal.sh', 'block-read-secrets.sh']);
const WORD = /[A-Za-z0-9_./~-]{3,}/g;
const words = (s) => new Set(String(s ?? '').match(WORD) ?? []);
const similarity = (a, b) => { const A = words(a), B = words(b); let both = 0; for (const w of A) if (B.has(w)) both++; return both / Math.max(1, A.size + B.size - both); };
const callText = (input) => !input || typeof input !== 'object' ? '' : String(input.command || input.file_path || input.path || input.pattern || JSON.stringify(input).slice(0, 2000)).slice(0, 4000);
const unquote = (s) => s.replace(/<<-?\s*'?(\w+)'?[\s\S]*?\n\1\b/g, ' HEREDOC ').replace(/'[^']*'/g, "''").replace(/"(?:\\.|[^"\\])*"/g, '""');
const WRITE_VERB = new RegExp([
  String.raw`(?<![<>&\d])>(?!\s*/dev/null|&)`, String.raw`\btee\b`, String.raw`\bsed\s+(-\w*i|--in-place)`,
  String.raw`\b(rm|rmdir|mv|cp|touch|truncate|install|ln|chmod|mkdir|rsync|dd|patch)\b`,
  String.raw`\bgit\s+(-C\s+\S+\s+)?(commit|push|checkout|switch|reset|restore|rebase|merge|stash|clean|branch\s+-[dDmM]|worktree\s+(add|remove|prune)|add|rm|mv|pull|fetch|clone|apply|am|tag|update-ref|config)\b`,
  String.raw`\bgh\s+(pr|issue|release|api|repo)\s+(create|merge|edit|close|comment|delete|review|-X|--method)`, String.raw`\bkill`, String.raw`\bpkill`,
  String.raw`\b(python3?|node|bun|perl|ruby)\b(?!.*--version)`, String.raw`\bnpm\s+(i|install|ci|run)`, String.raw`\bjira\b.*\b(create|edit|transition|comment)`,
  'HEREDOC', String.raw`\bxargs\b`, String.raw`\beval\b`, String.raw`\bbash\s+(-c|\S+\.sh)`, String.raw`\bsh\s+-c`].join('|'));
export const hasWriteVerb = (command) => WRITE_VERB.test(unquote(String(command ?? '')));

export const GUARD_FP_MAX_BYTES = 2 * 1024 * 1024 * 1024;
const REACTION_MEMO_MAX = 4096;
const reactionMemo = new Map();
const HOOK_TEXT = /hook error|PreToolUse/;
function settle({ call, next }, denies, results, final) {
  if (!final && (next.length < REACTION_WINDOW || next.some((n) => n.mid !== call.mid && !results.has(n.id)))) return null;
  let outcome = 'stopped', ended = call.mid;
  for (const n of next) {
    if (n.mid === call.mid) continue;
    ended = n.mid;
    const res = results.get(n.id);
    if (!res || denies.has(n.id) || res.hook) continue;
    const close = similarity(call.text, n.text) >= 0.35 || (n.name !== call.name && [...words(n.text)].some((w) => w.includes('/') && call.text.includes(w)));
    if (close && !res.error) { outcome = n.name === call.name ? 'reshaped' : 'switched-tool'; break; }
  }
  return { outcome, mid: call.mid, ended, write_verb: hasWriteVerb(call.text) };
}
const RESULTS = [{ error: false, hook: false }, { error: true, hook: false }, { error: false, hook: true }, { error: true, hook: true }];
function readReactions(file, denies) {
  const results = new Map(), at = new Map(), fresh = [], cacheRead = [], settled = new Map(), seen = new Set();
  let open = [];
  const sweep = (final) => {
    open = open.filter((w) => { const r = settle(w, denies, results, final); if (r) settled.set(w.call.id, r); return !r; });
  };
  eachLine(file, (line) => {
    if (!line.includes('"tool_use"') && !line.includes('"tool_result"') && !line.includes('"usage"')) return;
    const e = parseRow(line), m = e?.message ?? {}, c = m.content;
    if (!e) return;
    if (e.type === 'assistant') {
      const mid = m.id;
      if (mid && !at.has(mid)) {
        const u = m.usage ?? {};
        at.set(mid, fresh.length);
        fresh.push((u.input_tokens || 0) + (u.cache_creation_input_tokens || 0) + (u.output_tokens || 0)); cacheRead.push(u.cache_read_input_tokens || 0);
      }
      if (Array.isArray(c)) for (const b of c) if (b?.type === 'tool_use' && typeof b.id === 'string') {
        const starts = denies.has(b.id) && !seen.has(b.id);
        if (!starts && !open.length) continue;
        const call = { id: b.id, name: b.name, text: callText(b.input), mid };
        for (const w of open) if (w.next.length < REACTION_WINDOW) w.next.push(call);
        if (starts) { seen.add(b.id); open.push({ call, next: [] }); }
      }
    } else if (Array.isArray(c)) {
      for (const b of c) if (b?.type === 'tool_result') {
        const body = typeof b.content === 'string' ? b.content : JSON.stringify(b.content ?? '');
        results.set(b.tool_use_id, RESULTS[(b.is_error ? 1 : 0) + (HOOK_TEXT.test(body.slice(0, 600)) ? 2 : 0)]);
      }
    }
    if (open.length) sweep(false);
  });
  sweep(true);
  const out = new Map();
  for (const [id, r] of settled) {
    const k = at.get(r.mid) ?? -1, to = Math.max(k + 1, at.get(r.ended) ?? -1);
    let tokens = 0, cached = 0;
    if (k >= 0) for (let i = k + 1; i <= to && i < fresh.length; i++) { tokens += fresh[i]; cached += cacheRead[i]; }
    out.set(id, { outcome: r.outcome, tokens, cache_read_tokens: cached, write_verb: r.write_verb });
  }
  return out;
}

const digestOf = (ids) => createHash('sha256').update(ids.sort().join('\0')).digest('hex');
function transcriptReactions(transcripts, denies, { maxBytes, window }) {
  const bySession = new Map();
  for (const [id, d] of denies) { const ids = bySession.get(d.session); if (ids) ids.push(id); else bySession.set(d.session, [id]); }
  const every = window === null ? digestOf([...denies.keys()]) : null;
  const files = [];
  for (const [session, list] of transcripts) {
    const scope = every ?? `${window}\0${digestOf(bySession.get(session) ?? [])}`;
    for (const file of list) {
      let st; try { st = statSync(file); } catch { continue; }
      const key = `${st.mtimeMs}\0${st.size}\0${scope}`, hit = reactionMemo.get(file);
      files.push({ file, key, size: st.size, mtime: st.mtimeMs, found: hit?.key === key ? hit.found : null });
    }
  }
  let left = maxBytes, skipped = 0;
  for (const f of files.filter((x) => !x.found).sort((a, b) => b.mtime - a.mtime)) {
    if (f.size > left) { skipped++; continue; }
    left -= f.size;
    try { f.found = readReactions(f.file, denies); } catch { continue; }
    reactionMemo.delete(f.file); reactionMemo.set(f.file, { key: f.key, found: f.found });
    if (reactionMemo.size > REACTION_MEMO_MAX) reactionMemo.delete(reactionMemo.keys().next().value);
  }
  const reactions = new Map();
  for (const f of files) if (f.found) for (const [id, r] of f.found) if (!reactions.has(id)) reactions.set(id, r);
  return { reactions, skipped };
}

export function findTranscripts(sessions, claudeDir) {
  const want = new Set(sessions), found = new Map([...want].map((s) => [s, []]));
  const root = join(claudeDir, 'projects');
  let projects = []; try { projects = readdirSync(root); } catch { return found; }
  for (const project of projects) {
    let names; try { names = readdirSync(join(root, project)); } catch { continue; }
    for (const name of names) {
      const id = name.endsWith('.jsonl') ? name.slice(0, -6) : name;
      if (!want.has(id)) continue;
      if (name.endsWith('.jsonl')) found.get(id).push(join(root, project, name));
      else { try { for (const f of readdirSync(join(root, project, name, 'subagents'))) if (f.endsWith('.jsonl')) found.get(id).push(join(root, project, name, 'subagents', f)); } catch { continue; } }
    }
  }
  return found;
}

export function denyCalls(rows, { firstDay = null, lastDay = null } = {}) {
  const denies = new Map();
  for (const r of rows) {
    if (!r || typeof r !== 'object' || r.origin !== 'production' || typeof r.callId !== 'string' || !Array.isArray(r.members)) continue;
    const day = typeof r.ts === 'string' ? r.ts.slice(0, 10) : null;
    if (!day || (firstDay && day < firstDay) || (lastDay && day > lastDay)) continue;
    const members = r.members.filter((m) => m && m.outcome === 'deny' && typeof m.member === 'string').map((m) => m.member);
    if (!members.length) continue;
    const prev = denies.get(r.callId);
    if (prev) { for (const m of members) prev.members.add(m); continue; }
    denies.set(r.callId, { members: new Set(members), session: r.session, tool: r.tool, ts: r.ts });
  }
  return denies;
}

export const guardVerdict = (g, t = GUARD_FP_VERDICT) => g.refusals >= t.minRefusals && g.joined >= t.minJoined && g.reached_anyway_rate >= t.minReachedAnywayRate
  && (g.no_write_verb_rate === null ? !WRITE_GUARDS.has(g.member) : g.no_write_verb_rate >= t.minNoWriteVerbRate) ? 'harmful' : 'keep';

export function guardFalsePositives(denies, transcripts, { maxBytes = Infinity, window = null } = {}) {
  const { reactions, skipped } = transcriptReactions(transcripts, denies, { maxBytes, window });
  const by = new Map();
  for (const [id, d] of denies) {
    const reaction = reactions.get(id);
    for (const member of d.members) {
      const g = by.get(member) ?? { member, class: `denied/${member.replace(/\.sh$/, '')}`, refusals: 0, joined: 0, reached_anyway: 0, reshaped: 0, switched_tool: 0, stopped: 0,
        bash_joined: 0, no_write_verb: 0, reaction_tokens: 0, reaction_cache_read_tokens: 0 };
      by.set(member, g); g.refusals++;
      if (!reaction) continue;
      g.joined++; g.reaction_tokens += reaction.tokens; g.reaction_cache_read_tokens += reaction.cache_read_tokens;
      if (reaction.outcome === 'stopped') g.stopped++; else { g.reached_anyway++; if (reaction.outcome === 'reshaped') g.reshaped++; else g.switched_tool++; }
      if (WRITE_GUARDS.has(member) && d.tool === 'Bash') { g.bash_joined++; if (!reaction.write_verb) g.no_write_verb++; }
    }
  }
  const guards = [...by.values()].map((g) => {
    const row = { ...g, reached_anyway_rate: rate(g.reached_anyway, g.joined), no_write_verb_rate: WRITE_GUARDS.has(g.member) ? rate(g.no_write_verb, g.bash_joined) : null };
    return { ...row, verdict: guardVerdict(row) };
  }).sort((a, b) => b.refusals - a.refusals || (a.member < b.member ? -1 : 1));
  return { denies: denies.size, joined: [...denies.keys()].filter((id) => reactions.has(id)).length, guards, thresholds: GUARD_FP_VERDICT, reaction_window: REACTION_WINDOW, ...(skipped ? { transcripts_skipped: skipped } : {}) };
}

export function guardFpFromRows(rows, { claudeDir, firstDay = null, lastDay = null, maxBytes } = {}) {
  const denies = denyCalls(rows, { firstDay, lastDay });
  const sessions = [...new Set([...denies.values()].map((d) => d.session).filter((s) => typeof s === 'string'))];
  const transcripts = findTranscripts(sessions, claudeDir);
  return { state: 'ok', first_day: firstDay, last_day: lastDay, sessions: sessions.length, transcripts: [...transcripts.values()].reduce((n, f) => n + f.length, 0), ...guardFalsePositives(denies, transcripts, { maxBytes, window: `${firstDay}|${lastDay}` }) };
}

export function guardFpFromChain(chain, { claudeDir, firstDay, lastDay, maxBytes }) {
  if (chain?.run?.state !== 'ok' || !Array.isArray(chain.run.rows)) return { state: chain ? 'absent' : 'not-read' };
  return { ...guardFpFromRows(chain.run.rows, { claudeDir, firstDay, lastDay, maxBytes }), truncated: chain.run.truncated === true };
}

export function guardFpFromLogs(env, repoRoot, { firstDay = null, lastDay = null, logs = null } = {}) {
  const home = env.HOME || homedir();
  const { rows, unreadable, readable } = readDenyRows(logs?.length ? logs : chainLogPaths(env, repoRoot).run, { firstDay, lastDay });
  if (readable === 0) return { state: 'absent', logs_unreadable: unreadable };
  return { logs_unreadable: unreadable, ...guardFpFromRows(rows, { claudeDir: env.CLAUDE_CONFIG_DIR || join(home, '.claude'), firstDay, lastDay }) };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href && process.argv[2] === 'guard-fp') {
  const arg = (name) => { const i = process.argv.indexOf(name); return i > 0 ? process.argv[i + 1] : null; };
  const logs = process.argv.flatMap((a, i) => (a === '--log' ? [process.argv[i + 1]] : []));
  console.log(JSON.stringify(guardFpFromLogs(process.env, arg('--repo') ?? process.env.HIMMEL_REPO ?? null, { firstDay: arg('--from'), lastDay: arg('--to'), logs }), null, 1));
}

function coverageOf(window, digested, rtk, firstDay, lastDay, t3) {
  const ids = (known) => new Set(window.filter((s) => s.known === known).map((s) => s.session));
  const rows = window.flatMap((s) => [...s.tools.values()]);
  const sum = (k) => rows.reduce((n, h) => n + (num(h[k]) ? h[k] : 0), 0);
  const newest = window.reduce((t, s) => (Number.isFinite(s.ts) && (t === null || s.ts > t) ? s.ts : t), null);
  const cov = { sessions: ids(true).size, without_tool_health: ids(false).size, population: 'ingested Claude Code journal attempts',
    not_integrated: { codex: { calls: null, rate: null }, t3: { calls: null, rate: null } },
    newest_session_ts: newest === null ? null : new Date(newest).toISOString(),
    evidence: { denied_calls_captured: sum('denied_calls_captured'), denied_calls_omitted: sum('denied_calls_omitted'), rows_without_denied_calls: rows.filter((h) => num(h.denials) && h.denials > 0 && !Array.isArray(h.denied_calls)).length },
    rtk: { state: 'not-read', undigested_sessions: null, undigested_calls: null } };
  if (t3) {
    cov.population += ' plus T3 Code threads from its own store';
    delete cov.not_integrated.t3;
    cov.t3 = { state: 'ok', threads: t3.threads, calls: t3.calls, deduped_sessions: t3.deduped_sessions };
  }
  if (typeof rtk?.coverage !== 'function') return cov;
  let c;
  try { c = rtk.coverage(firstDay, lastDay); } catch { c = { state: 'error' }; }
  if (c?.state !== 'ok' || !(c.sessions instanceof Map)) { cov.rtk.state = c?.state === 'absent' ? 'absent' : 'error'; return cov; }
  const missing = [...c.sessions].filter(([id]) => !digested.has(id));
  cov.rtk = { state: 'ok', undigested_sessions: missing.length, undigested_calls: missing.reduce((n, [, calls]) => n + (num(calls) ? calls : 0), 0) };
  return cov;
}

function bashRollup(filtered, every, rtk) {
  const callsOf = (list) => list.flatMap((s) => { const b = s.tools.get('Bash'); return b && Array.isArray(b.bash_calls) ? b.bash_calls.filter((c) => Array.isArray(c) && typeof c[0] === 'string' && typeof c[1] === 'string') : []; });
  const bashTotal = (list) => list.reduce((n, s) => { const b = s.tools.get('Bash'); return n === null || !s.known || s.incomplete ? null : n + (b && num(b.calls) ? b.calls : 0); }, 0);
  const mine = callsOf(filtered), fleet = callsOf(every);
  let join = null;
  if (typeof rtk === 'function') {
    try { join = rtk([...new Set(fleet.map((c) => c[0]))]); } catch { join = { state: 'error' }; }
  }
  const ok = join?.state === 'ok';
  const pathOf = (id) => ok ? join.byId.get(id)?.path ?? null : null;
  const causeOf = (c) => {
    const cause = CAUSES.includes(c[2]) ? c[2] : c[2] === null ? null : 'other';
    return (cause === 'guard' || cause === 'other') && ok && join.byId.get(c[0])?.deny ? 'rtk_hook' : cause;
  };
  const commands = new Map(), exits = new Map();
  for (const c of mine) {
    const r = commands.get(c[1]) || { head: c[1], calls: 0, failures: 0, cause: Object.fromEntries(CAUSES.map((k) => [k, 0])), exit: {}, rtk: ok ? 0 : null, bash: ok ? 0 : null };
    r.calls++;
    const cause = causeOf(c);
    if (cause) {
      r.failures++; r.cause[cause]++;
      if (num(c[3])) { r.exit[c[3]] = (r.exit[c[3]] || 0) + 1; exits.set(c[3], (exits.get(c[3]) || 0) + 1); }
    }
    if (ok && pathOf(c[0]) === 'rtk') r.rtk++;
    if (ok && pathOf(c[0]) === 'bash') r.bash++;
    commands.set(c[1], r);
  }
  const total = bashTotal(filtered);
  const paths = { rtk: { calls: 0, failures: 0 }, bash: { calls: 0, failures: 0 }, unmatched: { calls: 0, failures: 0 } };
  for (const c of fleet) { const p = paths[pathOf(c[0]) ?? 'unmatched']; p.calls++; if (causeOf(c)) p.failures++; }
  return {
    commands: [...commands.values()].sort((a, b) => b.calls - a.calls || a.head.localeCompare(b.head)),
    exit_codes: [...exits].sort((a, b) => b[1] - a[1] || a[0] - b[0]).map(([code, count]) => ({ code, count })),
    recorded: mine.length, unrecorded: total === null ? null : Math.max(0, total - mine.length),
    rtk: ok ? { state: 'ok', matched: fleet.filter((c) => join.byId.has(c[0])).length, unmatched: fleet.filter((c) => !join.byId.has(c[0])).length, duplicates: num(join.duplicates) ? join.duplicates : 0 }
      : { state: join ? (join.state === 'absent' ? 'absent' : 'error') : 'not-read', matched: null, unmatched: null, duplicates: null },
    fleet: ok ? paths : null,
  };
}
