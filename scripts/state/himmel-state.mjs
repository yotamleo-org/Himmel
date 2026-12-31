#!/usr/bin/env node
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import * as D from './db.mjs';
import { run as ingestRun, purge, rebaseStatusLog, mergeHistory, importGithubMerges, importGithubPulls, SLICE_RE, versionCountDue, recordVersionCount, importVersionCounts } from './ingest.mjs';
import * as S from './shadow.mjs';
import * as L from './ledger.mjs';
import { alert } from './alerts.mjs';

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
    else if (a === '--source-key') {
      const v = argv[++i];
      if (v === undefined || !v.trim() || v === '--json' || v === '--since' || v === '--source-key') usage('--source-key needs a non-empty value');
      flags.sourceKey = v;
    }
    else pos.push(a);
  }
  return { pos, flags };
}

const reasonOf = (pos, i) => {
  const r = pos.slice(i).join(' ').trim();
  if (!r) usage('a reason is required');
  return r;
};

function refuseWorktree(R) {
  if (R.override) return;
  let git;
  try { git = fs.lstatSync(path.join(D.hooks.checkout(), '.git')); } catch { return; }
  if (git.isFile()) throw new StateDbError('containment', 'the live database is not migrated from a worktree; run it from the primary checkout');
}

const isPending = (db) => {
  let m;
  try { m = metaOf(db); } catch (e) { if (/no such table/i.test(e.message)) return true; throw e; }
  return pendingMigrations(m) > 0;
};

function cmdMigratePending() {
  const { R, db } = open(false);
  if (!db) return noDb();
  if (!isPending(db)) return 0;
  refuseWorktree(R);
  const b = L.backup(R);
  const kept = path.join(L.backupDir(R), `pre-migrate-${path.basename(b.file)}`);
  fs.copyFileSync(b.file, kept);
  fs.chmodSync(kept, 0o600);
  const r = D.migrate(db);
  reconcileHint(R, db);
  out(`migrated: ${r.applied.join(', ')}; the database as it was is at ${kept}`);
  return 0;
}

function cmdMigrate(pos) {
  if (pos[1] === 'pending') return cmdMigratePending();
  if (pos.length > 1) usage('migrate [pending]');
  refuseWorktree(D.resolveRoot());
  const { R, db } = open(true);
  const r = D.migrate(db);
  reconcileHint(R, db);
  out(r.applied.length ? `migrated: ${r.applied.join(', ')}` : 'schema is current');
  return 0;
}

function cmdEnable() {
  refuseWorktree(D.resolveRoot());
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

function cmdProof([, op, ...args]) {
  if (op === 'list' && args.length <= 1) {
    const { db } = openRead();
    if (!db) return noDb();
    out(JSON.stringify(D.ticketProofMeta(db, { ticket: args[0] })));
    return 0;
  }
  const [ticket, value, proof_target, ...rest] = args;
  if (op !== 'set' || !ticket || !['true', 'false'].includes(value) || rest.length) {
    usage('proof list [ticket] | proof set <ticket> <true|false> [proof_target]');
  }
  const { R, db } = open(false);
  if (!db) throw new StateDbError('missing', 'no database');
  const result = life(db, (tx) => {
    if (txMeta(tx).enabled !== '1') throw new StateDbError('disabled', 'state is disabled');
    D.setTicketProofMeta(tx, { ticket, needs_model_call: value === 'true', proof_target }, OPR);
  });
  reconcileHint(R, db);
  out(JSON.stringify({ event_id: result.ids[0] }));
  return 0;
}

function cmdWhere([, ticket, ...extra]) {
  if (!ticket || extra.length) usage('where <ticket>');
  const { db } = openRead();
  if (!db) return noDb();
  out(JSON.stringify(D.whereIs(db, ticket)));
  return 0;
}

const GO_USAGE = 'go-step list [ticket [pr]] | go-step get <ticket> <pr> | go-step set <ticket> <pr> <head_sha> <step> [note] [--source-key <key>]';
function cmdGoStep([, op, ...args], flags) {
  if (op === 'list' || op === 'get') {
    const [ticket, pr, ...extra] = args;
    if (extra.length || (op === 'get' && !(ticket && pr)) || (pr !== undefined && !/^[0-9]+$/.test(pr))) usage(GO_USAGE);
    const { db } = openRead();
    if (!db) return noDb();
    const rows = D.goSteps(db, { ticket: ticket ?? null, number: pr === undefined ? null : Number(pr) });
    out(JSON.stringify(op === 'get' ? (rows[0] ?? null) : rows));
    return 0;
  }
  const [ticket, pr, head_sha, step, note, ...rest] = args;
  if (op !== 'set' || !ticket || !/^[0-9]+$/.test(pr ?? '') || !head_sha || !step || rest.length) usage(GO_USAGE);
  const { R, db } = open(false);
  if (!db) throw new StateDbError('missing', 'no database');
  const result = D.transact(db, (tx) => {
    const ready = step === 'ready' && flags.sourceKey === `go-ready-${pr}-${head_sha}`;
    const detail = note ?? (ready ? D.readyRunNote(tx, ticket, head_sha) : undefined);
    D.setGoStep(tx, { ticket, number: Number(pr), head_sha, step, note: detail }, { ...OPR, source_key: flags.sourceKey });
  }, { rows: true });
  reconcileHint(R, db);
  out(JSON.stringify(result.ids[0] === undefined ? { duplicate: true } : { event_id: result.ids[0] }));
  return 0;
}

function cmdSlice([, op, key, slice, spec, ...extra]) {
  if (op !== 'add' || !/^[A-Z][A-Z0-9]*-[0-9]+$/i.test(key ?? '') || key.length > 1024 ||
      !SLICE_RE.test(slice ?? '') || !spec?.trim() || spec.length > 1024 || extra.length) usage('slice add <ticket> <slice> <spec>');
  const ticket = key.toUpperCase();
  const { R, db } = open(false);
  if (!db) throw new StateDbError('missing', 'no database');
  D.transact(db, (tx) => {
    const blocked = tx.get('SELECT why FROM v_dispatch_blocked WHERE ticket=? AND slice=?', [ticket, slice]);
    if (blocked) throw new StateDbError('row-conflict', blocked.why);
    const current = tx.get('SELECT spec FROM slices WHERE ticket=? AND slice=?', [ticket, slice]);
    if (current && current.spec !== spec) throw new StateDbError('row-conflict', 'slice already has a different spec');
    if (current) return;
    const { id } = tx.append({ ...OPR, kind: 'slice.added', subject: ticket, body: { ticket, slice, spec } });
    L.leakCheck(R, L.exportLine(tx.get('SELECT * FROM events WHERE id=?', [id]), D.SCHEMA_MAX));
  }, { rows: true });
  out(`slice ${ticket} ${slice} is open`);
  return 0;
}

function cmdImport([, op, file, flag, ...extra]) {
  if (op === 'github-merges' && file && flag && !extra.length) {
    const { db } = open(false);
    if (db) out(`imported ${importGithubMerges(db, file, flag)} merge events`);
    return 0;
  }
  if (op === 'github-pulls' && file && flag === undefined) {
    const { R, db } = open(false);
    if (db) out(`imported ${importGithubPulls(db, file, { root: R })} pull events`);
    return 0;
  }
  if (op !== 'merges' || !file || (flag !== undefined && flag !== '--dry-run') || extra.length) usage('import merges <file> [--dry-run] | import github-merges <repo-dir> <cursor-file> | import github-pulls <repo-dir>');
  const { events, incomplete } = mergeHistory(file);
  if (flag) out(`would consider ${events.length} merges`);
  else {
    const { db } = open(false);
    if (!db) throw new StateDbError('missing', 'no database');
    const { ids } = D.transact(db, (tx) => {
      for (const e of events) tx.append(e);
    }, { rows: true });
    out(`imported ${ids.length} merge events`);
  }
  return incomplete ? 1 : 0;
}

/** One line per recorded merge: ticket, number, and `closes` when the feed itself has to close the ticket. */
function cmdMerges() {
  const { db } = open(false);
  if (!db) throw new StateDbError('missing', 'no database');
  for (const m of db.prepare("SELECT m.ticket, m.number, m.contract='yes' AND e.source='github' closes FROM merges m JOIN events e ON e.id=m.event_id").all()) out(`${m.ticket}\t${m.number}\t${m.closes ? 'closes' : '-'}`);
  return 0;
}

const ROW_USAGE = 'row list|log [<json>] | row open|claim|release|answer|miss|deliver|line|heading <json>';
const ROW_TEXT_MAX = 1000;
function cmdRow([, op, json, ...rest]) {
  if (rest.length || !['list', 'log', 'open', 'claim', 'release', 'answer', 'miss', 'deliver', 'line', 'heading'].includes(op)) usage(ROW_USAGE);
  let a;
  try { a = JSON.parse(op === 'line' && json === '-' ? fs.readFileSync(0, 'utf8') : json ?? '{}'); } catch { usage(ROW_USAGE); }
  if (!a || typeof a !== 'object' || Array.isArray(a)) usage(ROW_USAGE);
  const notReady = () => new StateDbError('rows-not-ready', 'rows are not ready here (no database, disabled, or schema 2 pending); send it as a message');
  if (op === 'list' || op === 'log') {
    const { db } = openRead();
    if (!db) throw notReady();
    const m = metaOf(db);
    if (m.enabled !== '1' || Number(m.schema_version) < 2) throw notReady();
    process.stdout.write(JSON.stringify(op === 'log' ? D.rowLog(db, { type: a.type, id: a.id }) : D.listRows(db, a)) + '\n');
    return 0;
  }
  for (const data of op === 'line' && Array.isArray(a.data) ? a.data : [a.data]) {
    const values = Object.values(data ?? {});
    if (values.some((v) => typeof v !== 'string')) throw new StateDbError('bad-body', 'every data field is a text');
    if (values.reduce((n, v) => n + v.length, 0) > ROW_TEXT_MAX) throw new StateDbError('bad-body', `over ${ROW_TEXT_MAX} characters; shorten it or point to a file`);
  }
  const { R, db } = open(false);
  if (!db) throw notReady();
  const check = (tx, id) => L.leakCheck(R, L.exportLine(tx.get('SELECT * FROM events WHERE id=?', [id]), D.SCHEMA_MAX));
  try { out(JSON.stringify(op === 'line' ? D.writeLine(db, a, { check }) : op === 'heading' ? D.writeHeading(db, a, { check }) : D.writeRow(db, op, a, { check }))); } catch (e) {
    if (e.code === 'secret-found') throw new StateDbError('bad-body', 'refused: the text looks like it holds a secret; nothing was written');
    if (e.code === 'scan-unavailable') throw new StateDbError('rows-not-ready', 'the secret scan did not run; nothing was written; send it as a message');
    if (['disabled', 'migration-pending'].includes(e.code)) throw notReady();
    throw e;
  }
  return 0;
}

/** The alerts of the cadences, a row per cause. Exit 3: no rows are kept here, so the caller tells it its own way. */
function cmdAlert(args) {
  if (!process.env.HIMMEL_STATE_DB_DIR && process.env.HOME !== D.hooks.home()) return 3;
  const { R, db } = open(false);
  const off = (why) => { err(`no alert row is kept here: ${why}`); return 3; };
  if (!db) return 3;
  try {
    for (const line of alert(R, db, args, { log: process.env.CADENCE_ALERT_HISTORY, sent: process.env.CADENCE_ALERT_HISTORY_SENT })) out(line);
    return 0;
  } catch (e) {
    if (['disabled', 'migration-pending', 'rows-not-ready', 'scan-unavailable'].includes(e.code)) return off(e.message);
    throw e;
  }
}

const VC_USAGE = 'version-count list <version> | due | record <version> <came_in> <done> <open> | import <version> <trend-file>';
function cmdVersionCount([, op, ...args]) {
  const [version, ...rest] = args;
  const good = op === 'due' ? !args.length : !!version?.trim() && (op === 'list' ? !rest.length
    : op === 'import' ? rest.length === 1 : op === 'record' && rest.length === 3 && rest.every((n) => /^\d+$/.test(n)));
  if (!good) usage(VC_USAGE);
  const { R, db } = op === 'list' || op === 'due' ? openRead() : open(false);
  if (!db && (op === 'record' || op === 'import')) throw new StateDbError('missing', 'no database');
  if (!db) return noDb();
  if (op === 'due') out(versionCountDue(db) ? 'yes' : 'no');
  else if (op === 'list') out(JSON.stringify(D.versionCounts(db, version)));
  else if (op === 'import') out(JSON.stringify(importVersionCounts(db, R.root, version, fs.readFileSync(rest[0], 'utf8'))));
  else {
    const [came_in, done, opened] = rest.map(Number);
    out(JSON.stringify({ added: recordVersionCount(db, R.root, { version, came_in, done, open: opened }) }));
  }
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

function cmdBackup(pos) {
  if (pos.length > 1) {
    if (pos[1] !== 'verified' || pos.length !== 3) usage('backup [verified <ledger-dir>]');
    const R = D.resolveRoot();
    refuseWorktree(R);
    out(JSON.stringify(L.verifiedBackup(R, pos[2])));
    return 0;
  }
  const { R, db } = openRead();
  if (!db) return noDb();
  db.close();
  const b = L.backup(R);
  out(`backed up to ${b.file}${b.pruned ? `; pruned ${b.pruned}` : ''}`);
  return 0;
}

function cmdRestore(pos) {
  if (pos.length !== 4 || !/^[0-9a-f]{64}$/.test(pos[3])) usage('restore <backup-file> <ledger-dir> <saved-head-hash>');
  refuseWorktree(D.resolveRoot());
  const R = D.resolveRoot({ create: true });
  const result = L.restore(R, pos[1], pos[2], pos[3]);
  try {
    const db = D.openReader(R.dbPath);
    try { reconcileHint(R, db); } finally { db.close(); }
  } catch (e) {
    e.message = `database installed at ${R.dbPath}, check the active hint before restarting clients: ${e.message}`;
    throw e;
  }
  out(JSON.stringify(result));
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

export function main(argv) {
  if (argv[0] === 'alert') return cmdAlert(argv.slice(1));
  const { pos, flags } = parseArgs(argv);
  switch (pos[0]) {
    case 'migrate': return cmdMigrate(pos);
    case 'row': return cmdRow(pos);
    case 'slice': return cmdSlice(pos);
    case 'import': return cmdImport(pos);
    case 'merges': return cmdMerges();
    case 'enable': return cmdEnable();
    case 'disable': return cmdDisable();
    case 'status': return cmdStatus(flags);
    case 'proof': return cmdProof(pos);
    case 'go-step': return cmdGoStep(pos, flags);
    case 'where': return cmdWhere(pos);
    case 'version-count': return cmdVersionCount(pos);
    case 'verify': return cmdVerify(flags);
    case 'ingest': return cmdIngest(flags);
    case 'cache-reset': return cmdCacheReset();
    case 'shadow-status': return cmdShadowStatus(flags);
    case 'shadow': return cmdShadow(pos);
    case 'scope': return cmdScope(pos);
    case 'roster': return cmdRoster(pos);
    case 'source': return cmdSource(pos);
    case 'metrics': return cmdMetrics(flags);
    case 'backup': return cmdBackup(pos);
    case 'restore': return cmdRestore(pos);
    case 'export': return cmdExport(pos);
    case 'rebuild': return cmdRebuild(pos, flags);
    case 'health': return cmdHealth(pos);
    default: return usage('ops: migrate enable disable status proof go-step version-count row alert slice import merges verify ingest cache-reset shadow-status shadow scope roster source metrics backup restore export rebuild health');
  }
}

if (process.argv[1] && fileURLToPath(import.meta.url) === path.resolve(process.argv[1])) {
  let code = 0;
  try { code = main(process.argv.slice(2)); } catch (e) {
    if (e instanceof StateDbError) { err(e.message); code = e.code === 'usage' ? 2 : e.exitCode; } else { err(e?.message ?? String(e)); code = 1; }
  }
  process.exitCode = code;
}
