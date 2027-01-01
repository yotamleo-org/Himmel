// alerts.mjs: one row per cause of an alert, from the first time it was seen to its end. himmel-state.mjs alert runs it for scripts/luna/cadence-alert.sh.
// A row holds what, why, how often, since when, who has it and when it was last told. The same cause is told again only after a day.
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import * as D from './db.mjs';
import * as L from './ledger.mjs';

const { StateDbError } = D;
const ACTOR = 'cadence-alert', DAY = 86_400_000, IMPORT_OPEN_MS = 7 * DAY, CLAIM_MS = 600_000;
const WITHHELD = 'the text is left out here, because it looks like it holds a secret; the log has it';
const DOCTOR = 'himmel-doctor';

/** What only the operator can do, or what can lose data. Everything else is the chief's, and so is a job with a `/`: what follows it is a free name, like a branch. */
const FOR_YOU = /^(?:vault-stall|security-audit|snyk-scan|config-audit|state-ledger|disk-full|memory-full|[^/]*(?:backup|-login-)[^/]*)$/;
const CHECKS_FOR_YOU = /^(?:C48-tmp-usage|C69-qmd-cli-key|C118-sudo-chat|C131-state-(?:backup|chain|db|export))$/;
/** An alert that cannot say why is not one the operator can act on. */
const NO_CAUSE = /^unknown\b/;

const flat = (s) => String(s ?? '').replace(/[\s\u0000-\u001f\u007f]+/g, ' ').trim();
const cut = (s, n) => { const t = flat(s); return t.length > n ? `${t.slice(0, n - 1)}…` : t; };
/** Cut between two words: half a key would pass the secret scan. */
const cutWords = (s, n) => { const t = flat(s); return t.length > n ? `${t.slice(0, n).replace(/\S*$/, '')}…` : t; };

/** The words of a text without its paths, hashes and numbers, so the same fault in another file is the same cause. An exit code stays. */
export function causeOf(text, paths = false) {
  const kept = [], words = flat(text).replace(/(?:[\w.~@-]*\/)+[\w.@-]+(?::\d+)?/g, (p) => (paths ? `<${'x'.repeat(kept.push(p.replace(/:\d+$/, '')))}>` : '')).replace(/\b(?=[a-f]*\d)[0-9a-f]{7,}\b/g, '')
    .replace(/\brc[-= ]?\d+|(?<![A-Za-z\d])\d+/g, (m) => (m.startsWith('rc') ? m : 'n'));
  return cut([...new Set(words.split(/[;:,]\s+/).map(flat).filter(Boolean))].join('; ').replace(/<(x+)>/g, (m, x) => kept[x.length - 1] ?? m), 300);
}

const hash = (s, n) => crypto.createHash('sha256').update(s).digest('hex').slice(0, n);

/** How many findings a check has and the first three, with the step of the first: failures in `first` come first, then the other failures. */
function wordsOf(id, list, first = new Set()) {
  const rank = (f) => (f.level !== 'FAIL' ? 2 : first.has(f.hash) ? 0 : 1), sorted = [...list].sort((a, b) => rank(a) - rank(b)), more = list.length - 3;
  const text = list.length === 1 ? list[0].text : `${list.length} findings: ${sorted.slice(0, 3).map((f) => cutWords(f.text, 160)).join('; ')}${more > 0 ? `; and ${more} more` : ''}`;
  return { text: `${id}: ${flat(text)}`, todo: sorted[0].todo };
}

/** All findings of one check are one alert. `fails` are its failures, to tell a new one from one that was there before. */
function perCheck(found) {
  const checks = new Map();
  for (const f of found) checks.set(f.id, [...(checks.get(f.id) ?? []), { ...f, hash: hash(causeOf(f.text, true), 8) }]);
  return [...checks].map(([id, list]) => {
    const failed = list.filter((f) => f.level === 'FAIL');
    return { cause: id, ...wordsOf(id, list), level: failed.length ? 'FAIL' : 'WARN', fails: [...new Set(failed.map((f) => f.hash))], list };
  });
}

/** The findings in the output of the doctor, by check, each with the step it names. */
export function findingsOf(log) {
  const lines = log.split('\n');
  return perCheck(lines.flatMap((line, i) => {
    const m = /^(FAIL|WARN) +([A-Za-z0-9_-]+): *(.*)$/.exec(line);
    return m ? [{ level: m[1], id: m[2], text: m[3], todo: /^ *→ *(.*?)(?: +#.*)?$/.exec(lines[i + 1] ?? '')?.[1] ?? '' }] : [];
  }));
}

/** One alert as its causes: the doctor puts several checks into one. */
function partsOf(worker, reason) {
  const list = worker === DOCTOR && /^\d+ new findings?: (.*)$/.exec(reason)?.[1];
  const parts = list ? list.split(/; (?=(?:FAIL|WARN) )/).map((p) => /^(FAIL|WARN) ([A-Za-z0-9_-]+): *(.*)$/.exec(p)).filter(Boolean) : [];
  return parts.length ? perCheck(parts.map((m) => ({ level: m[1], id: m[2], text: m[3] }))) : [{ cause: causeOf(reason), text: reason }];
}

const whoOf = (worker, { cause, level }, why) => (!NO_CAUSE.test(why) && (FOR_YOU.test(worker) || (level === 'FAIL' && CHECKS_FOR_YOU.test(cause))) ? 'you' : 'chief');
const sighting = (worker, part, more) => ({ worker, cause: part.cause, list: part.list, data: {
  text: cutWords(flat(part.text).replace(/^rc-(\d+)$/, 'it ended with code $1'), 600), why: cut(more.why, 400), todo: cut(part.todo ?? more.todo, 400), log: cut(more.log, 400),
  who: whoOf(worker, part, flat(more.why)), quiet: ['WARN', 'OFF'].includes(part.level), off: part.level === 'OFF', ...(part.fails ? { fails: part.fails } : {}),
} });
/** A check keeps its own row, also when its words are left out. */
const withheld = (s) => ({ ...s, ...(s.list ? { list: undefined } : { cause: 'withheld' }), data: { ...s.data, text: s.list ? `${s.cause}: ${WITHHELD}` : WITHHELD, why: '', todo: '' } });
const pathless = (s) => ({ ...s, data: { ...s.data, log: '' } });

const keyOf = (r) => JSON.stringify([r.worker, r.cause]);

const within = (then, at, ms) => !!then && Date.parse(at) - Date.parse(then) < ms;

/** The rows of one thing in several places, like `critic-review/<change>`: the same cause is told once a day for all of them. */
const besideOf = (rows, { worker, cause }) => (worker.includes('/') ? rows.filter((r) => r.body.worker !== worker && r.body.cause === cause && r.body.worker.split('/')[0] === worker.split('/')[0]) : []);

/** Told when it was never told, and in a new spell only when the last word is a day old; never while another call is telling it. */
const due = (b, at, beside) => !b.quiet && !within(b.claim, at, CLAIM_MS) && (!b.told || (b.told < b.since && !within(b.told, at, DAY)))
  && !beside.some((r) => within(r.body.told, at, DAY) || within(r.body.claim, at, CLAIM_MS));

/** The failures of the last run, and those that went away within a day, each with the time of the first run without it. */
function failsBefore(was, at) {
  const gone = Object.entries(was.gone ?? {}).filter(([, t]) => within(t, at, DAY));
  return { gone, known: new Set([...(was.fails ?? []), ...gone.map(([f]) => f)]) };
}

/** The change one more sighting makes to its row, or the new row. The call that finds it due claims the telling in the same write. */
function seen(cur, { worker, cause, data, list }, at, rows, call, each) {
  const was = cur?.body ?? { worker, cause, count: 0, first: at, since: at, told: '' };
  const { gone, known } = failsBefore(was, at), now = data.fails ?? [], fresh = now.filter((f) => !known.has(f)), untold = [...(was.told ? [] : was.untold ?? []), ...fresh];
  const words = list && untold.length ? wordsOf(cause, list, new Set(untold)) : null, sameSpell = worker === DOCTOR && within(was.over, at, DAY);
  const next = { ...data, count: was.count + 1, last: at, over: '', ...(cur && cur.state !== 'open' && !sameSpell ? { since: at } : {}),
    ...(data.fails ? { untold, gone: Object.fromEntries([...(was.fails ?? []).map((f) => [f, at]), ...gone].filter(([f]) => !now.includes(f))) } : {}),
    ...(fresh.length ? { told: '' } : {}), ...(words ? { text: cutWords(words.text, 600), todo: cut(words.todo ?? data.todo, 400) } : {}) };
  if (each || due({ ...was, ...next }, at, besideOf(rows, was))) Object.assign(next, { claim: at, call });
  return cur ? { cur, kind: 'row.set', state: 'open', data: next } : { data: { ...was, ...next } };
}
const ended = (cur, at, why = '') => ({ cur, kind: 'row.close', state: 'done', data: { over: at, ...(why ? { ended: why } : {}) } });

function eventsOf(c, next) {
  const event = (kind, body, key = body) => ({ actor: ACTOR, actor_role: 'cron', trust: 'exec', source: 'row', kind, subject: body.id, body, source_key: D.rowKey(key) });
  if (c.cur) return [event(c.kind, { id: c.cur.id, prev: c.cur.event_id, state: c.state, data: c.data })];
  const id = `a-${next}`, events = [event('row.open', { id, type: 'alert', data: c.data }, { id, prev: 0, state: 'open' })];
  if (c.done) events.push(event('row.set', { id, prev: next, state: 'done' }));
  return events;
}

const rowsOf = (q) => q("SELECT id, state, body, event_id FROM rows WHERE type='alert' ORDER BY event_id").map((r) => ({ ...r, body: JSON.parse(r.body) }));
const readRows = (db) => rowsOf((sql) => db.prepare(sql).all());

function write(R, db, changesOf, after = () => {}) {
  D.transact(db, (tx) => {
    if (Number(tx.get("SELECT value FROM meta WHERE key='schema_version'").value) < 2) throw new StateDbError('rows-not-ready', 'rows need schema 2');
    const changes = changesOf(rowsOf((sql) => tx.all(sql)));
    if (changes.length) L.appendScannedRows(R, tx, changes, eventsOf, L.leakCheck);
    after(rowsOf((sql) => tx.all(sql)));
  }, { rows: true });
}

/** All in one write; when the secret scan stops that, one by one, and what it stops alone is written without its text, then without its path too. */
function writeEach(R, db, items, changesOf, plain, after) {
  const attempt = (some, onSecret) => { try { write(R, db, (rows) => changesOf(rows, some), after); } catch (e) { if (e.code !== 'secret-found') throw e; onSecret(); } };
  attempt(items, () => items.forEach((s) => attempt([s], () => attempt([plain(s)], () => write(R, db, (rows) => changesOf(rows, [pathless(plain(s))]), after)))));
}

const LINE = /^(\d{4}-\d\d-\d\dT[\d:]+Z) (\S+) (.*?)(?: (\/\S+))?$/;

/** The log from before the rows, as rows: every cause with its real number and times. Open is what was told, never cleared and seen within a week. */
export function historyOf(text, notCleared, at) {
  const causes = new Map();
  for (const line of text.split('\n')) {
    const [, ts, worker, reason, log = ''] = LINE.exec(line) ?? [];
    if (!ts || /^(?:skipped:|switched-off$)/.test(reason)) continue;
    for (const part of partsOf(worker, reason)) {
      const s = sighting(worker, part, { log }), was = causes.get(keyOf(s));
      const open = notCleared(worker, reason) && Date.parse(at) - Date.parse(ts) < IMPORT_OPEN_MS;
      causes.set(keyOf(s), { ...s, done: !open, data: { worker, cause: s.cause, ...s.data, count: (was?.data.count ?? 0) + 1, first: was?.data.first ?? ts, since: was?.data.first ?? ts, last: ts, told: open ? ts : '', over: open ? '' : ts } });
    }
  }
  return [...causes.values()];
}

function importHistory(R, db, { log, sent }, at) {
  if (!log || readRows(db).length || !fs.existsSync(log)) return;
  const slug = (s) => s.replace(/[^A-Za-z0-9_-]/g, '_');
  const notCleared = (worker, reason) => !!sent && fs.existsSync(path.join(sent, `${slug(worker)}.${hash(reason, 16)}`));
  const plain = (s) => { const w = withheld(s); return { ...w, data: { ...w.data, cause: w.cause } }; };
  writeEach(R, db, historyOf(fs.readFileSync(log, 'utf8'), notCleared, at), (rows, some) => {
    const have = new Set(rows.map((r) => keyOf(r.body)));
    return some.filter((s) => !have.has(keyOf(s)));
  }, plain);
}

/** Returns what is to be told now, one line each: who, the row and the words. It is read in the write that claims it, before another call can change the row. */
function sight(R, db, sightings, at, call, each = false) {
  const lines = new Map(), once = [...new Map(sightings.map((s) => [keyOf(s), s])).values()];
  writeEach(R, db, once, (rows, some) => {
    const have = new Map(rows.map((r) => [keyOf(r.body), r]));
    return some.map((s) => seen(have.get(keyOf(s)), s, at, rows, call, each));
  }, withheld, (rows) => rows.filter((r) => r.state === 'open' && r.body.call === call && r.body.claim).forEach((r) => lines.set(r.id, [r.body.who, r.id, messageOf(r.body)].join('\t'))));
  return [...lines.values()];
}

const messageOf = ({ worker, text, why, todo, log }) => [`${worker}: ${text.replace(/\.$/, '')}.`, why && `Cause: ${why.replace(/\.$/, '')}.`, todo && `Do: ${todo.replace(/\.$/, '')}.`, log && `Log: ${log}`].filter(Boolean).join(' ');

const USAGE = 'alert fail <worker> <reason> <log> <cause> <do> [each] | off <worker> <text> <log> | findings <worker> <doctor output> | told <id> | untold <id> | clear <worker> | close <id> <why>';

/** Returns the lines to print. history: {log, sent} of cadence-alert.sh, read once, before the first row. */
export function alert(R, db, [op, ...a], history = {}, at = D.now()) {
  const bad = () => { throw new StateDbError('usage', USAGE); }, call = crypto.randomInt(2 ** 40).toString(36);
  if (op === 'fail' && (a.length === 5 || (a.length === 6 && a[5] === 'each'))) {
    const [worker, reason, log, why, todo, each] = a;
    importHistory(R, db, history, at);
    const lines = sight(R, db, partsOf(worker, flat(reason)).map((p) => sighting(worker, p, { log, why, todo })), at, call, !!each);
    write(R, db, (rows) => rows.filter((r) => r.state === 'open' && r.body.worker === worker && r.body.off).map((r) => ended(r, at)));
    return lines;
  }
  if ((op === 'findings' && a.length === 2) || (op === 'off' && a.length === 3)) {
    const worker = a[0], log = a.at(-1), parts = op === 'off' ? [{ cause: causeOf(a[1]), text: a[1], level: 'OFF' }] : findingsOf(fs.readFileSync(log, 'utf8'));
    const found = parts.map((p) => sighting(worker, p, { log }));
    importHistory(R, db, history, at);
    const lines = sight(R, db, found, at, call);
    write(R, db, (rows) => rows.filter((r) => r.state === 'open' && r.body.worker === worker && r.body.last !== at).map((r) => ended(r, at)));
    return lines;
  }
  if (op === 'clear' && a.length === 1) {
    write(R, db, (rows) => rows.filter((r) => r.state === 'open' && r.body.worker === a[0]).map((r) => ended(r, at)));
    return [];
  }
  if (['told', 'untold', 'close'].includes(op) && a.length === (op === 'close' ? 2 : 1)) {
    write(R, db, (rows) => {
      const cur = rows.find((r) => r.id === a[0]);
      if (!cur) throw new StateDbError('row-conflict', `no alert ${a[0]}`);
      if (op !== 'close') return [{ cur, kind: 'row.set', state: cur.state, data: { claim: '', ...(op === 'told' ? { told: at } : {}) } }];
      return cur.state === 'open' ? [ended(cur, at, cut(a[1], 300))] : [];
    });
    return [];
  }
  return bad();
}
