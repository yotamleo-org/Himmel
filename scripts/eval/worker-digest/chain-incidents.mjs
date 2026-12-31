// Reader for the two hook-chain logs behind the Tool health page.
import { closeSync, createReadStream, existsSync, fstatSync, openSync, readdirSync, readFileSync, readSync, statSync } from 'node:fs';
import { open } from 'node:fs/promises';
import { homedir } from 'node:os';
import { basename, dirname, join } from 'node:path';
import { Worker } from 'node:worker_threads';
import { createGunzip, gunzipSync } from 'node:zlib';
import { RETENTION_DAYS, dayDiff, expandHookLogFiles, hookLogStem, listHookLogPieces, parseHookLogPiece, pieceOverlapsWindow } from '../../observability/hook-log-rotate.mjs';

export const CACHE_ENTRY_CAP = 256;
export const CACHE_BYTE_CAP = 128 * 1024 * 1024;
export const EVENT_CAP = 300;
export const MEMBER_EVENT_CAP = 20;
export const KINDS = ['rule', 'timeout', 'deadline', 'buffer', 'other'];
const MERGED_CAP = 4;
const SEEN_CAP = 4096;
const SCAN_CHUNK = 256 * 1024;
const READ_CHUNK = 8 * 1024 * 1024;
const YIELD_ROWS = 500;
const KIND_OF = { RULE: 'rule', ETIMEDOUT: 'timeout', ENTRY_DEADLINE: 'deadline', ENOBUFS: 'buffer' };
const NEVER_STARTED = new Set(['INTEGRITY', 'ENTRY_DEADLINE', 'SPAWN']);
const DENY_LINE_MAX_CODE_POINTS = 240;
const CALL_ID = /^[A-Za-z0-9_.:-]{1,128}$/;
const INVOCATION = /^[0-9a-f]{12}$/;
const MEMBER = /^[A-Za-z0-9_.-]{1,120}$/;
const REASON = /^[A-Za-z0-9_=.:-]{1,40}$/;
const TOOL = /^[A-Za-z0-9_.:-]{1,160}$/;
const SESSION = /^[A-Za-z0-9_.:-]{1,128}$/;
const AUDIT_KEYS = ['total', 'accepted', 'excluded_fixture', 'unverified', 'non_tool', 'malformed', 'duplicates', 'outside_window'];
// eslint-disable-next-line no-control-regex
const NOT_PRINTABLE = new RegExp('[\\u0000-\\u001f\\u007f-\\u009f' + String.fromCharCode(0x2028, 0x2029) + ']', 'g');
const nonNegative = (n) => typeof n === 'number' && Number.isFinite(n) && n >= 0;
const count = (n) => Number.isSafeInteger(n) && n >= 0;
const isObject = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);

function t3WorktreeLogDirs(home) {
  const root = join(home, '.t3', 'worktrees'), dirs = [];
  let unreadable = false;
  const subdirs = (dir) => {
    try { return readdirSync(dir, { withFileTypes: true }).filter((e) => e.isDirectory() || e.isSymbolicLink()).map((e) => join(dir, e.name)); } catch (e) { if (e?.code !== 'ENOENT') unreadable = true; return []; }
  };
  for (const project of subdirs(root)) {
    for (const dir of [project, ...subdirs(project)]) {
      const logs = join(dir, '.claude', 'logs');
      if (existsSync(logs)) dirs.push(logs);
    }
  }
  return { dirs, unreadable };
}

export function chainLogPaths(env, repoRoot, window) {
  const skipOverride = (env.RUN_HOOK_CHAIN_SKIP_LOG || '').trim();
  const runOverride = (env.RUN_HOOK_CHAIN_RUN_LOG || '').trim();
  const dirs = [];
  let worktreesUnreadable = false;
  if (repoRoot && (!skipOverride || !runOverride)) {
    dirs.push(join(repoRoot, '.claude', 'logs'));
    const worktrees = join(repoRoot, '.claude', 'worktrees');
    if (existsSync(worktrees)) {
      try {
        for (const name of readdirSync(worktrees)) {
          const dir = join(worktrees, name);
          try { if (statSync(dir).isDirectory()) dirs.push(join(dir, '.claude', 'logs')); } catch (e) { if (e?.code !== 'ENOENT') worktreesUnreadable = true; }
        }
      } catch { worktreesUnreadable = true; }
    }
    const t3 = t3WorktreeLogDirs(env.HOME || homedir());
    dirs.push(...t3.dirs); worktreesUnreadable ||= t3.unreadable;
  }
  const liveRuns = runOverride ? [runOverride] : dirs.map((d) => join(d, 'hook-runs.jsonl'));
  const run = window?.liveOnly
    ? liveRuns
    : [...new Set(liveRuns.flatMap((live) => expandHookLogFiles(live, window)))];
  return {
    skip: skipOverride ? [skipOverride] : dirs.map((d) => join(d, 'hook-chain-skips.jsonl')),
    run,
    worktreesUnreadable,
  };
}

function lineSplitter(take) {
  let carry = [];
  return {
    push(chunk) {
      const cut = chunk.lastIndexOf(10);
      if (cut < 0) { carry.push(Buffer.from(chunk)); return; }
      const head = chunk.subarray(0, cut);
      const whole = carry.length ? Buffer.concat([...carry, head]) : head;
      for (const line of whole.toString('utf8').split('\n')) take(line);
      carry = cut + 1 < chunk.length ? [Buffer.from(chunk.subarray(cut + 1))] : [];
    },
    end() { if (carry.length) take(Buffer.concat(carry).toString('utf8')); carry = []; },
  };
}

function eachLineSync(fd, take) {
  const chunk = Buffer.alloc(READ_CHUNK), lines = lineSplitter(take);
  let pos = 0, n;
  while ((n = readSync(fd, chunk, 0, READ_CHUNK, pos)) > 0) { pos += n; lines.push(chunk.subarray(0, n)); }
  lines.end();
}

const GZIP_INLINE_CAP = 16 * 1024 * 1024;
const GUNZIP_WORKER = `
const { createReadStream } = require('node:fs');
const { createGunzip } = require('node:zlib');
const { workerData } = require('node:worker_threads');
const { file, control, data } = workerData;
const signal = (v) => { Atomics.store(control, 0, v); Atomics.notify(control, 0); };
(async () => {
  const src = createReadStream(file);
  const gz = createGunzip();
  src.on('error', (e) => gz.destroy(e));
  src.pipe(gz);
  for await (const chunk of gz) {
    for (let i = 0; i < chunk.length; i += data.length) {
      const slice = chunk.subarray(i, i + data.length);
      data.set(slice);
      signal(slice.length);
      while (Atomics.load(control, 0) === slice.length && !Atomics.load(control, 1)) {
        Atomics.wait(control, 0, slice.length);
      }
      if (Atomics.load(control, 1)) { gz.destroy(); src.destroy(); return; }
    }
  }
  signal(-1);
})().catch(() => signal(-2));
`;

function eachGzipLineSync(file, take) {
  const lines = lineSplitter(take);
  const control = new Int32Array(new SharedArrayBuffer(8));
  const data = new Uint8Array(new SharedArrayBuffer(SCAN_CHUNK));
  const worker = new Worker(GUNZIP_WORKER, { eval: true, workerData: { file, control, data } });
  try {
    for (;;) {
      while (Atomics.load(control, 0) === 0) Atomics.wait(control, 0, 0);
      const size = Atomics.load(control, 0);
      if (size === -1) break;
      if (size < 0) throw new Error('gzip stream failed');
      lines.push(Buffer.from(data.subarray(0, size)));
      Atomics.store(control, 0, 0);
      Atomics.notify(control, 0);
    }
    lines.end();
  } finally {
    Atomics.store(control, 1, 1);
    Atomics.notify(control, 0);
    worker.terminate();
  }
}

export function eachLineOfFileSync(file, take) {
  const fd = openSync(file, 'r');
  if (!file.endsWith('.gz')) {
    try { eachLineSync(fd, take); } finally { closeSync(fd); }
    return;
  }
  let size;
  let inlineBuf = null;
  try {
    size = fstatSync(fd).size;
    if (size < GZIP_INLINE_CAP) inlineBuf = readFileSync(fd);
  } finally {
    closeSync(fd);
  }
  if (inlineBuf !== null) {
    const lines = lineSplitter(take);
    lines.push(gunzipSync(inlineBuf));
    lines.end();
    return;
  }
  eachGzipLineSync(file, take);
}

const sourceState = (readable, unreadable) => (unreadable ? 'error' : readable ? 'ok' : 'absent');

function denyRow(r, firstDay, lastDay) {
  if (!(isObject(r) && r.origin === 'production' && typeof r.callId === 'string' && Array.isArray(r.members) && typeof r.ts === 'string')) return null;
  const day = r.ts.slice(0, 10);
  if (!day || (firstDay && day < firstDay) || (lastDay && day > lastDay)) return null;
  const members = r.members.filter((m) => m && m.outcome === 'deny' && typeof m.member === 'string').map((m) => m.member);
  return members.length ? { ts: r.ts, callId: r.callId, session: r.session, tool: r.tool, members } : null;
}

const fullDenyRow = ({ members, ...row }) => ({ ...row, origin: 'production', members: members.map((member) => ({ member, outcome: 'deny' })) });

export function readDenyRows(files, { firstDay = null, lastDay = null } = {}) {
  const rows = [];
  let unreadable = 0, readable = 0;
  const take = (text) => {
    if (!text.includes('"deny"')) return;
    let r; try { r = JSON.parse(text); } catch { return; }
    const day = typeof r?.ts === 'string' ? r.ts.slice(0, 10) : null;
    if (day && (!firstDay || day >= firstDay) && (!lastDay || day <= lastDay)) rows.push(r);
  };
  const expanded = [...new Set(files.flatMap((file) => expandHookLogFiles(file, { firstDay, lastDay })))];
  for (const file of expanded) {
    try { eachLineOfFileSync(file, take); readable++; } catch (e) { if (e?.code !== 'ENOENT') unreadable++; }
  }
  return { rows, unreadable, readable };
}

export function readChainLogs(env = process.env, repoRoot = null, { firstDay = null, lastDay = null } = {}) {
  const paths = chainLogPaths(env, repoRoot, { firstDay, lastDay });
  const tally = createTally(firstDay, lastDay), denyRows = [];
  const source = (name) => {
    let malformed = 0, readable = 0, unreadable = 0;
    const take = (line) => {
      if (!line.trim()) return;
      let r; try { r = JSON.parse(line); } catch { malformed++; return; }
      tally.add(name, r);
      const denied = name === 'run' ? denyRow(r, firstDay, lastDay) : null;
      if (denied) denyRows.push(fullDenyRow(denied));
    };
    for (const file of paths[name]) {
      try { eachLineOfFileSync(file, take); readable++; } catch (e) { if (e?.code !== 'ENOENT') unreadable++; }
    }
    return { state: sourceState(readable, unreadable), rows: [], malformed, truncated: false, files: readable };
  };
  const skip = source('skip'), run = source('run');
  run.rows = denyRows;
  return { skip, run, worktreesUnreadable: paths.worktreesUnreadable, tally: tally.finish() };
}

const dayOf = (ms) => new Date(ms).toISOString().slice(0, 10);

export function chainWindow(query = new URLSearchParams(), now = Date.now()) {
  const utcDay = (t) => (Number.isFinite(t) && Math.abs(t) <= 8640000000000000 ? dayOf(t) : null);
  const days = query.get('days') === '30' ? 30 : 7, since = query.get('since');
  const lastDay = utcDay(now);
  return { firstDay: since ? utcDay(Date.parse(since)) : utcDay(Date.parse(lastDay) - (days - 1) * 86400000), lastDay };
}

function skipIdentity(r) {
  const ok = (r.action === 'deny' || r.action === 'skip') && MEMBER.test(r.member ?? '') && REASON.test(r.reason ?? '')
    && SESSION.test(r.sessionId ?? '') && CALL_ID.test(r.callId ?? '') && INVOCATION.test(r.invocation ?? '') && count(r.occurrence);
  return ok ? `${r.callId}\0${r.invocation}\0${r.member}\0${r.occurrence}` : null;
}

function runMembersValid(members) {
  return Array.isArray(members) && members.every((m) => isObject(m) && MEMBER.test(m.member ?? '') && count(m.occurrence)
    && ['allow', 'deny', 'skip', 'error'].includes(m.outcome) && (m.reason == null || REASON.test(m.reason)));
}

function runIdentity(r) {
  const ok = r.v === 1 && SESSION.test(r.session ?? '') && CALL_ID.test(r.callId ?? '') && INVOCATION.test(r.invocation ?? '') && runMembersValid(r.members);
  return ok ? `${r.session}\0${r.callId}\0${r.invocation}` : null;
}

const nonToolRow = (r) => typeof r.event === 'string' && !/ToolUse|Permission/.test(r.event);

const clipLine = (v) => {
  if (typeof v !== 'string') return null;
  const line = v.replace(NOT_PRINTABLE, ' ').trim();
  return line ? Array.from(line).slice(0, DENY_LINE_MAX_CODE_POINTS).join('') : null;
};

function makeEvent(ts, base, entry) {
  const reason = entry.reason ?? 'RULE';
  const elapsed = nonNegative(entry.elapsed) ? entry.elapsed : null, budget = nonNegative(entry.budget) ? entry.budget : null;
  const notStarted = NEVER_STARTED.has(reason);
  return {
    ts, outcome: entry.outcome, reason, kind: KIND_OF[reason] ?? 'other', member: base.member, occurrence: base.occurrence,
    tool: TOOL.test(base.tool ?? '') ? base.tool : null, session: base.session, call_id: base.callId, invocation: base.invocation,
    deny_line: entry.outcome === 'deny' ? clipLine(entry.denyLine) : null, elapsed_ms: elapsed, budget_ms: budget, not_started: notStarted,
    ratio: elapsed !== null && budget !== null && budget > 0 && !notStarted ? elapsed / budget : null,
  };
}

const blankMember = (member) => ({ member, denials: 0, skips: 0, by_reason: Object.fromEntries(KINDS.map((k) => [k, 0])), runs: 0, errors: 0, run_ms: 0, max_ms: 0, events: [] });

function classifyRow(name, r, firstDay, lastDay) {
  const ms = isObject(r) ? Date.parse(r.ts) : NaN;
  if (!isObject(r) || !Number.isFinite(ms) || Math.abs(ms) > 8640000000000000) return { as: 'malformed', start: null };
  const day = dayOf(ms);
  const start = name === 'run' && r.origin === 'production' && !nonToolRow(r) && runIdentity(r) !== null ? ms : null;
  if ((firstDay && day < firstDay) || (lastDay && day > lastDay)) return { as: 'outside_window', start };
  if (r.origin === 'test') return { as: 'excluded_fixture', start };
  if (r.origin !== 'production') return { as: 'unverified', start };
  if (nonToolRow(r)) return { as: 'non_tool', start };
  const identity = name === 'skip' ? skipIdentity(r) : runIdentity(r);
  return identity === null ? { as: 'unverified', start } : { as: 'accepted', start, ms, identity };
}

const earliest = (a, b) => (a === null || (b !== null && b < a) ? b : a);

function createTally(firstDay, lastDay) {
  const audit = Object.fromEntries(AUDIT_KEYS.map((k) => [k, 0]));
  const events = new Map(), members = new Map(), seen = new Set(), hookMs = new Map();
  let invocations = 0, joined = 0, runStart = null;
  const member = (name) => { if (!members.has(name)) members.set(name, blankMember(name)); return members.get(name); };
  const addEvent = (ts, base, entry) => {
    const ev = makeEvent(ts, base, entry), key = `${base.callId}\0${base.invocation}\0${base.member}\0${base.occurrence}`, prev = events.get(key);
    if (!prev) { events.set(key, ev); return; }
    joined++;
    if (!prev.deny_line && ev.deny_line) prev.deny_line = ev.deny_line;
  };
  const add = (name, r) => {
    audit.total++;
    const c = classifyRow(name, r, firstDay, lastDay);
    runStart = earliest(runStart, c.start);
    if (c.as !== 'accepted') { audit[c.as]++; return; }
    const dedupe = `${name}\0${c.identity}`;
    if (seen.has(dedupe)) { audit.duplicates++; return; }
    seen.add(dedupe); audit.accepted++;
    const ts = new Date(c.ms).toISOString();
    if (name === 'skip') {
      addEvent(ts, { member: r.member, occurrence: r.occurrence, tool: r.tool, session: r.sessionId, callId: r.callId, invocation: r.invocation },
        { outcome: r.action, reason: r.reason, elapsed: r.elapsed, budget: r.budget, denyLine: r.denyLine });
      return;
    }
    invocations++;
    if (nonNegative(r.elapsed) && TOOL.test(r.tool ?? '')) { if (!hookMs.has(r.tool)) hookMs.set(r.tool, []); hookMs.get(r.tool).push(r.elapsed); }
    for (const m of r.members) {
      const stats = member(m.member);
      if (!NEVER_STARTED.has(m.reason)) {
        stats.runs++;
        if (m.outcome === 'error') stats.errors++;
        if (nonNegative(m.elapsed)) { stats.run_ms += m.elapsed; stats.max_ms = Math.max(stats.max_ms, m.elapsed); }
      }
      if (m.outcome === 'deny' || m.outcome === 'skip') {
        addEvent(ts, { member: m.member, occurrence: m.occurrence, tool: r.tool, session: r.session, callId: r.callId, invocation: r.invocation }, m);
      }
    }
  };
  const addCounted = (counts, start) => {
    for (const [k, n] of Object.entries(counts)) { audit[k] += n; audit.total += n; }
    runStart = earliest(runStart, start);
  };
  const finish = () => {
    const list = [...events.values()].sort((a, b) => (a.ts < b.ts ? 1 : a.ts > b.ts ? -1 : 0));
    const byReason = Object.fromEntries(KINDS.map((k) => [k, 0]));
    const byAction = { deny: 0, skip: 0 };
    for (const ev of list) {
      byReason[ev.kind]++; byAction[ev.outcome]++;
      const m = member(ev.member);
      m.by_reason[ev.kind]++; if (ev.outcome === 'deny') m.denials++; else m.skips++;
      if (m.events.length < MEMBER_EVENT_CAP) m.events.push(ev);
    }
    const nearest = (xs, p) => xs[Math.ceil(p * xs.length) - 1];
    const hookByTool = Object.fromEntries([...hookMs].map(([tool, xs]) => { xs.sort((a, b) => a - b); return [tool, { n: xs.length, p50_ms: nearest(xs, 0.5), p95_ms: nearest(xs, 0.95) }]; }));
    return { firstDay, lastDay, audit, list, byReason, byAction, members, hookByTool, invocations, joined, runStart };
  };
  return { add, addCounted, finish };
}

export function rollupChain(chain, { firstDay = null, lastDay = null, refused = null, eventCap = EVENT_CAP } = {}) {
  if (!isObject(chain)) return { state: 'not-read' };
  const sources = {};
  for (const name of ['skip', 'run']) {
    const s = isObject(chain[name]) ? chain[name] : { state: 'absent' };
    sources[name] = { state: s.state === 'ok' || s.state === 'error' ? s.state : 'absent', rows: Array.isArray(s.rows) ? s.rows : [], malformed: count(s.malformed) ? s.malformed : 0, truncated: s.truncated === true, files: count(s.files) ? s.files : null, missing: count(s.missing) ? s.missing : 0, stale: count(s.stale) ? s.stale : 0 };
  }
  let tally = chain.tally;
  if (tally && (tally.firstDay !== firstDay || tally.lastDay !== lastDay)) throw new Error('chain tally was built for another day window');
  if (!tally) {
    const t = createTally(firstDay, lastDay);
    for (const name of ['skip', 'run']) for (const r of sources[name].rows) t.add(name, r);
    tally = t.finish();
  }
  const { list, byReason, byAction, members, joined, invocations, runStart } = tally;
  const audit = { ...tally.audit };
  const unparsed = sources.skip.malformed + sources.run.malformed;
  audit.total += unparsed; audit.malformed += unparsed;

  const ruleKnown = sources.run.state === 'ok', infraKnown = sources.skip.state === 'ok' || sources.run.state === 'ok';
  const infra = byReason.timeout + byReason.deadline + byReason.buffer + byReason.other;
  const usable = sources.skip.state === 'ok' || sources.run.state === 'ok';
  const worktreesUnreadable = chain.worktreesUnreadable === true;
  const lost = sources.skip.missing + sources.skip.stale + sources.run.missing + sources.run.stale;
  const complete = sources.skip.state === 'ok' && sources.run.state === 'ok' && audit.unverified === 0 && audit.malformed === 0 && !sources.skip.truncated && !sources.run.truncated && !worktreesUnreadable && lost === 0;
  const state = !usable ? (sources.skip.state === 'error' || sources.run.state === 'error' ? 'error' : 'absent') : complete ? 'ok' : 'partial';
  const unknown = (n, known) => known ? n : null;
  const reasonView = (r) => ({ ...r, rule: unknown(r.rule, ruleKnown), timeout: unknown(r.timeout, infraKnown), deadline: unknown(r.deadline, infraKnown), buffer: unknown(r.buffer, infraKnown), other: unknown(r.other, ruleKnown) });
  const runLogStart = runStart === null ? null : new Date(runStart).toISOString();
  const gaps = {};
  if (ruleKnown && refused instanceof Map) {
    for (const [name, rows] of refused) {
      const denies = list.filter((ev) => ev.member === name && ev.outcome === 'deny');
      const keyOf = (session, id) => `${session}\0${id}`;
      const kindOf = new Map();
      for (const ev of denies) { const k = keyOf(ev.session, ev.call_id); if (!kindOf.has(k)) kindOf.set(k, ev.kind); }
      const used = new Set(), byReason = Object.fromEntries(KINDS.map((k) => [k, 0]));
      let total = 0, withReason = 0, before = 0, notJoinable = 0;
      for (const row of rows) {
        const want = count(row.count) ? row.count : 0, session = typeof row.session === 'string' && row.session ? row.session : null;
        const ids = session && Array.isArray(row.ids) ? [...new Set(row.ids.filter((id) => typeof id === 'string'))] : [];
        let reasoned = 0;
        for (const id of ids) {
          const k = keyOf(session, id);
          if (reasoned >= want || used.has(k) || !kindOf.has(k)) continue;
          used.add(k); reasoned++; byReason[kindOf.get(k)]++;
        }
        const rest = want - reasoned;
        if (runStart !== null && Number.isFinite(row.last) && row.last < runStart) before += rest;
        else notJoinable += Math.min(rest, Math.max(0, want - ids.length));
        total += want; withReason += reasoned;
      }
      gaps[name] = { refused: total, with_reason: withReason, by_reason: byReason, before_reasons_logged: before, not_joinable: notJoinable,
        not_established: total - withReason - before - notJoinable,
        unmatched_chain: denies.filter((ev) => !used.has(keyOf(ev.session, ev.call_id))).length, run_log_start: runLogStart };
    }
  }
  return {
    state, gaps, run_log_start: runLogStart, hook_ms_by_tool: ruleKnown ? tally.hookByTool : null,
    sources: Object.fromEntries(Object.entries(sources).map(([k, s]) => [k, { state: s.state, files: s.files, malformed: s.malformed, truncated: s.truncated, ...(s.missing ? { missing: s.missing } : {}), ...(s.stale ? { stale: s.stale } : {}) }])),
    audit, joined, rule_known: ruleKnown, infra_known: infraKnown, worktrees_unreadable: worktreesUnreadable,
    by_reason: reasonView(byReason), by_action: ruleKnown ? { ...byAction } : { deny: null, skip: null },
    infra: unknown(infra, ruleKnown), denials: unknown(byAction.deny, ruleKnown),
    invocations: unknown(invocations, ruleKnown),
    events: list.slice(0, eventCap), events_total: list.length,
    members: Object.fromEntries([...members].map(([k, m]) => [k, { ...m, by_reason: reasonView(m.by_reason), runs: unknown(m.runs, ruleKnown), errors: unknown(m.errors, ruleKnown), run_ms: unknown(m.run_ms, ruleKnown), max_ms: unknown(m.max_ms, ruleKnown) }])),
  };
}

export function denyLinesByCall(chain) {
  const lines = new Map();
  for (const ev of rollupChain(chain, { eventCap: Infinity }).events ?? []) {
    const key = `${ev.call_id}\0${ev.member}`;
    if (ev.outcome === 'deny' && ev.deny_line && !lines.has(key)) lines.set(key, ev.deny_line);
  }
  return (callId, member) => lines.get(`${callId}\0${member}`) ?? null;
}

export const memberOfGuardClass = (cls) => typeof cls === 'string' && cls.startsWith('denied/') ? `${cls.slice(7)}.sh` : null;

const nextTurn = () => new Promise((resolve) => setImmediate(resolve));
const identityOf = (st) => `${st.dev}:${st.ino}:${st.size}:${st.mtimeMs}:${st.ctimeMs}`;

function packer() {
  const parts = [];
  let lines = [];
  const flush = () => { if (lines.length) parts.push(Buffer.from(`${lines.join('\n')}\n`)); lines = []; };
  return {
    push(row) { lines.push(JSON.stringify(row)); if (lines.length === YIELD_ROWS) flush(); },
    done() { flush(); return Buffer.concat(parts); },
  };
}

function createFileScanner(name, { firstDay, lastDay }) {
  const names = new Map(), rows = packer(), denies = packer();
  const counted = { malformed: 0, outside_window: 0, excluded_fixture: 0, unverified: 0, non_tool: 0 };
  let unparsed = 0, start = null;
  const nameId = (n) => { if (!names.has(n)) names.set(n, names.size); return names.get(n); };
  const lines = lineSplitter((line) => {
    if (!line.trim()) return;
    let r; try { r = JSON.parse(line); } catch { unparsed++; return; }
    const denied = name === 'run' ? denyRow(r, firstDay, lastDay) : null;
    if (denied) denies.push([denied.ts, denied.callId, denied.session, denied.tool, denied.members.map(nameId)]);
    const c = classifyRow(name, r, firstDay, lastDay);
    start = earliest(start, c.start);
    if (c.as !== 'accepted') { counted[c.as]++; return; }
    rows.push(name === 'skip'
      ? [r.ts, r.action, r.member, r.reason, r.sessionId, r.callId, r.invocation, r.occurrence, r.tool, r.elapsed, r.budget, r.denyLine]
      : [r.ts, r.session, r.callId, r.invocation, r.tool, r.elapsed, r.members.map((m) => [nameId(m.member), m.occurrence, m.outcome, m.reason, m.elapsed, m.budget, m.outcome === 'deny' ? m.denyLine : null])]);
  });
  return {
    lines,
    finish(short) {
      lines.end();
      const out = { name, names: [...names.keys()], rows: rows.done(), denies: denies.done(), unparsed, counted, start, short };
      out.bytes = 1024 + out.rows.length + out.denies.length + out.names.reduce((n, x) => n + 2 * x.length, 0);
      return out;
    },
  };
}

async function scanFile(handle, size, name, window) {
  const scanner = createFileScanner(name, window);
  const chunk = Buffer.allocUnsafe(SCAN_CHUNK);
  let pos = 0;
  while (pos < size) {
    const { bytesRead } = await handle.read(chunk, 0, Math.min(SCAN_CHUNK, size - pos), pos);
    if (bytesRead === 0) break;
    pos += bytesRead;
    scanner.lines.push(chunk.subarray(0, bytesRead));
    await nextTurn();
  }
  return scanner.finish(pos < size);
}

async function scanGzipFile(file, name, window) {
  const scanner = createFileScanner(name, window);
  const src = createReadStream(file, { highWaterMark: SCAN_CHUNK });
  const gz = createGunzip();
  src.on('error', (err) => gz.destroy(err));
  src.pipe(gz);
  for await (const chunk of gz) {
    scanner.lines.push(chunk);
    await nextTurn();
  }
  return scanner.finish(false);
}

async function eachPacked(buf, take) {
  let at = 0, n = 0;
  while (at < buf.length) {
    const end = buf.indexOf(10, at);
    take(JSON.parse(buf.toString('utf8', at, end)));
    at = end + 1;
    if (++n % YIELD_ROWS === 0) await nextTurn();
  }
}

function unpackRow({ name, names }, a) {
  if (name === 'skip') {
    const [ts, action, member, reason, sessionId, callId, invocation, occurrence, tool, elapsed, budget, denyLine] = a;
    return { ts, origin: 'production', action, member, reason, sessionId, callId, invocation, occurrence, tool, elapsed, budget, denyLine };
  }
  const [ts, session, callId, invocation, tool, elapsed, members] = a;
  return { ts, origin: 'production', v: 1, session, callId, invocation, tool, elapsed,
    members: members.map(([id, occurrence, outcome, reason, ms, budget, denyLine]) => ({ member: names[id], occurrence, outcome, reason, elapsed: ms, budget, denyLine })) };
}

export function createChainReader({ maxEntries = CACHE_ENTRY_CAP, maxBytes = CACHE_BYTE_CAP } = {}) {
  const cache = new Map(), flights = new Map(), merged = new Map(), mergedFlights = new Map(), seenPaths = new Map();
  let bytes = 0, scans = 0;

  const drop = (slot) => { const e = cache.get(slot); if (e) { bytes -= e.summary.bytes; cache.delete(slot); } };
  const keep = (slot, identity, summary) => {
    drop(slot);
    if (summary.short || summary.bytes > maxBytes) return;
    cache.set(slot, { identity, summary }); bytes += summary.bytes;
    while (cache.size > maxEntries || bytes > maxBytes) drop(cache.keys().next().value);
  };

  async function summaryOf({ file, identity }, name, window) {
    const slot = `${name}\0${window.firstDay}\0${window.lastDay}\0${file}`;
    const hit = cache.get(slot);
    if (hit?.identity === identity) { cache.delete(slot); cache.set(slot, hit); return hit.summary; }
    const key = `${slot}\0${identity}`;
    let flight = flights.get(key);
    if (!flight) {
      flight = (async () => {
        let handle;
        try {
          handle = await open(file, 'r');
          const st = await handle.stat();
          scans++;
          let summary;
          if (file.endsWith('.gz')) {
            await handle.close();
            handle = null;
            summary = await scanGzipFile(file, name, window);
          } else {
            summary = await scanFile(handle, st.size, name, window);
          }
          keep(slot, identityOf(st), summary);
          return summary;
        } catch (e) { return e?.code === 'ENOENT' ? { gone: true } : { error: true }; } finally { await handle?.close(); }
      })().finally(() => flights.delete(key));
      flights.set(key, flight);
    }
    return flight;
  }

  function runAbsence(file, stemByDir, present, span, refDay) {
    const dir = dirname(file);
    const stem = stemByDir.get(dir) ?? 'hook-runs';
    const piece = parseHookLogPiece(basename(file), stem);
    if (piece) {
      if (!pieceOverlapsWindow(piece, span.firstDay, span.lastDay)) return 'outside';
      if (!piece.compressed && (present.has(`${file}.gz`) || existsSync(`${file}.gz`))) return 'retired';
      if (piece.compressed && (present.has(file.slice(0, -3)) || existsSync(file.slice(0, -3)))) return 'retired';
      if (dayDiff(piece.lastDay, refDay) > RETENTION_DAYS) return 'retired';
      return 'missing';
    }
    return listHookLogPieces(file).length > 0 ? 'retired' : 'missing';
  }

  async function merge(files, missing, worktreesUnreadable, window) {
    const tally = createTally(window.firstDay, window.lastDay);
    const sources = {}, denyRows = [];
    let cacheable = true;
    let runRotated = false;
    for (const name of ['skip', 'run']) {
      const out = { rows: [], malformed: 0, truncated: false, files: 0, missing: missing[name], stale: 0 };
      let unreadable = 0;
      for (const f of files[name]) {
        if (f.identity === null) { unreadable++; continue; }
        const s = await summaryOf(f, name, window);
        if (s.gone) {
          if (name === 'run' && (existsSync(`${f.file}.gz`) || listHookLogPieces(f.file).length > 0)) runRotated = true;
          out.missing++;
          cacheable = false;
          continue;
        }
        if (s.error) { unreadable++; cacheable = false; continue; }
        if (s.short) { out.stale++; cacheable = false; }
        out.files++; out.malformed += s.unparsed;
        tally.addCounted(s.counted, s.start);
        await eachPacked(s.rows, (a) => tally.add(name, unpackRow(s, a)));
        if (name === 'run') await eachPacked(s.denies, ([ts, callId, session, tool, ids]) => denyRows.push(fullDenyRow({ ts, callId, session, tool, members: ids.map((id) => s.names[id]) })));
      }
      sources[name] = { state: sourceState(out.files, unreadable), ...out };
    }
    sources.run.rows = denyRows;
    await nextTurn();
    return { chain: { ...sources, worktreesUnreadable, tally: tally.finish() }, cacheable, runRotated };
  }

  async function read(env = process.env, repoRoot = null, window = {}, attempt = 0) {
    const span = { firstDay: window.firstDay ?? null, lastDay: window.lastDay ?? null };
    const live = chainLogPaths(env, repoRoot, { liveOnly: true });
    const stemByDir = new Map(live.run.map((f) => [dirname(f), hookLogStem(f)]));
    const paths = chainLogPaths(env, repoRoot, span);
    const scope = JSON.stringify([repoRoot, env.HOME, env.RUN_HOOK_CHAIN_SKIP_LOG, env.RUN_HOOK_CHAIN_RUN_LOG]);
    if (!seenPaths.has(scope)) seenPaths.set(scope, new Map());
    const seen = seenPaths.get(scope);
    const files = { skip: [], run: [] }, missing = { skip: 0, run: 0 }, present = new Set();
    let refDay = span.lastDay ?? dayOf(Date.now());
    for (const name of ['skip', 'run']) {
      for (const file of paths[name]) {
        let identity = null;
        try { identity = identityOf(statSync(file)); } catch (e) { if (e?.code === 'ENOENT') continue; }
        present.add(file); files[name].push({ file, identity });
        seen.delete(file); seen.set(file, name);
        if (name === 'run') {
          const piece = parseHookLogPiece(basename(file), stemByDir.get(dirname(file)) ?? 'hook-runs');
          if (piece && piece.lastDay > refDay) refDay = piece.lastDay;
        }
      }
    }
    while (seen.size > SEEN_CAP) seen.delete(seen.keys().next().value);
    const retired = [];
    for (const [file, name] of seen) {
      if (present.has(file)) continue;
      if (name === 'run') {
        const why = runAbsence(file, stemByDir, present, span, refDay);
        if (why === 'retired') { retired.push(file); continue; }
        if (why === 'outside') continue;
      }
      missing[name]++;
    }
    for (const file of retired) seen.delete(file);
    const slot = `${scope}\0${span.firstDay}\0${span.lastDay}`;
    const fingerprint = JSON.stringify([files, missing, paths.worktreesUnreadable]);
    const hit = merged.get(slot);
    if (hit?.fingerprint === fingerprint) return hit.chain;
    const key = `${slot}\0${fingerprint}`;
    let flight = mergedFlights.get(key);
    if (!flight) {
      flight = merge(files, missing, paths.worktreesUnreadable, span).then(({ chain, cacheable, runRotated }) => {
        merged.delete(slot);
        if (cacheable) merged.set(slot, { fingerprint, chain });
        while (merged.size > MERGED_CAP) merged.delete(merged.keys().next().value);
        return { chain, runRotated };
      }).finally(() => mergedFlights.delete(key));
      mergedFlights.set(key, flight);
    }
    const { chain, runRotated } = await flight;
    if (runRotated && attempt === 0) return read(env, repoRoot, window, 1);
    return chain;
  }

  return { read, stats: () => ({ entries: cache.size, bytes, scans, maxEntries, maxBytes }) };
}

export const readChainLogsAsync = createChainReader().read;
