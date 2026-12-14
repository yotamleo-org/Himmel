#!/usr/bin/env node
/*
# standalone-cli: chief — lossless JSONL ledger telemetry ingester
*/
import { createHash } from 'node:crypto';
import { existsSync, mkdirSync, readFileSync, readSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { acquireIngestLock, openTelemetryWriter } from './db.mjs';
import { snapshotLedger, registryPath } from '../observability/ledger-archive.mjs';
import { telemetryPath } from './read.mjs';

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

/** Facts written before schema 004 count as version 1. Bump when normalize() changes what a row stores. */
export const NORMALIZE_VERSION = 2;
const MiB = 1024 ** 2;
const BATCH_ROWS = 10_000, BATCH_BYTES = 64 * MiB, MAX_LINE = 64 * MiB, SEGMENT = 4 * MiB, AUDIT_BUDGET = 256 * MiB, PREFIX = 4096;

const DAY_ROWS = 'SELECT ordinal,data_json FROM jsonl_occurrence_facts WHERE ledger_id=? AND day=?';
/** `+ordinal` keeps the planner on the key indexes instead of walking (ledger_id, ordinal). */
export const ROLLUP_SQL = {
  phaseDay: `${DAY_ROWS} AND kind='phase-cost' AND json_extract(data_json,'$.session') IS NOT NULL AND json_extract(data_json,'$.phase') IS NOT NULL
    ORDER BY json_extract(data_json,'$.session'), json_extract(data_json,'$.phase'), +ordinal`,
  evalDay: `${DAY_ROWS} AND json_extract(data_json,'$.eval') IS NOT NULL
    ORDER BY json_extract(data_json,'$.eval'), json_extract(data_json,'$.confighash'), json_extract(data_json,'$.status'), +ordinal`,
  hookDay: `${DAY_ROWS} ORDER BY +ordinal`,
  ticket: `SELECT ordinal,line_sha256,day,data_json FROM jsonl_occurrence_facts
    WHERE ledger_id=? AND kind='ticket' AND json_extract(data_json,'$.ticket')=? ORDER BY +ordinal DESC LIMIT 1`,
};

const bump = (map, key, make, apply) => { const row = map.get(key) ?? make(); apply(row); map.set(key, row); };

/** Stream key-ordered rows and emit once per run of equal keys, holding one group in memory. */
function grouped(rows, keyOf, start, step, emit) {
  let current, group;
  for (const row of rows) {
    const data = JSON.parse(row.data_json), next = JSON.stringify(keyOf(data));
    if (next !== current) {
      if (group) emit(group);
      current = next;
      group = start();
    }
    step(group, data, row.ordinal);
  }
  if (group) emit(group);
}

const MARKS = ['counted', 'derived', 'unpriced'];
/** One phase rollup from the newest row of each login. */
function phaseRow(accounts) {
  const g = [...accounts.values()];
  if (g.length === 1) return g[0];
  const last = g.reduce((a, f) => (f.ordinal > a.ordinal ? f : a));
  const total = field => g.reduce((a, f) => a + (f.data[field] ?? 0), 0);
  const usd = g.every(f => f.data.usd === null) ? null : total('usd');
  const mark = g.map(f => f.data.mark).reduce((a, m) => (MARKS.indexOf(m) > MARKS.indexOf(a) ? m : a), 'counted');
  const model = [...new Set(g.flatMap(f => (f.data.model ?? '').split(',').filter(Boolean)))].sort().join(',');
  return { ordinal: last.ordinal, data: { ...last.data, model, calls: total('calls'), in: total('in'), out: total('out'), cache_read: total('cache_read'), cc_5m: total('cc_5m'), cc_1h: total('cc_1h'), usd, mark } };
}

function recomputeUsageDay(db, ledgerId, day) {
  db.prepare('DELETE FROM usage_phase_rollups WHERE day=?').run(day);
  const insert = db.prepare('INSERT INTO usage_phase_rollups VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)');
  const daily = new Map();
  grouped(db.prepare(ROLLUP_SQL.phaseDay).iterate(ledgerId, day), d => [d.session, d.phase], () => new Map(),
    (accounts, data, ordinal) => accounts.set(data.account ?? 'unknown', { data, ordinal }), accounts => {
      const { data: d, ordinal } = phaseRow(accounts);
      insert.run(day, d.session, d.phase, d.parent, d.lane, d.class, d.model, d.phase_rule, d.calls, d.in, d.out, d.cache_read, d.cc_5m, d.cc_1h, d.usd, d.mark, ordinal);
      bump(daily, JSON.stringify([d.model ?? '', d.lane ?? '']), () => ({ phases: 0, unpriced: 0, calls: 0, tin: 0, tout: 0, cache: 0, usd: 0 }), r => {
        r.phases++; r.unpriced += d.usd === null || d.mark === 'unpriced' ? 1 : 0; r.calls += d.calls ?? 0; r.tin += d.in ?? 0; r.tout += d.out ?? 0; r.cache += d.cache_read ?? 0; r.usd += d.usd ?? 0;
      });
    });
  db.prepare('DELETE FROM usage_daily_rollups WHERE day=?').run(day);
  const total = db.prepare('INSERT INTO usage_daily_rollups VALUES (?,?,?,?,?,?,?,?,?,?)');
  for (const [pair, r] of daily) {
    const [model, lane] = JSON.parse(pair);
    total.run(day, model, lane, r.phases, r.unpriced, r.calls, r.tin, r.tout, r.cache, r.usd);
  }
}

function recomputeEvalDay(db, ledgerId, day) {
  db.prepare('DELETE FROM eval_run_rollups WHERE day=?').run(day);
  const insert = db.prepare('INSERT INTO eval_run_rollups VALUES (?,?,?,?,?,?,?,?)');
  grouped(db.prepare(ROLLUP_SQL.evalDay).iterate(ledgerId, day), d => [d.eval, d.confighash, d.status], () => ({ runs: 0 }),
    (r, data, ordinal) => { r.runs++; r.data = data; r.ordinal = ordinal; },
    ({ runs, data, ordinal }) => insert.run(data.eval, data.confighash, day, data.status, runs, ordinal, data.ts, JSON.stringify(data.metrics)));
}

function recomputeHookDay(db, ledgerId, day) {
  const daily = new Map(), incidents = new Map();
  for (const row of db.prepare(ROLLUP_SQL.hookDay).iterate(ledgerId, day)) {
    const data = JSON.parse(row.data_json);
    bump(daily, data.event, () => ({ chains: 0, nonzero: 0, elapsed: 0 }), r => {
      r.chains++; r.nonzero += data.exit ? 1 : 0; r.elapsed += data.elapsed ?? 0;
    });
    for (const m of data.members) {
      if (m.outcome === 'allow') continue;
      bump(incidents, JSON.stringify([m.member, m.outcome]), () => ({ n: 0, ts: null }), r => { r.n++; r.ts = data.ts; });
    }
  }
  db.prepare('DELETE FROM hook_daily_rollups WHERE day=?').run(day);
  db.prepare('DELETE FROM hook_incident_rollups WHERE day=?').run(day);
  const chain = db.prepare('INSERT INTO hook_daily_rollups VALUES (?,?,?,?,?)');
  for (const event of [...daily.keys()].sort()) {
    const r = daily.get(event);
    chain.run(day, event, r.chains, r.nonzero, r.elapsed);
  }
  const incident = db.prepare('INSERT INTO hook_incident_rollups VALUES (?,?,?,?,?)');
  for (const pair of [...incidents.keys()].sort()) {
    const [member, outcome] = JSON.parse(pair), r = incidents.get(pair);
    incident.run(day, member, outcome, r.n, r.ts);
  }
}

const RECOMPUTE_DAY = { 'usage-records': recomputeUsageDay, 'eval-runs': recomputeEvalDay, 'hook-runs': recomputeHookDay };

/** Record the rollup keys one fact payload belongs to. */
function touch(touched, ledgerId, day, kind, data) {
  if (ledgerId === 'usage-records') {
    if (kind === 'ticket' && typeof data.ticket === 'string') touched.tickets.add(data.ticket);
    else if (kind === 'phase-cost' && day) touched.days.add(day);
  } else if (day) touched.days.add(day);
}

function recompute(db, ledgerId, touched) {
  for (const day of [...touched.days].sort()) RECOMPUTE_DAY[ledgerId](db, ledgerId, day);
  if (ledgerId === 'usage-records') {
    const latest = db.prepare(ROLLUP_SQL.ticket), remove = db.prepare('DELETE FROM usage_ticket_rollups WHERE ticket=?');
    const insert = db.prepare('INSERT INTO usage_ticket_rollups VALUES (?,?,?,?,?,?,?,?,?)');
    for (const ticket of touched.tickets) {
      remove.run(ticket);
      const f = latest.get(ledgerId, ticket);
      if (!f) continue;
      const d = JSON.parse(f.data_json);
      insert.run(ticket, f.day, d.kind, d.usd, d.tokens, JSON.stringify(d.totals ?? {}), JSON.stringify(d.cr ?? {}), f.ordinal, f.line_sha256);
    }
  }
  touched.days.clear();
  touched.tickets.clear();
}

const sourceChanged = () => new Error('hot generation or prefix hash mismatch');
const segmentMismatch = why => new Error(`consumed segment mismatch (source rewritten or truncated): ${why}`);
const discontinuity = ledgerId => new Error(`ordinal discontinuity for ${ledgerId}`);

/** Hash captured bytes [start,end) in bounded chunks; returns the open hash and the last byte. */
function hashRange(fd, start, end, onChunk) {
  const hash = createHash('sha256'), buffer = Buffer.allocUnsafe(Math.min(MiB, end - start));
  let position = start, last;
  while (position < end) {
    const n = readSync(fd, buffer, 0, Math.min(buffer.length, end - position), position);
    if (n <= 0) throw segmentMismatch('short read');
    hash.update(buffer.subarray(0, n));
    onChunk(n);
    last = buffer[n - 1];
    position += n;
  }
  return { hash, last };
}

/** Complete lines of the captured hot file from `start`; a partial last line is never yielded. */
function* hotLines(snap, start, read) {
  let parts = [], size = 0, offset = start, position = start;
  while (position < snap.hot.size) {
    const buffer = Buffer.allocUnsafe(Math.min(MiB, snap.hot.size - position));
    const n = readSync(snap.hot.fd, buffer, 0, buffer.length, position);
    if (n <= 0) return;
    position += n;
    read.payload += n;
    const chunk = buffer.subarray(0, n);
    for (let from = 0; from < chunk.length;) {
      const newline = chunk.indexOf(10, from);
      const part = chunk.subarray(from, newline < 0 ? chunk.length : newline + 1);
      size += part.length;
      if (size > MAX_LINE) throw new Error('oversized-record');
      parts.push(part);
      if (newline < 0) break;
      yield { raw: parts.length === 1 ? part : Buffer.concat(parts, size), offset };
      offset += size;
      parts = [];
      size = 0;
      from = newline + 1;
    }
  }
}

/** Verify bytes already consumed against their segments and append segments for new ones. */
function segmenter(db, ledgerId, generationId, existing) {
  const covered = existing.at(-1)?.end_offset ?? 0;
  const save = db.prepare('INSERT INTO jsonl_consumed_segments VALUES (?,?,?,?,?,?,NULL) ON CONFLICT DO UPDATE SET end_offset=excluded.end_offset, sha256=excluded.sha256');
  let at = 0, hash = createHash('sha256'), open = null, dirty = false;
  const flush = () => {
    if (dirty) save.run(ledgerId, generationId, open.seg_no, open.start_offset, open.end_offset, hash.copy().digest('hex'));
    dirty = false;
  };
  return {
    flush,
    /** Continue after the last segment, whose bytes the boundary check already hashed. */
    resume(last, lastHash) { open = { ...last }; hash = lastHash; at = existing.length; },
    add(raw, offset) {
      const end = offset + raw.length;
      if (offset < covered) {
        const segment = existing[at];
        if (!segment || end > segment.end_offset) throw segmentMismatch('line boundaries moved');
        hash.update(raw);
        if (end < segment.end_offset) return;
        if (hash.copy().digest('hex') !== segment.sha256) throw segmentMismatch(`segment ${segment.seg_no}`);
        open = { ...segment };
        if (++at < existing.length) hash = createHash('sha256');
        return;
      }
      if (!open || end - open.start_offset > SEGMENT) {
        flush();
        open = { seg_no: open ? open.seg_no + 1 : 0, start_offset: offset };
        hash = createHash('sha256');
      }
      hash.update(raw);
      open.end_offset = end;
      dirty = true;
    },
    finish() {
      if (at < existing.length) throw segmentMismatch('source is shorter than its consumed bytes');
      flush();
    },
  };
}

/** Re-hash up to AUDIT_BUDGET of older consumed segments, round-robin. The last one is the boundary check's. */
function audit(db, ledgerId, snap, segments, state, stamp, read) {
  const older = segments.slice(0, -1);
  let at = state.audit_next_seg < older.length ? state.audit_next_seg : 0, spent = 0;
  const mark = db.prepare('UPDATE jsonl_consumed_segments SET audited_at=? WHERE ledger_id=? AND generation_id=? AND seg_no=?');
  for (let n = 0; n < older.length; n++) {
    const s = older[at];
    if (spent && spent + (s.end_offset - s.start_offset) > AUDIT_BUDGET) return { next: at, full: state.last_full_audit_at };
    const { hash } = hashRange(snap.hot.fd, s.start_offset, s.end_offset, bytes => { read.audit += bytes; spent += bytes; });
    if (hash.digest('hex') !== s.sha256) throw segmentMismatch(`segment ${s.seg_no}`);
    mark.run(stamp, ledgerId, s.generation_id, s.seg_no);
    at = (at + 1) % older.length;
    if (!at) return { next: 0, full: stamp };
  }
  return { next: at, full: older.length ? state.last_full_audit_at : stamp };
}

/** The captured logical chain: one entry per hot generation, archived ones first. */
function generations(snap) {
  let inherited = 0, first = 0;
  const chain = snap.manifest.archives.map(archive => {
    const entry = { id: archive.origin_generation, archive, inherited, first, count: archive.archived_count - inherited };
    first += entry.count;
    inherited = archive.kept_count;
    return entry;
  });
  return [...chain, { id: snap.manifest.generation_id, hot: true, inherited: snap.inherited, first: snap.ordinal }];
}

/** Compressed archive and sidecar hashes are proven before the first History write. */
function verifyFiles(snap, chain) {
  for (const { archive } of chain) {
    if (!archive) continue;
    const sidecars = [archive.map, archive.kept].filter(list => list?.path).map(list => [list.path, list.sha256]);
    for (const [path, expected] of [[archive.archive_path, archive.archive_sha256], ...sidecars]) {
      const hash = createHash('sha256'), buffer = Buffer.allocUnsafe(MiB), fd = snap.fds.get(path);
      for (let position = 0, n; (n = readSync(fd, buffer, 0, buffer.length, position)) > 0; position += n) hash.update(buffer.subarray(0, n));
      if (hash.digest('hex') !== expected) throw new Error('archive or sidecar SHA-256 mismatch: ' + path);
    }
  }
}

const decoder = new TextDecoder('utf-8', { fatal: true });
function parse(raw, where) {
  let record;
  try { record = JSON.parse(decoder.decode(raw)); } catch { throw new Error('malformed JSONL at ' + where); }
  if (!record || typeof record !== 'object' || Array.isArray(record)) throw new Error('malformed JSONL record at ' + where);
  return record;
}

/**
 * Ingest one captured ledger in bounded batches, each committing facts, touched rollups and the cursor.
 * A negative stored normalize_version marks a backfill to that version in progress.
 */
function ingestSnapshot(db, ledgerId, snap, { now, onPhase }) {
  const { manifest, hot, path } = snap, uuid = manifest.ledger_uuid, stamp = now.toISOString();
  const read = { payload: 0, prefix: 0, boundary: 0, audit: 0 };
  const state = db.prepare('SELECT * FROM jsonl_ledger_state WHERE ledger_id=?').get(ledgerId);
  const cursor = db.prepare('SELECT * FROM jsonl_ingest_cursors WHERE ledger_id=?').get(ledgerId);
  const held = db.prepare('SELECT ledger_uuid FROM jsonl_occurrence_facts WHERE ledger_id=? ORDER BY ordinal LIMIT 1').get(ledgerId);
  if ((held && held.ledger_uuid !== uuid) || (state?.byte_offset > 0 && state.ledger_uuid !== uuid)) {
    throw new Error(`ledger identity changed for ${ledgerId}; refusing to merge history`);
  }
  const top = db.prepare('SELECT max(ordinal) AS n FROM jsonl_occurrence_facts WHERE ledger_id=?').get(ledgerId).n ?? -1;
  const known = state?.ledger_uuid === uuid ? state : null;
  const stored = state?.normalize_version ?? (held ? 1 : NORMALIZE_VERSION);
  if (stored > NORMALIZE_VERSION) throw new Error(`ledger ${ledgerId} was normalized by newer code`);
  const backfill = stored !== NORMALIZE_VERSION;
  const skipThrough = stored === -NORMALIZE_VERSION ? state.backfill_through_ordinal ?? -1 : -1;
  const chain = generations(snap);
  const at = known ? chain.findIndex(g => g.id === known.generation_id) : -1;
  if (known && at < 0) throw new Error(`cursor generation outside lineage for ${ledgerId}`);
  if (at >= 0 && chain[at].hot && (hot.dev !== known.hot_dev || hot.ino !== known.hot_ino || hot.size < known.byte_offset)) throw sourceChanged();
  const segmentsOf = db.prepare('SELECT * FROM jsonl_consumed_segments WHERE ledger_id=? AND generation_id=? ORDER BY seg_no');
  const segments = at >= 0 ? segmentsOf.all(ledgerId, chain[at].id) : [];
  const resume = at >= 0 && !backfill && cursor?.complete === 1 && cursor.ledger_uuid === uuid && cursor.byte_offset === known.byte_offset &&
    (segments.at(-1)?.end_offset ?? 0) === known.byte_offset;
  if (resume && (top + 1 !== known.logical_next_ordinal || known.logical_next_ordinal < chain[at].first)) throw discontinuity(ledgerId);
  const from = resume ? at : 0;
  verifyFiles(snap, chain.slice(from));
  const sealBytes = resume && chain[at].hot ? 0 : manifest.hot.bytes;
  if (sealBytes > 0 && hashRange(hot.fd, 0, sealBytes, n => { read.boundary += n; }).hash.digest('hex') !== manifest.hot.sha256) throw sourceChanged();

  let next = resume ? known.logical_next_ordinal : 0, added = 0, rows = 0, bytes = 0, torn = false;
  let auditNext = known?.audit_next_seg ?? 0, fullAudit = known?.last_full_audit_at ?? null;
  let gen, segment, head, position;
  const touched = { days: new Set(), tickets: new Set() };
  const find = db.prepare('SELECT ordinal,line_sha256,day,kind,data_json FROM jsonl_occurrence_facts WHERE ledger_uuid=? AND origin_generation=? AND start_offset=?');
  const taken = db.prepare('SELECT 1 FROM jsonl_occurrence_facts WHERE ledger_id=? AND ordinal=?');
  const insert = db.prepare('INSERT INTO jsonl_occurrence_facts VALUES (?,?,?,?,?,?,?,?,?)');
  const update = db.prepare('UPDATE jsonl_occurrence_facts SET day=?, kind=?, data_json=? WHERE ledger_uuid=? AND origin_generation=? AND start_offset=?');

  function apply(raw, offset, ordinal) {
    const record = parse(raw, `${path}: ${gen.id}:${offset}`);
    const n = normalize(ledgerId, record), data = JSON.stringify(n.data), line = sha256(JSON.stringify(record));
    const old = find.get(uuid, gen.id, offset);
    if (old ? old.line_sha256 !== line || old.ordinal !== ordinal : taken.get(ledgerId, ordinal)) {
      throw new Error(`conflicting occurrence ${uuid}:${gen.id}:${offset}`);
    }
    if (!old) {
      insert.run(uuid, gen.id, offset, ledgerId, ordinal, line, n.day, n.kind, data);
      added++;
    } else {
      if (old.day === n.day && old.kind === n.kind && old.data_json === data) return;
      update.run(n.day, n.kind, data, uuid, gen.id, offset);
      touch(touched, ledgerId, old.day, old.kind, JSON.parse(old.data_json));
    }
    touch(touched, ledgerId, n.day, n.kind, n.data);
  }

  /** `done` marks the batch that reached the captured end; only it publishes the version and complete=1. */
  function commit(done) {
    segment.flush();
    recompute(db, ledgerId, touched);
    const publish = done || !backfill;
    db.prepare('INSERT OR REPLACE INTO jsonl_ledger_state VALUES (?,?,?,?,?,?,?,?,?,?,?,?)').run(ledgerId, uuid, gen.id, hot.dev, hot.ino, position, next,
      publish ? NORMALIZE_VERSION : -NORMALIZE_VERSION, publish ? null : Math.max(skipThrough, next - 1), auditNext, fullAudit, torn ? 'torn-tail' : null);
    db.prepare('INSERT INTO jsonl_ingest_cursors VALUES (?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(ledger_id) DO UPDATE SET ' +
      'ledger_uuid=excluded.ledger_uuid, manifest_generation=excluded.manifest_generation, dev=excluded.dev, ino=excluded.ino, ' +
      'byte_offset=excluded.byte_offset, prefix_sha256_4k=excluded.prefix_sha256_4k, last_ordinal=excluded.last_ordinal, ' +
      'complete=excluded.complete, source_path=excluded.source_path, updated_at=excluded.updated_at, ingested_at=excluded.ingested_at')
      .run(ledgerId, uuid, chain.indexOf(gen), hot.dev, hot.ino, position, sha256(head.subarray(0, Math.min(PREFIX, position))), next - 1,
        done && !torn ? 1 : 0, path, stamp, stamp);
    onPhase('before-commit');
    db.exec('COMMIT');
    onPhase('after-batch');
  }

  db.exec('BEGIN IMMEDIATE');
  for (let k = from; k < chain.length; k++) {
    gen = chain[k];
    const resuming = resume && k === at, seek = resuming && gen.hot;
    const existing = k === at ? segments : segmentsOf.all(ledgerId, gen.id);
    segment = segmenter(db, ledgerId, gen.id, existing);
    head = Buffer.alloc(0);
    position = 0;
    if (seek && known.byte_offset > 0) {
      position = known.byte_offset;
      head = Buffer.alloc(Math.min(PREFIX, position));
      for (let offset = 0, n; offset < head.length; offset += n) {
        n = readSync(hot.fd, head, offset, head.length - offset, offset);
        if (n <= 0) throw sourceChanged();
        read.prefix += n;
      }
      if (sha256(head) !== cursor.prefix_sha256_4k) throw segmentMismatch('first 4 KiB');
      const last = existing.at(-1);
      const boundary = hashRange(hot.fd, last.start_offset, last.end_offset, n => { read.boundary += n; });
      if (boundary.hash.copy().digest('hex') !== last.sha256 || boundary.last !== 10) throw segmentMismatch(`segment ${last.seg_no}`);
      segment.resume(last, boundary.hash);
      ({ next: auditNext, full: fullAudit } = audit(db, ledgerId, snap, existing, known, stamp, read));
    }
    let index = 0;
    /** The sealed prefix is hashed again from the bytes actually consumed; a rewrite after the check above commits nothing past it. */
    const seal = gen.hot && sealBytes > 0 ? createHash('sha256') : null;
    for (const { raw, offset } of gen.hot ? hotLines(snap, position, read) : snap.archiveLines(gen.archive)) {
      if (seal && offset < sealBytes) {
        seal.update(raw);
        if (offset + raw.length >= sealBytes && seal.digest('hex') !== manifest.hot.sha256) throw sourceChanged();
      }
      segment.add(raw, offset);
      if (head.length < PREFIX && offset === head.length) head = Buffer.concat([head, raw.subarray(0, PREFIX - head.length)]);
      position = offset + raw.length;
      const i = index++;
      if (!seek && i < gen.inherited) continue;
      if (resuming && offset < known.byte_offset) continue;
      const ordinal = seek ? next : gen.first + i - gen.inherited;
      if (ordinal !== next) throw discontinuity(ledgerId);
      if (ordinal > skipThrough) apply(raw, offset, ordinal);
      next++;
      bytes += raw.length;
      if (++rows >= BATCH_ROWS || bytes >= BATCH_BYTES) {
        commit(false);
        rows = bytes = 0;
        db.exec('BEGIN IMMEDIATE');
      }
    }
    if (seal && position < sealBytes) throw sourceChanged();
    segment.finish();
    if (gen.hot) torn = position < hot.size;
    else if (next !== gen.first + gen.count) throw discontinuity(ledgerId);
    if (k === at && !seek) fullAudit = stamp;
  }
  if (top >= next || next < (manifest.next_ordinal ?? 0)) throw new Error(`ordinal discontinuity for ${ledgerId}: the source lost rows`);
  if (at >= 0 && !chain[at].hot) auditNext = 0;
  db.prepare('DELETE FROM jsonl_consumed_segments WHERE ledger_id=? AND generation_id<>?').run(ledgerId, gen.id);
  commit(true);
  return { added, total: next, read, ...(torn ? { torn: true } : {}) };
}

/** Contention leaves the cursor as it was; anything else about a known ledger marks it incomplete. */
function markFailed(db, ledgerId, error) {
  if (/^(ledger lock busy|prepared journal, retry|manifest changed, retry|usage commit journal pending|database is locked)/.test(error.message)) return;
  if (!db.prepare('UPDATE jsonl_ingest_cursors SET complete=0 WHERE ledger_id=?').run(ledgerId).changes) return;
  db.prepare('INSERT INTO jsonl_ledger_state (ledger_id, coverage_reason) VALUES (?,?) ON CONFLICT(ledger_id) DO UPDATE SET coverage_reason=excluded.coverage_reason')
    .run(ledgerId, String(error.message).slice(0, 200));
}

function defaultRegistry() {
  return JSON.parse(readFileSync(new URL('../observability/ledgers.json', import.meta.url), 'utf8'));
}

/**
 * Resume each ledger inside its validated lineage; source fences are released before decoding starts.
 * SQLite sort files land beside the store, never on tmpfs.
 */
export function ingestJsonl(env = process.env, { now = new Date(), registry = defaultRegistry(), ledgers, cwd = process.cwd(), onPhase = () => {} } = {}) {
  const explicit = Array.isArray(ledgers);
  const ids = explicit ? ledgers : LEDGER_IDS;
  for (const id of ids) {
    if (!LEDGER_IDS.includes(id)) throw new Error(`unsupported telemetry ledger: ${id}`);
    if (!registry.ledgers.some(r => r.id === id)) throw new Error(`unregistered ledger: ${id}`);
  }
  const lock = acquireIngestLock(env);
  const sorts = process.env.SQLITE_TMPDIR;
  let db;
  try {
    const temp = join(dirname(telemetryPath(env)), 'tmp');
    mkdirSync(temp, { recursive: true, mode: 0o700 });
    process.env.SQLITE_TMPDIR = temp;
    db = openTelemetryWriter(env, { schema: 4 });
    db.exec('PRAGMA temp_store=FILE');
    const result = { skipped: [], ledgers: {} };
    let torn;
    for (const id of ids) {
      const row = registry.ledgers.find(r => r.id === id);
      let snap;
      try {
        snap = snapshotLedger({ registry, id, writer: row.writer, env, cwd, onPhase });
        onPhase('after-capture');
        result.ledgers[id] = ingestSnapshot(db, id, snap, { now, onPhase });
        if (result.ledgers[id].torn) torn ??= snap.path;
      } catch (error) {
        if (db.isTransaction) db.exec('ROLLBACK');
        if (!snap && error.code === 'ENOENT' && !existsSync(registryPath(row, env, cwd))) {
          if (explicit) throw error;
          result.skipped.push(id);
          continue;
        }
        markFailed(db, id, error);
        throw error;
      } finally { snap?.close(); }
    }
    onPhase('after-commit');
    if (torn) throw new Error(`torn JSONL line at ${torn}; complete rows are committed`);
    return result;
  } finally {
    if (sorts === undefined) delete process.env.SQLITE_TMPDIR;
    else process.env.SQLITE_TMPDIR = sorts;
    try { db?.close(); } finally { lock.release(); }
  }
}
