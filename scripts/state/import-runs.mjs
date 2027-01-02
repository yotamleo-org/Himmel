#!/usr/bin/env node
// import-runs.mjs <dir|rows.jsonl>: copies test run rows from rows.jsonl into type='run' rows of the state database, file first and idempotent.
// The file stays the record; no file or no schema-2 database writes nothing and exits 0. Exit 1: a row was refused by the secret scan, the path could not be read, or the file had unreadable lines.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import * as D from './db.mjs';
import * as L from './ledger.mjs';
import { clean } from './reducers.mjs';

const ACTOR = 'import-runs', CHUNK = 50, STALE_SEC = 7200, MAX_DATE_MS = 8_640_000_000_000_000;
const VERDICTS = new Set(['PASS', 'FAIL', 'SKIP', 'TIMEOUT', 'NORESULT']);
const SHA40 = /^[0-9a-f]{40}$/;
const SHA64 = /^[0-9a-f]{64}$/;
const TICKET = /^[A-Z][A-Z0-9]*-[0-9]+$/;
const RUN_ID = /^[A-Za-z0-9._:-]{1,128}$/;

const validAt = (v) => {
  if (typeof v !== 'number' && (typeof v !== 'string' || !v.trim())) return false;
  const n = Number(v);
  return Number.isFinite(n) && Math.abs(n * 1000) <= MAX_DATE_MS && Number.isFinite(new Date(n * 1000).getTime());
};
const toIso = (sec) => new Date(sec * 1000).toISOString();
const cleanSuite = (s) => s.trim().replace(/^\.\//, '');

function groupRunEvents(text) {
  const byId = new Map();
  let bad = 0;
  const lines = text.split('\n');
  for (let i = 0; i < lines.length; i += 1) {
    const line = lines[i];
    if (!line.trim()) continue;
    try {
      const e = JSON.parse(line);
      if (!e || typeof e !== 'object' || typeof e.id !== 'string' || !RUN_ID.test(e.id) || !['start', 'running', 'sent', 'tried', 'end', 'stopped'].includes(e.ev) || !validAt(e.at)) throw new Error('malformed');
      const entry = byId.get(e.id);
      if (entry) entry.events.push(e);
      else byId.set(e.id, { line: i + 1, events: [e] });
    } catch { bad += 1; }
  }
  return { byId, bad };
}

function parseRunResults(raw) {
  const results = Object.create(null);
  if (typeof raw !== 'string') return results;
  for (const row of raw.split('\n')) {
    if (!row) continue;
    const tab = row.indexOf('\t');
    if (tab < 1) continue;
    const s = cleanSuite(row.slice(0, tab));
    const v = row.slice(tab + 1).trim();
    if (s && VERDICTS.has(v)) results[s] = v;
  }
  return results;
}

function parseEndEvent(endEv, initialPlace) {
  const ended = toIso(Number(endEv.at));
  if (endEv.ev === 'stopped') {
    return { state: 'stopped', ended, rc: undefined, signal: String(endEv.signal ?? ''), place: initialPlace, sha256: '', logFile: '', results: Object.create(null) };
  }
  const state = endEv.state === 'green' ? 'green' : endEv.state === 'red' ? 'red' : 'noresult';
  const hasRc = Number.isSafeInteger(endEv.rc) || (typeof endEv.rc === 'string' && /^-?\d+$/.test(endEv.rc) && Number.isSafeInteger(Number(endEv.rc)));
  const rc = hasRc ? Number(endEv.rc) : undefined;
  const place = typeof endEv.place === 'string' && endEv.place ? endEv.place : initialPlace;
  const sha256 = typeof endEv.sha256 === 'string' && SHA64.test(endEv.sha256) ? endEv.sha256 : '';
  const logFile = typeof endEv.log === 'string' && endEv.log ? path.basename(endEv.log) : '';
  return { state, ended, rc, signal: undefined, place, sha256, logFile, results: parseRunResults(endEv.results) };
}

function resolveRunOutcome(events, nowSec) {
  const lastRunning = [...events].reverse().find((e) => e.ev === 'running');
  const place = String(lastRunning?.place ?? '');
  const endEv = events.find((e) => e.ev === 'end' || e.ev === 'stopped');
  if (endEv) return parseEndEvent(endEv, place);
  const last = events.at(-1);
  const state = nowSec - Number(last.at) >= STALE_SEC ? 'noresult' : last.ev === 'running' ? 'running' : 'waiting';
  return { state, ended: undefined, rc: undefined, signal: undefined, place, sha256: '', logFile: '', results: Object.create(null) };
}

function startHeader(start, events) {
  const sent = events.filter((e) => e.ev === 'sent');
  const basis = sent.length ? sent : [start];
  const commits = new Set(basis.map((e) => String(e.commit ?? '')).filter(Boolean));
  const lastSent = sent.at(-1) ?? start;
  const rawCommit = String(lastSent.commit ?? '');
  const rawTree = String(lastSent.tree ?? '');
  const rawTicket = typeof start.ticket === 'string' ? start.ticket.trim() : '';
  return {
    commit: SHA40.test(rawCommit) ? rawCommit : '',
    tree: SHA40.test(rawTree) ? rawTree : '',
    dirty: commits.size > 1 || basis.some((e) => e.dirty !== 'no'),
    suites: typeof start.suites === 'string' ? start.suites.split('\n').map(cleanSuite).filter(Boolean) : [],
    ticket: TICKET.test(rawTicket) ? rawTicket : '',
    owner: typeof start.owner === 'string' ? start.owner.trim() : '',
    purpose: typeof start.for === 'string' ? start.for.trim() : '',
    started: toIso(Number(start.at)),
  };
}

function buildRunEntry(id, events, start, nowSec) {
  const { commit, tree, dirty, suites, ticket, owner, purpose, started } = startHeader(start, events);
  const beganEv = events.find((e) => e.ev === 'running');
  const { state, ended, rc, signal, place, sha256, logFile, results } = resolveRunOutcome(events, nowSec);
  const data = {
    run_id: id, event_count: events.length, ticket, commit, tree, dirty, for: purpose, place, started, suites,
    ...(beganEv ? { began: toIso(Number(beganEv.at)) } : {}),
    ...(ended ? { ended } : {}),
    ...(rc !== undefined ? { rc } : {}),
    ...(signal ? { signal } : {}),
    ...(Object.keys(results).length ? { results } : {}),
    ...(sha256 ? { sha256 } : {}),
    ...(logFile ? { log_file: logFile } : {}),
  };
  const fields = clean(data, 'data', 'row');
  if (JSON.stringify(fields) !== JSON.stringify(data) || clean(owner, 'owner', 'row') !== owner) throw new Error('lossy run');
  return { state, owner, fields };
}

export function foldRuns(text, nowSec = Math.floor(Date.now() / 1000)) {
  const { byId, bad: badLines } = groupRunEvents(text);
  let bad = badLines;
  const runs = [];
  for (const [id, { line, events }] of byId) {
    const start = events.find((e) => e.ev === 'start');
    if (!start) continue;
    try {
      const { state, owner, fields } = buildRunEntry(id, events, start, nowSec);
      runs.push({ state, owner: owner || null, fields, line });
    } catch { bad += 1; }
  }
  return Object.assign(runs, { bad });
}

export function runChanges(have, runs) {
  const byRunId = new Map(have.filter((r) => r.body.run_id && r.body.event_count).map((r) => [r.body.run_id, r]));
  const out = [];
  for (const run of runs) {
    const cur = byRunId.get(run.fields.run_id);
    const payload = { ...(run.owner ? { owner: run.owner } : {}), ...run.fields };
    if (!cur) {
      out.push({ state: run.state, payload, line: run.line });
      continue;
    }

    if (cur.body.event_count > run.fields.event_count || cur.body.ended) continue;
    if (cur.body.event_count === run.fields.event_count && (cur.state === run.state || cur.state === 'noresult')) continue;
    out.push({ cur, kind: run.fields.ended ? 'row.close' : 'row.set', state: run.state, payload: run.fields, line: run.line });
  }
  return out;
}

function runEvents(c, next) {
  const id = c.cur?.id ?? `r-${next}`;
  const body = c.cur
    ? { id, prev: c.cur.event_id, state: c.state, data: c.payload }
    : { id, type: 'run', state: c.state, data: c.payload };
  const key = c.cur ? body : { id, prev: 0, state: 'open' };
  return [{ actor: ACTOR, actor_role: 'cron', trust: 'exec', source: 'row', kind: c.kind ?? 'row.open', subject: id, body, source_key: D.rowKey(key) }];
}

export function applyRunChanges(R, db, runs, scan = L.leakCheck) {
  const refused = [];
  let written = 0;
  const put = (part) => {
    let wrote = 0;
    D.transact(db, (tx) => {
      const have = tx.all(`SELECT id, state, owner, body, event_id FROM rows WHERE type='run'
        AND json_extract(body, '$.run_id') IN (SELECT value FROM json_each(?))`, [JSON.stringify(part.map((r) => r.fields.run_id))])
        .map((r) => ({ ...r, body: JSON.parse(r.body) }));
      const list = runChanges(have, part);
      if (!list.length) return;
      L.appendScannedRows(R, tx, list, runEvents, scan);
      wrote = list.length;
    }, { rows: true });
    written += wrote;
  };
  const attempt = (part, onSecret) => { try { put(part); } catch (e) { if (e.code !== 'secret-found') throw e; onSecret(); } };
  for (let i = 0; i < runs.length; i += CHUNK) {
    const part = runs.slice(i, i + CHUNK);
    attempt(part, () => part.forEach((r) => attempt([r], () => refused.push(r.line))));
  }
  return { written, refused };
}

export function main(target) {
  if (!target) { console.error('usage: import-runs.mjs <dir|rows.jsonl>'); return 64; }
  let file = target;
  try {
    if (fs.statSync(target).isDirectory()) file = path.join(target, 'rows.jsonl');
  } catch (e) {
    if (e?.code === 'ENOENT') return 0;
    console.error(`import-runs: cannot read ${target}: ${e?.code ?? e?.message}`);
    return 1;
  }
  let text;
  try {
    text = fs.readFileSync(file, 'utf8').replace(/\r\n?/g, '\n');
  } catch (e) {
    if (e?.code === 'ENOENT') return 0;
    console.error(`import-runs: cannot read ${file}: ${e?.code ?? e?.message}`);
    return 1;
  }
  const notReady = () => { console.log('import-runs: the state database has no rows yet; nothing was written'); return 0; };
  const R = D.resolveRoot();
  if (!fs.existsSync(R.dbPath)) return notReady();
  const db = D.openWriter(R.dbPath);
  try {
    let meta;
    try { meta = Object.fromEntries(db.prepare('SELECT key, value FROM meta').all().map((m) => [m.key, m.value])); } catch (e) {
      if (/no such table/i.test(String(e?.message))) return notReady();
      throw e;
    }
    if (meta.enabled !== '1' || Number(meta.schema_version) < 2) return notReady();
    const nowSec = Math.floor(Date.parse(D.now()) / 1000);
    const runs = foldRuns(text, nowSec);
    const { written, refused } = applyRunChanges(R, db, runs);
    console.log(`import-runs: ${runs.length} read, ${written} written`);
    if (refused.length) console.error(`import-runs: ${refused.length} refused by the secret scan (lines ${refused.join(', ')})`);
    if (runs.bad) console.error(`import-runs: ${runs.bad} unreadable lines skipped`);
    return refused.length || runs.bad ? 1 : 0;
  } finally { db.close(); }
}

if (process.argv[1] && fileURLToPath(import.meta.url) === path.resolve(process.argv[1])) process.exitCode = main(process.argv[2]);
