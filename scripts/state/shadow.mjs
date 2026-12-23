import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { spawnSync } from 'node:child_process';
import {
  transact, now, witness, resolveRoot, openChecked, SHADOW_DURABLE_FIELDS, SHADOW_LIVE_FIELDS,
} from './db.mjs';
import { scopeClass } from './reducers.mjs';
import { hooks as ingestHooks, parseRecord } from './ingest.mjs';

export { SHADOW_DURABLE_FIELDS, SHADOW_LIVE_FIELDS };

const MIN = 60000;
const DAY = 86400000;
const KB = 1024;
const EV = { actor: 'himmel-state', actor_role: 'system', trust: 'system', source: 'shadow' };
const WORKER_RE = /^[A-Za-z][A-Za-z0-9]*-[0-9]+\.json$/;
const ISO_RE = /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z$/;
const KEY_RE = /^[A-Za-z][A-Za-z0-9]*-[0-9]+$/;
const REASONS = ['draft', 'grace', 'lock-owner', 'cloud', 'dependabot-other-repo', 'record-owner', 'no-branch', 'other'];

const ms = (s) => Date.parse(s);
const iso = (v) => (typeof v === 'number' ? new Date(v).toISOString() : v);
const sha = (b) => crypto.createHash('sha256').update(b).digest('hex');
const bound = (scope) => (scope.startsWith('jira-mirror:') ? DAY : 15 * MIN);
const metaOf = (q, k) => q.get('SELECT value FROM meta WHERE key=?', [k])?.value ?? null;
const minIso = (a, b) => (ms(a) <= ms(b) ? a : b);
const maxIso = (a, b) => (ms(a) >= ms(b) ? a : b);

export const dbq = (db) => ({
  get: (s, p = []) => { const r = db.prepare(s).get(...p); return r ? { ...r } : undefined; },
  all: (s, p = []) => db.prepare(s).all(...p).map((r) => ({ ...r })),
});

function parseMono(s) {
  if (!s) return {};
  try { return JSON.parse(s); } catch { return {}; }
}

function overdueRows(q, at) {
  return q.all("SELECT subject, pending_since FROM shadow_subjects WHERE class='c' ORDER BY pending_since").filter((r) => ms(r.pending_since) + DAY <= ms(at));
}

function canClose(q, gap, t, w) {
  if (gap.until != null && !(ms(t) > ms(gap.until))) return false;
  if (gap.why === 'pending-expired' && overdueRows(q, now()).length) return false;
  const entries = Object.entries(parseMono(gap.until_mono));
  if (!entries.length) return true;
  if (!w || typeof w.boot !== 'string' || !Number.isSafeInteger(w.mono)) return false;
  const cur = witness().boot;
  return entries.every(([b, m]) => (w.boot === b ? w.mono > m : w.boot === cur));
}

export function recordPair(tx, cls, scope, ok, sample, w = null) {
  const g = Number(metaOf(tx, 'generation'));
  const t = iso(sample);
  const proc = now();
  const row = tx.get('SELECT * FROM assessment WHERE class=? AND scope=?', [cls, scope]);
  const prior = row && row.generation === g ? row : null;
  const b = bound(scope);
  const priorOk = prior?.last_ok ?? null;
  const gapNow = () => tx.get('SELECT * FROM open_gaps WHERE scope=?', [scope]);
  const append = (kind, body, ts) => tx.append({ ...EV, kind, subject: scope, ...(ts ? { ts } : {}), body });
  const probe = ok ? t : proc;
  if (priorOk && !gapNow()) {
    const wall = ms(probe) > ms(priorOk) + b;
    const mono = prior.ok_boot && w && w.boot === prior.ok_boot && w.mono - prior.ok_mono > b / 10;
    if (wall || mono) {
      const at = iso(ms(priorOk) + b);
      append('shadow.gap-open', { scope, why: 'expired', since: at, until: at, ...(prior.ok_boot ? { witness: { boot: prior.ok_boot, mono: prior.ok_mono + b / 10 } } : {}) });
    }
  }
  const upsert = (lastOk, okFlag, okBoot, okMono) => tx.cache(
    `INSERT INTO assessment(class,scope,generation,last_try,last_ok,ok,sample,ok_boot,ok_mono) VALUES (?,?,?,?,?,?,?,?,?)
     ON CONFLICT(class,scope) DO UPDATE SET generation=excluded.generation, last_try=excluded.last_try, last_ok=excluded.last_ok, ok=excluded.ok, sample=excluded.sample, ok_boot=excluded.ok_boot, ok_mono=excluded.ok_mono`,
    [cls, scope, g, t, lastOk, okFlag, t, okBoot, okMono]);
  if (!ok) {
    const since = priorOk ? minIso(t, iso(ms(priorOk) + b)) : t;
    append('shadow.gap-open', { scope, why: 'failed', since, until: t, witness: w ?? witness() });
    upsert(priorOk, 0, prior?.ok_boot ?? null, prior?.ok_mono ?? null);
    return { ok: false };
  }
  let lastOk = priorOk, okBoot = prior?.ok_boot ?? null, okMono = prior?.ok_mono ?? null;
  if (!priorOk || ms(t) > ms(priorOk)) {
    lastOk = t;
    okBoot = w?.boot ?? null;
    okMono = Number.isSafeInteger(w?.mono) ? w.mono : null;
  }
  let gap = gapNow();
  if (gap) {
    if (canClose(tx, gap, t, w)) {
      append('shadow.gap-close', { scope, ...(w ? { witness: w } : {}) }, proc);
      gap = null;
    }
  } else if (!prior) {
    append('shadow.gap-open', { scope, why: 'first', since: t, until: t }, t);
    append('shadow.gap-close', { scope }, t);
  }
  upsert(lastOk, gap ? 0 : 1, okBoot, okMono);
  return { ok: !gap };
}

function onScopes(tx, scopes, why, at) {
  for (const scope of scopes) {
    if (tx.get('SELECT 1 x FROM roster WHERE scope=?', [scope])) continue;
    tx.append({ ...EV, kind: 'shadow.scope-add', subject: scope, body: { scope, class: scopeClass(scope), reason: why } });
    tx.append({ ...EV, kind: 'shadow.gap-open', subject: scope, body: { scope, why: 'joined', since: iso(at) } });
  }
}

function recordsOf(dir) {
  const out = new Map();
  let names;
  try { names = fs.readdirSync(dir); } catch { return null; }
  for (const n of names) {
    if (!WORKER_RE.test(n)) continue;
    let r;
    try { r = openChecked(path.join(dir, n), 256 * KB); } catch (e) { if (e.code === 'ENOENT') continue; r = null; }
    out.set(n.slice(0, -5).toUpperCase(), r ? parseRecord(r.bytes) : { state: 'unknown', malformed: 1 });
  }
  return out;
}

function holdBody(slug, name, bytes) {
  const base = { slug, name };
  if (bytes === null) return { ...base, kind: 'bad', bytes_sha: sha('') };
  const text = bytes.toString('utf8');
  const g = name.match(/\.grant\.([A-Za-z][A-Za-z0-9]*-[0-9]+)$/);
  if (g) {
    const f = text.replace(/\n$/, '').split('\t');
    if (f.length === 4 && f[0] === 'granted' && ISO_RE.test(f[1]) && f[2]) {
      const o = { ...base, kind: 'grant', ticket: g[1].toUpperCase(), granted_at: f[1], grantor: f[2] };
      if (f[3]) o.session = f[3];
      return o;
    }
    return { ...base, kind: 'bad', bytes_sha: sha(bytes) };
  }
  const f = text.replace(/\n$/, '').split('\t');
  if ((text.match(/\n/g) ?? []).length <= 1 && f.length === 5 && KEY_RE.test(f[0]) && ['brief', 'claim', 'pr'].includes(f[3])) {
    const o = { ...base, kind: 'row', ticket: f[0].toUpperCase(), label: f[1], doc: f[2], source: f[3] };
    if (f[4] !== '') o.pr = f[4];
    return o;
  }
  return { ...base, kind: 'bad', bytes_sha: sha(bytes) };
}

function holdsOf(dir) {
  const out = new Map();
  let slugs;
  try { slugs = fs.readdirSync(dir, { withFileTypes: true }); } catch { return null; }
  for (const s of slugs) {
    if (s.name.startsWith('%00') || !s.isDirectory()) continue;
    let files;
    try { files = fs.readdirSync(path.join(dir, s.name), { withFileTypes: true }); } catch { return null; }
    for (const f of files) {
      if (f.name.startsWith('%00') || !f.isFile()) continue;
      let r;
      try { r = openChecked(path.join(dir, s.name, f.name), 64 * KB); } catch (e) { if (e.code === 'ENOENT') continue; r = null; }
      out.set(`${s.name}/${f.name}`, holdBody(s.name, f.name, r ? r.bytes : null));
    }
  }
  return out;
}

const TICKET_FIELDS = ['state', 'raw_state', 'malformed', 'leg', 'doc', 'lock_seen', 'lock_gone_sweeps'];
const HOLD_FIELDS = ['kind', 'ticket', 'label', 'doc', 'source', 'pr', 'granted_at', 'grantor', 'session', 'bytes_sha'];
const same = (fields, a, b) => fields.every((k) => (a[k] ?? null) === (b[k] ?? null));

function compare(tx, cls, domain, mismatch, at, detail) {
  const open = new Map(tx.all('SELECT subject, state FROM shadow_open WHERE class=?', [cls]).map((r) => [r.subject, r.state]));
  for (const s of domain) {
    const bad = mismatch(s);
    if (bad && !open.has(s)) tx.append({ ...EV, source: 'shadow', kind: 'shadow.diff', subject: s, body: { class: cls, subject: s, since: iso(at), detail: detail(s) } });
    else if (!bad && open.has(s)) tx.append({ ...EV, kind: 'shadow.clear', subject: s, body: { class: cls, subject: s } });
  }
}

function preScan(scope) {
  const R = resolveRoot();
  return scope === 'workers' ? recordsOf(R.sources.workers) : holdsOf(R.sources.holds);
}

function afterScan(tx, scope, _set, at, _w, parsed) {
  if (!parsed) return;
  if (scope === 'workers') {
    const dbRows = new Map(tx.all('SELECT * FROM tickets').map((r) => [r.key, r]));
    const keys = new Set([...parsed.keys(), ...dbRows.keys(), ...tx.all("SELECT subject FROM shadow_open WHERE class='b'").map((r) => r.subject.slice(8))]);
    compare(tx, 'b', [...keys].sort().map((k) => `workers:${k}`), (s) => {
      const k = s.slice(8), p = parsed.get(k), d = dbRows.get(k);
      if (!p) return !!d && d.record_present === 1;
      return !d || d.record_present !== 1 || !same(TICKET_FIELDS, { malformed: 0, ...p }, d);
    }, at, () => 'parsed-vs-db');
  } else if (scope === 'holds-register') {
    const dbRows = new Map(tx.all('SELECT * FROM holds').map((r) => [`${r.slug}/${r.name}`, r]));
    const keys = new Set([...parsed.keys(), ...dbRows.keys(), ...tx.all("SELECT subject FROM shadow_open WHERE class='g'").map((r) => r.subject.slice(6))]);
    compare(tx, 'g', [...keys].sort().map((k) => `holds:${k}`), (s) => {
      const k = s.slice(6), p = parsed.get(k), d = dbRows.get(k);
      return !p || !d ? !!p !== !!d : !same(HOLD_FIELDS, p, d);
    }, at, () => 'parsed-vs-db');
  }
}

function mirrorHook(tx, read) {
  const { scope, project, lastSync, held, done } = read;
  const proc = now();
  const pend = tx.all("SELECT subject, pending_since FROM shadow_subjects WHERE class='c'");
  const over = overdueRows(tx, proc);
  if (over.length) {
    tx.append({ ...EV, kind: 'shadow.gap-open', subject: scope, body: { scope, why: 'pending-expired', since: iso(ms(over[0].pending_since) + DAY), until: proc, witness: witness() } });
  }
  const pre = `${project}-`;
  const dbHeld = new Set(tx.all('SELECT DISTINCT ticket FROM ticket_holds WHERE released_event IS NULL').map((r) => r.ticket).filter((k) => k.startsWith(pre)));
  const newer = new Map();
  for (const e of tx.all("SELECT subject, ts FROM events WHERE kind IN ('ticket.held','ticket.hold-released') ORDER BY julianday(ts)")) {
    if (e.subject.startsWith(pre) && ms(e.ts) > ms(lastSync) && !newer.has(e.subject)) newer.set(e.subject, e.ts);
  }
  const heldSet = new Set(held), doneSet = new Set(done);
  const pendSet = new Set(pend.map((r) => r.subject));
  const openC = new Map(tx.all("SELECT subject, state FROM shadow_open WHERE class='c'").map((r) => [r.subject, r.state]));
  const files = new Set(read.names);
  const domain = new Set([...dbHeld, ...heldSet, ...openC.keys(), ...pendSet, ...newer.keys()]);
  for (const s of [...domain].sort()) {
    if (newer.has(s) && !doneSet.has(s)) {
      if (!pendSet.has(s)) tx.append({ ...EV, kind: 'shadow.pending', subject: s, body: { class: 'c', subject: s, op: 'open', since: newer.get(s) } });
      continue;
    }
    const bad = !doneSet.has(s) && dbHeld.has(s) !== heldSet.has(s);
    if (bad && !openC.has(s)) {
      tx.append({ ...EV, kind: 'shadow.diff', subject: s, body: { class: 'c', subject: s, since: iso(lastSync), detail: dbHeld.has(s) && !files.has(s) ? 'mirror-missing' : 'label-mismatch' } });
    } else if (!bad && openC.has(s)) tx.append({ ...EV, kind: 'shadow.clear', subject: s, body: { class: 'c', subject: s } });
    if (pendSet.has(s)) tx.append({ ...EV, kind: 'shadow.pending', subject: s, body: { class: 'c', subject: s, op: 'done' } });
  }
  recordPair(tx, 'c', scope, true, lastSync, read.witness ?? null);
}

export function runOracle(h) {
  if (!h.snapDir) return { ok: false, why: 'no-snapshot' };
  const r = spawnSync('bash', [ingestHooks.orphan, '--doc', path.join(h.snapDir, 'doc.md'), '--repo', h.repoDir], {
    encoding: 'utf8', timeout: 15000, env: { ...process.env, ORPHAN_PR_CHECK_PRS: path.join(h.snapDir, 'prs.json'), TICKET_STATUS_STATE_DIR: h.snapDir }, stdio: ['ignore', 'pipe', 'ignore'],
  });
  if (r.status === 0 && r.stdout === '') return { ok: true, unmapped: [] };
  if (r.status !== 1) return { ok: false, why: r.error ? 'timeout' : `exit-${r.status}` };
  const nums = [];
  for (const line of r.stdout.split('\n').filter(Boolean)) {
    const m = line.match(/^UNMAPPED (\d+) \S+/);
    if (!m) return { ok: false, why: 'malformed' };
    nums.push(Number(m[1]));
  }
  return nums.length ? { ok: true, unmapped: nums.sort((a, b) => a - b) } : { ok: false, why: 'empty' };
}

export function parseTick(tokens) {
  const flat = (tokens ?? []).join(',').split(/[\s,]+/).filter(Boolean);
  if (flat.includes('?')) return null;
  const out = [];
  for (const tk of flat) {
    if (tk === 'none') continue;
    const m = tk.match(/^#(\d+):\d+m(:dispatch-owed)?$/);
    if (!m) return null;
    out.push(Number(m[1]));
  }
  return out;
}

export function classifyDepartures(tx, h, tickSet, dbSet) {
  const prs = new Map(tx.all('SELECT * FROM prs WHERE repo=?', [h.repo]).map((r) => [r.number, r]));
  const out = {};
  const bump = (r) => { out[r] = (out[r] ?? 0) + 1; };
  const owners = new Set(h.ownerKeys ?? []), cloud = new Set(h.cloudKeys ?? []);
  for (const n of dbSet) {
    if (tickSet.has(n)) continue;
    const p = prs.get(n);
    if (!p) { bump('other'); continue; }
    if (p.is_draft) bump('draft');
    else if (Number.isFinite(h.grace) && ms(iso(h.lo)) - ms(p.created_at) < h.grace * MIN) bump('grace');
    else if (p.ticket && owners.has(p.ticket)) bump('lock-owner');
    else if (p.ticket && cloud.has(p.ticket)) bump('cloud');
    else if (!p.ticket) bump('no-branch');
    else bump('other');
  }
  for (const n of tickSet) {
    if (dbSet.has(n)) continue;
    const p = prs.get(n);
    if (!p) bump('dependabot-other-repo');
    else if (/dependabot/i.test(p.author) || p.branch.startsWith('dependabot/')) bump('dependabot-other-repo');
    else if (p.ticket && tx.get("SELECT 1 x FROM tickets WHERE key=? AND record_present=1 AND state NOT IN ('wrapped','none')", [p.ticket])) bump('record-owner');
    else bump('other');
  }
  return out;
}

export function classA(h, tx, oracle = runOracle(h)) {
  if (!oracle.ok) return { ok: false, why: oracle.why };
  const expected = new Set(oracle.unmapped), dbSet = new Set(h.dbUnowned ?? []);
  const doc = h.doc;
  const suffix = `@${doc}`, pre = `pr:${h.repo}#`;
  const numOf = (s) => Number(s.slice(pre.length, s.length - suffix.length));
  const openRows = tx ? tx.all("SELECT subject FROM shadow_open WHERE class='a'").map((r) => r.subject).filter((s) => s.startsWith(pre) && s.endsWith(suffix)) : [];
  const nums = new Set([...expected, ...dbSet, ...openRows.map(numOf)]);
  const subjects = [...nums].sort((a, b) => a - b).map((n) => ({ subject: `${pre}${n}${suffix}`, n, expected: expected.has(n), db: dbSet.has(n), match: expected.has(n) === dbSet.has(n) }));
  return { ok: true, expected, subjects };
}

const wit = (boot, mono) => (typeof boot === 'string' && boot && Number.isSafeInteger(mono) ? { boot, mono } : null);

function observation(db, h) {
  const fence = { generation: h.generation, run: h.run };
  const qs = `queue:${h.doc}`;
  const loIso = iso(h.lo);
  if (h.unassessable) {
    const w = witness();
    const r = transact(db, (tx) => { recordPair(tx, 'a', qs, false, loIso, w); }, { fence });
    return r.skipped ? 'fenced' : 'published';
  }
  const raw = runOracle(h);
  const oracle = classA(h, null, raw);
  const wAfter = witness();
  let stale = false;
  const r = transact(db, (tx) => {
    if (!tx.get('SELECT 1 x FROM pending_assess WHERE obs=?', [h.obs])) { stale = true; return; }
    if (tx.get("SELECT 1 x FROM ingest_obs WHERE scope=? AND phase='assessed' AND lo>? AND obs<>?", [qs, loIso, h.obs])) { stale = true; return; }
    tx.cache('DELETE FROM pending_assess WHERE obs=?', [h.obs]);
    if (!oracle.ok) {
      tx.cache("UPDATE ingest_obs SET phase='discarded', why=? WHERE obs=? AND scope=? AND phase='applied'", [oracle.why, h.obs, qs]);
      recordPair(tx, 'a', qs, false, loIso, wAfter);
      return;
    }
    const cls = classA(h, tx, raw);
    const open = new Set(tx.all("SELECT subject FROM shadow_open WHERE class='a'").map((x) => x.subject));
    for (const s of cls.subjects) {
      if (!s.match && !open.has(s.subject)) {
        tx.append({ ...EV, kind: 'shadow.diff', subject: s.subject, body: { class: 'a', subject: s.subject, since: loIso, detail: s.expected ? 'oracle-only' : 'db-only' } });
      } else if (s.match && open.has(s.subject)) tx.append({ ...EV, kind: 'shadow.clear', subject: s.subject, body: { class: 'a', subject: s.subject } });
    }
    const tick = parseTick(h.tickUnowned);
    if (tick) {
      const dep = classifyDepartures(tx, h, new Set(tick), new Set(h.dbUnowned ?? []));
      tx.cache('INSERT INTO cache_meta(key,value) VALUES (?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value', [`dep:${qs}`, JSON.stringify(dep)]);
    }
    tx.cache("UPDATE ingest_obs SET phase='assessed' WHERE obs=? AND scope=? AND phase='applied'", [h.obs, qs]);
    recordPair(tx, 'a', qs, true, loIso, wit(h.boot, h.mono0) ?? witness());
  }, { fence });
  if (r.skipped) return 'fenced';
  return stale ? 'stale' : 'published';
}

export function makeAssess(db) {
  return { pair: recordPair, preScan, afterScan, onScopes, mirror: mirrorHook, observation: (h) => observation(db, h) };
}

export function spoolScan(spool, g, at) {
  const out = { obs: 0, tmp: 0, drop: 0, skip: 0, overflow: 0, losses: [], drops: [], stale: false };
  let names = [];
  try { names = fs.readdirSync(spool); } catch (e) {
    if (e.code !== 'ENOENT') out.stale = true;
    return out;
  }
  for (const n of names) {
    let age = 0;
    try { age = ms(at) - fs.lstatSync(path.join(spool, n)).mtimeMs; } catch (e) { if (e.code !== 'ENOENT') out.stale = true; continue; }
    const m = n.match(/^(\d+)-.*\.(obs|tmp|drop)$/);
    if (/^skip\.\d{1,2}$/.test(n)) out.skip++;
    else if (n === 'overflow' || n === 'overflow.claimed') { out.overflow++; out.losses.push(n); } else if (m && m[2] === 'obs') out.obs++;
    else if (m && m[2] === 'drop') { out.drop++; out.drops.push({ n, gen: Number(m[1]) }); if (Number(m[1]) === g) out.losses.push(n); } else if (m || (n.startsWith('.') && n.includes('drop'))) {
      out.tmp++;
      if (age > 10 * MIN) out.stale = true;
    }
  }
  return out;
}

export function activeState(root, meta) {
  let text = null;
  try { text = fs.readFileSync(path.join(root, 'active'), 'utf8'); } catch { text = null; }
  if (meta.enabled !== '1') return text === null ? 'ok' : 'stray';
  if (text === null) return 'missing';
  return text === `${meta.generation} ${meta.lifecycle_seq}\n` ? 'ok' : 'mismatch';
}

function metaMap(q) {
  return Object.fromEntries(q.all('SELECT key, value FROM meta').map((r) => [r.key, r.value]));
}

function pairFresh(r, t, cur) {
  if (!r || r.ok !== 1 || !r.last_ok) return false;
  const age = ms(t) - ms(r.last_ok);
  const b = bound(r.scope);
  if (!(age >= 0 && age <= b)) return false;
  if (r.ok_boot !== cur.boot || !Number.isSafeInteger(r.ok_mono)) return false;
  const d = cur.mono - r.ok_mono;
  return d >= 0 && d <= b / 10;
}

function pairsOf(q, g, t, cur) {
  const have = new Map(q.all('SELECT * FROM assessment WHERE generation=?', [g]).map((r) => [r.scope, r]));
  return q.all("SELECT scope, class FROM roster WHERE state='required' ORDER BY scope").map((r) => {
    const a = have.get(r.scope);
    return { class: r.class, scope: r.scope, last_ok: a?.last_ok ?? null, fresh: pairFresh(a, t, cur), ok: a?.ok === 1 };
  });
}

export function status(db, at, spool) {
  const g = Number(dbq(db).get("SELECT value FROM meta WHERE key='generation'")?.value ?? 0);
  const sp = spoolScan(spool, g, at);
  const own = !db.isTransaction;
  if (own) db.exec('BEGIN');
  try { return statusRead(db, at, spool, sp); } finally { if (own) db.exec('COMMIT'); }
}

function statusRead(db, at, spool, scan) {
  const q = dbq(db);
  const root = path.dirname(spool);
  const meta = metaMap(q);
  const g = Number(meta.generation ?? 0);
  const dropNames = new Set(scan.drops.map((d) => d.n));
  const sp = { ...scan, losses: [...scan.losses.filter((n) => !dropNames.has(n)), ...scan.drops.filter((d) => d.gen === g).map((d) => d.n)] };
  const enabled = meta.enabled === '1';
  const cur = witness();
  const pairs = pairsOf(q, g, at, cur);
  const active = activeState(root, meta);
  const pending = q.all("SELECT subject, pending_since AS since FROM shadow_subjects ORDER BY pending_since, subject");
  const overdue = overdueRows(q, at);
  const open = q.all('SELECT class, subject, since, state FROM shadow_open ORDER BY class, subject');
  const gaps = q.all('SELECT scope, since, why FROM open_gaps ORDER BY scope');
  const dirty = Number(meta.roster_dirty ?? 0);
  const state = !enabled ? 'disabled' : meta.clock_start ? 'running' : 'awaiting-first-complete';
  let days = 0;
  if (state === 'running' && active === 'ok' && meta.roster_confirmed && !dirty && !open.some((r) => r.state === 'open') && !gaps.length
    && pairs.every((p) => p.fresh) && !overdue.length && !sp.losses.length && !sp.stale && meta.clean_since && ms(at) >= ms(meta.clean_since)) {
    days = Math.floor((ms(at) - ms(meta.clean_since)) / DAY);
  }
  const departures = {};
  const retired = new Set(q.all("SELECT scope FROM roster WHERE state='retired'").map((r) => r.scope));
  for (const r of q.all("SELECT key, value FROM cache_meta WHERE key LIKE 'dep:%'")) {
    if (retired.has(r.key.slice(4))) continue;
    for (const [k, v] of Object.entries(JSON.parse(r.value))) departures[k] = (departures[k] ?? 0) + v;
  }
  let holdsOff = false;
  try { holdsOff = fs.existsSync(path.join(resolveRoot().sources.holds, 'OFF')); } catch { holdsOff = false; }
  return {
    state, generation: g, clock_start: meta.clock_start ?? null, clean_since: meta.clean_since ?? null, roster_confirmed: meta.roster_confirmed ?? null,
    roster_dirty: dirty, open, gaps, roster: q.all('SELECT scope, class, state FROM roster ORDER BY scope'),
    clean_days: days, active, pairs: pairs.map(({ class: c, scope, last_ok, fresh }) => ({ class: c, scope, last_ok, fresh })),
    pending, pending_losses: sp.losses, departures, holds_off: holdsOff,
  };
}

export function evalClock(db) {
  const q = dbq(db);
  const check = (qq) => {
    const meta = metaMap(qq);
    if (meta.enabled !== '1' || meta.clock_start || !meta.roster_confirmed || Number(meta.roster_dirty ?? 0)) return false;
    const t = now();
    const g = Number(meta.generation);
    const pairs = pairsOf(qq, g, t, witness());
    return pairs.some((p) => p.scope.startsWith('queue:')) && pairs.every((p) => p.fresh)
      && !qq.get('SELECT 1 x FROM open_gaps LIMIT 1') && !overdueRows(qq, t).length;
  };
  if (!check(q)) return false;
  let wrote = false;
  transact(db, (tx) => {
    if (!check(tx)) return;
    const g = Number(metaOf(tx, 'generation'));
    tx.append({ ...EV, kind: 'shadow.clock-start', subject: 'shadow', ts: now(), body: { generation: g } });
    wrote = true;
  }, { lifecycle: true });
  return wrote;
}

const pct = (arr, p) => {
  const s = [...arr].sort((a, b) => a - b);
  return s[Math.max(0, Math.ceil((p / 100) * s.length) - 1)];
};

export function metrics(db, since) {
  const q = dbq(db);
  const at = now();
  const runs = q.all('SELECT * FROM ingest_runs WHERE started >= ? ORDER BY started', [since]);
  if (!runs.length) {
    return { runs: null, runs_inputs_incomplete: null, incremental: null, max_txn_ms: null, max_lock_ms: null, max_body_ms: null, max_commit_ms: null, max_busy_ms: null, drops: null, skips: null, stale_assessments: null, discards: null };
  }
  const out = { initial: {}, incremental: {} };
  let incomplete = 0;
  for (const r of runs) {
    const bucket = (out[r.kind] ??= {});
    let key = r.outcome;
    if (r.ended == null) {
      if (ms(at) - ms(r.started) <= 10 * MIN) continue;
      key = 'aborted';
    } else if (r.inputs_complete === 0) incomplete++;
    bucket[key] = (bucket[key] ?? 0) + 1;
  }
  const inc = runs.filter((r) => r.kind === 'incremental' && r.outcome === 'complete' && r.inputs_complete === 1 && (r.selected ?? 0) >= 1 && r.ms != null).map((r) => r.ms);
  const sum = (k) => runs.reduce((a, r) => a + (r[k] ?? 0), 0);
  const max = (k) => runs.reduce((a, r) => Math.max(a, r[k] ?? 0), 0);
  const split = new Map(q.all("SELECT key, value FROM cache_meta WHERE key LIKE 'txn:%'").map((r) => [r.key.slice(4), JSON.parse(r.value)]));
  const maxSplit = (k) => runs.reduce((a, r) => Math.max(a, split.get(r.run)?.[k] ?? 0), 0);
  const discards = {};
  for (const r of runs) for (const [k, v] of Object.entries(r.discarded ? JSON.parse(r.discarded) : {})) discards[k] = (discards[k] ?? 0) + v;
  return {
    runs: out,
    runs_inputs_incomplete: incomplete,
    incremental: inc.length ? { count: inc.length, p50_ms: pct(inc, 50), p95_ms: pct(inc, 95), max_ms: Math.max(...inc) } : null,
    max_txn_ms: max('max_txn_ms'),
    max_lock_ms: maxSplit('max_lock_ms'),
    max_body_ms: maxSplit('max_body_ms'),
    max_commit_ms: maxSplit('max_commit_ms'),
    max_busy_ms: max('busy_ms'),
    drops: sum('drops'),
    skips: sum('skips'),
    stale_assessments: sum('stale_assessments'),
    discards,
  };
}

export { REASONS };
