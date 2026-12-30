// alerts.mjs: one row per cause of an alert, from the first time it was seen to its end. himmel-state.mjs alert runs it for scripts/luna/cadence-alert.sh.
// A row holds what, why, how often, since when, who has it and when it was last told. The same cause is told again only after a day.
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import * as D from './db.mjs';
import * as L from './ledger.mjs';

const { StateDbError } = D;
const ACTOR = 'cadence-alert', DAY = 86_400_000, IMPORT_OPEN_MS = 7 * DAY;
const WITHHELD = 'the text is left out here, because it looks like it holds a secret; the log has it';
const DOCTOR = 'himmel-doctor';

/** What only the operator can do, or what can lose data. Everything else is the chief's. */
const FOR_YOU = /^(?:vault-stall|security-audit|snyk-scan|config-audit|state-ledger|disk-full|memory-full)$|backup|-login-/;
const CHECKS_FOR_YOU = ['C48-tmp-usage', 'C131-state-backup'];

const flat = (s) => String(s ?? '').replace(/[\s\u0000-\u001f\u007f]+/g, ' ').trim();
const cut = (s, n) => { const t = flat(s); return t.length > n ? `${t.slice(0, n - 1)}…` : t; };

/** The words of a text without its paths, hashes and numbers, so the same fault in another file is the same cause. An exit code stays. */
export function causeOf(text) {
  const words = flat(text).replace(/(?:[\w.~@-]*\/)+[\w.@-]+(?::\d+)?/g, '').replace(/\b(?=[a-f]*\d)[0-9a-f]{7,}\b/g, '')
    .replace(/\brc[-= ]?\d+|(?<![A-Za-z\d])\d+/g, (m) => (m.startsWith('rc') ? m : 'n'));
  return cut([...new Set(words.split(/[;:,]\s+/).map(flat).filter(Boolean))].join('; '), 300);
}

const finding = (level, id, text) => ({ cause: id, text: `${id}: ${flat(text)}`, level });

/** The findings in the output of the doctor, each with the step it names. */
export function findingsOf(log) {
  const lines = log.split('\n');
  return lines.flatMap((line, i) => {
    const m = /^(FAIL|WARN) +([A-Za-z0-9_-]+): *(.*)$/.exec(line);
    return m ? [{ ...finding(m[1], m[2], m[3]), todo: /^ *→ *(.*?)(?: +#.*)?$/.exec(lines[i + 1] ?? '')?.[1] ?? '' }] : [];
  });
}

/** One alert as its causes: the doctor puts several findings into one. */
function partsOf(worker, reason) {
  const list = worker === DOCTOR && /^\d+ new findings?: (.*)$/.exec(reason)?.[1];
  const parts = list ? list.split(/; (?=(?:FAIL|WARN) )/).map((p) => /^(FAIL|WARN) ([A-Za-z0-9_-]+): *(.*)$/.exec(p)).filter(Boolean) : [];
  return parts.length ? parts.map((m) => finding(m[1], m[2], m[3])) : [{ cause: causeOf(reason), text: reason }];
}

const whoOf = (worker, { cause, level }) => (FOR_YOU.test(worker) || (level === 'FAIL' && CHECKS_FOR_YOU.includes(cause)) ? 'you' : 'chief');
const sighting = (worker, part, more) => ({ worker, cause: part.cause, data: {
  text: cut(flat(part.text).replace(/^rc-(\d+)$/, 'it ended with code $1'), 600), why: cut(more.why, 400), todo: cut(part.todo ?? more.todo, 400), log: cut(more.log, 400),
  who: whoOf(worker, part), quiet: part.level === 'WARN',
} });
const withheld = (s) => ({ ...s, cause: 'withheld', data: { ...s.data, text: WITHHELD, why: '', todo: '' } });

const keyOf = (r) => JSON.stringify([r.worker, r.cause]);

/** The change one more sighting makes to its row, or the new row. */
function seen(cur, { worker, cause, data }, at) {
  if (!cur) return { data: { worker, cause, ...data, count: 1, first: at, since: at, last: at, told: '', over: '' } };
  return { cur, kind: 'row.set', state: 'open', data: { ...data, count: cur.body.count + 1, last: at, over: '', ...(cur.state === 'open' ? {} : { since: at }) } };
}
const ended = (cur, at, why = '') => ({ cur, kind: 'row.close', state: 'done', data: { over: at, ...(why ? { ended: why } : {}) } });

/** Told when it was never told, and in a new spell only when the last word is a day old. */
const due = (b, at) => !b.quiet && (!b.told || (b.told < b.since && Date.parse(at) - Date.parse(b.told) >= DAY));

function eventsOf(c, next) {
  const event = (kind, body, key = body) => ({ actor: ACTOR, actor_role: 'cron', trust: 'exec', source: 'row', kind, subject: body.id, body, source_key: D.rowKey(key) });
  if (c.cur) return [event(c.kind, { id: c.cur.id, prev: c.cur.event_id, state: c.state, data: c.data })];
  const id = `a-${next}`, events = [event('row.open', { id, type: 'alert', data: c.data }, { id, prev: 0, state: 'open' })];
  if (c.done) events.push(event('row.set', { id, prev: next, state: 'done' }));
  return events;
}

const rowsOf = (q) => q("SELECT id, state, body, event_id FROM rows WHERE type='alert' ORDER BY event_id").map((r) => ({ ...r, body: JSON.parse(r.body) }));
const readRows = (db) => rowsOf((sql) => db.prepare(sql).all());

function write(R, db, changesOf) {
  D.transact(db, (tx) => {
    if (Number(tx.get("SELECT value FROM meta WHERE key='schema_version'").value) < 2) throw new StateDbError('rows-not-ready', 'rows need schema 2');
    const changes = changesOf(rowsOf((sql) => tx.all(sql)));
    if (changes.length) L.appendScannedRows(R, tx, changes, eventsOf, L.leakCheck);
  }, { rows: true });
}

/** All in one write; when the secret scan stops that, one by one, and what it stops alone is written without its text. */
function writeEach(R, db, items, changesOf, plain) {
  const attempt = (some, onSecret) => { try { write(R, db, (rows) => changesOf(rows, some)); } catch (e) { if (e.code !== 'secret-found') throw e; onSecret(); } };
  attempt(items, () => items.forEach((s) => attempt([s], () => write(R, db, (rows) => changesOf(rows, [plain(s)])))));
}

const LINE = /^(\d{4}-\d\d-\d\dT[\d:]+Z) (\S+) (.*?)(?: (\/\S+))?$/;

/** The log from before the rows, as rows: every cause with its real number and times. Open is what was never cleared and was seen within a week. */
export function historyOf(text, notCleared, at) {
  const causes = new Map();
  for (const line of text.split('\n')) {
    const [, ts, worker, reason, log = ''] = LINE.exec(line) ?? [];
    if (!ts || reason.startsWith('skipped:')) continue;
    for (const part of partsOf(worker, reason)) {
      const s = sighting(worker, part, { log }), was = causes.get(keyOf(s));
      const open = notCleared(worker, reason) && Date.parse(at) - Date.parse(ts) < IMPORT_OPEN_MS;
      causes.set(keyOf(s), { ...s, done: !open, data: { worker, cause: s.cause, ...s.data, count: (was?.data.count ?? 0) + 1, first: was?.data.first ?? ts, since: was?.data.first ?? ts, last: ts, told: ts, over: open ? '' : ts } });
    }
  }
  return [...causes.values()];
}

function importHistory(R, db, { log, sent }, at) {
  if (!log || readRows(db).length || !fs.existsSync(log)) return;
  const slug = (s) => s.replace(/[^A-Za-z0-9_-]/g, '_'), hash = (s) => crypto.createHash('sha256').update(s).digest('hex').slice(0, 16);
  const notCleared = (worker, reason) => !!sent && fs.existsSync(path.join(sent, `${slug(worker)}.${hash(reason)}`));
  const plain = (s) => { const w = withheld(s); return { ...w, data: { ...w.data, cause: w.cause } }; };
  writeEach(R, db, historyOf(fs.readFileSync(log, 'utf8'), notCleared, at), (rows, some) => {
    const have = new Set(rows.map((r) => keyOf(r.body)));
    return some.filter((s) => !have.has(keyOf(s)));
  }, plain);
}

function sight(R, db, sightings, at) {
  const once = [...new Map(sightings.map((s) => [keyOf(s), s])).values()];
  writeEach(R, db, once, (rows, some) => {
    const have = new Map(rows.map((r) => [keyOf(r.body), r]));
    return some.map((s) => seen(have.get(keyOf(s)), s, at));
  }, withheld);
}

const messageOf = ({ worker, text, why, todo, log }) => [`${worker}: ${text.replace(/\.$/, '')}.`, why && `Cause: ${why.replace(/\.$/, '')}.`, todo && `Do: ${todo.replace(/\.$/, '')}.`, log && `Log: ${log}`].filter(Boolean).join(' ');

/** What is to be told now about one worker: who, the row and the words, one line each. */
const tellLines = (db, worker, at) => readRows(db).filter((r) => r.state === 'open' && r.body.worker === worker && r.body.last === at && due(r.body, at))
  .map((r) => [r.body.who, r.id, messageOf(r.body)].join('\t'));

const USAGE = 'alert fail <worker> <reason> <log> <cause> <do> | findings <worker> <doctor output> | told <id> | clear <worker> | close <id> <why>';

/** Returns the lines to print. history: {log, sent} of cadence-alert.sh, read once, before the first row. */
export function alert(R, db, [op, ...a], history = {}, at = D.now()) {
  const bad = () => { throw new StateDbError('usage', USAGE); };
  if (op === 'fail' && a.length === 5) {
    const [worker, reason, log, why, todo] = a;
    importHistory(R, db, history, at);
    sight(R, db, partsOf(worker, flat(reason)).map((p) => sighting(worker, p, { log, why, todo })), at);
    return tellLines(db, worker, at);
  }
  if (op === 'findings' && a.length === 2) {
    const [worker, log] = a, found = findingsOf(fs.readFileSync(log, 'utf8')).map((p) => sighting(worker, p, { log }));
    importHistory(R, db, history, at);
    sight(R, db, found, at);
    write(R, db, (rows) => rows.filter((r) => r.state === 'open' && r.body.worker === worker && r.body.last !== at).map((r) => ended(r, at)));
    return tellLines(db, worker, at);
  }
  if (op === 'clear' && a.length === 1) {
    write(R, db, (rows) => rows.filter((r) => r.state === 'open' && r.body.worker === a[0]).map((r) => ended(r, at)));
    return [];
  }
  if (['told', 'close'].includes(op) && a.length === (op === 'told' ? 1 : 2)) {
    write(R, db, (rows) => {
      const cur = rows.find((r) => r.id === a[0]);
      if (!cur) throw new StateDbError('row-conflict', `no alert ${a[0]}`);
      if (op === 'told') return [{ cur, kind: 'row.set', state: cur.state, data: { told: at } }];
      return cur.state === 'open' ? [ended(cur, at, cut(a[1], 300))] : [];
    });
    return [];
  }
  return bad();
}
