#!/usr/bin/env node
// import-work.mjs <dir>: copies the work lists that <dir>/work-import.json names into rows of the state database, one way, again and again.
// {"ledger": "<jsonl>" or false, "needs": "<md>", "order": "<md>", "audits": ["<audit folder>/<tsv>"]}, each optional; no such file, nothing to do. A row somebody else has changed is left alone.
// Row types: work, need (for the operator), piece (of an audit), list (a source and when it was written). Exit 1: a row was refused or a file could not be read.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import * as D from './db.mjs';
import { InventoryError, worktreeRows } from './worktree-audit.mjs';
import * as L from './ledger.mjs';
import { parseOrder, stageOf, waitOf } from './order-tables.mjs';

const ACTOR = 'import-work', CHUNK = 50;
const LIVE = ['open', 'running', 'waiting'];
const flat = (s) => String(s ?? '').replace(/[\s\u0000-\u001f\u007f]+/g, ' ').trim();
const cut = (s, n) => { const t = flat(s); return t.length > n ? `${t.slice(0, n - 1)}…` : t; };
const word = (s, n) => (/^[-–—]?$/.test(flat(s)) ? '' : cut(s, n));

const ENDED = ['done', 'letgo'];
const BETWEEN_PIECES = /\s\+\s(?=[^\s#]+#)/;
const CHANGE = /\bpull\/(\d+)\b|\b(?:PR|pull request)\s*#?\s*(\d+)\b|(?<![\w#])#(\d{3,})\b/i;
const COMMIT = /\bcommit\s+([0-9a-f]{7,40})\b/i;
const NO_END = { pieces: [], main: '', end: '', proof: '', why: '', version: '', stage: '' };

/** The merged change or else the commit that a row names, "" where it names neither. */
function proofOf(r) {
  const said = [r.where, r.next, r.changed, r.waits].map(flat);
  for (const [name, shape] of [['PR #', CHANGE], ['commit ', COMMIT]]) {
    for (const text of said) {
      const found = shape.exec(text)?.slice(1).find(Boolean);
      if (found) return `${name}${found}`;
    }
  }
  return '';
}

/** What a row says about pieces of an audit; a row that names none says nothing. */
function pieceData(r) {
  const named = flat(r.piece);
  if (!named) return {};
  const end = ENDED.includes(r.state) ? { end: r.state, proof: proofOf(r), why: cut(r.next || r.waits || r.changed, 220) } : {};
  return { pieces: named.split(BETWEEN_PIECES), ...(flat(r.main) === 'part' ? { main: 'part' } : {}), ...end };
}

const whole = (v, top) => (Number.isInteger(v) && v >= 1 && v <= top ? String(v) : '');

/** The rows of the list; lost counts the lines that give no row, bad those of them that cannot be read at all. */
export function ledgerRows(text) {
  const rows = [];
  let lost = 0, bad = 0;
  for (const line of text.split('\n').filter((l) => l.trim())) {
    try {
      const r = JSON.parse(line);
      if (!r.id) throw new Error('no id');
      const piece = pieceData(r);
      rows.push({ src: `ledger:${r.id}`, type: 'work', state: LIVE.includes(r.state) ? r.state : piece.end ? 'done' : null,
        data: { text: cut(r.what, 260), who: word(r.owner, 80), waits: word(r.waits, 200),
          place: whole(r.place, 7), rank: whole(r.rank, Number.MAX_SAFE_INTEGER),
          wakes: r.wakes == null || typeof r.wakes === 'string' ? word(r.wakes, 1024) : 'invalid',
          next: word(r.next, 220), where: word(r.where, 120), kind: flat(r.kind), since: new Date(r.ts * 1000).toISOString(), ...piece } });
      if (!LIVE.includes(r.state) && !ENDED.includes(r.state)) lost += 1;
    } catch { lost += 1; bad += 1; }
  }
  return Object.assign(rows, { lost, bad });
}

export const BREAK = '\u2424';
const POINT = /^(?:([0-9]+[a-z]?)\.\s+(.*)|\*\*([A-Z])\.\s+(.*))$/;

/** The lines outside the Done section and the smaller headings in it. */
function undone(text) {
  let level = 0;
  return text.split('\n').filter((line) => {
    const head = /^(#+)\s+(.*)$/.exec(line);
    if (head && (!level || head[1].length <= level)) level = /^done\b/i.test(head[2]) ? head[1].length : 0;
    return !level;
  });
}
const NOTHING = /^[\s*_(-]*(?:none|nothing)(?: (?:now|right now|for now|at the moment|yet|today|open|new))?[\s.!)*_]*$/i;
/** Everything is done, by a Done section or by a word for nothing: outside Done there are only headings, under the first one words that are no point, and under a later one a word for nothing. A section that says nothing and more is no end. Gives the count of those words, or null. */
function allDone(text) {
  let heads = 0, words = 0, none = false, more = false;
  for (const line of undone(text)) {
    if (/^#+\s/.test(line)) { heads += 1; none = more = false; }
    else if (!line.trim()) continue;
    else if (heads > 0 && NOTHING.test(line)) { words += 1; none = true; }
    else if (heads !== 1 || /^\s*(?:\d|[-*+•])/.test(line)) return null;
    else more = true;
    if (none && more) return null;
  }
  return words || /^#+\s+done\b/im.test(text) ? words : null;
}

/** Every point of every section but Done, in its order: "1. **Title** rest", "8a. ..." or "**A. Title** rest". A line break of the text is kept as one BREAK. */
export function needRows(text) {
  const rows = [];
  let part = null, item = null;
  const close = () => {
    if (!item) return;
    const lines = item.lines.map(flat).filter(Boolean).join(BREAK), m = /^\*\*(.+?)\*\*(.*)$/.exec(lines);
    const title = (m ? m[1] : lines).replace(/[.:]$/, ''), rest = m ? m[2].replace(/^(?:[\s\u2424,:;]|\.(?=[\s\u2424]|$))+/, '') : '';
    rows.push({ src: `need:${cut(title, 100)}`, type: 'need', state: 'open', data: { text: cut(title, 260), todo: cut(rest, 700), part: cut(part, 120), no: item.no, place: String(rows.length + 1) } });
    item = null;
  };
  for (const line of undone(text)) {
    const head = /^#+\s+(.*)$/.exec(line), point = POINT.exec(line);
    if (head) { close(); part = head[1]; }
    else if (point) { close(); if (part) item = { no: point[1] ?? point[3], lines: [point[1] ? point[2] : `**${point[4]}`] }; }
    else if (item) item.lines.push(line);
  }
  close();
  return rows;
}

/** The tables under "In front" and "Behind" of the order of work. */
export function orderRows(text) {
  const rows = [];
  let part = false, cols = null;
  for (const line of text.split('\n')) {
    const head = /^#+\s+(.*)$/.exec(line);
    if (head) { part = /^(In front|Behind)\b/.test(head[1]); cols = null; continue; }
    if (!part || !line.startsWith('|')) continue;
    const cells = line.split(/(?<!\\)\|/).slice(1, -1).map((c) => flat(c.replaceAll('\\|', '|')));
    if (!cols) { cols = cells; continue; }
    if (cells.every((c) => /^:?-+:?$/.test(c))) continue;
    const cell = (re) => cells[cols.findIndex((c) => re.test(c))] ?? '', wait = waitOf(cell(/^Runs/));
    const { stage, state, next } = stageOf(cell(/^State/), wait !== null);
    rows.push({ src: `order:${cut(cell(/^What$/), 100)}`, type: 'work', state,
      data: { text: cut(cell(/^What$/), 260), who: stage === 'nobody' ? '' : word(cell(/^Owner$/), 80), waits: cut(wait ?? '', 200),
        next: cut(next, 220), where: cut(cell(/^Tickets$/), 120),
        kind: 'improve', place: String(rows.length + 1), ...(stage ? { stage } : {}) } });
  }
  return rows;
}

/** The pieces of one audit: the first two columns of each line, without the ones whose word lets them go. */
export function auditRows(text, audit) {
  const [head = [], ...lines] = text.split('\n').filter((l) => l.trim()).map((l) => l.split('\t').map(flat));
  const at = (name) => head.findIndex((h) => name.test(h)), letgo = at(/^word$/i), worth = at(/^worth/i), version = at(/^version$/i), rows = new Map();
  for (const cells of lines) {
    const [key, what] = cells;
    if (!key || /^LET GO/.test(cells[letgo] ?? '')) continue;
    rows.set(key, { src: `piece:${audit}#${key}`, type: 'piece', state: 'open', data: { audit, key, text: cut(what, 260), worth: cells[worth] ?? '', ...(cells[version] ? { version: cells[version] } : {}) } });
  }
  return [...rows.values()];
}

const PARTS = { ledger: [ledgerRows, 'ledger:'], needs: [needRows, 'need:'], order: [orderRows, 'order:'] };
const COUNTED = { 'list:ledger': 'ledger:', 'list:needs': 'need:' };

function readPartList(dir, fileRel, name, rowsOf, orderSource) {
  const file = path.join(dir, fileRel), at = fs.statSync(file).mtime.toISOString(), text = fs.readFileSync(file, 'utf8').replace(/\r\n?/g, '\n'), got = rowsOf(text), seen = new Set();
  const ranked = name === 'order' && orderSource === 'file' ? parseOrder(text).lines.filter((l) => ['front', 'behind'].includes(l.place)) : null;
  if (ranked && got.length !== ranked.length) throw new Error('incomplete ranked list');
  const words = !got.length && name === 'needs' ? allDone(text) : null;
  if (!got.length && !ranked && words === null) throw new Error('no row was found in it');
  for (const r of got) {
    while (seen.has(r.src)) r.src += '+';
    seen.add(r.src);
  }
  const listRow = { src: `list:${name}`, type: 'list', state: 'open', data: { text: name, written: at, ...(COUNTED[`list:${name}`] ? { lost: String(got.lost ?? 0) } : {}) } };
  return { got, listRow, words };
}

function readAuditLists(dir, audits, rows, failed) {
  let whole = true;
  for (const name of audits) {
    let audit;
    try {
      const file = path.resolve(dir, name);
      audit = path.basename(path.dirname(file));
      const at = fs.statSync(file).mtime.toISOString();
      const got = auditRows(fs.readFileSync(file, 'utf8').replace(/\r\n?/g, '\n'), audit);
      if (!got.length) throw new Error('no piece was found in it');
      rows.push(...got, { src: `list:audit:${audit}`, type: 'list', state: 'open', data: { text: `audit:${audit}`, written: at, count: String(got.length) } });
    } catch (e) { failed.push(`${audit ? `audit:${audit}: ` : ''}${name}: ${e.message}`); whole = false; }
  }
  return whole;
}

export function wanted(dir, orderSource) {
  const rows = [], read = [], failed = [], partial = [], skipped = [];
  let files;
  try {
    files = JSON.parse(fs.readFileSync(path.join(dir, 'work-import.json'), 'utf8'));
    if (!files || typeof files !== 'object') throw new Error('it holds no lists');
  } catch (e) { return { rows, read, failed: Object.keys(PARTS).map((name) => `${name}: work-import.json: ${e.message}`), partial, skipped, unlisted: false, damaged: true }; }
  for (const [name, [rowsOf, prefix]] of Object.entries(PARTS)) {
    if (name === 'ledger' && files[name] === false) {
      rows.push({ src: 'list:ledger', type: 'list', state: 'open', data: { text: name, written: 'none', lost: '0' } });
      read.push(prefix);
    }
    if (!files[name] || (name === 'order' && orderSource && orderSource !== 'file')) continue;
    try {
      const { got, listRow, words } = readPartList(dir, files[name], name, rowsOf, orderSource);
      if (words) skipped.push(`${name}: ${words} ${words === 1 ? 'line that says' : 'lines that say'} there is nothing`);
      rows.push(...got, listRow);
      if (got.bad) partial.push(`${name}: ${got.bad} lines cannot be read`);
      else read.push(prefix);
    } catch (e) { failed.push(`${name}: ${e.message}`); }
  }
  const whole = readAuditLists(dir, files.audits ?? [], rows, failed);
  if (whole && files.audits) read.push('piece:', 'list:audit:');
  return { rows, read, failed, partial, skipped, unlisted: !files.audits };
}

const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);

function gone(src, want) {
  if (src.startsWith('ledger:') && ![...want].some((s) => s.startsWith('ledger:'))) return { why: 'work-import.json says that nobody keeps this list' };
  const audit = /^piece:([^#]*)#/.exec(src)?.[1];
  if (audit !== undefined && want.has(`list:audit:${audit}`)) return { why: 'the audit no longer has this key' };
  return audit !== undefined || src.startsWith('list:audit:') ? { why: 'work-import.json no longer names this audit' } : {};
}

export function changes(have, { rows, read }) {
  const mine = new Map(have.filter((r) => r.body.src).map((r) => [r.body.src, r])), out = [], want = new Set(rows.map((r) => r.src));
  for (const { src, type, state, data: given } of rows) {
    const cur = mine.get(src), data = { ...given, src };
    if (cur && cur.actor !== ACTOR) continue;
    if (cur?.body.failed) data.failed = '';
    if (!cur) { if (state) out.push({ type, state, data }); continue; }
    let ended = false;
    for (const [k, none] of Object.entries(NO_END)) {
      if (cur.body[k] !== undefined && data[k] === undefined && !same(cur.body[k], none)) { data[k] = none; ended = true; }
    }
    if (!state) {
      if (cur.state !== 'done') out.push({ cur, kind: 'row.close', state: 'done', data });
      else if (ended) out.push({ cur, kind: 'row.set', state: 'done', data });
    } else if (cur.state !== state || Object.keys(data).some((k) => !same(cur.body[k], data[k]))) out.push({ cur, kind: 'row.set', state, data });
  }
  for (const [src, cur] of mine) {
    if (cur.actor === ACTOR && cur.state !== 'done' && !want.has(src) && read.some((p) => src.startsWith(p))) out.push({ cur, kind: 'row.close', state: 'done', data: { src, ...gone(src, want) } });
  }
  return out;
}

function workEvents(c, next) {
  const event = (kind, body, key = body) => ({
    actor: ACTOR, actor_role: 'cron', trust: 'exec', source: 'row', kind, subject: body.id, body, source_key: D.rowKey(key),
  });
  if (c.cur) return [event(c.kind, { id: c.cur.id, prev: c.cur.event_id, state: c.state, data: c.data })];
  const id = `${c.type[0]}-${next}`;
  const events = [event('row.open', { id, type: c.type, data: c.data }, { id, prev: 0, state: 'open' })];
  if (c.state !== 'open') events.push(event('row.set', { id, prev: next, state: c.state }));
  return events;
}

/** A part the secret scan refuses is tried again row by row, so that one bad row holds back only itself. */
export function apply(R, db, list, scan = L.leakCheck, orderVersion) {
  const refused = [];
  const put = (part) => D.transact(db, (tx) => {
    const version = tx.get("SELECT event_id FROM rows WHERE type='chieforder'")?.event_id;
    const stale = version !== orderVersion || (version === undefined && R?.root && fs.existsSync(path.join(R.root, 'chief-order.json')));
    const kept = part.filter((c) => !(stale && (c.data.src === 'list:order' || c.data.src.startsWith('order:'))));
    if (kept.length) L.appendScannedRows(R, tx, kept, workEvents, scan);
  }, { rows: true });
  const attempt = (part, onSecret) => { try { put(part); } catch (e) { if (e.code !== 'secret-found') throw e; onSecret(); } };
  for (let i = 0; i < list.length; i += CHUNK) {
    const part = list.slice(i, i + CHUNK);
    attempt(part, () => part.forEach((c) => attempt([c], () => refused.push(c.data.src))));
  }
  return refused;
}

export function main(dir, repo, cache) {
  if (!dir || Boolean(repo) !== Boolean(cache)) { console.error('usage: import-work.mjs <dir> [repo pr-cache]'); return 64; }
  if (!repo && !fs.existsSync(path.join(dir, 'work-import.json'))) return 0;
  const notReady = () => {
    if (repo) {
      console.error('import-work: worktree inventory requires an enabled state database with row support');
      return 1;
    }
    console.log('import-work: the state database has no rows yet; nothing was written');
    return 0;
  };
  const R = D.resolveRoot();
  if (!fs.existsSync(R.dbPath)) return notReady();
  const db = D.openWriter(R.dbPath);
  try {
    const meta = Object.fromEntries(db.prepare('SELECT key, value FROM meta').all().map((m) => [m.key, m.value]));
    if (meta.enabled !== '1' || Number(meta.schema_version) < 2) return notReady();
    const order = db.prepare("SELECT state,event_id FROM rows WHERE type='chieforder'").get();
    const have = db.prepare("SELECT r.id, r.state, r.body, r.event_id, e.actor FROM rows r JOIN events e ON e.id = r.event_id WHERE r.type IN ('work','need','list','piece') ORDER BY r.event_id").all()
      .map((r) => ({ ...r, body: JSON.parse(r.body) }));
    let want;
    if (repo) {
      try { want = { rows: worktreeRows(repo, cache, have), read: [], failed: [], partial: [], skipped: [] }; }
      catch (e) {
        const reason = e instanceof InventoryError ? e.message : e.code || 'command failed (exit ' + e.status + ')';
        console.error('import-work: worktree inventory unavailable, previous rows preserved:', reason);
        return 1;
      }
    } else want = wanted(dir, order?.state ?? (fs.existsSync(path.join(R.root, 'chief-order.json')) ? 'pending' : null));
    const isCount = (r) => Object.hasOwn(COUNTED, r.src);
    const unread = want.failed.map((f) => `list:${f.split(': ')[0]}`), since = new Date().toISOString();
    const stale = have.filter((r) => r.actor === ACTOR && (unread.includes(r.body.src) || (want.damaged && r.body.src?.startsWith('list:audit:'))) && !r.body.failed)
      .map((cur) => ({ cur, kind: 'row.set', state: cur.state, data: { ...cur.body, failed: since } }));
    const list = [...changes(have, want).filter((c) => !isCount(c.data)), ...stale], refused = apply(R, db, list, L.leakCheck, order?.event_id);
    const absent = new Set(list.filter((c) => (!c.cur || c.cur.state === 'done') && LIVE.includes(c.state)).map((c) => c.data.src)), held = (prefix) => refused.filter((s) => s.startsWith(prefix) && (prefix === 'need:' || absent.has(s))).length;
    const counts = changes(have, { rows: want.rows.filter(isCount).map((r) => ({ ...r, data: { ...r.data, lost: String(Number(r.data.lost) + held(COUNTED[r.src])) } })), read: [] });
    refused.push(...apply(R, db, counts));
    list.push(...counts);
    console.log(`import-work: ${want.rows.length} read, ${list.length - refused.length} written`);
    if (refused.length) console.error(`import-work: ${refused.length} refused by the secret scan: ${refused.map((s) => (s.startsWith('ledger:') ? s : `one ${s.split(':')[0]}`)).join(', ')}`);
    for (const f of want.failed) console.error(`import-work: not read, its rows stay as they are: ${f.replace(/^audit:[^:]*: /, '')}`);
    for (const f of want.skipped) console.log(`import-work: skipped in ${f}`);
    for (const f of want.partial) console.error(`import-work: not read in full, no row is closed: ${f}`);
    const kept = want.unlisted && have.some((r) => r.actor === ACTOR && r.state !== 'done' && /^(piece:|list:audit:)/.test(r.body.src));
    if (kept) console.error('import-work: work-import.json has no "audits" list, so no row of an audit is closed; "audits": [] closes them all');
    return refused.length || want.failed.length || want.partial.length || kept ? 1 : 0;
  } finally { db.close(); }
}

if (process.argv[1] && fileURLToPath(import.meta.url) === path.resolve(process.argv[1])) process.exitCode = main(...process.argv.slice(2));
