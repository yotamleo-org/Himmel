import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';

function neverEnabled() {
  const dir = process.env.HIMMEL_STATE_DB_DIR || path.join(os.userInfo().homedir, '.himmel', 'state', 'db');
  try { fs.lstatSync(path.join(dir, 'himmel-state.db')); return false; } catch (e) { return e.code === 'ENOENT'; }
}
const D = neverEnabled() ? null : await import('./db.mjs');
const { StateDbError } = D ?? {};
const BUSY_MS = 1500;
const UNDER_WAY_MS = 60000;
const WATCHER = { actor: 'config-watch', actor_role: 'system', trust: 'system', source: 'config-audit' };
const OPERATOR = { actor: 'operator', actor_role: 'operator', trust: 'text', source: 'config-audit' };
const WRITER = { kind: 'config.write', actor_role: 'system', trust: 'claim', source: 'config-audit' };
const subjectOf = (p) => `file:${p}`;

function openDb(station, write) {
  const env = process.env;
  if (!env.HIMMEL_STATE_DB_DIR) {
    const own = path.join(D.hooks.home(), '.himmel');
    if (env.HOME !== D.hooks.home() || env.HIMMEL_TEST_FIXTURE === '1' || D.realLoose(path.resolve(station)) !== D.realLoose(own)) throw new StateDbError('absent');
  }
  const R = D.resolveRoot();
  if (!fs.existsSync(R.dbPath)) throw new StateDbError('absent');
  const db = write ? D.openWriter(R.dbPath) : D.openReader(R.dbPath);
  db.exec(`PRAGMA busy_timeout=${BUSY_MS}`);
  return db;
}

const requireEnabled = (get) => { if (get("SELECT value FROM meta WHERE key='enabled'")?.value !== '1') throw new StateDbError('disabled'); };
const reading = (station, fn) => {
  const db = openDb(station, false);
  const get = (sql, p = []) => db.prepare(sql).get(...p);
  try { requireEnabled(get); return fn({ get, all: (sql, p = []) => db.prepare(sql).all(...p) }); } finally { db.close(); }
};
const writing = (station, fn) => {
  const db = openDb(station, true);
  try { return D.transact(db, fn, { rows: true }); } finally { db.close(); }
};

function recorded(q, p) {
  const row = q.get('SELECT * FROM config_files WHERE path=?', [p]);
  if (!row) return null;
  const last = q.get('SELECT kind, ts, pid, body FROM events WHERE id=?', [row.event_id]);
  return { ...row, kind: last.kind, ts: last.ts, pid: last.pid, body: JSON.parse(last.body) };
}

const sameWrite = (row, body, pid) => row?.kind === 'config.write' && row.pid === pid
  && ['action', 'script', 'backup', 'sha_before', 'sha_after'].every((k) => (row.body[k] ?? null) === (body[k] ?? null));

const unarrived = (row, sha) => row?.kind === 'config.write' && !row.body.late && row.sha !== sha && (row.body.sha_before ?? null) === sha;
const underWay = (row, sha) => unarrived(row, sha ?? null) && Date.now() - Date.parse(row.ts) < UNDER_WAY_MS;

function judge(row, f) {
  const sha = f.sha ?? null;
  if (!row) return f.loss ? 'unrecorded' : sha === null ? null : 'first-seen';
  if (row.sha === sha) return null;
  return unarrived(row, sha) && f.seen !== row.sha ? 'write-not-applied' : 'unrecorded';
}

const openDrifts = (q) => q.all(`SELECT e.id, e.ts, e.body FROM config_files c JOIN events e ON e.subject='file:' || c.path AND e.kind='config.drift'
  WHERE e.id > coalesce(c.acked_event, 0) AND json_extract(e.body, '$.reason') <> 'first-seen' ORDER BY e.id`)
  .map((r) => ({ id: r.id, ts: r.ts, ...JSON.parse(r.body) }));

const drifts = (q) => ({ open: openDrifts(q), head: q.get('SELECT max(id) m FROM events')?.m ?? 0, db: q.get("SELECT value FROM meta WHERE key='created'")?.value ?? '' });
const isAbsent = (e) => ['ENOENT', 'ENOTDIR'].includes(e.code);
const goneDir = (p) => { try { fs.statSync(p); return false; } catch (e) { return isAbsent(e); } };
const shaOf = (p) => {
  try { return { sha: crypto.createHash('sha256').update(fs.readFileSync(p)).digest('hex') }; } catch (e) { return isAbsent(e) ? {} : { unreadable: p }; }
};

const acknowledge = (tx, open, f) => tx.append({ ...OPERATOR, kind: 'config.ack', subject: subjectOf(f.path), body: { ...f, drift: open.filter((d) => d.path === f.path).at(-1)?.id } });

const ops = {
  write({ station, late, pid, ...body }) {
    writing(station, (tx) => {
      if (late && sameWrite(recorded(tx, body.path), body, pid)) return;
      tx.append({ ...WRITER, subject: subjectOf(body.path), body: { ...body, late }, actor: body.script || 'config-audit', pid });
    });
    return {};
  },
  withdraw({ station, late, pid, ...body }) {
    writing(station, (tx) => {
      const row = recorded(tx, body.path);
      if (!sameWrite(row, body, pid)) return;
      const subject = subjectOf(body.path);
      const prior = tx.get("SELECT coalesce(json_extract(body, '$.sha_after'), json_extract(body, '$.sha')) sha FROM events WHERE subject=? AND kind LIKE 'config.%' AND id<? ORDER BY id DESC LIMIT 1", [subject, row.event_id]);
      tx.append({ ...WRITER, subject, actor: body.script || 'config-audit', pid,
        body: { path: body.path, file: body.file, action: 'withdrawn', script: body.script, sha_before: body.sha_after, sha_after: prior ? prior.sha ?? undefined : body.sha_before } });
    });
    return {};
  },
  compare({ station, files }) {
    return reading(station, (q) => ({
      differ: files.map((f) => [f, recorded(q, f.path)]).filter(([f, row]) => judge(row, f)).map(([f, row]) => ({ path: f.path, event: row?.event_id ?? null })),
      ...drifts(q),
    }));
  },
  drift({ station, files }) {
    let passed;
    writing(station, (tx) => {
      passed = 0;
      for (const { loss, seen, event, ...f } of files) {
        const row = recorded(tx, f.path);
        if ((row?.event_id ?? null) !== event) { passed += 1; continue; }
        const reason = judge(row, { ...f, loss, seen });
        if (!reason) continue;
        const names = reason === 'first-seen' ? { added: undefined, removed: undefined, changed: undefined } : {};
        tx.append({ ...WATCHER, kind: 'config.drift', subject: subjectOf(f.path), body: { ...f, ...names, reason, sha_recorded: row?.sha } });
      }
    });
    return { ...reading(station, drifts), passed };
  },
  accept({ station, files, head, path: file }) {
    if (file) return acceptFile(station, file);
    let left, missed, unreadable;
    writing(station, (tx) => {
      const open = openDrifts(tx);
      missed = files.some((f) => { const row = recorded(tx, f.path); return row && (!(row.event_id <= head) || underWay(row, f.sha)); });
      unreadable = files.filter((f) => !f.sha).map((f) => shaOf(f.path).unreadable).find(Boolean);
      if (missed || unreadable) return;
      const live = files.filter((f) => f.sha || recorded(tx, f.path));
      const others = [...new Map(open.filter((d) => !live.some((f) => f.path === d.path)).map((d) => [d.path, { path: d.path, file: d.file }])).values()];
      const removed = others.filter((f) => goneDir(path.dirname(f.path)));
      left = others.filter((f) => !removed.includes(f)).map((f) => f.path);
      for (const f of [...live, ...removed]) acknowledge(tx, open, f);
    });
    return { left, missed, unreadable };
  },
  view({ station, absent }) {
    return reading(station, (q) => ({
      ...drifts(q),
      missing: absent.filter((p) => {
        const row = recorded(q, p);
        return row && (row.sha !== null || (row.kind === 'config.drift' && row.body.reason === 'unrecorded'));
      }),
    }));
  },
};

function acceptFile(station, file) {
  let acked = false, missed = false, unreadable;
  writing(station, (tx) => {
    const open = openDrifts(tx), d = open.find((x) => x.path === file);
    if (!d) return;
    const is = shaOf(file);
    unreadable = is.unreadable;
    missed = !unreadable && underWay(recorded(tx, file), is.sha);
    if (missed || unreadable) return;
    acknowledge(tx, open, { path: file, file: d.file, sha: is.sha });
    acked = true;
  });
  return { acked, missed, unreadable };
}

function statusOf(e) {
  if (e instanceof StateDbError && ['absent', 'disabled'].includes(e.code)) return { status: e.code };
  if (/locked|busy/i.test(e?.message ?? '')) return { status: 'locked' };
  return { status: 'broken', why: String(e?.code ?? 'error').slice(0, 40) };
}

let result = { status: 'absent' };
if (D) try { result = { status: 'ok', ...ops[process.argv[2]](JSON.parse(fs.readFileSync(0, 'utf8'))) }; } catch (e) { result = statusOf(e); }
process.stdout.write(JSON.stringify(result));
