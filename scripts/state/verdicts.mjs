#!/usr/bin/env node
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { DatabaseSync } from 'node:sqlite';
import * as D from './db.mjs';
import { mayExist, openReadOnly } from './open-readonly.mjs';

const { StateDbError } = D;
const SCHEMA = 4;
const TICKET = /\b(?!(?:UTF|SHA|ISO|RFC|CVE|MD|AES)-)[A-Z]{2,}-[0-9]+\b/;
const KNOWN_TICKET = /(?:^|[^a-z0-9])(himmel-[0-9]+)(?=$|[^a-z0-9])/i;
const BRANCH_TICKET = /(?:^|\/)(?!(?:pr|utf|sha|iso|rfc|cve|md|aes|round|step|part|slice|feat|fix|chore|docs|test|ci|build|refactor|perf|revert)-)([a-z]{2,12}-[0-9]+)(?=$|[^a-z0-9])/i;
const EXPLICIT_TICKET = /^(?!(?:UTF|SHA|ISO|RFC|CVE|MD|AES)-)([A-Z][A-Z0-9]*-[0-9]+)$/i;

const ticketIn = (s, exact = false) => {
  if (typeof s !== 'string' || !s) return null;
  if (exact) {
    const e = s.trim().match(EXPLICIT_TICKET);
    if (e) return e[1].toUpperCase();
  }
  const u = s.match(TICKET);
  if (u) return u[0];
  const k = s.match(KNOWN_TICKET);
  return k ? k[1].toUpperCase() : null;
};

const branchTicket = (s) => {
  const direct = ticketIn(s);
  if (direct) return direct;
  if (typeof s !== 'string' || !s) return null;
  const m = s.match(BRANCH_TICKET);
  return m ? m[1].toUpperCase() : null;
};

const repoMatches = (dbRepo, rowRepo, slug) => {
  if (!dbRepo) return false;
  const a = dbRepo.toLowerCase();
  if (rowRepo && rowRepo.includes('/')) return a === rowRepo.toLowerCase();
  const b = String(rowRepo || slug || '').toLowerCase();
  return Boolean(b) && (a === b || a.endsWith(`/${b}`));
};

function paperTicket(file) {
  if (!stillThere(file)) return null;
  const lines = fs.readFileSync(file, 'utf8').replaceAll('\r', '').split('\n');
  const at = lines.findIndex((l) => /^## Verdict\s*$/.test(l));
  const first = at < 0 ? -1 : lines.findIndex((l, i) => i > at && l.trim());
  const end = first < 0 ? -1 : lines.findIndex((l, i) => i > first + 1 && !l.trim());
  const header = first < 0 ? [] : lines.slice(first + 2, end < 0 ? undefined : end);
  const raw = header.find((l) => l.startsWith('ticket: '))?.slice(8).trim();
  return ticketIn(raw, true) ?? ticketIn(lines[0] ?? '');
}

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
const stillThere = (file) => Boolean(statOf(path.dirname(file))?.isDirectory() && statOf(file)?.isFile());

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
  const at = path.join(fs.realpathSync(path.dirname(file)), path.basename(file));
  D.cacheWrite(db, () => {
    const row = rowOf(at);
    if (!row) throw new StateDbError('bad-call', `${file} is no regular file`);
    if (ready(db)) upsert(db).run(...valuesOf(row));
  });
}

const FLOOR = 'judge_threads_floor';
const CURSOR = 'judge_threads_read';
const SAID_NONE = /^\W*none\b(?!\s+of\b)|^\W*no findings\.|^\W*(?:blocking )?findings:\W*none\b|^\W*verdict:[^\n]{0,20}\bnone\b/i;

const SAID_YES = /^\W*(?:GO|SOUND)\b|^[^\n]{0,60}[:)]\W*GO\b|^[^\n]{0,60}[)`]:\W*[Nn]one\b(?![^\n]*\bmissing\b)/;
const saidNone = (text) => {
  const start = text.replace(/^\[harness:[^\]]*\]\s*/, '').slice(0, 400);
  return !/^\W*NO[- ]?GO\b/i.test(start) && (SAID_NONE.test(start) || SAID_YES.test(start));
};

function answersOf(items, settled) {
  const out = [];
  let last = null;
  for (const item of items) {
    if (item.type === 'assistant_message') { if (item.text) last = item; continue; }
    if (last) out.push(last);
    last = null;
  }
  if (last && settled) out.push(last);
  return out;
}

function threadRows(t3, thread, floor) {
  const meta = JSON.parse(thread.payload_json);
  if (meta.lineage?.relationshipToParent !== 'subagent') return [];
  const items = t3.prepare(`SELECT type, updated_at AS at, json_extract(payload_json, '$.text') AS text FROM orchestration_v2_projection_turn_items
    WHERE thread_id=? AND type IN ('user_message', 'assistant_message') ORDER BY ordinal`).all(thread.thread_id);
  const asked = items.find((i) => i.type === 'user_message')?.text ?? '';
  const ticket = (thread.title.match(TICKET) ?? asked.match(TICKET))?.[0] ?? null;
  const ours = Boolean(ticket?.startsWith('HIMMEL-'));
  const pr = thread.title.match(/(?:\bPR|\bpull request|#|^judge:?)\s*#?([0-9]{4,6})\b/i)?.[1];
  return answersOf(items, meta.settledOverride === 'settled' || (meta.settledOverride !== 'unsettled' && Boolean(meta.settledAt))).map((a, n) => ({
    path: `t3:${thread.thread_id}#${n + 1}`, qid: thread.thread_id, name: `round-${n + 1}`, stamp: '',
    pr: ours && pr ? Number(pr) : null, repo: ours ? 'himmel' : null, branch: ticket, head: null,
    verdict: saidNone(a.text) ? 'GO' : 'NO-GO', model: meta.modelSelection?.model ?? null, written_at: a.at, cause: null, points: '[]',
  })).filter((r) => r.written_at > floor);
}

export function importThreads(db, file) {
  if (!fs.existsSync(file)) return { written: 0 };
  const meta = (key) => db.prepare('SELECT value FROM meta WHERE key=?').get(key)?.value;
  const floor = meta(FLOOR) ?? db.prepare("SELECT max(written_at) AS at FROM verdicts WHERE path NOT LIKE 't3:%'").get().at ?? '';
  const since = meta(CURSOR) ?? floor;
  const t3 = openReadOnly(DatabaseSync, file);
  let threads, rows;
  try {
    t3.exec('PRAGMA busy_timeout=2000');
    threads = t3.prepare("SELECT thread_id, updated_at, title, payload_json FROM orchestration_v2_projection_threads WHERE updated_at > ? AND title LIKE 'judge%'").all(since);
    rows = threads.flatMap((t) => threadRows(t3, t, floor));
  } finally { t3.close(); }
  if (!threads.length) return { written: 0 };
  D.cacheWrite(db, () => {
    const put = upsert(db);
    for (const row of rows) put.run(...valuesOf(row));
    const keep = db.prepare('INSERT INTO meta(key,value) VALUES (?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value');
    keep.run(FLOOR, floor);
    keep.run(CURSOR, threads.reduce((at, t) => (t.updated_at > at ? t.updated_at : at), since));
  });
  return { written: rows.length };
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

const LIST_LIMIT = 100;

export function latestByPr(db, limit = LIST_LIMIT) {
  const newest = db.prepare(`SELECT * FROM verdicts WHERE (pr IS NOT NULL OR (path LIKE 't3:%' AND repo IS NOT NULL)) AND verdict IS NOT NULL AND qid NOT LIKE 'go-pr-%' AND qid NOT GLOB 'dsk[0-9]*'
    ORDER BY written_at DESC, name LIKE 'import-%', path`);
  const push = (map, k, v) => { const list = map.get(k); if (list) list.push(v); else map.set(k, [v]); };
  const mergesByPr = new Map(), mergesByHead = new Map();
  for (const m of db.prepare('SELECT repo, number, ticket, sha FROM merges ORDER BY event_id DESC').all()) {
    push(mergesByPr, m.number, m);
    if (m.sha) push(mergesByHead, m.sha, m);
  }
  const prsByPr = new Map(), prsByHead = new Map();
  for (const p of db.prepare('SELECT repo, number, ticket, branch, head FROM prs ORDER BY event_id DESC').all()) {
    push(prsByPr, p.number, p);
    if (p.head) push(prsByHead, p.head, p);
  }
  const slicesByPr = new Map();
  for (const s of db.prepare('SELECT repo, pr, ticket FROM slices WHERE pr IS NOT NULL ORDER BY event_id DESC').all()) push(slicesByPr, s.pr, s);
  const knownTickets = new Set(db.prepare('SELECT key FROM tickets').all().map((r) => r.key));
  const stepByHeadPr = new Map(), stepsByHead = new Map(), stepsByPr = new Map();
  for (const e of db.prepare("SELECT subject AS ticket, json_extract(body,'$.number') AS pr, json_extract(body,'$.head_sha') AS head FROM events WHERE kind='pr.go_step' ORDER BY id DESC").all()) {
    const t = ticketIn(e.ticket, true);
    if (!t) continue;
    const ePr = typeof e.pr === 'number' && e.pr > 0 ? e.pr : null;
    if (e.head && ePr !== null && !stepByHeadPr.has(`${e.head}#${ePr}`)) stepByHeadPr.set(`${e.head}#${ePr}`, t);
    if (e.head) push(stepsByHead, e.head, { pr: ePr, ticket: t });
    if (ePr !== null) push(stepsByPr, ePr, { head: e.head || null, ticket: t });
  }
  const runByHead = new Map();
  for (const r of db.prepare("SELECT json_extract(body,'$.commit') AS head, json_extract(body,'$.ticket') AS ticket FROM rows WHERE type='run' ORDER BY event_id DESC").all()) {
    const t = ticketIn(r.ticket, true);
    if (r.head && t && !runByHead.has(r.head)) runByHead.set(r.head, t);
  }
  const slugOf = (r) => (r.path.startsWith('t3:') ? r.repo : path.basename(path.dirname(path.dirname(path.dirname(r.path)))));
  const verdictsByHead = new Map(), verdictsByPr = new Map();
  for (const v of db.prepare(`SELECT path, repo, pr, head FROM verdicts WHERE verdict IS NOT NULL AND qid NOT LIKE 'go-pr-%' AND qid NOT GLOB 'dsk[0-9]*'`).all()) {
    const entry = { repo: v.repo, slug: slugOf(v), pr: v.pr };
    if (v.head) push(verdictsByHead, v.head, entry);
    if (v.pr !== null) push(verdictsByPr, v.pr, entry);
  }
  const samePr = (a, b) => a === null || b === null || a === b;
  const verdictRepoMatches = (v, r, repo) => {
    if (v.repo?.includes('/') && r.repo?.includes('/')) return v.repo.toLowerCase() === r.repo.toLowerCase();
    if (v.repo?.includes('/')) return repoMatches(v.repo, r.repo, repo);
    if (r.repo?.includes('/')) return repoMatches(r.repo, v.repo, v.slug);
    const a = String(v.repo || v.slug || '').toLowerCase();
    const b = String(r.repo || repo || '').toLowerCase();
    return Boolean(a) && a === b;
  };
  const prKnownTicket = (p) => {
    const t = ticketIn(p.ticket, true);
    return t && knownTickets.has(t) ? t : null;
  };
  const ticketFor = (r, repo) => {
    if (r.path.startsWith('t3:')) {
      const fromThread = ticketIn(r.branch, true);
      if (fromThread) return fromThread;
    }
    const merges = r.pr !== null ? (mergesByPr.get(r.pr) ?? []) : [];
    const prs = r.pr !== null ? (prsByPr.get(r.pr) ?? []) : [];
    const slices = r.pr !== null ? (slicesByPr.get(r.pr) ?? []) : [];
    const prVerdicts = r.pr !== null ? (verdictsByPr.get(r.pr) ?? []) : [];
    const headPrs = r.head ? (prsByHead.get(r.head) ?? []) : [];
    const headMerges = r.head ? (mergesByHead.get(r.head) ?? []) : [];
    const headSteps = r.head ? (stepsByHead.get(r.head) ?? []) : [];
    const headVerdicts = r.head ? (verdictsByHead.get(r.head) ?? []) : [];
    const hasPrDbRow = merges.length > 0 || prs.length > 0 || slices.length > 0;
    const prRepoOk =
      merges.every((m) => repoMatches(m.repo, r.repo, repo)) &&
      prs.every((p) => repoMatches(p.repo, r.repo, repo)) &&
      slices.every((s) => repoMatches(s.repo, r.repo, repo)) &&
      (hasPrDbRow || (
        prVerdicts.every((v) => verdictRepoMatches(v, r, repo)) &&
        (!r.head || (
          headPrs.every((p) => !samePr(p.number, r.pr) || repoMatches(p.repo, r.repo, repo)) &&
          headMerges.every((m) => !samePr(m.number, r.pr) || repoMatches(m.repo, r.repo, repo)) &&
          headVerdicts.every((v) => !samePr(v.pr, r.pr) || verdictRepoMatches(v, r, repo))
        ))
      ));
    const headScoped = Boolean(r.head) &&
      headPrs.every((p) => repoMatches(p.repo, r.repo, repo) && samePr(p.number, r.pr)) &&
      headMerges.every((m) => repoMatches(m.repo, r.repo, repo) && samePr(m.number, r.pr)) &&
      headSteps.every((s) => samePr(s.pr, r.pr) && (s.pr === null || prRepoOk)) &&
      headVerdicts.every((v) => verdictRepoMatches(v, r, repo) && samePr(v.pr, r.pr));
    const stepHeadOk = (stHead) => {
      if (!stHead) return true;
      const stPrs = prsByHead.get(stHead) ?? [];
      const stMerges = mergesByHead.get(stHead) ?? [];
      if (!stPrs.every((p) => repoMatches(p.repo, r.repo, repo) && samePr(p.number, r.pr))) return false;
      if (!stMerges.every((m) => repoMatches(m.repo, r.repo, repo) && samePr(m.number, r.pr))) return false;
      if (!hasPrDbRow) {
        const stVerdicts = verdictsByHead.get(stHead) ?? [];
        if (!stVerdicts.every((v) => verdictRepoMatches(v, r, repo) && samePr(v.pr, r.pr))) return false;
      }
      return true;
    };
    if (r.pr !== null) {
      for (const m of merges) if (repoMatches(m.repo, r.repo, repo)) { const t = ticketIn(m.ticket, true); if (t) return t; }
      for (const s of slices) if (repoMatches(s.repo, r.repo, repo)) { const t = ticketIn(s.ticket, true); if (t) return t; }
    }
    if (!r.path.startsWith('t3:')) {
      const fromPaper = paperTicket(r.path);
      if (fromPaper) return fromPaper;
    }
    for (const p of prs) if (repoMatches(p.repo, r.repo, repo)) { const t = prKnownTicket(p); if (t) return t; }
    for (const p of headPrs) if (repoMatches(p.repo, r.repo, repo) && samePr(p.number, r.pr)) { const t = prKnownTicket(p); if (t) return t; }
    if (r.pr !== null && prRepoOk) {
      if (r.head && stepHeadOk(r.head)) {
        const st = stepByHeadPr.get(`${r.head}#${r.pr}`);
        if (st) return st;
      }
      for (const st of stepsByPr.get(r.pr) ?? []) {
        if (stepHeadOk(st.head)) return st.ticket;
      }
    }
    if (headScoped) {
      const run = runByHead.get(r.head);
      if (run) return run;
    }
    for (const p of prs) if (repoMatches(p.repo, r.repo, repo)) { const t = branchTicket(p.branch); if (t) return t; }
    for (const p of headPrs) if (repoMatches(p.repo, r.repo, repo) && samePr(p.number, r.pr)) { const t = branchTicket(p.branch); if (t) return t; }
    return branchTicket(r.branch) ?? ticketIn(r.qid);
  };
  const out = new Map();
  for (const r of newest.iterate()) {
    const repo = slugOf(r);
    const key = `${repo}#${r.pr ?? r.branch}`;
    if (out.has(key)) continue;
    const points = JSON.parse(r.points).map((p) => ({ ...p, state: p.kind === 'leftover' && TICKET.test(p.text) ? 'filed' : 'open' }));
    out.set(key, { id: r.path, repo, pr: r.pr, branch: r.branch, ticket: ticketFor(r, repo), verdict: r.verdict, cause: r.cause, model: r.model, writtenAt: r.written_at, points });
    if (out.size === limit) break;
  }
  return [...out.values()];
}

const MODEL = /claude-(opus|sonnet|haiku|fable)(-[0-9]+)+|gpt-[0-9.]+(-[a-z]+)?|gemini-[0-9]+(-[a-z]+)?/;
const WEEKS = 12;

const mondayOf = (at) => {
  const d = new Date(at ?? '');
  if (Number.isNaN(d.getTime())) return null;
  d.setUTCDate(d.getUTCDate() - ((d.getUTCDay() + 6) % 7));
  return d.toISOString().slice(0, 10);
};

export function numbersOf(db) {
  const rows = db.prepare(`SELECT verdict, head, written_at, model, cause FROM verdicts AS p WHERE verdict IS NOT NULL AND qid NOT LIKE 'go-pr-%' AND qid NOT GLOB 'dsk[0-9]*'
    AND coalesce(model,'') NOT IN ('auto-go','chief-delta-noop') AND name NOT LIKE 'bind-%' AND name NOT LIKE 'delta-noop-%'
    AND NOT (name LIKE 'import-pr%' AND EXISTS (SELECT 1 FROM verdicts AS o WHERE o.head=p.head AND o.verdict=p.verdict AND o.written_at=p.written_at AND o.path<>p.path
      AND substr(o.path, 1, length(o.path) - length(o.qid) - length(o.name) - 4)=substr(p.path, 1, length(p.path) - length(p.qid) - length(p.name) - 4)
      AND ((o.qid=p.qid AND p.name='import-pr' || p.pr || '-' || o.name)
        OR (p.qid='lane-pr' || p.pr AND p.name='import-pr' || p.pr || '-' || o.qid || CASE o.name WHEN 'lane' THEN '' ELSE '-' || o.name END))))`).all();
  const lastYes = new Map();
  for (const r of rows) if (r.verdict === 'GO' && r.written_at > (lastYes.get(r.head) ?? '')) lastYes.set(r.head, r.written_at);
  const total = { go: 0, nogo: 0 };
  const weeks = new Map(), reasons = new Map(), models = new Map();
  const bucket = (map, key, start) => map.get(key) ?? map.set(key, start).get(key);
  for (const r of rows) {
    const side = r.verdict === 'GO' ? 'go' : 'nogo';
    total[side]++;
    const from = mondayOf(r.written_at);
    if (from) bucket(weeks, from, { from, go: 0, nogo: 0 })[side]++;
    const model = r.model?.match(MODEL)?.[0] ?? (!r.model || r.model === 'unknown' ? null : 'other');
    bucket(models, model, { model, go: 0, nogo: 0 })[side]++;
    if (side === 'go') continue;
    const reason = bucket(reasons, r.cause, { cause: r.cause, nogo: 0, flipped: 0 });
    reason.nogo++;
    if (r.head && lastYes.get(r.head) > r.written_at) reason.flipped++;
  }
  return {
    ...total,
    weeks: [...weeks.values()].sort((a, b) => b.from.localeCompare(a.from)).slice(0, WEEKS),
    reasons: [...reasons.values()].sort((a, b) => b.nogo - a.nogo || String(a.cause).localeCompare(String(b.cause))),
    models: [...models.values()].sort((a, b) => b.go + b.nogo - a.go - a.nogo || String(a.model).localeCompare(String(b.model))),
  };
}

export function paperText(db, file) {
  if (!db.prepare('SELECT 1 x FROM verdicts WHERE path=?').get(file) || !stillThere(file)) throw new StateDbError('missing', 'no such paper');
  return fs.readFileSync(file, 'utf8');
}

const ROOT_ENV_KEYS = ['HOME', 'HIMMEL_STATE_DB_DIR', 'HIMMEL_TMP_ROOT', 'TICKET_STATUS_STATE_DIR', 'HIMMEL_JIRA_MIRROR', 'JIRA_PROJECT_KEY'];
const dbEnvCache = new Map();
const snapshotRootEnv = (env) => Object.fromEntries(ROOT_ENV_KEYS.filter((k) => env[k] !== undefined).map((k) => [k, env[k]]));
const rememberDbEnv = (file, env) => {
  dbEnvCache.delete(file);
  if (dbEnvCache.size >= 64) dbEnvCache.delete(dbEnvCache.keys().next().value);
  dbEnvCache.set(file, env);
};

export function judgesDbFile(env = process.env) {
  try {
    const file = D.resolveRoot({ env }).dbPath;
    rememberDbEnv(file, snapshotRootEnv(env));
    return file;
  } catch {
    const file = env.HIMMEL_STATE_DB_DIR
      ? path.join(env.HIMMEL_STATE_DB_DIR, 'himmel-state.db')
      : path.join(env.HOME || os.homedir(), '.himmel', 'state', 'db', 'himmel-state.db');
    rememberDbEnv(file, null);
    return file;
  }
}

export function stateDbJudgesWatermark(Database, file, env) {
  if (!file) return null;
  let checkEnv;
  if (env != null) checkEnv = env;
  else if (dbEnvCache.has(file)) {
    checkEnv = dbEnvCache.get(file);
    if (!checkEnv) return null;
  } else checkEnv = process.env;
  let resolved;
  try { resolved = D.resolveRoot({ env: checkEnv }).dbPath; } catch { return null; }
  if (resolved !== file) return null;
  if (!mayExist(file)) return 'db:absent';
  let db;
  try {
    db = openReadOnly(Database, file, 1000);
    db.exec('PRAGMA busy_timeout = 1000');
    const all = (sql) => (typeof db.query === 'function' ? db.query(sql).all() : db.prepare(sql).all());
    const one = (sql) => (typeof db.query === 'function' ? db.query(sql).get() : db.prepare(sql).get());
    const iter = (sql) => (typeof db.query === 'function' ? db.query(sql).iterate() : db.prepare(sql).iterate());
    const meta = all(`SELECT key, value FROM meta
      WHERE key IN ('enabled', 'schema_version', 'judge_threads_floor', 'judge_threads_read')
      ORDER BY key`);
    const m = Object.fromEntries(meta.map((r) => [r.key, r.value]));
    if (m.enabled !== '1' || Number(m.schema_version) < SCHEMA) {
      return `db:off:${m.enabled ?? ''}:${m.schema_version ?? ''}`;
    }
    const h = crypto.createHash('sha256');
    for (const r of meta) h.update(`m:${r.key}=${r.value}\n`);
    const agg = one(`SELECT
      (SELECT count(*) || ':' || coalesce(max(event_id), 0) FROM merges) AS merges,
      (SELECT count(*) || ':' || coalesce(max(event_id), 0) FROM prs) AS prs,
      (SELECT count(*) || ':' || coalesce(max(event_id), 0) FROM slices WHERE pr IS NOT NULL) AS slices,
      (SELECT count(*) || ':' || coalesce(max(event_id), 0) FROM tickets) AS tickets,
      (SELECT count(*) || ':' || coalesce(max(id), 0) FROM events WHERE kind = 'pr.go_step') AS steps,
      (SELECT count(*) || ':' || coalesce(max(event_id), 0) FROM rows WHERE type = 'run') AS runs`);
    h.update(`a:${agg.merges}|${agg.prs}|${agg.slices}|${agg.tickets}|${agg.steps}|${agg.runs}\n`);
    let count = 0;
    for (const r of iter(`SELECT path, stamp, pr, repo, branch, head, verdict, model, written_at, cause, points
      FROM verdicts ORDER BY path`)) {
      count++;
      h.update(`v:${r.path}\0${r.stamp}\0${r.pr ?? ''}\0${r.repo ?? ''}\0${r.branch ?? ''}\0${r.head ?? ''}\0${r.verdict ?? ''}\0${r.model ?? ''}\0${r.written_at ?? ''}\0${r.cause ?? ''}\0${r.points}\n`);
    }
    return `db:sql:${count}:${h.digest('hex')}`;
  } catch {
    return null;
  } finally {
    db?.close();
  }
}

function main([op, arg, ...extra]) {
  const whole = op === 'list' || op === 'numbers';
  const known = whole ? !arg : ['import', 'add', 'head', 'text', 'threads'].includes(op) && arg;
  if (!known || extra.length) throw new StateDbError('usage', 'verdicts.mjs import <verdicts-dir> | add <paper.md> | head <sha> | list | numbers | text <paper.md> | threads <t3-db>');
  const optional = op === 'add' || op === 'threads';
  let R;
  try { R = D.resolveRoot(); } catch (e) {
    if (optional) return 0;
    throw e;
  }
  const none = () => {
    if (optional) return 0;
    if (whole) { process.stdout.write('null\n'); return 0; }
    throw new StateDbError('missing', 'no database with the paper table here; run himmel-state migrate from the primary checkout');
  };
  if (!fs.existsSync(R.dbPath)) return none();
  const db = op === 'import' || optional ? D.openWriter(R.dbPath) : D.openReader(R.dbPath);
  try {
    if (!ready(db)) return none();
    if (op === 'add') addPaper(db, arg);
    else if (op === 'threads') process.stdout.write(`${JSON.stringify(importThreads(db, arg))}\n`);
    else if (op === 'text') process.stdout.write(paperText(db, arg));
    else if (whole) process.stdout.write(`${JSON.stringify(op === 'list' ? latestByPr(db) : numbersOf(db))}\n`);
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
