#!/usr/bin/env node
/*
# standalone-cli: chief — lossless JSONL ledger telemetry ingester
*/
import { createHash } from 'node:crypto';
import { closeSync, existsSync, openSync, readFileSync, readSync, statSync } from 'node:fs';
import { acquireIngestLock, openTelemetryWriter } from './db.mjs';
import { readLogicalLedger, registeredLedger, registryPath } from '../observability/ledger-archive.mjs';

export const LEDGER_IDS = ['usage-records', 'eval-runs', 'hook-runs'];
const sha256 = value => createHash('sha256').update(value).digest('hex');
const num = v => (typeof v === 'number' && Number.isFinite(v) ? v : null);
const str = v => (typeof v === 'string' ? v.slice(0, 200) : null);
const key = v => (typeof v === 'string' ? v.slice(0, 4096) : null);
const tree = (v, depth = 0) => (num(v) !== null ? v : v && typeof v === 'object' && !Array.isArray(v) && depth < 3
  ? Object.fromEntries(Object.entries(v).slice(0, 50).map(([k, x]) => [k.slice(0, 100), tree(x, depth + 1)]).filter(([, x]) => x !== null && (typeof x !== 'object' || Object.keys(x).length)).sort(([a], [b]) => (a < b ? -1 : 1))) : null);
const day = v => (typeof v === 'string' && /^\d{4}-\d{2}-\d{2}/.test(v) ? v.slice(0, 10) : null);
const pick = (record, spec) => Object.fromEntries(Object.entries(spec).map(([key, f]) => [key, f(record[key])]));

const LEG_META = ['started_ts', 'leg', 'profile', 'launch_gap', 'tool_health', 'tool_failures'];
const LEG_CONFIG = ['digest_v', 'profile'];
const own = (record, keys) => (record && typeof record === 'object' && !Array.isArray(record)
  ? Object.fromEntries(keys.filter(k => record[k] !== undefined).map(k => [k, record[k]])) : {});

function bounded(v, cut, depth = 0) {
  if (v === null || typeof v === 'boolean') return v;
  if (typeof v === 'number') return Number.isFinite(v) ? v : null;
  if (typeof v === 'string') { cut.hit ||= v.length > 200; return v.slice(0, 200); }
  if (depth >= 6) { cut.hit = true; return null; }
  if (Array.isArray(v)) { cut.hit ||= v.length > 5000; return v.slice(0, 5000).map(x => bounded(x, cut, depth + 1)); }
  if (typeof v === 'object') {
    const entries = Object.entries(v).filter(([, x]) => x !== undefined);
    cut.hit ||= entries.length > 64;
    return Object.fromEntries(entries.slice(0, 64).map(([k, x]) => { cut.hit ||= k.length > 100; return [k.slice(0, 100), bounded(x, cut, depth + 1)]; }));
  }
  cut.hit = true;
  return null;
}

function legRow(record) {
  const cut = { hit: false };
  const text = v => (typeof v === 'string' ? bounded(v, cut) : null);
  const row = { eval: text(record.eval), run_id: text(record.run_id), status: text(record.status), ts: text(record.ts), lane: text(record.lane), model: text(record.model),
    config: bounded(own(record.config, LEG_CONFIG), cut), meta: bounded(own(record.meta, LEG_META), cut) };
  return { row, truncated: cut.hit };
}

/** Whitelisted, size-capped normalization: no transcript bodies or free text reach the store. */
export function normalize(ledgerId, record) {
  if (ledgerId === 'usage-records') {
    if (record.kind === 'phase-cost') {
      return { day: day(record.day), kind: 'phase-cost', data: pick(record, { session: key, parent: key, lane: str, class: str, model: str,
        phase: key, account: str, phase_rule: str, calls: num, in: num, out: num, cache_read: num, cc_5m: num, cc_1h: num, usd: num, mark: str }) };
    }
    if (typeof record.ticket === 'string') {
      return { day: day(record.day) ?? day(record.ts), kind: 'ticket', data: { ticket: key(record.ticket), kind: str(record.kind),
        usd: num(record.usd) ?? num(record.cost_usd), tokens: num(record.tokens) ?? num(record.est_total_tokens),
        totals: tree(record.totals) ?? {}, cr: tree({ rounds: record.cr?.rounds, est_tokens: record.cr?.est_tokens }) ?? {} } };
    }
    return { day: day(record.day) ?? day(record.ts), kind: str(record.kind) ?? 'other', data: {} };
  }
  if (ledgerId === 'eval-runs') {
    const metrics = Object.fromEntries(Object.entries(record.metrics && typeof record.metrics === 'object' ? record.metrics : {})
      .filter(([k, v]) => k.length <= 100 && (v === null || num(v) !== null)).sort(([a], [b]) => (a < b ? -1 : 1)).slice(0, 50));
    return { day: day(record.ts), kind: 'eval-run', data: { eval: key(record.eval), confighash: key(record.confighash) ?? '', status: str(record.status) ?? '',
      ts: str(record.ts), metrics, ...(record.eval === 'leg-trajectory' ? legRow(record) : {}) } };
  }
  const members = (Array.isArray(record.members) ? record.members : []).map(m => ({ member: str(m?.member) ?? '', outcome: str(m?.outcome) ?? '',
    elapsed: num(m?.elapsed) })).filter(m => m.member);
  return { day: day(record.ts), kind: 'hook-run', data: { event: str(record.event) ?? '', exit: num(record.exit), elapsed: num(record.elapsed),
    ts: str(record.ts), members } };
}

const bump = (map, key, make, apply) => { const row = map.get(key) ?? make(); apply(row); map.set(key, row); };

function rebuild(db, ledgerId) {
  const facts = db.prepare('SELECT ordinal,line_sha256,day,kind,data_json FROM jsonl_occurrence_facts WHERE ledger_id=? ORDER BY ordinal').all(ledgerId)
    .map(f => ({ ...f, data: JSON.parse(f.data_json) }));
  if (ledgerId === 'usage-records') {
    const phases = new Map(), tickets = new Map();
    for (const f of facts) {
      if (f.kind === 'phase-cost' && f.data.session !== null && f.data.phase !== null && f.day) phases.set(JSON.stringify([f.day, f.data.session, f.data.phase, f.data.account ?? 'unknown']), f);
      else if (f.kind === 'ticket') tickets.set(f.data.ticket, f);
    }
    for (const t of ['usage_phase_rollups', 'usage_daily_rollups', 'usage_ticket_rollups']) db.exec(`DELETE FROM ${t}`);
    const phase = db.prepare('INSERT INTO usage_phase_rollups VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)');
    const daily = new Map();
    const logins = new Map();
    for (const f of phases.values()) bump(logins, JSON.stringify([f.day, f.data.session, f.data.phase]), () => [], g => g.push(f));
    const MARKS = ['counted', 'derived', 'unpriced'];
    const rolled = new Map([...logins].map(([k, g]) => {
      if (g.length === 1) return [k, g[0]];
      const last = g.reduce((a, f) => (f.ordinal > a.ordinal ? f : a));
      const total = field => g.reduce((a, f) => a + (f.data[field] ?? 0), 0);
      const usd = g.every(f => f.data.usd === null) ? null : total('usd');
      const mark = g.map(f => f.data.mark).reduce((a, m) => (MARKS.indexOf(m) > MARKS.indexOf(a) ? m : a), 'counted');
      const model = [...new Set(g.flatMap(f => (f.data.model ?? '').split(',').filter(Boolean)))].sort().join(',');
      return [k, { ...last, data: { ...last.data, model, calls: total('calls'), in: total('in'), out: total('out'), cache_read: total('cache_read'), cc_5m: total('cc_5m'), cc_1h: total('cc_1h'), usd, mark } }];
    }));
    for (const key of [...rolled.keys()].sort()) {
      const { data: d, day: dd, ordinal } = rolled.get(key);
      phase.run(dd, d.session, d.phase, d.parent, d.lane, d.class, d.model, d.phase_rule, d.calls, d.in, d.out, d.cache_read, d.cc_5m, d.cc_1h, d.usd, d.mark, ordinal);
      bump(daily, JSON.stringify([dd, d.model ?? '', d.lane ?? '']), () => ({ phases: 0, unpriced: 0, calls: 0, tin: 0, tout: 0, cache: 0, usd: 0 }), r => {
        r.phases++; r.unpriced += d.usd === null || d.mark === 'unpriced' ? 1 : 0; r.calls += d.calls ?? 0; r.tin += d.in ?? 0; r.tout += d.out ?? 0; r.cache += d.cache_read ?? 0; r.usd += d.usd ?? 0;
      });
    }
    for (const [key, r] of daily) {
      const [dd, model, lane] = JSON.parse(key);
      db.prepare('INSERT INTO usage_daily_rollups VALUES (?,?,?,?,?,?,?,?,?,?)').run(dd, model, lane, r.phases, r.unpriced, r.calls, r.tin, r.tout, r.cache, r.usd);
    }
    for (const t of [...tickets.keys()].sort()) {
      const f = tickets.get(t);
      db.prepare('INSERT INTO usage_ticket_rollups VALUES (?,?,?,?,?,?,?,?,?)').run(t, f.day, f.data.kind, f.data.usd, f.data.tokens, JSON.stringify(f.data.totals ?? {}), JSON.stringify(f.data.cr ?? {}), f.ordinal, f.line_sha256);
    }
  } else if (ledgerId === 'eval-runs') {
    const groups = new Map();
    for (const f of facts) {
      if (!f.day || f.data.eval === null) continue;
      bump(groups, JSON.stringify([f.data.eval, f.data.confighash, f.day, f.data.status]), () => ({ runs: 0 }), r => {
        r.runs++; r.f = f;
      });
    }
    db.exec('DELETE FROM eval_run_rollups');
    for (const key of [...groups.keys()].sort()) {
      const { runs, f } = groups.get(key);
      db.prepare('INSERT INTO eval_run_rollups VALUES (?,?,?,?,?,?,?,?)').run(f.data.eval, f.data.confighash, f.day, f.data.status, runs, f.ordinal, f.data.ts, JSON.stringify(f.data.metrics));
    }
  } else {
    const daily = new Map(), incidents = new Map();
    for (const f of facts) {
      if (!f.day) continue;
      bump(daily, JSON.stringify([f.day, f.data.event]), () => ({ chains: 0, nonzero: 0, elapsed: 0 }), r => {
        r.chains++; r.nonzero += f.data.exit ? 1 : 0; r.elapsed += f.data.elapsed ?? 0;
      });
      for (const m of f.data.members) {
        if (m.outcome === 'allow') continue;
        bump(incidents, JSON.stringify([f.day, m.member, m.outcome]), () => ({ n: 0, ts: null }), r => { r.n++; r.ts = f.data.ts; });
      }
    }
    db.exec('DELETE FROM hook_daily_rollups; DELETE FROM hook_incident_rollups');
    for (const key of [...daily.keys()].sort()) {
      const [dd, event] = JSON.parse(key), r = daily.get(key);
      db.prepare('INSERT INTO hook_daily_rollups VALUES (?,?,?,?,?)').run(dd, event, r.chains, r.nonzero, r.elapsed);
    }
    for (const key of [...incidents.keys()].sort()) {
      const [dd, member, outcome] = JSON.parse(key), r = incidents.get(key);
      db.prepare('INSERT INTO hook_incident_rollups VALUES (?,?,?,?,?)').run(dd, member, outcome, r.n, r.ts);
    }
  }
}

function defaultRegistry() {
  return JSON.parse(readFileSync(new URL('../observability/ledgers.json', import.meta.url), 'utf8'));
}

function prefixHash(path, bytes) {
  const fd = openSync(path, 'r');
  try {
    const buffer = Buffer.alloc(Math.min(4096, bytes));
    const n = readSync(fd, buffer, 0, buffer.length, 0);
    return sha256(buffer.subarray(0, n));
  } finally { closeSync(fd); }
}

/** Drain one logical ledger; the source fence is released before this returns. */
function capture(ledgerId, { registry, env, cwd }) {
  if (!LEDGER_IDS.includes(ledgerId)) throw new Error(`unsupported telemetry ledger: ${ledgerId}`);
  const row = registry.ledgers.find(r => r.id === ledgerId);
  if (!row) throw new Error(`unregistered ledger: ${ledgerId}`);
  const options = { registry, id: ledgerId, writer: row.writer, env, cwd };
  const { path } = registeredLedger(options);
  const manifestFile = path + '.manifest.json';
  const before = existsSync(manifestFile) ? JSON.parse(readFileSync(manifestFile, 'utf8')) : null;
  const occurrences = [...readLogicalLedger(options)];
  const manifest = JSON.parse(readFileSync(manifestFile, 'utf8'));
  if (before && (before.ledger_uuid !== manifest.ledger_uuid || before.generation !== manifest.generation)) {
    throw new Error(`ledger ${ledgerId} rotated during ingest; retry`);
  }
  const hot = statSync(path);
  const prefix = prefixHash(path, Math.min(4096, manifest.hot.bytes));
  const after = JSON.parse(readFileSync(manifestFile, 'utf8'));
  if (after.ledger_uuid !== manifest.ledger_uuid || after.generation !== manifest.generation || after.hot.ino !== hot.ino) {
    throw new Error(`ledger ${ledgerId} rotated during ingest; retry`);
  }
  return { ledgerId, path, manifest, hot, prefix, occurrences };
}

/** Atomically commit occurrence facts, rebuilt rollups and the cursor for each ledger. */
export function ingestJsonl(env = process.env, { now = new Date(), registry = defaultRegistry(), ledgers, cwd = process.cwd(), onPhase = () => {} } = {}) {
  const explicit = Array.isArray(ledgers);
  const lock = acquireIngestLock(env);
  let db;
  try {
    const captured = [], skipped = [];
    for (const id of explicit ? ledgers : LEDGER_IDS) {
      try { captured.push(capture(id, { registry, env, cwd })); }
      catch (error) {
        const row = registry.ledgers.find(r => r.id === id);
        if (!explicit && error.code === 'ENOENT' && row && !existsSync(registryPath(row, env, cwd))) skipped.push(id); else throw error;
      }
    }
    db = openTelemetryWriter(env, { schema: 2 });
    const result = { skipped, ledgers: {} };
    db.exec('BEGIN IMMEDIATE');
    try {
      const insert = db.prepare('INSERT INTO jsonl_occurrence_facts VALUES (?,?,?,?,?,?,?,?,?)');
      const find = db.prepare('SELECT ledger_id,ordinal,line_sha256 FROM jsonl_occurrence_facts WHERE ledger_uuid=? AND origin_generation=? AND start_offset=?');
      for (const { ledgerId, path, manifest, hot, prefix, occurrences } of captured) {
        const other = db.prepare('SELECT 1 FROM jsonl_occurrence_facts WHERE ledger_id=? AND ledger_uuid<>? LIMIT 1').get(ledgerId, manifest.ledger_uuid);
        if (other) throw new Error(`ledger identity changed for ${ledgerId}; refusing to merge history`);
        let added = 0;
        for (const [ordinal, item] of occurrences.entries()) {
          const offset = Number(item.occurrenceId.slice(item.occurrenceId.lastIndexOf(':') + 1));
          const n = normalize(ledgerId, item.record);
          const line = sha256(JSON.stringify(item.record));
          const known = find.get(manifest.ledger_uuid, item.generationId, offset);
          if (known) {
            if (known.line_sha256 !== line || known.ordinal !== ordinal) throw new Error(`conflicting occurrence ${item.occurrenceId}`);
            continue;
          }
          insert.run(manifest.ledger_uuid, item.generationId, offset, ledgerId, ordinal, line, n.day, n.kind, JSON.stringify(n.data));
          added++;
        }
        rebuild(db, ledgerId);
        const stamp = now.toISOString();
        const cursor = [ledgerId, manifest.ledger_uuid, manifest.generation, hot.dev, hot.ino, manifest.hot.bytes,
          prefix, occurrences.length - 1, 1, path, stamp, stamp];
        db.prepare('INSERT INTO jsonl_ingest_cursors VALUES (?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(ledger_id) DO UPDATE SET ' +
          'ledger_uuid=excluded.ledger_uuid, manifest_generation=excluded.manifest_generation, dev=excluded.dev, ino=excluded.ino, ' +
          'byte_offset=excluded.byte_offset, prefix_sha256_4k=excluded.prefix_sha256_4k, last_ordinal=excluded.last_ordinal, ' +
          'complete=excluded.complete, source_path=excluded.source_path, updated_at=excluded.updated_at, ingested_at=excluded.ingested_at').run(...cursor);
        result.ledgers[ledgerId] = { added, total: occurrences.length };
      }
      onPhase('before-commit');
      db.exec('COMMIT');
    } catch (error) { db.exec('ROLLBACK'); throw error; }
    onPhase('after-commit');
    return result;
  } finally { try { db?.close(); } finally { lock.release(); } }
}
