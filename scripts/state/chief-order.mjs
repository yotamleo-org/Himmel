// One pilot on schema 002. The source row commits with the lines. The local
// pointer keeps host paths out of the event log and warns readers during outages.
import fs from 'node:fs';
import path from 'node:path';
import { createHash, randomUUID } from 'node:crypto';
import { isDeepStrictEqual } from 'node:util';
import * as D from './db.mjs';
import { leakCheck, exportLine } from './ledger.mjs';
import { parseOrder, places } from './order-tables.mjs';

const hash = (s) => createHash('sha256').update(s).digest('hex');
const fail = (why) => { throw new D.StateDbError('row-conflict', 'chief order: ' + why); };
const pointer = (root) => path.join(root, 'chief-order.json');
export const pointerThere = (env) => fs.existsSync(pointer(env.HIMMEL_STATE_DB_DIR || path.join(D.hooks.home(), '.himmel', 'state', 'db')));
const read = (file) => new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(D.openChecked(file, 8 * 1024 * 1024).bytes);
const source = (db) => db.prepare("SELECT * FROM rows WHERE type='chieforder'").get();
const next = (tx) => tx.get('SELECT coalesce(max(id),0)+1 AS n FROM events').n;

function fileOf(dir) {
  const root = D.checkSourceDir(dir);
  const scratch = path.resolve(process.env.HIMMEL_TMP_ROOT || path.join(D.hooks.home(), 'himmel_tmp'));
  if (process.env.HIMMEL_STATE_DB_DIR && root !== scratch && !root.startsWith(scratch + path.sep)) fail('work directory outside scratch');
  const { order } = JSON.parse(read(path.join(root, 'work-import.json')));
  if (!order || path.basename(order) !== order || !order.endsWith('.md')) fail('expected a local Markdown order');
  const file = path.join(root, order);
  const st = fs.lstatSync(file);
  if (!st.isFile() || st.nlink !== 1 || st.uid !== process.getuid()) fail('need an owned regular file with one link');
  return file;
}

function compare(want, got) {
  if (want.length !== got.length) fail('the line count changed');
  for (const [i, line] of want.entries()) if (!isDeepStrictEqual(line, got[i])) fail('different line at ' + (i + 1));
}

function setMode(file, mode, original) {
  const fd = fs.openSync(file, fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW | fs.constants.O_NONBLOCK);
  try {
    const st = fs.fstatSync(fd);
    if (!st.isFile() || st.nlink !== 1 || st.uid !== process.getuid()) fail('unsafe order file');
    if (st.dev !== original.dev || st.ino !== original.ino || st.ctimeMs !== original.ctimeMs) fail('file changed before setting permissions');
    fs.fchmodSync(fd, mode);
    fs.fsyncSync(fd);
  } finally { fs.closeSync(fd); }
}

function syncDirectory(dir) {
  const fd = fs.openSync(dir, 'r');
  try { fs.fsyncSync(fd); } finally { fs.closeSync(fd); }
}

function current(db) {
  return db.prepare("SELECT r.id,r.state,r.owner,r.body,json_extract(e.body,'$.log.why') why FROM rows r JOIN events e ON r.event_id=e.id WHERE r.type='line'").all()
    .map((r) => ({ id: r.id, place: r.state, owner: r.owner, ...JSON.parse(r.body), why: r.why }))
    .sort((a, b) => places.indexOf(a.place) - places.indexOf(b.place) || a.rank - b.rank);
}

function append(tx, actor, body) {
  const kind = body.prev ? 'row.set' : 'row.open';
  const key = body.prev ? body : { id: body.id, prev: 0, state: 'open' };
  const r = tx.append({ actor, actor_role: 'chief', trust: 'claim', source: 'row', kind, subject: body.id, body, source_key: D.rowKey(key) });
  if (r.duplicate) fail('duplicate event');
  return exportLine(tx.get('SELECT * FROM events WHERE id=?', [r.id]), D.SCHEMA_MAX);
}

function cutover(R, db, file, actor, owner) {
  D.transact(db, (tx) => {
    if (source(db) || current(db).length) fail('existing order or lines');
    const original = fs.statSync(file), text = read(file), { lines } = parseOrder(text, owner);
    const local = pointer(R.root), mode = original.mode & 0o777;
    const info = { file, mode, digest: hash(text) };
    const saved = fs.existsSync(local) ? JSON.parse(read(local)) : info;
    if (saved.file !== file || saved.digest !== info.digest || !(saved.mode & 0o200)) fail('check the original file before retrying');
    const write = next(tx);
    let events = '';
    for (const line of lines) {
      const { place, why, ...data } = line;
      line.id = 'l-' + next(tx);
      events += append(tx, actor, { id: line.id, type: 'line', state: place, data, log: { write, why } });
    }
    events += append(tx, actor, { id: 'o-' + next(tx), type: 'chieforder', state: 'database', data: { binding: hash(JSON.stringify(saved)) } });
    leakCheck(R, events);
    compare(lines, current(db));
    if (!fs.existsSync(local)) {
      const tmp = local + '.' + randomUUID();
      try {
        fs.writeFileSync(tmp, JSON.stringify(info), { flag: 'wx', mode: 0o600, flush: true });
        fs.renameSync(tmp, local);
      } finally { fs.rmSync(tmp, { force: true }); }
    }
    syncDirectory(R.root);
    setMode(file, mode & ~0o222, original);
    if (read(file) !== text) fail('file changed during import');
  }, { rows: true });
}

function binding(root, row) {
  const raw = read(pointer(root));
  if (hash(raw) !== JSON.parse(row.body).binding) fail('wrong file binding');
  return JSON.parse(raw);
}

function change(tx, R, actor, row, state) {
  leakCheck(R, append(tx, actor, { id: row.id, prev: row.event_id, state, data: {} }));
}

function rollback(R, db, file, actor) {
  D.transact(db, (tx) => {
    const row = source(db);
    const saved = row && binding(R.root, row);
    if (saved?.file !== file) fail('not the imported order');
    if (row.state === 'database') {
      if (fs.statSync(file).mode & 0o222) fail('expected a frozen order');
      if (hash(read(file)) !== saved.digest) fail('the frozen order changed');
      change(tx, R, actor, row, 'exporting');
    }
  }, { rows: true });
  let installed;
  D.transact(db, (tx) => {
    const row = source(db), { digest, mode } = binding(R.root, row);
    if (row.state === 'file') {
      installed = fs.statSync(file);
      if (installed.mode & 0o200) fail('the file already owns the order');
      compare(current(db), parseOrder(read(file)).lines);
      return;
    }
    if (row.state !== 'exporting' || (fs.statSync(file).mode & 0o222)) fail('expected a frozen order');
    const lines = current(db), text = read(file);
    if (!lines.length) fail('missing lines');
    if (hash(text) === digest) {
      const tmp = file + '.' + randomUUID();
      fs.writeFileSync(tmp, parseOrder(text, 'chief').render(lines), { flag: 'wx', mode: mode & ~0o222, flush: true });
      try {
        compare(lines, parseOrder(read(tmp)).lines);
        const old = tmp + '.original';
        fs.renameSync(file, old);
        try {
          if (read(old) !== text || (fs.statSync(old).mode & 0o222)) fail('file changed during export');
          fs.linkSync(tmp, file);
        } catch (e) {
          try { fs.linkSync(old, file); }
          catch { fail('check concurrent changes and the displaced file at ' + old); }
          fs.unlinkSync(old);
          throw e;
        }
        fs.unlinkSync(old);
        syncDirectory(path.dirname(file));
      } finally { fs.rmSync(tmp, { force: true }); }
    }
    installed = fs.statSync(file);
    compare(lines, parseOrder(read(file)).lines);
    change(tx, R, actor, row, 'file');
  }, { rows: true });
  setMode(file, binding(R.root, source(db)).mode, installed);
}

export function switchOrder(verb, dir, { by, owner }) {
  const R = D.resolveRoot(), file = fileOf(dir), db = D.openWriter(R.dbPath);
  try {
    if (verb === 'cutover') cutover(R, db, file, by, owner);
    else rollback(R, db, file, by);
  } finally { db.close(); }
}

export function pilotLines(db, root, onFile) {
  const row = source(db);
  if (!row) {
    if (fs.existsSync(pointer(root))) fail('unfinished cutover or missing source');
    return null;
  }
  if (row.state === 'file') {
    const { file } = binding(root, row);
    D.checkSourceDir(path.dirname(file));
    onFile?.(file);
    return parseOrder(read(file)).lines;
  }
  const lines = current(db);
  if (!lines.length || !['database', 'exporting'].includes(row.state)) fail('no verified order');
  return lines;
}

export function showOrder({ onlySwitched = false } = {}) {
  const R = D.resolveRoot(), db = D.openReader(R.dbPath);
  try {
    db.exec('BEGIN');
    if (db.prepare("SELECT value FROM meta WHERE key='enabled'").get()?.value !== '1') fail('database unavailable');
    if (onlySwitched && (source(db)?.state === 'file' || (!source(db) && !fs.existsSync(pointer(R.root))))) return null;
    return pilotLines(db, R.root) ?? current(db);
  } finally { db.close(); }
}
