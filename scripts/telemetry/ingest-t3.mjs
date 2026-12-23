#!/usr/bin/env node
/*
# standalone-cli: chief — incremental T3 telemetry ingester
*/
import { randomUUID } from 'node:crypto';
import { realpathSync, statSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
import { DatabaseSync } from 'node:sqlite';
import { acquireIngestLock, openTelemetryWriter, supportsSchema } from './db.mjs';
import {
  HEAD, MISSING, HOOK_TOOL, T3_ANCHOR_SQL, T3_CANARY_MS, T3_STATE_VERSION, T3_VERIFY_MS,
  boundT3State, hasPendingRestore, matchesT3Watermark, openTelemetryReader, readT3Work, sourceSnapshot, sha, t3IngestInProgress, t3SourcePath, telemetryPath
} from './read.mjs';
import { guardOf, toolName } from '../eval/worker-digest/t3-tool-health.mjs';

const P = 'orchestration_v2_projection_';
const E = 'orchestration_events';
const HOUR = T3_CANARY_MS;
const VERIFY_NEVER = Number.MAX_SAFE_INTEGER;
class ThreadCaptureError extends Error {}
class ThreadConflict extends ThreadCaptureError {}
const TERMINAL = new Set(['completed', 'failed', 'cancelled', 'interrupted']);
const ITEM_TYPES = new Set(['secret_request', 'link_request', 'handoff_request', 'feedback_request', 'notification', 'user_message',
  'assistant_message', 'reasoning', 'proposed_plan', 'todo_list', 'user_input_request', 'file_change', 'command_execution', 'file_search',
  'web_search', 'approval_request', 'checkpoint', 'run_interrupt_request', 'run_interrupt_result', 'system_notice', 'error', 'compaction',
  'handoff', 'fork', 'thread_created', 'subagent', 'dynamic_tool']);
const ITEM_STATUSES = new Set(['idle', 'pending', 'running', 'waiting', 'completed', 'failed', 'cancelled', 'interrupted']);
const same = (a, b) => sha(a) === sha(b);
const statements = new WeakMap();
function stmt(db, sql) {
  if (!statements.has(db)) statements.set(db, new Map());
  const cache = statements.get(db);
  if (!cache.has(sql)) cache.set(sql, db.prepare(sql));
  return cache.get(sql);
}
const rows = (db, sql, ...args) => stmt(db, sql).all(...args);
const get = (db, sql, ...args) => stmt(db, sql).get(...args);
const run = (db, sql, ...args) => stmt(db, sql).run(...args);
const userVersion = db => get(db, 'PRAGMA user_version').user_version;
const text = value => typeof value === 'string' && value ? value : null;
const byId = (a, b) => Buffer.compare(Buffer.from(a), Buffer.from(b));

function transaction(db, mode, fn) {
  db.exec(mode);
  try { const value = fn(); db.exec('COMMIT'); return value; }
  catch (e) { db.exec('ROLLBACK'); throw e; }
}

function eligibleCount(db, thread) {
  return get(db, `SELECT item_count FROM ${P}thread_item_counts WHERE thread_id=?`, thread)?.item_count ?? 0;
}

function payloadOf(row) {
  try {
    const payload = JSON.parse(row.payload_json);
    if (payload && typeof payload === 'object' && !Array.isArray(payload)) return payload;
  } catch (error) { if (!(error instanceof SyntaxError)) throw error; }
  throw new ThreadCaptureError('invalid T3 projection payload');
}

function readThread(db, thread, incremental = null) {
  const id = thread.thread_id;
  const providers = rows(db, `SELECT * FROM ${P}provider_turns WHERE thread_id=? ORDER BY provider_turn_id`, id);
  const runs = rows(db, `SELECT * FROM ${P}runs WHERE thread_id=? ORDER BY run_id`, id);
  const sessions = new Map(rows(db, `SELECT * FROM ${P}provider_threads WHERE thread_id=? ORDER BY provider_thread_id`, id).map(r => [r.provider_thread_id, r]));
  const threadPayload = payloadOf(thread);
  const model = text(threadPayload.modelSelection?.model);
  const instance = thread.provider_instance_id ?? null;
  const settled = threadPayload.settledAt ?? null;
  const threadContent = { ...thread, payload_json: { ...threadPayload } };
  delete threadContent.deleted_at; delete threadContent.updated_at;
  delete threadContent.payload_json.deletedAt; delete threadContent.payload_json.updatedAt;
  const itemSelect = `SELECT i.*, ${HEAD} AS _head, ${MISSING} AS _missing, ${HOOK_TOOL} AS _hook_tool,
      CASE WHEN coalesce(run_id,'')='' OR EXISTS (SELECT 1 FROM ${P}runs r WHERE r.run_id=i.run_id) THEN 1 ELSE 0 END AS _eligible
      FROM ${P}turn_items i WHERE `;
  const items = incremental
    ? [...new Map([
      ...rows(db, itemSelect + 'thread_id=? AND ordinal>=? ORDER BY ordinal,turn_item_id', id, incremental.ordinal),
      ...incremental.open.map(key => get(db, itemSelect + 'turn_item_id=? AND thread_id=?', key, id)).filter(Boolean),
    ].map(item => [item.turn_item_id, item])).values()]
    : rows(db, itemSelect + 'thread_id=? ORDER BY ordinal,turn_item_id', id);
  const facts = items.map(({ _head, _missing, _hook_tool, _eligible, ...item }) => {
    const payload = payloadOf(item);
    if (!ITEM_STATUSES.has(item.status) || !Number.isSafeInteger(item.ordinal)) throw new ThreadCaptureError('unsupported T3 item status/ordinal');
    if (item.provider_thread_id && !sessions.has(item.provider_thread_id)) {
      sessions.set(item.provider_thread_id, get(db, `SELECT * FROM ${P}provider_threads WHERE provider_thread_id=?`, item.provider_thread_id) ?? null);
    }
    const sessionRow = sessions.get(item.provider_thread_id);
    const session = sessionRow ? text(payloadOf(sessionRow).nativeThreadRef?.nativeId) : null;
    const name = item.type === 'dynamic_tool' ? payload.toolName ?? null : null;
    const tool = item.turn_item_id.toLowerCase().includes('workspace-preparation') ? null : toolName(item.type, name, _hook_tool);
    const head = _head === null ? null : guardOf(_head);
    return { turn_item_id: item.turn_item_id, thread_id: id, run_key: item.run_id ?? '', item_type: item.type,
      tool_name: tool, status: item.status, error_kind: head ? 'denied' : _missing ? 'missing' : item.status === 'failed' ? 'error' : null,
      created_at: payload.createdAt ?? null, updated_at: item.updated_at, ordinal: item.ordinal, digest: sha(item), present: 1,
      eligible: _eligible, session, head, missing: _missing,
      group_key: sha([session, item.updated_at.slice(0, 10), item.type, name, item.status, _head, _missing, _hook_tool]) };
  });
  const providerFacts = providers.map(p => {
    const payload = payloadOf(p);
    const usage = payload.turnTokenUsage ?? payload.tokenUsage ?? {};
    const number = key => Number.isFinite(usage[key]) ? usage[key] : null;
    return { provider_turn_id: p.provider_turn_id, thread_id: id, status: p.status, digest: sha(p), present: 1,
      model: text(payload.model), input_tokens: number('inputTokens'), output_tokens: number('outputTokens'),
      cached_input_tokens: number('cachedInputTokens'), reasoning_tokens: number('reasoningTokens') ?? number('reasoningOutputTokens'),
      usage_status: text(usage.usageStatus), provider_thread_id: p.provider_thread_id ?? null, run_attempt_id: p.run_attempt_id ?? null };
  });
  return { facts, providerFacts, runs, attr: { thread_id: id, project_id: thread.project_id, updated_at: thread.updated_at, settled_at: settled,
    deleted_at: thread.deleted_at, frozen: 0, item_count: eligibleCount(db, id),
    max_ordinal: facts.reduce((max, f) => Math.max(max, f.ordinal), -1),
    digest: sha([thread, runs, providers, [...sessions.values()].filter(Boolean).sort((a,b) => byId(a.provider_thread_id, b.provider_thread_id))]),
    thread_content_digest: sha(threadContent), runs_digest: sha(runs), instance, model } };
}

function upsert(db, table, key, row) {
  const cols = Object.keys(row);
  run(db, `INSERT INTO ${table} (${cols.join(',')}) VALUES (${cols.map(() => '?').join(',')})
    ON CONFLICT(${key}) DO UPDATE SET ${cols.filter(c => c !== key).map(c => `${c}=excluded.${c}`).join(',')}`, ...Object.values(row));
}

function expectedRollups(facts, attr) {
  const groups = new Map();
  for (const f of facts) {
    if (!f.tool_name) continue;
    const r = groups.get(f.group_key) ?? { thread: attr.thread_id, session: f.session, day: f.updated_at.slice(0,10), tool: f.tool_name,
      status: f.status, head: f.head, missing: f.missing, n: 0, live_n: 0, instance: attr.instance, model: attr.model, group_key: f.group_key };
    r.n++; r.live_n += f.present; groups.set(f.group_key, r);
  }
  return [...groups.values()].sort((a,b) => a.group_key.localeCompare(b.group_key));
}
function writeThread(db, snapshot, full) {
  const { attr, facts, providerFacts } = snapshot, id = attr.thread_id;
  const existing = get(db, 'SELECT * FROM t3_thread_attrs WHERE thread_id=?', id);
  if (existing?.frozen && existing.deleted_at) return;
  const archive = attr.deleted_at && get(db, 'SELECT * FROM t3_archived_threads WHERE thread_id=? AND superseded_at IS NULL', id);
  let superseded = Boolean(archive && existing &&
    (existing.thread_content_digest !== attr.thread_content_digest || existing.runs_digest !== attr.runs_digest));
  const verifiedItems = archive && new Set(rows(db, 'SELECT turn_item_id FROM t3_turn_item_facts WHERE thread_id=? AND present=1', id).map(r => r.turn_item_id));
  const verifiedTurns = archive && new Set(rows(db, 'SELECT provider_turn_id FROM t3_provider_turn_facts WHERE thread_id=? AND present=1', id).map(r => r.provider_turn_id));
  if (full) run(db, 'UPDATE t3_turn_item_facts SET present=0 WHERE thread_id=?', id);
  run(db, 'UPDATE t3_provider_turn_facts SET present=0 WHERE thread_id=?', id);
  for (const f of facts) {
    const prior = get(db, 'SELECT * FROM t3_turn_item_facts WHERE turn_item_id=?', f.turn_item_id);
    if (prior && prior.thread_id !== id) throw new ThreadConflict('T3 item identity collision');
    if (archive && (!verifiedItems.has(f.turn_item_id) || !prior || !same({ ...prior, present: 1 }, f))) superseded = true;
    upsert(db, 't3_turn_item_facts', 'turn_item_id', f);
  }
  for (const f of providerFacts) {
    const prior = get(db, 'SELECT * FROM t3_provider_turn_facts WHERE provider_turn_id=?', f.provider_turn_id);
    if (prior && prior.thread_id !== id) throw new ThreadConflict('T3 provider turn identity collision');
    if (archive && (!verifiedTurns.has(f.provider_turn_id) || !prior || !same({ ...prior, present: 1 }, f))) superseded = true;
    upsert(db, 't3_provider_turn_facts', 'provider_turn_id', f);
  }
  const all = rows(db, 'SELECT * FROM t3_turn_item_facts WHERE thread_id=? ORDER BY turn_item_id', id);
  const current = all.filter(f => f.present);
  if (current.filter(f => f.eligible).length !== attr.item_count) throw new ThreadCaptureError(`T3 eligible item count mismatch for ${id}`);
  attr.max_ordinal = current.reduce((max, f) => Math.max(max, f.ordinal), -1);
  upsert(db, 't3_thread_attrs', 'thread_id', attr);
  run(db, 'DELETE FROM t3_open_turn_items WHERE thread_id=?', id);
  for (const f of current) if (!attr.deleted_at && !TERMINAL.has(f.status)) run(db, 'INSERT INTO t3_open_turn_items VALUES (?,?)', f.turn_item_id, id);
  run(db, 'DELETE FROM t3_thread_tool_rollups WHERE thread=?', id);
  for (const r of expectedRollups(all, attr)) run(db, 'INSERT INTO t3_thread_tool_rollups VALUES (?,?,?,?,?,?,?,?,?,?,?,?)', ...Object.values(r));
  if (!attr.deleted_at) run(db, 'DELETE FROM t3_archived_threads WHERE thread_id=?', id);
  else if (superseded) run(db, 'UPDATE t3_archived_threads SET superseded_at=? WHERE thread_id=?', attr.deleted_at, id);
}

function collectCandidates(source, tele, cursor, snapshot, baseline, canary) {
  const candidates = new Map();
  const add = (id, full) => candidates.set(id, Boolean(full || candidates.get(id)));
  if (baseline) {
    for (const { thread_id } of rows(source, `SELECT thread_id FROM ${P}threads`)) add(thread_id, true);
    for (const { thread_id } of rows(tele, 'SELECT thread_id FROM t3_thread_attrs')) add(thread_id, true);
  } else {
    const from = new Date(Date.parse(cursor.watermark_updated_at) - 10 * 60_000).toISOString();
    if (snapshot.last_sequence !== cursor.last_sequence || snapshot.updated_at !== cursor.watermark_updated_at) {
      for (const { project_id } of rows(source, `SELECT project_id FROM projection_projects UNION SELECT DISTINCT project_id FROM ${P}threads`)) {
        for (const { thread_id } of rows(source, `SELECT thread_id FROM ${P}threads WHERE project_id=? AND updated_at>=?`, project_id, from)) add(thread_id, false);
      }
    }
    for (const { stream_id } of rows(source, `SELECT DISTINCT stream_id FROM ${E}
      WHERE application_event_version=2 AND sequence>? AND sequence<=? AND aggregate_kind='thread'`, cursor.last_sequence, snapshot.last_sequence)) add(stream_id, true);
  }
  for (const { thread_id } of rows(tele, 'SELECT thread_id FROM t3_thread_verify WHERE pending_since IS NOT NULL')) add(thread_id, true);
  let canary_mismatches = 0, canary_threads = 0;
  if (canary) {
    const counts = new Map(rows(source, `SELECT thread_id,item_count FROM ${P}thread_item_counts`).map(r => [r.thread_id, r.item_count]));
    const threads = new Map(rows(source, `SELECT thread_id,updated_at,deleted_at FROM ${P}threads`).map(r => [r.thread_id, r]));
    canary_threads = threads.size;
    for (const prior of rows(tele, `SELECT a.thread_id,a.item_count,a.updated_at,a.deleted_at,a.frozen,
      coalesce(v.live_item_count,a.item_count) AS live_item_count
      FROM t3_thread_attrs a LEFT JOIN t3_thread_verify v USING(thread_id)`)) {
      const current = threads.get(prior.thread_id);
      threads.delete(prior.thread_id);
      const n = counts.get(prior.thread_id) ?? 0;
      const changed = prior.frozen && prior.deleted_at
        ? prior.live_item_count !== n || Boolean(current && !current.deleted_at)
        : !current ? !prior.frozen : prior.frozen || n !== prior.item_count ||
          prior.updated_at !== current.updated_at || prior.deleted_at !== current.deleted_at;
      if (changed) { add(prior.thread_id, true); canary_mismatches++; }
    }
    for (const id of threads.keys()) { add(id, true); canary_mismatches++; }
  }
  return { candidates: [...candidates], canary_mismatches, canary_threads };
}

function verificationPicks(tele, now, passGaps, candidates) {
  const active = get(tele, `SELECT count(*) AS n, count(*) FILTER (WHERE v.due_at<=? OR v.due_at IS NULL) AS overdue
    FROM t3_thread_attrs a LEFT JOIN t3_thread_verify v USING(thread_id) WHERE a.frozen=0`, now);
  const gaps = [...passGaps].sort((a, b) => a - b);
  const middle = Math.floor(gaps.length / 2);
  const median = gaps.length % 2 ? gaps[middle] : ((gaps[middle - 1] + gaps[middle]) / 2 || HOUR / 4);
  const tau = Math.min(HOUR, Math.max(HOUR / 4, median));
  const size = Math.max(64, Math.ceil(active.n * tau / (12 * HOUR))) + active.overdue;
  const planned = new Map(candidates);
  const picks = [];
  for (const { thread_id } of stmt(tele, `SELECT a.thread_id FROM t3_thread_attrs a LEFT JOIN t3_thread_verify v USING(thread_id)
    WHERE a.frozen=0 ORDER BY v.verified_at, a.thread_id`).iterate()) {
    if (planned.get(thread_id) !== true) picks.push([thread_id, true]);
    if (picks.length >= size) break;
  }
  return picks;
}

function captureThread(source, tele, id, full) {
  const thread = get(source, `SELECT * FROM ${P}threads WHERE thread_id=?`, id);
  const prior = get(tele, 'SELECT * FROM t3_thread_attrs WHERE thread_id=?', id);
  if (!thread) return { id, missing: true, liveItemCount: 0 };
  if (prior?.frozen && prior.deleted_at) {
    if (!thread.deleted_at) throw new ThreadConflict('T3 reset reused a frozen thread identity');
    const live = readThread(source, thread);
    if (live.facts.some(f => {
      const archived = get(tele, 'SELECT * FROM t3_turn_item_facts WHERE turn_item_id=? AND thread_id=?', f.turn_item_id, id);
      return !archived || !same({ ...archived, present: 1, eligible: f.eligible }, f);
    }) || (live.facts.length && (live.attr.model !== prior.model || live.attr.instance !== prior.instance))) {
      throw new ThreadConflict('T3 frozen source items changed; preserved history cannot certify current view');
    }
    if (live.providerFacts.some(f => {
      const archived = get(tele, 'SELECT * FROM t3_provider_turn_facts WHERE provider_turn_id=? AND thread_id=?', f.provider_turn_id, id);
      return !archived || !same({ ...archived, present: 1 }, f);
    })) throw new ThreadConflict('T3 frozen provider turn data changed; preserved history cannot certify current view');
    if (live.facts.filter(f => f.eligible).length !== live.attr.item_count) {
      throw new ThreadCaptureError(`T3 eligible item count mismatch for ${id}`);
    }
    return membership(id, live);
  }
  const reconcile = full || !prior || prior.frozen || thread.deleted_at !== null || prior.item_count !== eligibleCount(source, id);
  if (reconcile) return { data: readThread(source, thread), full: true };
  const open = rows(tele, 'SELECT turn_item_id FROM t3_open_turn_items WHERE thread_id=?', id).map(r => r.turn_item_id);
  const data = readThread(source, thread, { ordinal: prior.max_ordinal, open });
  if (data.attr.digest !== prior.digest || open.some(id => !data.facts.some(f => f.turn_item_id === id))) {
    return { data: readThread(source, thread), full: true };
  }
  return { data, full: false };
}

function membership(id, { facts, providerFacts }) {
  return { id, frozenItems: facts.map(f => f.turn_item_id), frozenTurns: providerFacts.map(f => f.provider_turn_id),
    liveItemCount: facts.filter(f => f.eligible).length };
}

function captureInGeneration(source, tele, id, full, generation) {
  const prior = get(tele, 'SELECT * FROM t3_thread_attrs WHERE thread_id=?', id);
  const owner = get(tele, 'SELECT generation_id FROM t3_thread_verify WHERE thread_id=?', id)?.generation_id;
  const foreign = Boolean(prior && owner !== generation);
  const captured = captureThread(source, tele, id, full || foreign);
  if (!foreign || !captured.data) return { captured, owner: foreign ? owner : generation };
  const { attr, facts, providerFacts } = captured.data;
  if (facts.filter(f => f.eligible).length !== attr.item_count) throw new ThreadCaptureError(`T3 eligible item count mismatch for ${id}`);
  const equal = (table, key, observed) => {
    const saved = rows(tele, `SELECT * FROM ${table} WHERE thread_id=? ORDER BY ${key}`, id);
    const byKey = new Map(saved.map(f => [f[key], f]));
    return (prior.frozen || observed.length === saved.filter(f => f.present).length) && observed.every(f => {
      const match = byKey.get(f[key]);
      return match && same({ ...match, present: 1 }, f);
    });
  };
  if (attr.digest !== prior.digest || !equal('t3_turn_item_facts', 'turn_item_id', facts) ||
      !equal('t3_provider_turn_facts', 'provider_turn_id', providerFacts)) {
    throw new ThreadConflict('T3 replacement reused a thread identity with different facts');
  }
  return { captured: { ...membership(id, captured.data), unfreeze: !attr.deleted_at }, owner: generation };
}

function applyCapture(tele, captured) {
  if (!captured) return;
  if (captured.missing) {
    run(tele, 'UPDATE t3_thread_attrs SET frozen=1 WHERE thread_id=?', captured.id);
    run(tele, 'UPDATE t3_turn_item_facts SET present=0 WHERE thread_id=?', captured.id);
    run(tele, 'UPDATE t3_provider_turn_facts SET present=0 WHERE thread_id=?', captured.id);
    run(tele, 'DELETE FROM t3_open_turn_items WHERE thread_id=?', captured.id);
    run(tele, 'UPDATE t3_thread_tool_rollups SET live_n=0 WHERE thread=?', captured.id);
  } else if (captured.frozenItems) {
    if (captured.unfreeze) run(tele, 'UPDATE t3_thread_attrs SET frozen=0 WHERE thread_id=?', captured.id);
    for (const [table, key, ids] of [['t3_turn_item_facts', 'turn_item_id', captured.frozenItems], ['t3_provider_turn_facts', 'provider_turn_id', captured.frozenTurns]]) {
      run(tele, `UPDATE ${table} SET present=CASE WHEN ${key} IN (SELECT value FROM json_each(?)) THEN 1 ELSE 0 END WHERE thread_id=?`, JSON.stringify(ids), captured.id);
      if (get(tele, `SELECT count(*) AS n FROM ${table} WHERE thread_id=? AND present=1`, captured.id).n !== ids.length) throw new Error('T3 frozen thread contains unrecorded facts');
    }
    if (captured.unfreeze) {
      run(tele, 'DELETE FROM t3_open_turn_items WHERE thread_id=?', captured.id);
      run(tele, `INSERT INTO t3_open_turn_items SELECT turn_item_id,thread_id FROM t3_turn_item_facts
        WHERE thread_id=? AND present=1 AND status NOT IN ('completed','failed','cancelled','interrupted')`, captured.id);
    }
    run(tele, `WITH counts AS (SELECT group_key,count(*) AS n FROM t3_turn_item_facts WHERE thread_id=? AND present=1 AND tool_name IS NOT NULL GROUP BY group_key)
      UPDATE t3_thread_tool_rollups SET live_n=coalesce((SELECT n FROM counts WHERE counts.group_key=t3_thread_tool_rollups.group_key),0) WHERE thread=?`, captured.id, captured.id);
  } else {
    writeThread(tele, captured.data, captured.full);
    if (captured.data.attr.deleted_at) run(tele, 'UPDATE t3_thread_attrs SET frozen=1 WHERE thread_id=?', captured.data.attr.thread_id);
  }
}

function sourceStamp(path, resolve = realpathSync) {
  const source_path = resolve(path);
  const { dev, ino } = statSync(path);
  return { source_path, dev, ino };
}

const sameFile = (a, b) => a.source_path === b.source_path && a.dev === b.dev && a.ino === b.ino;

function gateStamp(state, path) {
  const fast = sourceStamp(path, realpathSync.native);
  return sameFile(state, fast) ? fast : sourceStamp(path);
}

function continuous(db, previous, current) {
  if (!sameFile(previous, current) || previous.user_version !== current.user_version ||
      previous.metadata_schema_version !== current.metadata_schema_version || current.log_high_water < previous.log_high_water ||
      current.last_sequence < previous.anchor_sequence) return false;
  const anchor = get(db, T3_ANCHOR_SQL, previous.anchor_sequence);
  return anchor ? sha(anchor) === previous.anchor_digest : current.log_high_water >= previous.anchor_sequence;
}

function cacheCount(db) {
  return get(db, "SELECT 1 FROM sqlite_schema WHERE name='t3_open_turn_items'")
    ? get(db, 'SELECT count(*) AS n FROM t3_open_turn_items').n : -1;
}

function ensureOpenCache(db, expected) {
  const actual = cacheCount(db);
  if (actual === expected && actual >= 0) return;
  transaction(db, 'BEGIN IMMEDIATE', () => {
    if (actual < 0) db.exec(`CREATE TABLE t3_open_turn_items (
  turn_item_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL
);
CREATE INDEX open_thread_idx ON t3_open_turn_items(thread_id);`);
    db.exec(`DELETE FROM t3_open_turn_items;
      INSERT INTO t3_open_turn_items
      SELECT f.turn_item_id,f.thread_id FROM t3_turn_item_facts f JOIN t3_thread_attrs a USING(thread_id)
      WHERE f.present=1 AND a.deleted_at IS NULL AND f.status NOT IN ('completed','failed','cancelled','interrupted')`);
  });
}

/** Read the persisted cursor and test the current source identity without a writer or a lock. */
export function checkT3Gate(tele, source, paths, now, opened) {
  const persisted = () => {
    if (!supportsSchema(userVersion(tele), 3) || hasPendingRestore(paths.store)) return null;
    const cursor = get(tele, "SELECT * FROM ingest_cursors WHERE source='t3'");
    const state = boundT3State(tele, cursor, get);
    if (!state || now >= state.canary_due_at || now >= state.next_verify_due_at || state.pending_reconcile ||
        cacheCount(tele) !== state.open_cache_rows ||
        readT3Work(tele, get) ||
        get(tele, 'SELECT 1 FROM t3_thread_verify WHERE pending_since IS NOT NULL LIMIT 1')) return null;
    return { cursor, state };
  };
  const saved = transaction(tele, 'BEGIN', persisted);
  if (!saved) return null;
  const { cursor, state } = saved;
  const before = gateStamp(state, paths.source);
  if (!sameFile(state, before) || (opened && !sameFile(opened, before))) return null;
  const matches = transaction(source, 'BEGIN', () => userVersion(source) === state.user_version &&
    matchesT3Watermark(source, state, cursor, get));
  return matches && sameFile(state, gateStamp(state, paths.source)) ? { skipped: true, last_sequence: cursor.last_sequence } : null;
}

function recordCaptureFailure(tele, id, error, generation, now) {
  transaction(tele, 'BEGIN IMMEDIATE', () => {
    if (error instanceof ThreadConflict) {
      run(tele, `INSERT OR IGNORE INTO t3_conflicts VALUES (?,?,?,?)`, id, generation, now.toISOString(), error.message);
    } else {
      run(tele, `INSERT INTO t3_thread_verify(thread_id,pending_since,failures,last_failed_at,reason) VALUES (?,?,1,?,?)
        ON CONFLICT(thread_id) DO UPDATE SET pending_since=coalesce(pending_since,excluded.pending_since),
        failures=failures+1,last_failed_at=excluded.last_failed_at,reason=excluded.reason`, id, +now, +now, error.message);
    }
  });
}

function updateVerifiedThread(tele, id, data, now) {
  const { captured, owner } = data;
  const verified = captured.full === true || captured.unfreeze;
  run(tele, `INSERT INTO t3_thread_verify(thread_id,generation_id,live_item_count,verified_at,due_at) VALUES (?,?,?,?,?)
    ON CONFLICT(thread_id) DO UPDATE SET generation_id=excluded.generation_id,live_item_count=excluded.live_item_count,
    verified_at=coalesce(excluded.verified_at,verified_at),due_at=CASE WHEN excluded.verified_at IS NULL THEN due_at ELSE excluded.due_at END,
    pending_since=NULL,failures=0,last_failed_at=NULL,reason=NULL`,
  id, owner ?? null, captured.liveItemCount ?? captured.data.attr.item_count, verified ? +now : null, verified ? +now + T3_VERIFY_MS : 0);
}

function writeT3Work(tele, generation, snapshot) {
  upsert(tele, 't3_baseline_work', 'source', { source: 't3', generation_id: generation, snapshot_json: JSON.stringify(snapshot) });
}

function commitBatch(tele, source, batch, context, finish) {
  const { generation, now, checkContinuity, beforeCommit } = context;
  const { capturedAt, captures } = transaction(source, 'BEGIN', () => {
    const capturedAt = checkContinuity(context.floor);
    const captures = batch.map(([id, full]) => {
      try { return { id, data: captureInGeneration(source, tele, id, full, generation) }; }
      catch (error) {
        if (error instanceof ThreadCaptureError) return { id, error };
        if ([5, 6].includes(error.errcode)) return { id, error: new ThreadCaptureError('T3 projection busy') };
        if (error.errcode === 1 && error.message === 'malformed JSON') {
          return { id, error: new ThreadCaptureError('invalid T3 projection payload') };
        }
        throw error;
      }
    });
    return { capturedAt, captures };
  });
  if (!sameFile(context.opened, sourceStamp(context.path))) throw new Error('T3 source path changed during capture');
  for (const capture of captures) {
    if (capture.error) recordCaptureFailure(tele, capture.id, capture.error, generation, now);
  }
  const valid = captures.filter(c => !c.error);
  for (;;) {
    let failed;
    try {
      transaction(tele, 'BEGIN IMMEDIATE', () => {
        for (const { id, data } of valid) {
          failed = id;
          applyCapture(tele, data.captured);
          updateVerifiedThread(tele, id, data, now);
          run(tele, 'DELETE FROM t3_conflicts WHERE thread_id=? AND generation_id=?', id, generation);
        }
        failed = undefined;
        beforeCommit?.(batch.map(([id]) => id));
        transaction(source, 'BEGIN', () => checkContinuity(capturedAt));
        if (finish) finish(capturedAt);
        else writeT3Work(tele, generation, capturedAt);
      });
      context.floor = capturedAt;
      return;
    } catch (error) {
      if (!(failed && error instanceof ThreadCaptureError)) throw error;
      recordCaptureFailure(tele, failed, error, generation, now);
      valid.splice(valid.findIndex(c => c.id === failed), 1);
    }
  }
}

/** Ingest short source snapshots; publish their shared header watermark in the final batch. */
export function ingestT3(env = process.env, {
  now = new Date(), acquireLock = acquireIngestLock, openWriter = openTelemetryWriter, beforeLock, beforeCommit
} = {}) {
  const paths = { store: telemetryPath(env), source: t3SourcePath(env) };
  let tele, lock, source, opened;
  const openSource = () => {
    opened = sourceStamp(paths.source);
    source = new DatabaseSync(paths.source, { readOnly: true });
    source.exec('PRAGMA busy_timeout=3000');
  };
  try {
    try {
      if (!hasPendingRestore(paths.store)) openSource();
      tele = source && openTelemetryReader(env);
      const skipped = tele && checkT3Gate(tele, source, paths, +now, opened);
      if (skipped) return skipped;
    } catch (error) {
      if (error.code !== 'ENOENT' && ![5, 6].includes(error.errcode)) throw error;
    } finally {
      tele?.close();
      source?.close();
      tele = source = undefined;
    }
    beforeLock?.();
    lock = acquireLock(env);
    openSource();
    tele = openWriter(env);
    const skipped = checkT3Gate(tele, source, paths, +now, opened);
    if (skipped) return skipped;
    const cursor = get(tele, "SELECT * FROM ingest_cursors WHERE source='t3'");
    const previous = get(tele, "SELECT * FROM t3_source_state WHERE source='t3'");
    const working = readT3Work(tele, get);
    const bound = boundT3State(tele, cursor, get);
    ensureOpenCache(tele, previous?.open_cache_rows);
    const snapshot = () => {
      const value = sourceSnapshot(source, get);
      if (!sameFile(opened, value) || !sameFile(value, sourceStamp(paths.source))) throw new Error('T3 source path changed during capture');
      return value;
    };
    const header = transaction(source, 'BEGIN', () => {
      const current = snapshot();
      const resume = working && continuous(source, working.snapshot, current);
      const replay = Boolean(working && (!working.snapshot.committed_floor || !resume));
      const sameLineage = previous && cursor && previous.bound_ingested_at === cursor.ingested_at &&
        continuous(source, previous, current);
      const generation = (resume ? working.generation : sameLineage ? previous.generation_id : null) ?? randomUUID();
      const baseline = !bound || !sameLineage || replay;
      const gap = !baseline && get(source, `SELECT count(*) AS n FROM ${E} WHERE sequence>? AND sequence<=?`,
        cursor.last_sequence, current.last_sequence).n !== current.last_sequence - cursor.last_sequence;
      const canary = baseline || gap || +now >= previous.canary_due_at;
      return { current, generation, baseline, replay, canary, ...collectCandidates(source, tele, cursor, current, baseline, canary) };
    });
    const { current, generation, baseline, replay, canary, candidates } = header;
    if (baseline) transaction(tele, 'BEGIN IMMEDIATE', () => writeT3Work(tele, generation, current));
    const passGaps = bound ? [...JSON.parse(bound.pass_gaps), Math.max(0, +now - Date.parse(cursor.ingested_at))].slice(-8) : [];
    const verification = baseline ? [] : verificationPicks(tele, +now, passGaps, candidates);
    const checkContinuity = floor => {
      const latest = snapshot();
      if (!continuous(source, current, latest) || (floor !== current && !continuous(source, floor, latest))) {
        throw new Error('T3 source lineage changed during capture');
      }
      return latest;
    };
    const finish = capturedAt => {
      const ingested = now.toISOString();
      const provenance = get(tele, "SELECT 1 FROM sqlite_schema WHERE name='telemetry_restore_provenance'")
        ? get(tele, 'SELECT max(restored_at) AS at FROM telemetry_restore_provenance').at : null;
      const { last_sequence, updated_at, ...identity } = current;
      const state = { source: 't3', ...identity, generation_id: generation,
        canary_at: canary ? ingested : previous.canary_at, canary_due_at: canary ? +now + HOUR : previous.canary_due_at,
        canary_mismatches: canary ? header.canary_mismatches : previous.canary_mismatches,
        canary_threads: canary ? header.canary_threads : previous.canary_threads,
        next_verify_due_at: get(tele, `SELECT min(coalesce(v.due_at,0)) AS at FROM t3_thread_attrs a
          LEFT JOIN t3_thread_verify v USING(thread_id) WHERE a.frozen=0`).at ?? VERIFY_NEVER,
        pending_reconcile: get(tele, 'SELECT count(*) AS n FROM t3_thread_verify WHERE pending_since IS NOT NULL').n,
        conflicts: get(tele, 'SELECT count(*) AS n FROM t3_conflicts WHERE generation_id=?', generation).n,
        open_cache_rows: cacheCount(tele), bound_ingested_at: ingested,
        baseline_at: baseline ? (provenance > ingested ? provenance : ingested) : previous.baseline_at,
        state_version: T3_STATE_VERSION, pass_gaps: JSON.stringify(passGaps) };
      upsert(tele, 'ingest_cursors', 'source', { source: 't3', identity: sha(state), last_sequence,
        anchor: current.anchor_digest, watermark_updated_at: updated_at, swept_at: state.canary_at, ingested_at: ingested });
      upsert(tele, 't3_source_state', 'source', state);
      if (replay && state.pending_reconcile > 0) return;
      if (capturedAt.last_sequence > last_sequence) writeT3Work(tele, generation, { ...capturedAt, committed_floor: true });
      else run(tele, "DELETE FROM t3_baseline_work WHERE source='t3'");
    };
    const context = { generation, now, checkContinuity, beforeCommit, opened, path: paths.source, floor: current };
    const deadline = performance.now() + 120_000;
    const work = [...candidates, ...verification];
    let processed = 0;
    while (work.length - processed > 16 && (processed < candidates.length || performance.now() < deadline)) {
      commitBatch(tele, source, work.slice(processed, processed + 16), context);
      processed += 16;
    }
    const remaining = performance.now() < deadline || processed < candidates.length
      ? work.slice(processed, processed + 16) : [];
    commitBatch(tele, source, remaining, context, finish);
    return { skipped: false, last_sequence: current.last_sequence, threads: processed + remaining.length };
  } finally { try { source?.close(); tele?.close(); } finally { lock?.release(); } }
}

/** Call under the exclusive ingester lock with a readonly source and an upstream mutation fence.
 * Returns proof for the captured snapshot, not authorization to delete a T3 thread.
 */
export function verifyThreadArchived(telemetryDb, t3Db, threadId) {
  try {
    return transaction(telemetryDb, 'BEGIN IMMEDIATE', () => {
      if (t3IngestInProgress(telemetryDb)) return { ok: false, reason: 'ingest-in-progress' };
      const fail = reason => {
        run(telemetryDb, 'DELETE FROM t3_archived_threads WHERE thread_id=? AND NOT EXISTS (SELECT 1 FROM t3_thread_attrs a WHERE a.thread_id=t3_archived_threads.thread_id AND a.frozen=1)', threadId);
        return { ok: false, reason };
      };
      return transaction(t3Db, 'BEGIN', () => {
        const snapshot = sourceSnapshot(t3Db);
        const cursor = get(telemetryDb, "SELECT * FROM ingest_cursors WHERE source='t3'");
        const state = boundT3State(telemetryDb, cursor, get);
        if (!state || !continuous(t3Db, state, snapshot)) return fail('source identity changed');
        const thread = get(t3Db, `SELECT * FROM ${P}threads WHERE thread_id=?`, threadId);
        if (!thread || thread.deleted_at !== null) return fail('thread absent or deleted');
        const data = readThread(t3Db, thread);
        const { attr, facts, providerFacts, runs } = data;
        if (facts.some(f => !ITEM_TYPES.has(f.item_type))) return fail('unsupported T3 item type');
        if (!attr.settled_at || !Number.isFinite(Date.parse(attr.settled_at)) ||
            [...facts, ...providerFacts].some(r => !TERMINAL.has(r.status)) || runs.some(r => r.status !== 'rolled_back' && !TERMINAL.has(r.status))) return fail('thread is not settled and terminal');
        if (facts.filter(f => f.eligible).length !== attr.item_count) return fail('eligible item count mismatch');
        const stored = get(telemetryDb, 'SELECT thread_id,project_id,updated_at,settled_at,deleted_at,frozen,item_count,max_ordinal,digest,thread_content_digest,runs_digest,instance,model FROM t3_thread_attrs WHERE thread_id=?', threadId);
        const storedHistory = rows(telemetryDb, 'SELECT turn_item_id,thread_id,run_key,item_type,tool_name,status,error_kind,created_at,updated_at,ordinal,digest,present,eligible,session,head,missing,group_key FROM t3_turn_item_facts WHERE thread_id=? ORDER BY turn_item_id', threadId);
        const storedItems = storedHistory.filter(f => f.present);
        const storedTurns = rows(telemetryDb, 'SELECT provider_turn_id,thread_id,status,digest,present,model,input_tokens,output_tokens,cached_input_tokens,reasoning_tokens,usage_status,provider_thread_id,run_attempt_id FROM t3_provider_turn_facts WHERE thread_id=? AND present=1 ORDER BY provider_turn_id', threadId);
        const rollups = rows(telemetryDb, 'SELECT thread,session,day,tool,status,head,missing,n,live_n,instance,model,group_key FROM t3_thread_tool_rollups WHERE thread=? ORDER BY group_key', threadId);
        const items = [...facts].sort((a,b) => byId(a.turn_item_id, b.turn_item_id));
        if (!stored || !same(stored, attr) || !same(storedItems, items) || !same(storedTurns, providerFacts) ||
            !same(rollups, expectedRollups(storedHistory, attr))) return fail('thread history differs from live projection');
        const manifest = { thread_id: threadId, archived_at: new Date().toISOString(), item_count: facts.length,
          items_sha256: sha(items), provider_turns_count: providerFacts.length, settled_at: attr.settled_at,
          snapshot_sequence: snapshot.last_sequence, identity: cursor.identity, snapshot_sha256: sha([attr, items, providerFacts]), superseded_at: null };
        upsert(telemetryDb, 't3_archived_threads', 'thread_id', manifest);
        return { ok: true, ...manifest };
      });
    });
  } catch (e) {
    try { run(telemetryDb, 'DELETE FROM t3_archived_threads WHERE thread_id=? AND NOT EXISTS (SELECT 1 FROM t3_thread_attrs a WHERE a.thread_id=t3_archived_threads.thread_id AND a.frozen=1)', threadId); } catch { return { ok: false, reason: 'archive verification failed and manifest could not be invalidated' }; }
    return { ok: false, reason: String(e.message ?? e) };
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try { console.log(JSON.stringify(ingestT3())); }
  catch (error) { console.error(error.message); process.exitCode = 1; }
}
