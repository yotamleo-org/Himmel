import { createHash } from 'node:crypto';
import { existsSync, lstatSync, realpathSync, statSync } from 'node:fs';
import { userInfo } from 'node:os';
import { dirname, isAbsolute, join, resolve, relative, sep } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { schemaVersion, supportsSchema } from './db.mjs';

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
  const home = env.HOME;
  const actualHome = userInfo().homedir;
  if (!home || (!env.HIMMEL_TELEMETRY_DB_DIR && home !== actualHome)) throw new Error('telemetry requires the passwd HOME or a scratch HOME');
  const dir = env.HIMMEL_TELEMETRY_DB_DIR || join(home, '.himmel', 'state', 'telemetry');
  if (!isAbsolute(dir) || !isAbsolute(home)) throw new Error('telemetry paths must be absolute');
  const root = resolve(dir);
  for (const state of [join(home, '.himmel', 'state', 'db'), join(actualHome, '.himmel', 'state', 'db'), env.HIMMEL_STATE_DB_DIR].filter(Boolean)) {
    if (inside(resolve(state), root) || inside(root, resolve(state))) throw new Error('telemetry/state DB overlap');
  }
  const configuredScratch = env.HIMMEL_TMP_ROOT || join(actualHome, 'himmel_tmp');
  const scratch = resolve(configuredScratch);
  if (env.HIMMEL_TELEMETRY_DB_DIR) {
    const privateState = join(actualHome, '.himmel');
    if (inside(privateState, root) || inside(root, privateState)) throw new Error('telemetry override overlaps live state');
    if (!scratch || !isAbsolute(configuredScratch) || realpathSync(configuredScratch) !== scratch ||
        !inside(resolve(scratch), root) || root === resolve(scratch) ||
        !inside(resolve(scratch), resolve(home)) || resolve(home) === resolve(scratch) ||
        realpathSync(home) !== resolve(home) || !statSync(home).isDirectory()) {
      throw new Error('telemetry override must be under a canonical scratch root with scratch HOME');
    }
    if (env.T3CODE_HOME && (!isAbsolute(env.T3CODE_HOME) ||
        !inside(scratch, resolve(env.T3CODE_HOME)) || resolve(env.T3CODE_HOME) === scratch)) {
      throw new Error('telemetry T3CODE_HOME must be inside scratch');
    }
    const t3Home = env.T3CODE_HOME || join(home, '.t3');
    for (let path = t3File(t3Home); path !== scratch; path = dirname(path)) {
      try {
        if (lstatSync(path).isSymbolicLink()) throw new Error(`telemetry T3 source symlink: ${path}`);
      } catch (error) { if (error.code !== 'ENOENT') throw error; }
    }
  }
  for (let path = root; ; path = dirname(path)) {
    try {
      const st = lstatSync(path);
      if (st.isSymbolicLink()) throw new Error(`telemetry symlink: ${path}`);
      if (!st.isDirectory()) throw new Error(`not a directory: ${path}`);
      if (inside(env.HIMMEL_TELEMETRY_DB_DIR ? scratch : home, path) &&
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

/** Whether the store file is there; false when its path is refused. */
export function telemetryStoreExists(env = process.env) {
  try { return existsSync(telemetryPath(env)); } catch { return false; }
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

const t3File = home => join(home, 'userdata', 'statev2.sqlite');
export const t3SourcePath = (env = process.env) => t3File(env.T3CODE_HOME || join(env.HOME, '.t3'));
export const T3_STATE_VERSION = 1;
export const T3_CANARY_MS = 60 * 60_000;
export const T3_VERIFY_MS = 24 * T3_CANARY_MS;

const canonical = value => JSON.stringify(value, (_, v) => v && typeof v === 'object' && !Array.isArray(v)
  ? Object.fromEntries(Object.keys(v).sort().map(k => [k, v[k]])) : v);
export const sha = value => createHash('sha256').update(canonical(value)).digest('hex');

export const T3_METADATA_SQL = "SELECT schema_version,last_sequence,updated_at FROM orchestration_v2_projection_metadata WHERE projection_name='thread-projections'";
export const T3_ANCHOR_SQL = 'SELECT sequence,event_id,aggregate_kind,stream_id,stream_version FROM orchestration_events WHERE sequence=?';
const get = (db, sql, ...args) => db.prepare(sql).get(...args);
const rows = (db, sql, ...args) => db.prepare(sql).all(...args);

export function sourceSnapshot(db, query = get) {
  const metadata = query(db, T3_METADATA_SQL);
  if (!metadata || ![1, 2].includes(metadata.schema_version) || !Number.isSafeInteger(metadata.last_sequence) || metadata.last_sequence < 0 ||
      !Number.isFinite(Date.parse(metadata.updated_at))) throw new Error('unsupported T3 projection metadata');
  const source_path = realpathSync(rows(db, 'PRAGMA database_list').find(r => r.name === 'main').file);
  const { dev, ino } = statSync(source_path);
  const log_high_water = query(db, "SELECT seq FROM sqlite_sequence WHERE name='orchestration_events'")?.seq ?? 0;
  if (log_high_water < metadata.last_sequence) throw new Error('T3 log high water below projection sequence');
  const anchor = query(db, T3_ANCHOR_SQL, metadata.last_sequence);
  return { source_path, dev, ino, user_version: schemaVersion(db), metadata_schema_version: metadata.schema_version,
    log_high_water, last_sequence: metadata.last_sequence, anchor_sequence: metadata.last_sequence,
    anchor_digest: sha(anchor ?? null), updated_at: metadata.updated_at };
}

/** Check the source using only metadata and rowid lookups on an already-open read transaction. */
export function matchesT3Watermark(db, state, cursor, query = get) {
  const metadata = query(db, T3_METADATA_SQL);
  if (metadata?.schema_version !== state.metadata_schema_version || metadata.last_sequence !== cursor.last_sequence ||
      metadata.updated_at !== cursor.watermark_updated_at) return false;
  const anchor = query(db, T3_ANCHOR_SQL, cursor.last_sequence);
  return Boolean(anchor && sha(anchor) === state.anchor_digest);
}

export const hasPendingRestore = file => {
  try { lstatSync(join(dirname(file), 'restore-journal.json')); return true; }
  catch (error) { if (error.code === 'ENOENT') return false; throw error; }
};

export function boundT3State(db, cursor, query = get) {
  if (!cursor) return null;
  const state = query(db, "SELECT * FROM t3_source_state WHERE source='t3'");
  if (state?.state_version !== T3_STATE_VERSION || state.bound_ingested_at !== cursor.ingested_at ||
      state.anchor_sequence !== cursor.last_sequence || state.anchor_digest !== cursor.anchor) return null;
  if (query(db, "SELECT 1 FROM sqlite_schema WHERE name='telemetry_restore_provenance'") &&
      query(db, 'SELECT 1 FROM telemetry_restore_provenance WHERE restored_at>? LIMIT 1', state.baseline_at)) return null;
  return state;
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
    if (hasPendingRestore(path)) return null;
    const key = JSON.stringify([...storeStamp(path), ...storeStamp(sourcePath)]);
    if (toolCache?.key === key && Date.now() < toolCache.expires) return toolCache.rows;
    tele = openTelemetryReader(env, BunDatabase);
    if (!tele || !supportsSchema(schemaVersion(tele), 3)) return null;
    tele.exec('PRAGMA busy_timeout=0; BEGIN');
    const cursor = get(tele, "SELECT * FROM ingest_cursors WHERE source='t3'");
    const state = boundT3State(tele, cursor);
    if (!state || readT3Work(tele)) return null;
    const coverage = t3Coverage(tele, cursor, state, Date.now());
    if (coverage.state !== 'ok' || coverage.pending_reconcile > 0) return null;
    const matchesPath = () => {
      const { dev, ino } = statSync(sourcePath);
      return dev === state.dev && ino === state.ino && realpathSync(sourcePath) === state.source_path;
    };
    if (!matchesPath() || hasPendingRestore(path)) return null;
    source = BunDatabase ? new BunDatabase(sourcePath, { readonly: true }) : new DatabaseSync(sourcePath, { readOnly: true });
    source.exec('PRAGMA busy_timeout=0; BEGIN');
    if (schemaVersion(source) !== state.user_version || !matchesT3Watermark(source, state, cursor) || !matchesPath()) return null;
    source.exec('COMMIT');
    const result = rows(tele, 'SELECT thread,session,day,tool,status,head,missing,live_n AS n,instance,model FROM t3_thread_tool_rollups WHERE live_n>0');
    tele.exec('COMMIT');
    const mapped = result.map(r => ({ ...r, missing: r.missing === 1 }));
    if (key === JSON.stringify([...storeStamp(path), ...storeStamp(sourcePath)])) {
      toolCache = { key, expires: Math.min(state.canary_due_at, state.next_verify_due_at), rows: mapped };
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
    const version = schemaVersion(tele);
    if (!supportsSchema(version, 2)) return unavailable(`schema-${version}`);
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
export const INGEST_STALE_MS = 15 * 60_000;
const RANK = { ok: 0, stale: 1, incomplete: 2, missing: 3, unavailable: 4 };
const worst = states => states.reduce((a, b) => (RANK[b] > RANK[a] ? b : a), 'ok');
const freshness = (at, now) => { const age = now - Date.parse(at); return { state: Number.isFinite(age) && age <= INGEST_STALE_MS ? 'ok' : 'stale', at, age_ms: Number.isFinite(age) ? age : null }; };

export function readT3Work(db, query = get) {
  const row = query(db, "SELECT generation_id,snapshot_json FROM t3_baseline_work WHERE source='t3'");
  return row ? { generation: row.generation_id, snapshot: JSON.parse(row.snapshot_json) } : null;
}

export function t3IngestInProgress(db) {
  const work = readT3Work(db);
  return Boolean(work && !work.snapshot.committed_floor);
}

function t3Coverage(db, cursor, state, now) {
  const verification = get(db, `SELECT min(v.verified_at) AS oldest, count(*) FILTER (WHERE v.due_at<=? OR v.due_at IS NULL) AS overdue,
    count(*) FILTER (WHERE v.verified_at IS NULL) AS unverified
    FROM t3_thread_attrs a LEFT JOIN t3_thread_verify v USING(thread_id) WHERE a.frozen=0`, now);
  const pending = get(db, 'SELECT count(*) AS n, min(pending_since) AS oldest FROM t3_thread_verify WHERE pending_since IS NOT NULL');
  const conflicts = get(db, 'SELECT count(*) AS n FROM t3_conflicts WHERE generation_id=?', state.generation_id).n;
  const canary_age = now - Date.parse(state.canary_at);
  const incomplete = conflicts > 0 || (pending.n > 0 && now - pending.oldest > T3_CANARY_MS);
  const stale = state.canary_due_at === 0 || !Number.isFinite(canary_age) || canary_age > 2 * T3_CANARY_MS ||
    verification.unverified > 0 || (verification.oldest !== null && now - verification.oldest > 36 * T3_CANARY_MS);
  return { state: incomplete ? 'incomplete' : stale ? 'stale' : 'ok', at: state.canary_at, age_ms: canary_age,
    ingested_at: cursor.ingested_at, canary_age, oldest_verified_at: verification.oldest === null ? null : new Date(verification.oldest).toISOString(),
    overdue: verification.overdue, pending_reconcile: pending.n, conflicts, canary_mismatches: state.canary_mismatches, canary_threads: state.canary_threads };
}

function sourceCoverage(db, version, source, now) {
  if (!supportsSchema(version, source === 't3' ? 3 : 2)) return { state: 'unavailable', reason: `schema-${version}` };
  if (source === 't3') {
    if (t3IngestInProgress(db)) return { state: 'incomplete', reason: 'ingest-in-progress' };
    const cursor = get(db, "SELECT * FROM ingest_cursors WHERE source='t3'");
    const state = boundT3State(db, cursor);
    return state ? t3Coverage(db, cursor, state, now) : { state: 'missing', reason: 'no-cursor' };
  }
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
    const version = schemaVersion(db);
    if (!supportsSchema(version)) return none('unavailable', `schema-${version}`);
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

export function readToolHealthTelemetry(env = process.env, BunDatabase, { now = Date.now() } = {}) {
  const sources = ['t3', JSONL_LEDGERS.eval];
  const none = (state, reason) => ({ state, reason, coverage: Object.fromEntries(sources.map(s => [s, { state, reason }])), t3: null, legs: null });
  const usable = c => c.state === 'ok' || c.state === 'stale';
  let db;
  try {
    db = openTelemetryReader(env, BunDatabase);
    if (!db) return none('missing', 'no-store');
    db.exec('PRAGMA busy_timeout=0; BEGIN');
    const version = schemaVersion(db);
    if (!supportsSchema(version)) return none('unavailable', `schema-${version}`);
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
