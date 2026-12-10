#!/usr/bin/env node
/*
# standalone-cli: chief — incremental T3 telemetry ingester
*/
import { pathToFileURL } from 'node:url';
import { DatabaseSync } from 'node:sqlite';
import { acquireIngestLock, openTelemetryWriter } from './db.mjs';
import { HEAD, MISSING, HOOK_TOOL, t3SourcePath, T3_SWEEP_MS, sourceSnapshot, sha } from './read.mjs';
import { guardOf, toolName } from '../eval/worker-digest/t3-tool-health.mjs';

const P = 'orchestration_v2_projection_';
const E = 'orchestration_v2_events';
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

function readThread(db, thread, incremental = null) {
  const id = thread.thread_id;
  const providers = rows(db, `SELECT * FROM ${P}provider_turns WHERE thread_id=? ORDER BY provider_turn_id`, id);
  const runs = rows(db, `SELECT * FROM ${P}runs WHERE thread_id=? ORDER BY run_id`, id);
  const sessions = new Map(rows(db, `SELECT * FROM ${P}provider_threads WHERE thread_id=? ORDER BY provider_thread_id`, id).map(r => [r.provider_thread_id, r]));
  const threadPayload = JSON.parse(thread.payload_json);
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
    const payload = JSON.parse(item.payload_json);
    if (!ITEM_STATUSES.has(item.status) || !Number.isSafeInteger(item.ordinal)) throw new Error('unsupported T3 item status/ordinal');
    if (item.provider_thread_id && !sessions.has(item.provider_thread_id)) {
      sessions.set(item.provider_thread_id, get(db, `SELECT * FROM ${P}provider_threads WHERE provider_thread_id=?`, item.provider_thread_id) ?? null);
    }
    const sessionRow = sessions.get(item.provider_thread_id);
    const session = sessionRow ? text(JSON.parse(sessionRow.payload_json).nativeThreadRef?.nativeId) : null;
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
    const payload = JSON.parse(p.payload_json);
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
    if (prior && prior.thread_id !== id) throw new Error('T3 item identity collision');
    if (archive && (!verifiedItems.has(f.turn_item_id) || !prior || !same({ ...prior, present: 1 }, f))) superseded = true;
    upsert(db, 't3_turn_item_facts', 'turn_item_id', f);
  }
  for (const f of providerFacts) {
    const prior = get(db, 'SELECT * FROM t3_provider_turn_facts WHERE provider_turn_id=?', f.provider_turn_id);
    if (prior && prior.thread_id !== id) throw new Error('T3 provider turn identity collision');
    if (archive && (!verifiedTurns.has(f.provider_turn_id) || !prior || !same({ ...prior, present: 1 }, f))) superseded = true;
    upsert(db, 't3_provider_turn_facts', 'provider_turn_id', f);
  }
  const all = rows(db, 'SELECT * FROM t3_turn_item_facts WHERE thread_id=? ORDER BY turn_item_id', id);
  const current = all.filter(f => f.present);
  if (current.filter(f => f.eligible).length !== attr.item_count) throw new Error(`T3 eligible item count mismatch for ${id}`);
  attr.max_ordinal = current.reduce((max, f) => Math.max(max, f.ordinal), -1);
  upsert(db, 't3_thread_attrs', 'thread_id', attr);
  run(db, 'DELETE FROM t3_open_turn_items WHERE thread_id=?', id);
  for (const f of current) if (!attr.deleted_at && !TERMINAL.has(f.status)) run(db, 'INSERT INTO t3_open_turn_items VALUES (?,?)', f.turn_item_id, id);
  run(db, 'DELETE FROM t3_thread_tool_rollups WHERE thread=?', id);
  for (const r of expectedRollups(all, attr)) run(db, 'INSERT INTO t3_thread_tool_rollups VALUES (?,?,?,?,?,?,?,?,?,?,?,?)', ...Object.values(r));
  if (!attr.deleted_at) run(db, 'DELETE FROM t3_archived_threads WHERE thread_id=?', id);
  else if (superseded) run(db, 'UPDATE t3_archived_threads SET superseded_at=? WHERE thread_id=?', attr.deleted_at, id);
}

function collectCandidates(source, tele, cursor, snapshot, now, reset, sweep) {
  const candidates = new Map();
  const add = (id, full) => candidates.set(id, Boolean(full || candidates.get(id)));
  const from = reset || sweep ? '' : new Date(Date.parse(cursor.watermark_updated_at) - 10 * 60_000).toISOString();
  for (const { project_id } of rows(source, `SELECT project_id FROM projection_projects UNION SELECT DISTINCT project_id FROM ${P}threads`)) {
    for (const { thread_id } of rows(source, `SELECT thread_id FROM ${P}threads WHERE project_id=? AND updated_at>=?`, project_id, from)) add(thread_id, reset || sweep);
  }
  if (!reset) {
    const coverage = get(source, `SELECT count(*) AS n FROM ${E} WHERE sequence>? AND sequence<=?`, cursor.last_sequence, snapshot.last_sequence);
    if (coverage.n !== snapshot.last_sequence - cursor.last_sequence) {
      for (const { thread_id } of rows(source, `SELECT thread_id FROM ${P}threads`)) add(thread_id, true);
      for (const { thread_id } of rows(tele, 'SELECT thread_id FROM t3_thread_attrs')) add(thread_id, true);
    } else {
      for (const { thread_id } of rows(source, `SELECT DISTINCT thread_id FROM ${E} WHERE sequence>? AND sequence<=?`, cursor.last_sequence, snapshot.last_sequence)) add(thread_id, true);
    }
    const recent = new Date(now.getTime() - T3_SWEEP_MS).toISOString();
    for (const { thread_id } of rows(tele, 'SELECT thread_id FROM t3_thread_attrs WHERE frozen=0 AND (settled_at IS NULL OR updated_at>=?)', recent)) add(thread_id, sweep);
  }
  if (reset || sweep) {
    for (const { thread_id } of rows(tele, 'SELECT thread_id FROM t3_thread_attrs')) add(thread_id, true);
  }
  return [...candidates];
}

function captureThread(source, tele, id, full) {
  const thread = get(source, `SELECT * FROM ${P}threads WHERE thread_id=?`, id);
  const prior = get(tele, 'SELECT * FROM t3_thread_attrs WHERE thread_id=?', id);
  if (!thread) return { id, missing: true };
  if (prior?.frozen && prior.deleted_at) {
    if (!thread.deleted_at) throw new Error('T3 reset reused a frozen thread identity');
    const live = readThread(source, thread);
    if (live.facts.some(f => {
      const archived = get(tele, 'SELECT * FROM t3_turn_item_facts WHERE turn_item_id=? AND thread_id=?', f.turn_item_id, id);
      return !archived || !same({ ...archived, present: 1, eligible: f.eligible }, f);
    }) || (live.facts.length && (live.attr.model !== prior.model || live.attr.instance !== prior.instance))) {
      throw new Error('T3 frozen source items changed; preserved history cannot certify current view');
    }
    if (live.providerFacts.some(f => {
      const archived = get(tele, 'SELECT * FROM t3_provider_turn_facts WHERE provider_turn_id=? AND thread_id=?', f.provider_turn_id, id);
      return !archived || !same({ ...archived, present: 1 }, f);
    })) throw new Error('T3 frozen provider turn data changed; preserved history cannot certify current view');
    return { id, frozenItems: live.facts.map(f => f.turn_item_id), frozenTurns: live.providerFacts.map(f => f.provider_turn_id) };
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

function applyCapture(tele, captured) {
  if (!captured) return;
  if (captured.missing) {
    run(tele, 'UPDATE t3_thread_attrs SET frozen=1 WHERE thread_id=?', captured.id);
    run(tele, 'UPDATE t3_turn_item_facts SET present=0 WHERE thread_id=?', captured.id);
    run(tele, 'UPDATE t3_provider_turn_facts SET present=0 WHERE thread_id=?', captured.id);
    run(tele, 'DELETE FROM t3_open_turn_items WHERE thread_id=?', captured.id);
    run(tele, 'UPDATE t3_thread_tool_rollups SET live_n=0 WHERE thread=?', captured.id);
  } else if (captured.frozenItems) {
    for (const [table, key, ids] of [['t3_turn_item_facts', 'turn_item_id', captured.frozenItems], ['t3_provider_turn_facts', 'provider_turn_id', captured.frozenTurns]]) {
      run(tele, `UPDATE ${table} SET present=CASE WHEN ${key} IN (SELECT value FROM json_each(?)) THEN 1 ELSE 0 END WHERE thread_id=?`, JSON.stringify(ids), captured.id);
      if (get(tele, `SELECT count(*) AS n FROM ${table} WHERE thread_id=? AND present=1`, captured.id).n !== ids.length) throw new Error('T3 frozen thread contains unrecorded facts');
    }
    run(tele, `WITH counts AS (SELECT group_key,count(*) AS n FROM t3_turn_item_facts WHERE thread_id=? AND present=1 AND tool_name IS NOT NULL GROUP BY group_key)
      UPDATE t3_thread_tool_rollups SET live_n=coalesce((SELECT n FROM counts WHERE counts.group_key=t3_thread_tool_rollups.group_key),0) WHERE thread=?`, captured.id, captured.id);
  } else {
    writeThread(tele, captured.data, captured.full);
    if (captured.data.attr.deleted_at) run(tele, 'UPDATE t3_thread_attrs SET frozen=1 WHERE thread_id=?', captured.data.attr.thread_id);
  }
}

/** Ingest bounded source snapshots atomically; throws on source churn without advancing the cursor. */
export function ingestT3(env = process.env, { now = new Date() } = {}) {
  const lock = acquireIngestLock(env);
  let source, tele;
  try {
    source = new DatabaseSync(t3SourcePath(env), { readOnly: true });
    source.exec('PRAGMA busy_timeout=3000');
    tele = openTelemetryWriter(env);
    const cursor = get(tele, 'SELECT * FROM ingest_cursors WHERE source=?', 't3');
    const version = get(source, 'PRAGMA data_version').data_version;
    const unchanged = () => {
      if (get(source, 'PRAGMA data_version').data_version !== version) throw new Error('T3 source changed during capture; retry from prior cursor');
    };
    const header = transaction(source, 'BEGIN', () => {
      const snapshot = sourceSnapshot(source);
      const reset = !cursor || cursor.identity !== snapshot.identity || cursor.last_sequence > snapshot.last_sequence ||
        cursor.anchor !== sha(get(source, `SELECT * FROM ${E} WHERE sequence=?`, cursor.last_sequence) ?? null);
      const sweep = reset || now.getTime() - Date.parse(cursor.swept_at) >= T3_SWEEP_MS;
      if (!reset && !sweep && cursor.last_sequence === snapshot.last_sequence) return { snapshot, skipped: true };
      return { snapshot, sweep, candidates: collectCandidates(source, tele, cursor, snapshot, now, reset, sweep) };
    });
    unchanged();
    const { snapshot, sweep, candidates } = header;
    if (header.skipped) return { skipped: true, last_sequence: snapshot.last_sequence };
    return transaction(tele, 'BEGIN IMMEDIATE', () => {
      for (let i = 0; i < candidates.length; i += 16) {
        unchanged();
        const batch = transaction(source, 'BEGIN', () => candidates.slice(i, i + 16).map(([id, full]) => captureThread(source, tele, id, full)));
        unchanged();
        for (const captured of batch) applyCapture(tele, captured);
      }
      upsert(tele, 'ingest_cursors', 'source', { source: 't3', identity: snapshot.identity, last_sequence: snapshot.last_sequence,
        anchor: snapshot.anchor, watermark_updated_at: snapshot.updated_at, swept_at: sweep ? now.toISOString() : cursor.swept_at,
        ingested_at: now.toISOString() });
      return { skipped: false, last_sequence: snapshot.last_sequence, threads: candidates.length };
    });
  } finally { try { source?.close(); tele?.close(); } finally { lock.release(); } }
}

/** Call under the exclusive ingester lock with a readonly source and an upstream mutation fence.
 * Returns proof for the captured snapshot, not authorization to delete a T3 thread.
 */
export function verifyThreadArchived(telemetryDb, t3Db, threadId) {
  try {
    return transaction(telemetryDb, 'BEGIN IMMEDIATE', () => {
      const fail = reason => {
        run(telemetryDb, 'DELETE FROM t3_archived_threads WHERE thread_id=? AND NOT EXISTS (SELECT 1 FROM t3_thread_attrs a WHERE a.thread_id=t3_archived_threads.thread_id AND a.frozen=1)', threadId);
        return { ok: false, reason };
      };
      return transaction(t3Db, 'BEGIN', () => {
        const snapshot = sourceSnapshot(t3Db);
        const cursor = get(telemetryDb, 'SELECT * FROM ingest_cursors WHERE source=?', 't3');
        if (!cursor || cursor.identity !== snapshot.identity || cursor.last_sequence > snapshot.last_sequence ||
            cursor.anchor !== sha(get(t3Db, `SELECT * FROM ${E} WHERE sequence=?`, cursor.last_sequence) ?? null)) return fail('source identity changed');
        const thread = get(t3Db, `SELECT * FROM ${P}threads WHERE thread_id=?`, threadId);
        if (!thread || thread.deleted_at !== null) return fail('thread absent or deleted');
        const data = readThread(t3Db, thread);
        const { attr, facts, providerFacts, runs } = data;
        if (facts.some(f => !ITEM_TYPES.has(f.item_type))) return fail('unsupported T3 item type');
        if (!attr.settled_at || !Number.isFinite(Date.parse(attr.settled_at)) ||
            [...facts, ...providerFacts].some(r => !TERMINAL.has(r.status)) || runs.some(r => r.status !== 'rolled_back' && !TERMINAL.has(r.status))) return fail('thread is not settled and terminal');
        if (facts.filter(f => f.eligible).length !== attr.item_count) return fail('eligible item count mismatch');
        const stored = get(telemetryDb, 'SELECT * FROM t3_thread_attrs WHERE thread_id=?', threadId);
        const storedHistory = rows(telemetryDb, 'SELECT * FROM t3_turn_item_facts WHERE thread_id=? ORDER BY turn_item_id', threadId);
        const storedItems = storedHistory.filter(f => f.present);
        const storedTurns = rows(telemetryDb, 'SELECT * FROM t3_provider_turn_facts WHERE thread_id=? AND present=1 ORDER BY provider_turn_id', threadId);
        const rollups = rows(telemetryDb, 'SELECT * FROM t3_thread_tool_rollups WHERE thread=? ORDER BY group_key', threadId);
        const items = [...facts].sort((a,b) => byId(a.turn_item_id, b.turn_item_id));
        if (!stored || !same(stored, attr) || !same(storedItems, items) || !same(storedTurns, providerFacts) ||
            !same(rollups, expectedRollups(storedHistory, attr))) return fail('thread history differs from live projection');
        const manifest = { thread_id: threadId, archived_at: new Date().toISOString(), item_count: facts.length,
          items_sha256: sha(items), provider_turns_count: providerFacts.length, settled_at: attr.settled_at,
          snapshot_sequence: snapshot.last_sequence, identity: snapshot.identity, snapshot_sha256: sha([attr, items, providerFacts]), superseded_at: null };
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
