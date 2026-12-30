#!/usr/bin/env node
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import * as D from './db.mjs';

const { StateDbError } = D;
const SCHEMA = 4;
const TICKET = /\b(?!(?:UTF|SHA|ISO|RFC|CVE|MD|AES)-)[A-Z]{2,}-[0-9]+\b/;

export function parsePaper(text) {
  const lines = text.replaceAll('\r', '').split('\n');
  const at = lines.findIndex((l) => /^## Verdict\s*$/.test(l));
  const first = at < 0 ? -1 : lines.findIndex((l, i) => i > at && l.trim());
  const [, verdict = null, head = null] = (first < 0 ? null : lines[first].match(/^\*\*(GO|NO-GO)\*\* for head `([0-9a-f]{40})`\.?$/)) ?? [];
  const end = first < 0 ? -1 : lines.findIndex((l, i) => i > first + 1 && !l.trim());
  const header = first < 0 ? [] : lines.slice(first + 2, end < 0 ? undefined : end);
  const field = (name, from = header) => from.find((l) => l.startsWith(`${name}: `))?.slice(name.length + 2).trim() || null;
  const pr = field('pr');
  return {
    verdict, head,
    pr: /^[1-9][0-9]*$/.test(pr ?? '') ? Number(pr) : null,
    repo: field('repo'), branch: field('branch'), model: field('model'), cause: field('nogo-cause'),
    written_at: field('written-at', at < 0 ? lines : lines.slice(0, at)),
    points: pointsOf(end < 0 ? [] : lines.slice(end), verdict),
  };
}

function pointsOf(body, verdict) {
  const out = [];
  const notes = [];
  for (const line of body) {
    const m = line.match(/^(?:- )?(note|finding|leftover|residual):\s*(.*\S)/);
    if (!m) continue;
    const [, label, text] = m;
    if (label === 'finding') out.push({ kind: 'place', text });
    else if (label !== 'note') out.push({ kind: 'leftover', text });
    else {
      notes.push(text);
      const kind = /^why\b/i.test(text) ? 'why' : /^(smallest )?repair\b/i.test(text) ? 'repair' : /^(still )?owed\b/i.test(text) ? 'owed' : null;
      if (kind) out.push({ kind, text });
    }
  }
  if (verdict === 'NO-GO' && notes.length && !out.some((p) => p.kind === 'why')) out.unshift({ kind: 'why', text: notes[0] });
  return out;
}

const stampOf = (st) => `${st.size}:${st.mtimeNs}:${st.ctimeNs}:${st.ino}`;
const statOf = (file) => fs.lstatSync(file, { bigint: true, throwIfNoEntry: false });
const unchangedSince = (row) => { const st = statOf(row.path); return Boolean(st) && stampOf(st) === row.stamp; };
const stillThere = (file) => Boolean(statOf(file)?.isFile()) && fs.realpathSync(path.dirname(file)) === path.dirname(file);

function rowOf(file) {
  const st = statOf(file);
  if (!st?.isFile()) return null;
  const p = parsePaper(fs.readFileSync(file, 'utf8'));
  return { path: file, qid: path.basename(path.dirname(file)), name: path.basename(file, '.md'), stamp: stampOf(st), ...p, points: JSON.stringify(p.points) };
}

const COLUMNS = ['path', 'qid', 'name', 'stamp', 'pr', 'repo', 'branch', 'head', 'verdict', 'model', 'written_at', 'cause', 'points'];
const upsert = (db) => db.prepare(`INSERT OR REPLACE INTO verdicts(${COLUMNS.join(',')}) VALUES (${COLUMNS.map(() => '?').join(',')})`);
const valuesOf = (row) => COLUMNS.map((c) => row[c]);

const ready = (db) => {
  try {
    const m = Object.fromEntries(db.prepare('SELECT key, value FROM meta').all().map((r) => [r.key, r.value]));
    return m.enabled === '1' && Number(m.schema_version) >= SCHEMA;
  } catch (e) {
    if (/no such table/i.test(e.message)) return false;
    throw e;
  }
};

function papersUnder(dir) {
  const files = [];
  for (const d of fs.readdirSync(dir, { withFileTypes: true })) {
    if (!d.isDirectory()) continue;
    for (const f of fs.readdirSync(path.join(dir, d.name), { withFileTypes: true })) {
      if (f.isFile() && f.name.endsWith('.md')) files.push(path.join(dir, d.name, f.name));
    }
  }
  return files;
}

export function importPapers(db, dir) {
  const root = fs.realpathSync(dir);
  const known = new Map(db.prepare('SELECT path, stamp FROM verdicts WHERE path >= ? AND path < ?')
    .all(`${root}/`, `${root}0`).map((r) => [r.path, r.stamp]));
  const rows = [];
  let unchanged = 0;
  for (const file of papersUnder(root)) {
    const was = known.get(file);
    known.delete(file);
    const st = statOf(file);
    if (st && was === stampOf(st)) { unchanged++; continue; }
    const row = rowOf(file);
    if (row) rows.push(row);
  }
  let written = 0;
  let removed = 0;
  D.cacheWrite(db, () => {
    const put = upsert(db);
    for (const row of rows) if (unchangedSince(row)) written += Number(put.run(...valuesOf(row)).changes);
    const drop = db.prepare('DELETE FROM verdicts WHERE path=?');
    for (const file of known.keys()) if (!stillThere(file)) removed += Number(drop.run(file).changes);
  });
  return { written, unchanged, removed };
}

export function addPaper(db, file) {
  const row = rowOf(path.join(fs.realpathSync(path.dirname(file)), path.basename(file)));
  if (!row) throw new StateDbError('bad-call', `${file} is no regular file`);
  D.cacheWrite(db, () => { if (ready(db) && unchangedSince(row)) upsert(db).run(...valuesOf(row)); });
}

export function papersOfHead(db, head) {
  const newest = db.prepare('SELECT max(written_at) AS at FROM verdicts WHERE pr=? AND path >= ? AND path < ?');
  const folder = (file) => path.dirname(path.dirname(file));
  return db.prepare('SELECT * FROM verdicts WHERE head=? ORDER BY written_at DESC, path').all(head).map((r) => {
    const open = r.pr === null || r.written_at === newest.get(r.pr, `${folder(r.path)}/`, `${folder(r.path)}0`).at;
    const points = JSON.parse(r.points).map((p) => ({ ...p, state: p.kind === 'leftover' && TICKET.test(p.text) ? 'filed' : open ? 'open' : 'closed' }));
    return { ...r, points };
  });
}

function main([op, arg, ...extra]) {
  if (!['import', 'add', 'head'].includes(op) || !arg || extra.length) throw new StateDbError('usage', 'verdicts.mjs import <verdicts-dir> | add <paper.md> | head <sha>');
  let R;
  try { R = D.resolveRoot(); } catch (e) {
    if (op === 'add') return 0;
    throw e;
  }
  const none = () => {
    if (op === 'add') return 0;
    throw new StateDbError('missing', 'no database with the paper table here; run himmel-state migrate from the primary checkout');
  };
  if (!fs.existsSync(R.dbPath)) return none();
  const db = op === 'head' ? D.openReader(R.dbPath) : D.openWriter(R.dbPath);
  try {
    if (!ready(db)) return none();
    if (op === 'add') addPaper(db, arg);
    else process.stdout.write(`${JSON.stringify(op === 'head' ? papersOfHead(db, arg) : importPapers(db, arg))}\n`);
    return 0;
  } finally { db.close(); }
}

if (process.argv[1] && fileURLToPath(import.meta.url) === path.resolve(process.argv[1])) {
  try { process.exitCode = main(process.argv.slice(2)); } catch (e) {
    process.stderr.write(`verdicts: ${e.message}\n`);
    process.exitCode = e instanceof StateDbError ? (e.code === 'usage' ? 2 : e.exitCode) : 1;
  }
}
