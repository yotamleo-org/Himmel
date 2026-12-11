#!/usr/bin/env node
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import * as D from './db.mjs';
import { run as ingestRun, purge, rebaseStatusLog } from './ingest.mjs';
import * as S from './shadow.mjs';
import * as L from './ledger.mjs';

const { StateDbError, now, seam } = D;
const SYS = { actor: 'himmel-state', actor_role: 'system', trust: 'system', source: 'cli' };
const OPR = { actor: 'operator', actor_role: 'operator', trust: 'text', source: 'cli' };
const SCOPE_RE = /^(status-log|workers|holds-register|(prs|queue|jira-mirror):.+)$/;

const out = (s) => fs.writeSync(1, `${s}\n`);
const err = (s) => fs.writeSync(2, `himmel-state: ${s}\n`);
const sleepSync = (ms) => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
const usage = (msg) => { throw new StateDbError('usage', msg); };

function metaOf(db) {
  return Object.fromEntries(db.prepare('SELECT key, value FROM meta').all().map((r) => [r.key, r.value]));
}

const life = (db, build) => D.transact(db, build, { lifecycle: true });
const txMeta = (tx) => Object.fromEntries(tx.all('SELECT key, value FROM meta').map((r) => [r.key, r.value]));
const classOf = (scope) => (scope.startsWith('prs:') || scope.startsWith('queue:') ? 'a' : scope === 'status-log' ? 'd' : scope === 'workers' ? 'b' : scope === 'holds-register' ? 'g' : 'c');

export function reconcileHint(R, db) {
  seam('before-hint');
  const read = () => { const m = metaOf(db); return { enabled: m.enabled === '1', generation: m.generation, seq: m.lifecycle_seq }; };
  const file = path.join(R.root, 'active');
  let a = read();
  for (;;) {
    seam('hint-after-read');
    if (a.enabled) {
      const tmp = `${file}.${process.pid}.tmp`;
      fs.writeFileSync(tmp, `${a.generation} ${a.seq}\n`, { mode: 0o600 });
      fs.chmodSync(tmp, 0o600);
      fs.renameSync(tmp, file);
    } else {
      try { fs.unlinkSync(file); } catch (e) { if (e.code !== 'ENOENT') throw e; }
    }
    const b = read();
    if (b.enabled === a.enabled && b.generation === a.generation && b.seq === a.seq) return;
    a = b;
  }
}

function purgeNow(R, db) {
  const t0 = Date.now();
  while (D.lockIngest(R.root) !== 'ok') {
    if (Date.now() - t0 >= 30000) return { deferred: true, deleted: 0 };
    sleepSync(100);
  }
  const m = metaOf(db);
  seam('purge-after-read');
  return purge(R.root, { generation: Number(m.generation ?? 0), enabled: m.enabled ?? '0' });
}

function open(create) {
  const R = D.resolveRoot({ create });
  if (!create && !fs.existsSync(R.dbPath)) return { R, db: null };
  return { R, db: D.openWriter(R.dbPath, { create }) };
}

function openRead() {
  const R = D.resolveRoot();
  if (!fs.existsSync(R.dbPath)) return { R, db: null };
  return { R, db: D.openReader(R.dbPath) };
}

const noDb = () => { err('no database; nothing to do'); return 0; };

function parseArgs(argv) {
  const pos = [];
  const flags = {};
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === '--json') flags.json = true;
    else if (a === '--since') flags.since = argv[++i];
    else pos.push(a);
  }
  return { pos, flags };
}

const reasonOf = (pos, i) => {
  const r = pos.slice(i).join(' ').trim();
  if (!r) usage('a reason is required');
  return r;
};

function cmdMigrate() {
  const { R, db } = open(true);
  const r = D.migrate(db);
  reconcileHint(R, db);
  out(r.applied.length ? `migrated: ${r.applied.join(', ')}` : 'schema is current');
  return 0;
}

function cmdEnable() {
  const { R, db } = open(true);
  D.migrate(db);
  if (metaOf(db).enabled !== '1') {
    const project = process.env.JIRA_PROJECT_KEY || 'HIMMEL';
    life(db, (tx) => {
      const m = txMeta(tx);
      if (m.enabled === '1') return;
      tx.append({
        ...SYS, kind: 'state.enable', subject: 'state',
        body: { generation: Number(m.generation ?? 0) + 1, scopes: ['status-log', 'workers', 'holds-register', `jira-mirror:${project}`].map((scope) => ({ scope, class: classOf(scope) })) },
      });
    });
  }
  reconcileHint(R, db);
  out(`enabled generation ${metaOf(db).generation}`);
  return 0;
}

function cmdDisable() {
  const { R, db } = open(false);
  if (!db) return noDb();
  life(db, (tx) => {
    const m = txMeta(tx);
    if (m.enabled !== '1') return;
    tx.append({ ...SYS, kind: 'state.disable', subject: 'state', body: { generation: Number(m.generation), reason: 'operator' } });
  });
  reconcileHint(R, db);
  const p = purgeNow(R, db);
  out(p.deferred ? 'disabled; purge deferred to the next ingest' : `disabled; purged ${p.deleted}`);
  return 0;
}

function pendingMigrations(m) {
  const cur = Number(m.schema_version ?? 0);
  return fs.readdirSync(D.SCHEMA_DIR).map((f) => f.match(/^(\d{3})-.*\.sql$/)).filter((x) => x && Number(x[1]) > cur).length;
}

function cmdStatus(flags) {
  const { R, db } = openRead();
  if (!db) return noDb();
  const m = metaOf(db);
  const q = S.dbq(db);
  const g = Number(m.generation ?? 0);
  const sources = {};
  for (const r of q.all("SELECT scope FROM roster WHERE state='required' ORDER BY scope")) {
    const a = q.get('SELECT * FROM assessment WHERE scope=? AND generation=?', [r.scope, g]);
    const last = q.get('SELECT complete, rows FROM ingest_obs WHERE scope=? ORDER BY lo DESC LIMIT 1', [r.scope]);
    const skipped = {};
    for (const s of q.all('SELECT skipped, count(*) c FROM ingest_obs WHERE scope=? AND skipped IS NOT NULL GROUP BY skipped', [r.scope])) skipped[s.skipped] = s.c;
    sources[r.scope] = { last_try: a?.last_try ?? null, last_ok: a?.last_ok ?? null, complete: last ? last.complete === 1 : a ? a.ok === 1 : null, rows: last?.rows ?? null, skipped };
  }
  const sp = S.spoolScan(path.join(R.root, 'spool'), g, now());
  const o = {
    enabled: m.enabled === '1', generation: g, active: S.activeState(R.root, m), schema_version: Number(m.schema_version ?? 0),
    writer_min_version: Number(m.writer_min_version ?? 1), pending_migrations: pendingMigrations(m), modes_ok: true, sources,
    spool: { obs: sp.obs, tmp: sp.tmp, drop: sp.drop, skip: sp.skip, overflow: sp.overflow },
  };
  out(flags.json ? JSON.stringify(o) : `${o.enabled ? 'enabled' : 'disabled'} generation ${g} active ${o.active} schema ${o.schema_version} spool obs=${sp.obs} drop=${sp.drop} overflow=${sp.overflow}`);
  return 0;
}

function cmdVerify(flags) {
  const { db } = openRead();
  if (!db) return noDb();
  const r = D.verifyChain(db);
  if (flags.json) out(JSON.stringify({ ok: r.ok, first_bad: r.firstBad }));
  else if (r.ok) out('chain ok');
  else err(`chain broken at event ${r.firstBad}`);
  return r.ok ? 0 : 1;
}

function cmdIngest(flags) {
  const { R, db } = open(false);
  if (!db) return noDb();
  try { metaOf(db); } catch (e) {
    if (/no such table/i.test(e.message)) throw new StateDbError('migration-pending', 'the database is not migrated');
    throw e;
  }
  const res = ingestRun({ db, root: R.root, ...(D.testBudget() ?? {}), assess: S.makeAssess(db) });
  if (!res.busy && ['complete', 'budget-hit', 'empty'].includes(res.outcome)) S.evalClock(db);
  if (flags.json) out(JSON.stringify(res));
  return 0;
}

function cmdCacheReset() {
  const { R, db } = open(false);
  if (!db) return noDb();
  life(db, (tx) => { tx.append({ ...SYS, kind: 'state.cache-reset', subject: 'state', body: { reason: 'operator' } }); });
  reconcileHint(R, db);
  out('caches emptied');
  return 0;
}

function cmdShadowStatus(flags) {
  const { R, db } = openRead();
  if (!db) return noDb();
  const s = S.status(db, now(), path.join(R.root, 'spool'));
  out(flags.json ? JSON.stringify(s) : `${s.state} generation ${s.generation} clean_days ${s.clean_days} active ${s.active} open ${s.open.length} gaps ${s.gaps.length}`);
  return 0;
}

function cmdShadow(pos) {
  if (pos[1] !== 'explain') usage('shadow takes explain');
  const [, , cls, subject] = pos;
  if (!cls || !subject) usage('shadow explain <class> <subject> <reason>');
  const reason = reasonOf(pos, 4);
  const { R, db } = open(false);
  if (!db) return noDb();
  if (!db.prepare('SELECT 1 x FROM shadow_open WHERE class=? AND subject=?').get(cls, subject)) usage(`no counted difference ${cls} ${subject}`);
  life(db, (tx) => { tx.append({ ...OPR, kind: 'shadow.explain', subject, body: { class: cls, subject, reason } }); });
  reconcileHint(R, db);
  out(`explained ${cls} ${subject}`);
  return 0;
}

function cmdScope(pos) {
  const [, op, scope] = pos;
  if (!['add', 'retire'].includes(op) || !scope || !SCOPE_RE.test(scope)) usage('scope add|retire <scope> <reason>');
  const reason = reasonOf(pos, 3);
  const { R, db } = open(false);
  if (!db) return noDb();
  life(db, (tx) => {
    const cur = tx.get('SELECT state FROM roster WHERE scope=?', [scope]);
    if (op === 'add') {
      if (cur?.state === 'required') return;
      tx.append({ ...OPR, kind: 'shadow.scope-add', subject: scope, body: { scope, class: classOf(scope), reason } });
      tx.append({ ...SYS, kind: 'shadow.gap-open', subject: scope, body: { scope, why: 'joined', since: now() } });
    } else {
      if (cur?.state === 'retired') return;
      tx.append({ ...OPR, kind: 'shadow.scope-retire', subject: scope, body: { scope, reason } });
    }
  });
  reconcileHint(R, db);
  out(`${op} ${scope}`);
  return 0;
}

function cmdRoster(pos) {
  if (pos[1] !== 'confirm') usage('roster confirm <reason>');
  const reason = reasonOf(pos, 2);
  const { R, db } = open(false);
  if (!db) return noDb();
  if (metaOf(db).enabled !== '1') usage('the state DB is disabled');
  life(db, (tx) => {
    const g = Number(txMeta(tx).generation);
    const scopes = tx.all("SELECT scope FROM roster WHERE state='required' ORDER BY scope").map((r) => r.scope);
    tx.append({ ...OPR, kind: 'shadow.roster-confirm', subject: 'roster', body: { generation: g, scopes, reason } });
  });
  reconcileHint(R, db);
  out('roster confirmed');
  return 0;
}

function cmdSource(pos) {
  if (pos[1] !== 'rebase' || pos[2] !== 'status-log') usage('source rebase status-log <reason>');
  const reason = reasonOf(pos, 3);
  const { R, db } = open(false);
  if (!db) return noDb();
  const r = rebaseStatusLog(db, reason);
  reconcileHint(R, db);
  out(`rebased status-log generation ${r.status_log_generation} (matched ${r.matched}, ambiguous ${r.ambiguous}, imported ${r.imported})`);
  return 0;
}

function cmdMetrics(flags) {
  if (!flags.since || !Number.isFinite(Date.parse(flags.since))) usage('metrics --since <iso>');
  const { db } = openRead();
  if (!db) return noDb();
  const m = S.metrics(db, new Date(flags.since).toISOString());
  out(flags.json ? JSON.stringify(m) : JSON.stringify(m, null, 2));
  return 0;
}

function cmdBackup() {
  const { R, db } = openRead();
  if (!db) return noDb();
  db.close();
  const b = L.backup(R);
  out(`backed up to ${b.file}${b.pruned ? `; pruned ${b.pruned}` : ''}`);
  return 0;
}

function cmdExport(pos) {
  if (!pos[1]) usage('export <ledger-dir>');
  const { R, db } = openRead();
  if (!db) return noDb();
  db.close();
  const r = L.exportLedger(R, pos[1]);
  out(r.rows ? `exported ${r.rows} events (${r.first} to ${r.last}) to ${r.file}` : 'nothing new to export');
  return 0;
}

function cmdRebuild(pos, flags) {
  if (!pos[1]) usage('rebuild <ledger-dir>');
  const R = D.resolveRoot({ create: true });
  const r = L.rebuild(R, pos[1]);
  if (flags.json) out(JSON.stringify(r));
  else {
    out(`rebuilt ${r.events} events from ${r.files} file(s); the chain verifies`);
    out(`cache tables excluded, not rebuilt and not compared: ${r.excluded.join(', ')}`);
    if (!r.live) out('no live database; nothing to compare');
    for (const t of r.tables) out(`${t.table}: ${t.rows} rows, ${t.differences} differences${t.note ? ` (${t.note})` : ''}`);
    for (const t of r.tables) for (const k of ['only_live', 'only_rebuilt']) for (const row of t[k] ?? []) out(`  ${t.table} ${k}: ${row.slice(0, 300)}`);
    if (r.live) out(r.differences ? `${r.differences} differences` : 'zero differences');
  }
  return r.differences ? 1 : 0;
}

function cmdHealth(pos) {
  if (!pos[1]) usage('health <ledger-dir>');
  out(JSON.stringify(L.health(D.resolveRoot(), pos[1])));
  return 0;
}

const CONFIG_AUDIT = 'scripts/lib/config-audit.sh';
const CONFIG_ACTORS = {
  'config.write': (b) => ({ actor: b.session || b.script || 'config-audit', actor_role: 'system', trust: 'exec' }),
  'config.applied': (b) => ({ actor: b.script || 'config-audit', actor_role: 'system', trust: 'exec' }),
  'config.drift': () => ({ actor: 'config-audit watch', actor_role: 'system', trust: 'system' }),
  'config.ack': (b) => (b.reason === 'baseline'
    ? { actor: 'config-audit watch', actor_role: 'system', trust: 'system' }
    : { actor: 'operator', actor_role: 'operator', trust: 'text' }),
};

function readStdinJson() {
  try { return JSON.parse(fs.readFileSync(0, 'utf8')); } catch { return usage('config event takes a JSON body on stdin'); }
}

function cmdConfigEvent(kind) {
  const body = readStdinJson();
  const R = D.resolveRoot();
  if (!fs.existsSync(R.dbPath)) { err('no database; config event skipped'); return 0; }
  const db = D.openWriter(R.dbPath);
  let id = null, why = null;
  life(db, (tx) => {
    const m = txMeta(tx);
    if (m.enabled !== '1') { why = 'disabled'; return; }
    if (Number(m.schema_version ?? 0) < 2) { why = 'not migrated to schema 2'; return; }
    id = tx.append({ ...CONFIG_ACTORS[kind](body), kind, subject: `file:${body.name ?? 'unknown'}`, source: CONFIG_AUDIT, body }).id;
  });
  if (why === 'disabled') return 0;
  if (why) { err(`config event skipped: ${why}`); return 0; }
  out(`event ${id}`);
  return 0;
}

function cmdConfigStatus() {
  const { db } = openRead();
  if (!db) { out(JSON.stringify({ present: false })); return 0; }
  const m = metaOf(db);
  const base = { present: true, enabled: m.enabled === '1', ready: Number(m.schema_version ?? 0) >= 2 };
  if (!base.ready) { out(JSON.stringify(base)); return 0; }
  const files = db.prepare('SELECT path, name, sha, backup, before_sha, pending_ts, drift_event, drift_obs, acked_event FROM config_files ORDER BY path').all().map((r) => ({ ...r }));
  const open = db.prepare(`SELECT d.path, d.name, d.drift_event, d.drift_obs, json_extract(e.body, '$.reason') AS reason, e.ts
    FROM v_config_open_drift d JOIN events e ON e.id = d.drift_event ORDER BY d.drift_event`).all().map((r) => ({ ...r }));
  const gone = (p) => { try { fs.lstatSync(p); return false; } catch (e) { return e.code === 'ENOENT'; } };
  out(JSON.stringify({ ...base, files, open, missing: open.filter((d) => d.drift_obs === 'absent' && gone(d.path)).map((d) => ({ path: d.path, name: d.name })) }));
  return 0;
}

function cmdConfig(pos) {
  if (pos[1] === 'status') return cmdConfigStatus();
  if (pos[1] === 'event' && Object.hasOwn(CONFIG_ACTORS, pos[2])) return cmdConfigEvent(pos[2]);
  return usage('config event <config.write|config.applied|config.drift|config.ack> (JSON body on stdin) | config status');
}

export function main(argv) {
  const { pos, flags } = parseArgs(argv);
  switch (pos[0]) {
    case 'migrate': return cmdMigrate();
    case 'enable': return cmdEnable();
    case 'disable': return cmdDisable();
    case 'status': return cmdStatus(flags);
    case 'verify': return cmdVerify(flags);
    case 'ingest': return cmdIngest(flags);
    case 'cache-reset': return cmdCacheReset();
    case 'shadow-status': return cmdShadowStatus(flags);
    case 'shadow': return cmdShadow(pos);
    case 'scope': return cmdScope(pos);
    case 'roster': return cmdRoster(pos);
    case 'source': return cmdSource(pos);
    case 'metrics': return cmdMetrics(flags);
    case 'backup': return cmdBackup();
    case 'export': return cmdExport(pos);
    case 'rebuild': return cmdRebuild(pos, flags);
    case 'health': return cmdHealth(pos);
    case 'config': return cmdConfig(pos);
    default: return usage('ops: migrate enable disable status verify ingest cache-reset shadow-status shadow scope roster source metrics backup export rebuild health config');
  }
}

if (process.argv[1] && fileURLToPath(import.meta.url) === path.resolve(process.argv[1])) {
  let code = 0;
  try { code = main(process.argv.slice(2)); } catch (e) {
    if (e instanceof StateDbError) { err(e.message); code = e.code === 'usage' ? 2 : e.exitCode; } else { err(e?.message ?? String(e)); code = 1; }
  }
  process.exit(code);
}
