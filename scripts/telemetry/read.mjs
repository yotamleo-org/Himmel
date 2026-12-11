import { createHash } from 'node:crypto';
import { lstatSync, realpathSync, statSync } from 'node:fs';
import { homedir, userInfo } from 'node:os';
import { dirname, isAbsolute, join, resolve, relative, sep } from 'node:path';
import { DatabaseSync } from 'node:sqlite';

const FILE = 'himmel-telemetry.db';
const inside = (parent, child) => {
  const rel = relative(parent, child);
  return rel === '' || (!isAbsolute(rel) && rel !== '..' && !rel.startsWith('..' + sep));
};

export function checkPath(file, directory, mode) {
  let st;
  try { st = lstatSync(file); } catch (e) { if (e.code === 'ENOENT') return false; throw e; }
  if (st.isSymbolicLink()) throw new Error(`telemetry symlink: ${file}`);
  if (!(directory ? st.isDirectory() : st.isFile()) || st.uid !== process.getuid() || (!directory && st.nlink !== 1) ||
      (st.mode & 0o777) !== mode) throw new Error(`unsafe telemetry path: ${file}`);
  return true;
}

/** Resolve the store path without following incoming override symlinks. */
export function telemetryPath(env = process.env) {
  const home = env.HOME || homedir();
  const dir = env.HIMMEL_TELEMETRY_DB_DIR || join(home, '.himmel', 'state', 'telemetry');
  if (!isAbsolute(dir) || !isAbsolute(home)) throw new Error('telemetry paths must be absolute');
  const root = resolve(dir);
  const actualHome = userInfo().homedir;
  for (const state of [join(home, '.himmel', 'state', 'db'), join(actualHome, '.himmel', 'state', 'db'), env.HIMMEL_STATE_DB_DIR].filter(Boolean)) {
    if (inside(resolve(state), root) || inside(root, resolve(state))) throw new Error('telemetry/state DB overlap');
  }
  if (env.HIMMEL_TELEMETRY_DB_DIR) {
    const scratch = env.HIMMEL_TMP_ROOT || join(actualHome, 'himmel_tmp');
    const privateState = join(actualHome, '.himmel');
    if (inside(privateState, root) || inside(root, privateState)) throw new Error('telemetry override overlaps live state');
    if (!scratch || !isAbsolute(scratch) || realpathSync(scratch) !== resolve(scratch) ||
        !inside(resolve(scratch), root) || root === resolve(scratch) ||
        !inside(resolve(scratch), resolve(home)) || resolve(home) === resolve(scratch)) {
      throw new Error('telemetry override must be under a canonical scratch root with scratch HOME');
    }
  }
  for (let path = root; ; path = dirname(path)) {
    try {
      const st = lstatSync(path);
      if (st.isSymbolicLink()) throw new Error(`telemetry symlink: ${path}`);
      if (!st.isDirectory()) throw new Error(`not a directory: ${path}`);
      if (inside(env.HIMMEL_TELEMETRY_DB_DIR ? (env.HIMMEL_TMP_ROOT || join(actualHome, 'himmel_tmp')) : home, path) &&
          (st.uid !== process.getuid() || (st.mode & 0o022))) throw new Error(`unsafe telemetry ancestor: ${path}`);
      try { lstatSync(join(path, '.git')); throw new Error(`telemetry within Git: ${path}`); }
      catch (e) { if (e.code !== 'ENOENT') throw e; }
    } catch (e) { if (e.code !== 'ENOENT') throw e; }
    if (dirname(path) === path) break;
  }
  checkPath(root, true, 0o700);
  for (const name of [FILE, FILE + '-wal', FILE + '-shm', 'ingest.lock']) checkPath(join(root, name), false, 0o600);
  return join(root, FILE);
}

export function openTelemetryReader(env = process.env, BunDatabase) {
  const file = telemetryPath(env);
  if (!checkPath(file, false, 0o600)) return null;
  return BunDatabase ? new BunDatabase(file, { readonly: true }) : new DatabaseSync(file, { readOnly: true });
}

const OUT = "json_extract(payload_json, '$.output')";
const FAILED_TEXT = `status = 'failed' AND json_type(payload_json, '$.output') = 'text'`;
const AFTER_HOOK = `instr(${OUT}, 'hook error: ') + 12`;
export const HEAD = `CASE WHEN NOT (${FAILED_TEXT}) THEN NULL
  WHEN ${OUT} LIKE 'Error: PreToolUse:%hook error: %'
    THEN substr(${OUT}, CASE WHEN instr(${OUT}, '; fi]: ') > 0 THEN instr(${OUT}, '; fi]: ') + 7
      WHEN substr(${OUT}, ${AFTER_HOOK}, 1) = '[' AND instr(substr(${OUT}, ${AFTER_HOOK}), '"]: ') > 0 THEN ${AFTER_HOOK} + instr(substr(${OUT}, ${AFTER_HOOK}), '"]: ') + 3
      ELSE ${AFTER_HOOK} END, 80)
  WHEN ${OUT} LIKE 'tool call denied by pre-tool hook: {%' AND instr(${OUT}, '"permissionDecisionReason":"') > 0
    THEN substr(${OUT}, instr(${OUT}, '"permissionDecisionReason":"') + 28, 80)
  WHEN ${OUT} LIKE 'tool call denied by pre-tool hook: %' THEN substr(${OUT}, 36, 80) END`;
export const MISSING = `CASE WHEN ${FAILED_TEXT} AND (${OUT} LIKE 'Error: No such tool available: %' OR ${OUT} LIKE 'Tool ''%'' not found%'
  OR ${OUT} LIKE 'calling "tools/call": Tool ''%'' not found%') THEN 1 ELSE 0 END`;
export const HOOK_TOOL = `CASE WHEN ${FAILED_TEXT} AND ${OUT} LIKE 'Error: PreToolUse:% hook error: %' THEN substr(${OUT}, 19, instr(${OUT}, ' hook error: ') - 19) END`;

export const t3SourcePath = (env = process.env) => join(env.T3CODE_HOME || join(env.HOME || homedir(), '.t3'), 'userdata', 'statev2.sqlite');
export const T3_SWEEP_MS = 15 * 60 * 1000;

const canonical = value => JSON.stringify(value, (_, v) => v && typeof v === 'object' && !Array.isArray(v)
  ? Object.fromEntries(Object.keys(v).sort().map(k => [k, v[k]])) : v);
export const sha = value => createHash('sha256').update(canonical(value)).digest('hex');

const P = 'orchestration_v2_projection_';
const E = 'orchestration_v2_events';
const get = (db, sql, ...args) => db.prepare(sql).get(...args);
const rows = (db, sql, ...args) => db.prepare(sql).all(...args);
export function sourceSnapshot(db) {
  const metadata = get(db, `SELECT schema_version,last_sequence,updated_at FROM ${P}metadata WHERE projection_name='thread-projections'`);
  if (!metadata || ![1, 2].includes(metadata.schema_version) || !Number.isSafeInteger(metadata.last_sequence) || metadata.last_sequence < 0 ||
      !Number.isFinite(Date.parse(metadata.updated_at))) throw new Error('unsupported T3 projection metadata');
  const source = realpathSync(rows(db, 'PRAGMA database_list').find(r => r.name === 'main').file);
  const { dev, ino } = statSync(source);
  const first = get(db, `SELECT sequence,event_id FROM ${E} WHERE event_type='thread.created' ORDER BY sequence LIMIT 1`);
  const anchor = get(db, `SELECT * FROM ${E} WHERE sequence=?`, metadata.last_sequence);
  const identity = sha([source, dev, ino, get(db, 'PRAGMA user_version').user_version, metadata.schema_version, first ?? null]);
  if (metadata.last_sequence && !anchor) throw new Error('T3 snapshot anchor missing');
  return { source, identity, last_sequence: metadata.last_sequence, anchor: sha(anchor ?? null), updated_at: metadata.updated_at };
}


let toolCache = null;
function stamp(file) {
  try {
    const s = statSync(file);
    return `${s.dev}|${s.ino}|${s.size}|${s.mtimeMs}|${s.ctimeMs}`;
  } catch { return ''; }
}
const storeStamp = (file) => [file, stamp(file), stamp(file + '-wal')];
/** Return tool rows only for a fresh source identity/sequence, otherwise null. */
export function readFreshToolRows(env, BunDatabase) {
  let tele, source;
  try {
    const path = telemetryPath(env), sourcePath = t3SourcePath(env);
    const key = JSON.stringify([...storeStamp(path), ...storeStamp(sourcePath)]);
    if (toolCache?.key === key && Date.now() < toolCache.expires) return toolCache.rows;
    tele = openTelemetryReader(env, BunDatabase);
    if (!tele || ![1, 2].includes(get(tele, 'PRAGMA user_version').user_version)) return null;
    tele.exec('PRAGMA busy_timeout=0; BEGIN');
    const cursor = get(tele, "SELECT * FROM ingest_cursors WHERE source='t3'");
    const swept = Date.parse(cursor?.swept_at);
    if (!Number.isFinite(swept) || Date.now() >= swept + T3_SWEEP_MS) return null;
    source = BunDatabase ? new BunDatabase(t3SourcePath(env), { readonly: true }) : new DatabaseSync(t3SourcePath(env), { readOnly: true });
    source.exec('PRAGMA busy_timeout=0; BEGIN');
    const snapshot = sourceSnapshot(source);
    if (snapshot.identity !== cursor.identity || snapshot.last_sequence !== cursor.last_sequence || snapshot.anchor !== cursor.anchor) return null;
    source.exec('COMMIT');
    const result = rows(tele, 'SELECT thread,session,day,tool,status,head,missing,live_n AS n,instance,model FROM t3_thread_tool_rollups WHERE live_n>0');
    tele.exec('COMMIT');
    const mapped = result.map(r => ({ ...r, missing: r.missing === 1 }));
    if (key === JSON.stringify([...storeStamp(path), ...storeStamp(sourcePath)])) {
      toolCache = { key, expires: swept + T3_SWEEP_MS, rows: mapped };
    }
    return mapped;
  } catch { return null; }
  finally { source?.close(); tele?.close(); }
}

export const JSONL_LEDGERS = { usage: 'usage-records', eval: 'eval-runs', hook: 'hook-runs' };
const unavailable = reason => ({ available: false, reason });
/** Read-only rollups from the telemetry store; never opens a missing DB and never scans a source JSONL file. */
function readJsonlRollups(env, BunDatabase, domains, query) {
  let tele;
  try {
    tele = openTelemetryReader(env, BunDatabase);
    if (!tele) return unavailable('no-store');
    if (get(tele, 'PRAGMA user_version').user_version !== 2) return unavailable('schema-v1');
    tele.exec('PRAGMA busy_timeout=0; BEGIN');
    for (const domain of domains) {
      const cursor = get(tele, 'SELECT complete FROM jsonl_ingest_cursors WHERE ledger_id=?', JSONL_LEDGERS[domain]);
      if (!cursor) return unavailable(`no-cursor:${JSONL_LEDGERS[domain]}`);
      if (cursor.complete !== 1) return unavailable(`incomplete:${JSONL_LEDGERS[domain]}`);
    }
    const value = query(tele);
    tele.exec('COMMIT');
    return { available: true, ...value };
  } catch (error) { return unavailable(`error:${error.message}`); }
  finally { tele?.close(); }
}
export const readUsageTelemetry = (env = process.env, BunDatabase) => readJsonlRollups(env, BunDatabase, ['usage'], db => ({
  daily: rows(db, 'SELECT * FROM usage_daily_rollups ORDER BY day,model,lane'),
  phases: rows(db, 'SELECT * FROM usage_phase_rollups ORDER BY day,session,phase'),
  tickets: rows(db, 'SELECT * FROM usage_ticket_rollups ORDER BY ticket')
}));
export const readEvalTelemetry = (env = process.env, BunDatabase) => readJsonlRollups(env, BunDatabase, ['eval'], db => ({
  runs: rows(db, 'SELECT * FROM eval_run_rollups ORDER BY eval,confighash,day,status')
}));
export const readHookTelemetry = (env = process.env, BunDatabase) => readJsonlRollups(env, BunDatabase, ['hook'], db => ({
  daily: rows(db, 'SELECT * FROM hook_daily_rollups ORDER BY day,event'),
  incidents: rows(db, 'SELECT * FROM hook_incident_rollups ORDER BY day,member,outcome')
}));
export function readJsonlTelemetryRollups(env = process.env, BunDatabase) {
  const parts = { usage: readUsageTelemetry(env, BunDatabase), eval: readEvalTelemetry(env, BunDatabase), hook: readHookTelemetry(env, BunDatabase) };
  return { available: Object.values(parts).every(p => p.available), ...parts };
}

export const uiReadsTelemetry = env => env.HIMMEL_UI_READ_MODEL === 'telemetry';
export const INGEST_STALE_MS = T3_SWEEP_MS;
const RANK = { ok: 0, stale: 1, incomplete: 2, missing: 3, unavailable: 4 };
const worst = states => states.reduce((a, b) => (RANK[b] > RANK[a] ? b : a), 'ok');
const freshness = (at, now) => { const age = now - Date.parse(at); return { state: Number.isFinite(age) && age <= INGEST_STALE_MS ? 'ok' : 'stale', at, age_ms: Number.isFinite(age) ? age : null }; };

function sourceCoverage(db, version, source, now) {
  if (source === 't3') {
    const cursor = get(db, "SELECT swept_at, ingested_at FROM ingest_cursors WHERE source='t3'");
    return cursor ? { ...freshness(cursor.swept_at, now), ingested_at: cursor.ingested_at } : { state: 'missing', reason: 'no-cursor' };
  }
  if (version < 2) return { state: 'missing', reason: 'schema-v1' };
  const cursor = get(db, 'SELECT complete, ingested_at FROM jsonl_ingest_cursors WHERE ledger_id=?', source);
  if (!cursor) return { state: 'missing', reason: 'no-cursor' };
  const seen = freshness(cursor.ingested_at, now);
  if (cursor.complete !== 1) return { ...seen, state: 'incomplete' };
  if (source === JSONL_LEDGERS.eval && get(db, `SELECT 1 FROM jsonl_occurrence_facts WHERE ledger_id='eval-runs'
    AND json_extract(data_json,'$.eval')='leg-trajectory' AND json_extract(data_json,'$.row') IS NULL LIMIT 1`)) return { ...seen, state: 'incomplete', reason: 'rows-need-reingest' };
  return seen;
}

function readStore(env, BunDatabase, sources, { now = Date.now(), query } = {}) {
  const none = (state, reason) => ({ state, reason, coverage: Object.fromEntries(sources.map(s => [s, { state, reason }])), rows: [] });
  let db;
  try {
    db = openTelemetryReader(env, BunDatabase);
    if (!db) return none('missing', 'no-store');
    db.exec('PRAGMA busy_timeout=0; BEGIN');
    const version = get(db, 'PRAGMA user_version').user_version;
    const coverage = Object.fromEntries(sources.map(s => [s, sourceCoverage(db, version, s, now)]));
    const state = worst(Object.values(coverage).map(c => c.state));
    let found = [], truncated = 0;
    if (query && (state === 'ok' || state === 'stale')) ({ rows: found, truncated = 0 } = query(db));
    db.exec('COMMIT');
    return { state, coverage, rows: found, ...(truncated ? { truncated } : {}) };
  } catch (error) { return none('unavailable', `error:${error.message}`); }
  finally { db?.close(); }
}

export function readStoreCoverage(env = process.env, BunDatabase, { now = Date.now(), sources = ['t3', ...Object.values(JSONL_LEDGERS)] } = {}) {
  const { state, reason, coverage } = readStore(env, BunDatabase, sources, { now });
  const { t3, ...ledgers } = coverage;
  return { state, ...(reason ? { reason } : {}), ...(t3 ? { t3 } : {}), ledgers };
}

const t3ToolRows = (db, scope) => rows(db, `SELECT thread,session,day,tool,status,head,missing,n,live_n,instance,model FROM t3_thread_tool_rollups
  WHERE ${scope === 'current' ? 'live_n>0' : 'n>0'} ORDER BY thread,day,tool,status,group_key`)
  .map(r => ({ thread: r.thread, session: r.session, day: r.day, tool: r.tool, status: r.status, head: r.head, missing: r.missing === 1,
    n: scope === 'current' ? r.live_n : r.n, current: r.live_n, lifetime: r.n, instance: r.instance, model: r.model }));

export function readT3ToolTelemetry(env = process.env, BunDatabase, { now, scope = 'lifetime' } = {}) {
  return readStore(env, BunDatabase, ['t3'], { now, query: db => ({ rows: t3ToolRows(db, scope) }) });
}

const legTrajectoryRows = db => {
  const parsed = rows(db, "SELECT data_json FROM jsonl_occurrence_facts WHERE ledger_id='eval-runs' AND json_extract(data_json,'$.eval')='leg-trajectory' ORDER BY ordinal")
    .map(r => JSON.parse(r.data_json));
  return { rows: parsed.map(d => d.row), truncated: parsed.filter(d => d.truncated).length };
};

/** Tool-health inputs (T3 rows, leg rows) and the coverage that describes them, read in ONE transaction. */
export function readToolHealthTelemetry(env = process.env, BunDatabase, { now = Date.now() } = {}) {
  const sources = ['t3', JSONL_LEDGERS.eval];
  const none = (state, reason) => ({ state, reason, coverage: Object.fromEntries(sources.map(s => [s, { state, reason }])), t3: null, legs: null });
  const usable = c => c.state === 'ok' || c.state === 'stale';
  let db;
  try {
    db = openTelemetryReader(env, BunDatabase);
    if (!db) return none('missing', 'no-store');
    db.exec('PRAGMA busy_timeout=0; BEGIN');
    const version = get(db, 'PRAGMA user_version').user_version;
    const coverage = Object.fromEntries(sources.map(s => [s, sourceCoverage(db, version, s, now)]));
    const t3 = usable(coverage.t3) ? t3ToolRows(db, 'lifetime') : null;
    const legs = usable(coverage[JSONL_LEDGERS.eval]) ? legTrajectoryRows(db) : null;
    db.exec('COMMIT');
    return { state: worst(Object.values(coverage).map(c => c.state)), coverage, t3, legs };
  } catch (error) { return none('unavailable', `error:${error.message}`); }
  finally { db?.close(); }
}

export function readPhaseCostTelemetry(env = process.env, BunDatabase, { now } = {}) {
  return readStore(env, BunDatabase, [JSONL_LEDGERS.usage], { now, query: db => ({
    rows: rows(db, 'SELECT * FROM usage_phase_rollups ORDER BY day,session,phase').map(r => ({ kind: 'phase-cost', day: r.day, session: r.session, parent: r.parent,
      lane: r.lane, class: r.class, model: r.model, phase: r.phase, phase_rule: r.phase_rule, calls: r.calls, in: r.tokens_in, out: r.tokens_out,
      cache_read: r.cache_read, cc_5m: r.cc_5m, cc_1h: r.cc_1h, usd: r.usd, mark: r.mark })) }) });
}

export function readLegTrajectoryTelemetry(env = process.env, BunDatabase, { now } = {}) {
  return readStore(env, BunDatabase, [JSONL_LEDGERS.eval], { now, query: legTrajectoryRows });
}
