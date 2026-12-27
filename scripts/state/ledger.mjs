import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import * as D from './db.mjs';
import { sortKeys } from './reducers.mjs';

const { StateDbError } = D;
const REPO = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', '..');
const GITLEAKS = path.join(REPO, 'scripts', 'handover', 'chief-kit', 'bucket-gitleaks.sh');
const FILE_RE = /^events-\d{4}-\d{2}-\d{2}\.jsonl$/;
const BACKUP_RE = /^himmel-state-\d{8}T\d{6}Z\.db$/;
const COLS = ['id', 'ts', 'kind', 'subject', 'actor', 'actor_role', 'trust', 'source', 'source_key', 'writer_head', 'pid', 'host', 'body', 'prev', 'hash'];
const KEEP_BACKUPS = 10;
const sha256 = (s) => crypto.createHash('sha256').update(s).digest('hex');
const fail = (code, msg, exitCode) => Object.assign(new StateDbError(code, msg), exitCode ? { exitCode } : {});

const within = (child, parent) => child === parent || child.startsWith(parent.endsWith('/') ? parent : `${parent}/`);

export function backupDir(R) {
  return path.join(R.override ? process.env.HOME : R.home, '.himmel', 'backups', 'state');
}

function ledgerDir(R, dir, { write }) {
  if (!dir || !path.isAbsolute(dir)) throw new StateDbError('usage', 'the ledger directory must be an absolute path');
  const abs = D.realLoose(path.resolve(dir));
  const root = D.realLoose(R.root);
  if (within(abs, root) || within(root, abs)) throw fail('containment', `${abs} overlaps the state database directory`, 2);
  if (write && R.override) {
    const scratch = D.realLoose(path.resolve(process.env.HIMMEL_TMP_ROOT || path.join(R.home, 'himmel_tmp')));
    if (!within(abs, scratch)) throw fail('containment', `${abs} is outside the scratch root`, 2);
  }
  return abs;
}

function ledgerFiles(dir) {
  if (!fs.existsSync(dir)) return [];
  return fs.readdirSync(dir, { withFileTypes: true }).filter((e) => FILE_RE.test(e.name)).map((e) => {
    if (!e.isFile()) throw fail('containment', `${path.join(dir, e.name)} is not a regular file`, 2);
    return e.name;
  }).sort();
}

function lastRow(dir, { repair }) {
  const files = ledgerFiles(dir);
  for (let i = files.length - 1; i >= 0; i--) {
    const file = path.join(dir, files[i]);
    const text = fs.readFileSync(file, 'utf8');
    const cut = text.lastIndexOf('\n') + 1;
    if (cut < text.length && repair) fs.truncateSync(file, Buffer.byteLength(text.slice(0, cut)));
    const lines = text.slice(0, cut).split('\n').filter(Boolean);
    if (!lines.length) continue;
    try { return { row: JSON.parse(lines[lines.length - 1]), file }; } catch { throw fail('ledger-corrupt', `${file}: the last line is not JSON`); }
  }
  return null;
}

function openSnapshot(R) {
  if (!fs.existsSync(R.dbPath)) return null;
  const db = D.openReader(R.dbPath);
  db.exec('BEGIN');
  return db;
}

export function backup(R) {
  if (!fs.existsSync(R.dbPath)) return null;
  const dir = backupDir(R);
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  const stamp = D.now().replace(/[-:]/g, '').replace(/\.\d+Z$/, 'Z');
  const final = path.join(dir, `himmel-state-${stamp}.db`);
  const tmp = path.join(dir, `.himmel-state-${stamp}.db.tmp`);
  if (fs.existsSync(final)) return { file: final, pruned: 0 };
  fs.rmSync(tmp, { force: true });
  const db = D.openReader(R.dbPath, { queryOnly: false });
  try { db.exec(`VACUUM INTO '${tmp.replace(/'/g, "''")}'`); } finally { db.close(); }
  fs.chmodSync(tmp, 0o600);
  const chk = D.openReader(tmp);
  try {
    const r = chk.prepare('PRAGMA quick_check').get();
    if (r.quick_check !== 'ok') throw new StateDbError('bad-call', `the new backup fails quick_check: ${r.quick_check}`);
  } finally { chk.close(); }
  fs.renameSync(tmp, final);
  const old = fs.readdirSync(dir).filter((f) => BACKUP_RE.test(f)).sort().reverse().slice(KEEP_BACKUPS);
  for (const f of old) fs.rmSync(path.join(dir, f), { force: true });
  return { file: final, pruned: old.length };
}

export function leakCheck(R, rows) {
  const tmp = path.join(R.root, `export-check-${process.pid}.jsonl`);
  fs.writeFileSync(tmp, rows, { mode: 0o600 });
  try {
    const r = spawnSync('bash', [GITLEAKS, tmp], { encoding: 'utf8' });
    const line = (r.stdout || '').trim().split('\n').pop() || '';
    if (r.status === 0) return;
    if (r.status === 1) throw fail('secret-found', `the export stopped: ${line}; nothing was written`, 4);
    throw fail('scan-unavailable', `the export stopped: the secret scan did not run (${line || `rc ${r.status}`}); nothing was written`, 5);
  } finally { fs.rmSync(tmp, { force: true }); }
}

const goKey = (body) => `go-${body.step}-${body.number}-${body.head_sha}`;
const goShape = (kind, body) => kind === 'pr.go_step' && typeof body.step === 'string' && /^[a-z][a-z-]{0,31}$/.test(body.step)
  && Number.isSafeInteger(body.number) && typeof body.head_sha === 'string' && /^[0-9a-f]{40}$/.test(body.head_sha);
const goDerived = (r, body) => goShape(r.kind, body) && r.source_key === goKey(body);
const marker = (k, what) => k !== null && typeof k === 'object' && Object.keys(k).join() === 'derived' && k.derived === what;
const rowShape = (kind, body) => /^row\.(open|claim|set|close)$/.test(kind) && typeof body.id === 'string' && /^[a-z]-[0-9]+$/.test(body.id)
  && (kind === 'row.open' || (Number.isSafeInteger(body.prev) && typeof body.state === 'string' && /^[a-z]{1,16}$/.test(body.state)));
const rowKeyOf = (kind, body) => D.rowKey(kind === 'row.open' ? { id: body.id, prev: 0, state: 'open' } : body);

export function exportLine(r, schema) {
  const body = JSON.parse(r.body);
  const derived = goDerived(r, body) ? 'go-step' : rowShape(r.kind, body) && r.source_key === rowKeyOf(r.kind, body) ? 'row' : null;
  return `${JSON.stringify({ v: 1, schema, ...r, ...(derived ? { source_key: { derived } } : {}), body })}\n`;
}

export function appendScannedRows(R, tx, changes, eventsFor, scan) {
  if (typeof scan !== 'function') throw new StateDbError('bad-call', 'imports need a secret check');
  let last = tx.get('SELECT id, hash FROM events ORDER BY id DESC LIMIT 1');
  const rows = [];
  for (const change of changes) {
    for (const event of eventsFor(change, (last?.id ?? 0) + 1)) {
      last = D.prepareEvent(event, last);
      rows.push(last);
    }
  }
  const lines = rows.map((r) => exportLine({ ...r, body: JSON.stringify(sortKeys(r.body)) }, D.SCHEMA_MAX));
  const result = scan(R, lines.join(''));
  if (typeof result?.then === 'function') {
    result.then(undefined, () => {});
    throw new StateDbError('bad-call', 'the secret check of an import must finish before the write does');
  }
  for (const row of rows) {
    if (tx.append(row).hash !== row.hash) throw new StateDbError('row-conflict', 'the imported event changed after the scan');
  }
}

function withExportLock(R, fn) {
  const fd = fs.openSync(path.join(R.root, 'export.lock'), fs.constants.O_RDWR | fs.constants.O_CREAT | fs.constants.O_NOFOLLOW, 0o600);
  try {
    const r = spawnSync('flock', ['-n', '-E', '75', '3'], { stdio: ['ignore', 'ignore', 'ignore', fd] });
    if (r.status === 75) throw fail('export-busy', 'another export is running; nothing was written');
    if (r.status !== 0) throw fail('bad-call', `flock failed: ${r.error?.message ?? r.status}`);
    return fn();
  } finally { fs.closeSync(fd); }
}

export const exportLedger = (R, dir) => withExportLock(R, () => exportLocked(R, dir));

function exportLocked(R, dir) {
  const abs = ledgerDir(R, dir, { write: true });
  const db = openSnapshot(R);
  if (!db) return null;
  try {
    fs.mkdirSync(abs, { recursive: true });
    const last = lastRow(abs, { repair: true })?.row ?? null;
    if (last) {
      const there = db.prepare('SELECT hash FROM events WHERE id=?').get(last.id);
      if (there?.hash !== last.hash) throw fail('export-diverged', `the export ends at event ${last.id} (${last.hash.slice(0, 12)}) but the database has ${there ? `${there.hash.slice(0, 12)}` : 'no such event'} there; this is another database or an older copy`);
    }
    const schema = Number(db.prepare("SELECT value FROM meta WHERE key='schema_version'").get().value);
    const rows = db.prepare('SELECT * FROM events WHERE id > ? ORDER BY id').all(last?.id ?? 0);
    let prev = last?.hash ?? D.GENESIS;
    for (const r of rows) {
      if (r.prev !== prev || r.hash !== sha256(`${r.prev}\n${D.canonical(r)}`)) throw fail('chain-broken', `the database chain is broken at event ${r.id}; nothing was exported`);
      prev = r.hash;
    }
    if (!rows.length) return { rows: 0, file: null };
    const text = rows.map((r) => exportLine(r, schema)).join('');
    leakCheck(R, text);
    const file = path.join(abs, `events-${D.now().slice(0, 10)}.jsonl`);
    const { O_WRONLY, O_APPEND, O_CREAT, O_NOFOLLOW } = fs.constants;
    const fd = fs.openSync(file, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW, 0o600);
    try { fs.writeFileSync(fd, text); fs.fsyncSync(fd); } finally { fs.closeSync(fd); }
    return { rows: rows.length, file, first: rows[0].id, last: rows[rows.length - 1].id };
  } finally { db.close(); }
}

function readLedger(dir) {
  const rows = [];
  let prev = D.GENESIS;
  for (const name of ledgerFiles(dir)) {
    const file = path.join(dir, name);
    const text = fs.readFileSync(file, 'utf8');
    if (text && !text.endsWith('\n')) throw fail('ledger-corrupt', `${file}: the last line is unfinished`);
    text.split('\n').forEach((line, i) => {
      if (!line) return;
      const where = `${name}:${i + 1}`;
      let r;
      try { r = JSON.parse(line); } catch { throw fail('export-edited', `export row at ${where} is not JSON`); }
      const id = r?.id;
      const want = (rows.at(-1)?.id ?? 0) + 1;
      if (id !== want) throw fail('export-edited', `export row at ${where} has id ${id}, expected ${want}`);
      if (!COLS.every((k) => k in r) || r.body === null || typeof r.body !== 'object' || !Number.isInteger(r.schema)) throw fail('export-edited', `export row ${id} (${where}) is malformed`);
      if (r.prev !== prev) throw fail('export-edited', `export row ${id} (${where}): prev does not follow row ${id - 1}`);
      if (r.source_key !== null && typeof r.source_key !== 'string') {
        if (marker(r.source_key, 'go-step') && goShape(r.kind, r.body)) r.source_key = goKey(r.body);
        else if (marker(r.source_key, 'row') && rowShape(r.kind, r.body)) r.source_key = rowKeyOf(r.kind, r.body);
        else throw fail('export-edited', `export row ${id} (${where}): source_key is not text or a GO step marker or row marker, the row was edited`);
      }
      if (r.hash !== sha256(`${r.prev}\n${D.canonical(r)}`)) throw fail('export-edited', `export row ${id} (${where}): hash does not match its content, the row was edited`);
      prev = r.hash;
      rows.push({ ...r, body: JSON.stringify(sortKeys(r.body)) });
    });
  }
  return rows;
}

const tablesOf = (db) => db.prepare("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name").all().map((r) => r.name);
const META_KEYS = [...D.META_EVENT_KEYS, 'schema_version', 'writer_min_version'];
const dumpTable = (db, t) => (t === 'meta'
  ? db.prepare(`SELECT key, value FROM meta WHERE key IN (${META_KEYS.map(() => '?').join(',')})`).all(...META_KEYS)
  : db.prepare(`SELECT * FROM "${t}"`).all()).map((r) => JSON.stringify(r)).sort();

function compare(a, b) {
  const only = (x, y) => { const m = new Map(); for (const s of y) m.set(s, (m.get(s) ?? 0) + 1); return x.filter((s) => { const n = m.get(s) ?? 0; if (n) m.set(s, n - 1); return !n; }); };
  return { live: only(a, b), rebuilt: only(b, a) };
}

export function rebuild(R, dir) {
  const abs = ledgerDir(R, dir, { write: false });
  const rows = readLedger(abs);
  if (!rows.length) throw fail('export-edited', `no exported events under ${abs}`);
  const live = openSnapshot(R);
  const tmp = path.join(R.root, `rebuild-${process.pid}.db`);
  let fresh;
  try {
    const liveMax = live ? live.prepare('SELECT max(id) m FROM events').get().m ?? 0 : null;
    if (live && liveMax > rows.length) throw fail('export-behind', `the export ends at event ${rows.length} but the live database is at ${liveMax}; run himmel-state export first`);
    const use = live ? rows.slice(0, liveMax) : rows;
    const version = use.reduce((max, r) => Math.max(max, r.schema), 0);
    if (version > D.SCHEMA_MAX) throw new StateDbError('schema-too-new', `the export holds schema ${version}, this writer reads up to ${D.SCHEMA_MAX}`);
    fresh = D.openWriter(tmp, { create: true });
    D.replayRows(fresh, { version, writerMin: D.writerMinFor(version), rows: use });
    const chain = D.verifyChain(fresh);
    if (!chain.ok) throw fail('chain-broken', `the rebuilt chain is broken at event ${chain.firstBad}`);
    const out = { events: use.length, files: ledgerFiles(abs).length, excluded: [...D.CACHE_TABLES], tables: [], differences: 0, live: Boolean(live) };
    if (live) {
      const owned = tablesOf(fresh).filter((t) => !D.CACHE_TABLES.includes(t));
      const liveOwned = tablesOf(live).filter((t) => !D.CACHE_TABLES.includes(t));
      for (const t of [...new Set([...owned, ...liveOwned])]) {
        if (!owned.includes(t) || !liveOwned.includes(t)) { out.tables.push({ table: t, rows: 0, differences: 1, note: `table only in the ${owned.includes(t) ? 'rebuilt' : 'live'} database` }); out.differences++; continue; }
        const l = dumpTable(live, t), r = dumpTable(fresh, t);
        if (t === 'event_kinds') {
          for (const [metaKey, kind] of [['proof_kind_registered', 'ticket.proof_meta.set'], ['go_step_kind_registered', 'pr.go_step']]) {
            if (live.prepare('SELECT 1 FROM meta WHERE key=?').get(metaKey) ||
                live.prepare('SELECT 1 FROM event_kinds WHERE kind=?').get(kind) ||
                live.prepare('SELECT 1 FROM events WHERE kind=?').get(kind)) continue;
            const i = r.findIndex(row => JSON.parse(row).kind === kind);
            if (i !== -1) r.splice(i, 1);
          }
        }
        const d = compare(l, r);
        const n = d.live.length + d.rebuilt.length;
        out.tables.push({ table: t, rows: l.length, differences: n, ...(n ? { only_live: d.live.slice(0, 3), only_rebuilt: d.rebuilt.slice(0, 3) } : {}) });
        out.differences += n;
      }
      const past = rows.length - use.length;
      if (past) {
        out.tables.push({ table: 'export', rows: rows.length, differences: past, note: `${past} exported events past the end of the live database` });
        out.differences += past;
      }
    }
    return out;
  } finally {
    live?.close();
    fresh?.close();
    for (const s of ['', '-wal', '-shm']) fs.rmSync(tmp + s, { force: true });
  }
}

export function health(R, dir) {
  const abs = path.resolve(dir);
  const out = { db_present: fs.existsSync(R.dbPath), enabled: null, chain_ok: null, first_bad: null, db_max_id: null, exported_id: null, exported_kind: null,
    export_ahead: false, export_diverged: false, oldest_unexported_ts: null, lag_seconds: null, backup_age_seconds: null, newest_backup: null };
  const last = lastRow(abs, { repair: false })?.row ?? null;
  if (last) { out.exported_id = last.id; out.exported_kind = last.kind; }
  const bdir = backupDir(R);
  const newest = fs.existsSync(bdir) ? fs.readdirSync(bdir).filter((f) => BACKUP_RE.test(f)).sort().pop() : null;
  if (newest) {
    const m = newest.match(/(\d{4})(\d\d)(\d\d)T(\d\d)(\d\d)(\d\d)Z/);
    out.newest_backup = newest;
    out.backup_age_seconds = Math.round((Date.parse(D.now()) - Date.parse(`${m[1]}-${m[2]}-${m[3]}T${m[4]}:${m[5]}:${m[6]}Z`)) / 1000);
  }
  if (!out.db_present) return out;
  const db = D.openReader(R.dbPath);
  try {
    const c = D.verifyChain(db);
    out.chain_ok = c.ok;
    out.first_bad = c.firstBad;
    out.enabled = db.prepare("SELECT value FROM meta WHERE key='enabled'").get()?.value === '1';
    out.db_max_id = db.prepare('SELECT max(id) m FROM events').get().m ?? 0;
    out.export_ahead = (last?.id ?? 0) > out.db_max_id;
    if (last && !out.export_ahead) out.export_diverged = db.prepare('SELECT hash FROM events WHERE id=?').get(last.id)?.hash !== last.hash;
    const next = db.prepare('SELECT ts FROM events WHERE id > ? ORDER BY id LIMIT 1').get(last?.id ?? 0);
    if (next) {
      out.oldest_unexported_ts = next.ts;
      out.lag_seconds = Math.max(0, Math.round((Date.parse(D.now()) - Date.parse(next.ts)) / 1000));
    } else out.lag_seconds = 0;
  } finally { db.close(); }
  return out;
}
