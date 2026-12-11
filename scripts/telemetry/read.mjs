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
const NOT_BUILT = { state: 'unavailable', reason: 'not-built', coverage: {}, rows: [] };
export const readStoreCoverage = () => ({ state: 'unavailable', t3: NOT_BUILT, ledgers: {} });
export const readT3ToolTelemetry = () => NOT_BUILT;
export const readPhaseCostTelemetry = () => NOT_BUILT;
export const readLegTrajectoryTelemetry = () => NOT_BUILT;
