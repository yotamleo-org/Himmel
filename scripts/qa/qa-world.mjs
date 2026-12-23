import { existsSync, readFileSync, readdirSync } from 'node:fs';
import { join } from 'node:path';
import { openReader } from '../state/db.mjs';
import { fail, isObject } from './qa-lib.mjs';

const HOUR = 3_600_000;
const DAY = 24 * HOUR;
const REPO_NAME = 'sandbox/repo';
const CATEGORY = { Done: 'Done', Closed: 'Done', 'In Public': 'Done', 'wont do': 'Done', 'wont fix': 'Done', 'To Do': 'To Do', Backlog: 'To Do', 'In Progress': 'In Progress', 'IN CI': 'In Progress', 'In Review': 'In Progress' };
const TYPES = ['Task', 'Bug', 'Story', 'Epic', 'Sub-task'];
const PRIORITIES = ['Highest', 'High', 'Medium', 'Low', 'Lowest'];
const STATES = ['live', 'idle', 'IDLE-HELD', 'parked', 'wrapped', 'unknown', 'none'];
const HOLDS = ['chain-order', 'gate', 'file-collision', 'operator', 'date', 'unspecified'];
const EVENTS = ['started', 'progress', 'ready', 'blocked', 'wrapped', 'parked'];
const OWED = ['step', 'ruling', 'proof', 'ticket'];
const WORDS = ['queue', 'lock', 'report', 'worker', 'cache', 'ledger', 'status', 'page', 'retry', 'budget', 'merge', 'review', 'sweep', 'guard', 'lease', 'digest'];

function random(seed) {
  let s = seed >>> 0;
  const next = () => {
    s = (s + 0x6d2b79f5) >>> 0;
    let t = Math.imul(s ^ (s >>> 15), 1 | s);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
  const int = (n) => Math.floor(next() * n);
  return { int, pick: (list) => list[int(list.length)], weighted: (pairs) => { let r = next() * pairs.reduce((n, p) => n + p[1], 0); return (pairs.find((p) => (r -= p[1]) < 0) ?? pairs.at(-1))[0]; } };
}

const phrase = (rng, n) => Array.from({ length: n }, () => rng.pick(WORDS)).join(' ');
const iso = (ms) => new Date(ms).toISOString();

export function synthesize({ seed = 1, now, issues = 1200 }) {
  if (!Number.isSafeInteger(issues) || issues < 60) fail('--issues is a whole number, 60 or more');
  const rng = random(seed);
  const at = now.getTime();
  const key = (n) => `QA-${n}`;
  const world = { mode: 'synthetic', omitted: [], now: iso(at), ingestAgeMs: 5 * 60_000, issues: [], tickets: [], holds: [], docs: [], prs: [], workers: [], threads: [], owed: [] };
  world.docs = [{ doc: 'wave-1.md', state: 'active' }, { doc: 'wave-2.md', state: 'active' }, { doc: 'wave-3.md', state: 'retired' }];
  for (let n = 1; n <= issues; n++) {
    const status = n <= 40 ? rng.pick(['In Progress', 'IN CI', 'In Review']) : rng.weighted([['Done', 62], ['To Do', 20], ['Backlog', 6], ['wont do', 4], ['Closed', 3], ['In Public', 3], ['wont fix', 2]]);
    const created = at - (2 + rng.int(300)) * DAY;
    const updated = created + rng.int(Math.floor((at - created) / HOUR)) * HOUR;
    const done = CATEGORY[status] === 'Done';
    world.issues.push({ key: key(n), summary: phrase(rng, 5), type: rng.weighted([['Task', 50], ['Bug', 34], ['Story', 8], ['Sub-task', 6], ['Epic', 2]]), status, category: CATEGORY[status], priority: rng.pick(PRIORITIES), created: iso(created), updated: iso(updated), resolved: done ? iso(updated) : null });
    const state = n <= 12 ? 'live' : n <= 20 ? 'idle' : n <= 26 ? 'parked' : n <= 28 ? 'IDLE-HELD' : n <= 30 ? 'unknown' : done ? 'wrapped' : 'none';
    world.tickets.push({ key: key(n), state, doc: n <= 60 ? `wave-${1 + (n % 3)}.md` : null, present: state === 'none' ? 0 : 1 });
  }
  const CI = ['passing', 'failing', 'conflicting', 'pending', 'passing', 'failing', 'unknown'];
  for (let i = 0; i < 24; i++) {
    const ci = CI[i % CI.length];
    const orphan = i >= 22;
    world.prs.push({ number: 101 + i, ticket: orphan ? null : key(i + 1), branch: orphan ? `orphan-${'ab'[i - 22]}` : `fix/qa-${i + 1}-${phrase(rng, 2).replace(' ', '-')}`, draft: i % 8 === 7, state: 'open', ci, mergeable: ci === 'conflicting' ? 'CONFLICTING' : 'MERGEABLE', created: iso(at - (1 + i) * 5 * HOUR) });
  }
  for (let i = 0; i < 40; i++) world.prs.push({ number: 201 + i, ticket: key(100 + i <= issues ? 100 + i : 41), branch: `fix/old-${i}`, draft: false, state: 'gone', ci: 'passing', mergeable: 'UNKNOWN', created: iso(at - (30 + i) * DAY) });
  for (let n = 1; n <= 30; n++) {
    const stale = n > 8 && n <= 20;
    world.workers.push({ key: key(n), state: n <= 12 ? 'live' : n <= 20 ? 'idle' : 'parked', event: rng.pick(EVENTS), ts: iso(at - (stale ? (2 + n) * DAY : (5 + n) * 60_000)), prs: n <= 22 ? [100 + n] : [], doc: `wave-${1 + (n % 3)}.md` });
  }
  world.holds = [['operator', 27, 1], ['chain-order', 28, -1], ['gate', 21, 2], ['date', 22, -3]].map(([kind, n, days]) => ({ ticket: key(n), kind, set: iso(at - 5 * DAY), review: iso(at + days * DAY) }));
  for (let n = 1; n <= 14; n++) world.threads.push({ id: `thread-${n}`, ticket: key(n), status: n <= 9 ? 'active' : n <= 11 ? 'waiting' : 'settled', updated: iso(at - n * 7 * 60_000) });
  for (let n = 1; n <= 60; n++) world.owed.push({ op: 'add', id: `owed-${n}`, kind: OWED[n % OWED.length], key: key(n), text: phrase(rng, 6), ts: iso(at - (70 - n) * HOUR) });
  for (let n = 1; n <= 30; n++) world.owed.push({ op: 'close', ref: `owed-${n}`, key: key(n), ts: iso(at - 9 * HOUR) });
  for (let n = 1; n <= 8; n++) world.owed.push({ op: 'close', ref: `owed-${n}`, key: key(n), ts: iso(at - 8 * HOUR) });
  for (let n = 50; n <= 55; n++) world.owed.push({ ...world.owed[n - 1], ts: iso(at - 7 * HOUR) });
  world.owed.push({ op: 'close', ref: 'owed-unknown', key: key(1), ts: iso(at - 6 * HOUR) });
  return world;
}

const enumOf = (list, v, other) => (list.includes(v) ? v : other);
const time = (v, other) => (typeof v === 'string' && Number.isFinite(Date.parse(v)) ? iso(Date.parse(v)) : other);

function frontmatter(text) {
  const out = {};
  for (const line of (text.match(/^---\n([\s\S]*?)\n---/)?.[1] ?? '').split('\n')) {
    const m = line.match(/^([A-Za-z]+):\s*(.*)$/);
    if (m) out[m[1]] = m[2].replace(/^["']|["']$/g, '').trim();
  }
  return out;
}

export function sanitize({ home, owedFile = null, now }) {
  const state = join(home, '.himmel', 'state');
  const dbPath = join(state, 'db', 'himmel-state.db');
  if (!existsSync(dbPath)) fail('no state database under --from: use the synthetic snapshot instead');
  const fallback = iso(now.getTime());
  const maps = { key: new Map(), pr: new Map(), doc: new Map(), owed: new Map() };
  const mapped = (kind, real, make) => { const m = maps[kind]; if (!m.has(real)) m.set(real, make(m.size + 1)); return m.get(real); };
  const key = (v) => (typeof v === 'string' && /^[A-Z][A-Z0-9]*-[0-9]+$/.test(v) ? mapped('key', v, (n) => `QA-${n}`) : null);
  const prOf = (repo, n) => mapped('pr', `${repo}#${n}`, (i) => 100 + i);
  const doc = (v) => (v ? mapped('doc', v, (n) => `wave-${n}.md`) : null);
  const world = { mode: 'sanitized', omitted: ['threads', 'pull request CI', 'worker pull request lists', ...(owedFile ? [] : ['owed'])], now: fallback, ingestAgeMs: 0, issues: [], tickets: [], holds: [], docs: [], prs: [], workers: [], threads: [], owed: [] };

  const db = openReader(dbPath);
  try {
    const rows = (sql) => db.prepare(sql).all();
    const last = rows("SELECT max(ended) t FROM ingest_runs WHERE outcome='complete'")[0].t;
    world.ingestAgeMs = last ? Math.max(0, now.getTime() - Date.parse(last)) : 365 * DAY;
    for (const d of rows('SELECT doc, state FROM queue_docs ORDER BY doc')) world.docs.push({ doc: doc(d.doc), state: enumOf(['active', 'retired'], d.state, 'retired') });
    for (const t of rows('SELECT key, state, doc, record_present p FROM tickets ORDER BY key')) if (key(t.key)) world.tickets.push({ key: key(t.key), state: enumOf(STATES, t.state, 'unknown'), doc: doc(t.doc), present: t.p ? 1 : 0 });
    for (const h of rows('SELECT ticket, kind, set_at, review_by FROM ticket_holds WHERE released_event IS NULL')) if (key(h.ticket)) world.holds.push({ ticket: key(h.ticket), kind: enumOf(HOLDS, h.kind, 'unspecified'), set: time(h.set_at, fallback), review: time(h.review_by, fallback) });
    for (const p of rows('SELECT repo, number, ticket, is_draft, gh_state, created_at FROM prs ORDER BY repo, number')) {
      const ticket = key(p.ticket);
      const number = prOf(p.repo, p.number);
      world.prs.push({ number, ticket, branch: ticket ? `fix/${ticket.toLowerCase()}` : 'orphan', draft: !!p.is_draft, state: p.gh_state === 'open' ? 'open' : 'gone', ci: 'unknown', mergeable: 'UNKNOWN', created: time(p.created_at, fallback) });
    }
  } finally { db.close(); }

  const read = (path) => readFileSync(path, 'utf8');
  const names = (dir, ext) => (existsSync(dir) ? readdirSync(dir).filter((n) => n.endsWith(ext)).sort() : []);
  const mirror = join(state, 'jira-mirror');
  for (const project of existsSync(mirror) ? readdirSync(mirror, { withFileTypes: true }).filter((e) => e.isDirectory()).map((e) => e.name) : []) {
    for (const name of names(join(mirror, project), '.md')) {
      const f = frontmatter(read(join(mirror, project, name)));
      if (!key(f.key)) continue;
      const status = enumOf(Object.keys(CATEGORY), f.status, 'To Do');
      world.issues.push({ key: key(f.key), summary: 'removed', type: enumOf(TYPES, f.type, 'Task'), status, category: CATEGORY[status], priority: enumOf(PRIORITIES, f.priority, 'Medium'), created: time(f.created, fallback), updated: time(f.updated, fallback), resolved: CATEGORY[status] === 'Done' ? time(f.resolved, fallback) : null });
    }
  }
  for (const name of names(join(state, 'workers'), '.json')) {
    let w;
    try { w = JSON.parse(read(join(state, 'workers', name))); } catch { continue; }
    if (isObject(w) && key(w.key)) world.workers.push({ key: key(w.key), state: enumOf(STATES, w.state, 'unknown'), event: enumOf(EVENTS, w.last_event, 'progress'), ts: time(w.last_event_ts, fallback), prs: [], doc: doc(w.doc) });
  }
  if (owedFile) {
    for (const line of read(owedFile).split('\n').filter(Boolean)) {
      let r;
      try { r = JSON.parse(line); } catch { continue; }
      const id = (v) => mapped('owed', String(v), (n) => `owed-${n}`);
      const base = { key: key(r.key), ts: time(r.ts, fallback) };
      if (r.op === 'add') world.owed.push({ op: 'add', id: id(r.id), kind: enumOf(OWED, r.kind, 'step'), text: 'removed', ...base });
      else if (r.op === 'close') world.owed.push({ op: 'close', ref: id(r.ref), ...base });
    }
  }
  return world;
}

const tally = (rows, of) => rows.reduce((o, r) => ({ ...o, [of(r)]: (o[of(r)] ?? 0) + 1 }), {});

export function truthOf(world) {
  const now = Date.parse(world.now);
  const adds = new Set(world.owed.filter((r) => r.op === 'add').map((r) => r.id));
  const closes = world.owed.filter((r) => r.op === 'close');
  const closed = new Set(closes.map((r) => r.ref).filter((id) => adds.has(id)));
  const open = world.prs.filter((p) => p.state === 'open');
  return {
    v: 1, now: world.now,
    issues: { total: world.issues.length, by_category: tally(world.issues, (i) => i.category), by_status: tally(world.issues, (i) => i.status) },
    tickets: { total: world.tickets.length, by_state: tally(world.tickets, (t) => t.state) },
    prs: { open: open.length, draft: open.filter((p) => p.draft).length, orphan: open.filter((p) => p.ticket === null).length, failing: open.filter((p) => p.ci === 'failing').length, conflicting: open.filter((p) => p.mergeable === 'CONFLICTING').length },
    workers: { total: world.workers.length, stale: world.workers.filter((w) => ['live', 'idle'].includes(w.state) && now - Date.parse(w.ts) > DAY).length },
    threads: tally(world.threads, (t) => t.status),
    holds: { open: world.holds.length, overdue: world.holds.filter((h) => Date.parse(h.review) <= now).length },
    owed: { rows: world.owed.length, distinct: adds.size, open: adds.size - closed.size, closed: closed.size, repeat_closes: closes.filter((r) => adds.has(r.ref)).length - closed.size, repeat_adds: world.owed.filter((r) => r.op === 'add').length - adds.size, closes_without_add: closes.filter((r) => !adds.has(r.ref)).length },
    ingest: { stale: world.ingestAgeMs > HOUR },
  };
}

export { REPO_NAME };
