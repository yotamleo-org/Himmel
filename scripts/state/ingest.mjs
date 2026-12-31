import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { parseRepo, clean } from './reducers.mjs';
import { leakCheck, appendScannedRows } from './ledger.mjs';
import { closeListed } from './tree-rows.mjs';
import { spawnSync } from 'node:child_process';
import { fileURLToPath, pathToFileURL } from 'node:url';
import {
  transact, acquireLease, releaseLease, lockIngest, now, witness, seam, resolveRoot, checkSourceDir, openChecked, rowKey,
  hooks as dbHooks, StateDbError,
} from './db.mjs';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const O = fs.constants;
const KB = 1024;
const REC_MAX = 256 * KB;
const SNAP_MAX = 16 * KB * KB;
const ENTRY_FILE_MAX = 512 * KB;
const DAY = 86400000;
const CHUNK = KB * KB;
const PER_ENTRY_MS = 20000;
const KNOWN_STATES = ['live', 'idle', 'IDLE-HELD', 'parked', 'wrapped', 'unknown', 'none'];
const HOLD_KINDS = ['chain-order', 'gate', 'file-collision', 'operator', 'date', 'unspecified'];
const ISO_RE = /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z$/;
const KEY_RE = /^[A-Za-z][A-Za-z0-9]*-[0-9]+$/;
const WORKER_RE = /^[A-Za-z][A-Za-z0-9]*-[0-9]+\.json$/;
const ENTRY_RE = /^(\d+)-(\d+)-(\d+)-(\d+)-([0-9a-f]{8})\.obs$/;
const SKIP_RE = /^skip\.\d{1,2}$/;
const TOKEN_SKIP = /^[0-9a-f]{32}\n$/;
const TOKEN_OVERFLOW = /^[0-9a-f]{32} (-|\d{4}-\d\d-\d\dT[\d:.]+Z) \d{4}-\d\d-\d\dT[\d:.]+Z\n$/;
const SOURCE_SCOPES = { 'status-log': 'd', workers: 'b', 'holds-register': 'g' };

export const hooks = {
  orphan: path.join(HERE, '..', 'handover', 'chief-kit', 'orphan-pr-check.sh'),
  mirrorMid: () => {},
};

let mirrorState = null;
try { ({ mirrorState } = await import(pathToFileURL(path.join(HERE, '..', 'jira', 'src', 'mirror-cursor.ts')).href)); } catch { mirrorState = null; }

class Stop extends Error {}
class Fault extends Error {}

const sha = (b) => crypto.createHash('sha256').update(b).digest('hex');
const iso = (ms) => new Date(ms).toISOString();
const sleepSync = (ms) => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
const rmrf = (p) => fs.rmSync(p, { recursive: true, force: true });
const isDir = (p) => { try { return fs.lstatSync(p).isDirectory(); } catch { return false; } };
const exists = (p) => { try { fs.lstatSync(p); return true; } catch { return false; } };
const ticketOf = (branch) => branch.match(/[a-z][a-z0-9]*-[0-9]+/i)?.[0].toUpperCase() ?? null;
const later = (a, b) => (a == null ? b : b == null ? a : Date.parse(a) >= Date.parse(b) ? a : b);
const num = (v) => (typeof v === 'number' && Number.isSafeInteger(v) ? v : typeof v === 'string' && /^\d{1,12}$/.test(v) ? Number(v) : null);
const wit = (boot, mono) => (typeof boot === 'string' && boot && num(mono) !== null ? { boot, mono: num(mono) } : null);

function openNoFollow(p) {
  try { return fs.openSync(p, O.O_RDONLY | O.O_NOFOLLOW | O.O_NONBLOCK); } catch (e) {
    if (e.code === 'ENOENT') throw e;
    throw new Fault(`${path.basename(p)}: ${e.code}`);
  }
}

function checkedStat(fd, p) {
  const st = dbHooks.fstat(fd);
  if (!st.isFile()) throw new Fault(`${path.basename(p)} is not a regular file`);
  if (st.uid !== dbHooks.uid()) throw new Fault(`${path.basename(p)} is not owned by the uid`);
  return st;
}

function readFd(fd, size) {
  const buf = Buffer.alloc(size);
  let n = 0;
  while (n < size) {
    const r = fs.readSync(fd, buf, n, size - n, n);
    if (r === 0) break;
    n += r;
  }
  return buf.subarray(0, n);
}

function readSmall(p, max) {
  let fd;
  try { fd = openNoFollow(p); } catch (e) { if (e.code === 'ENOENT') return null; throw e; }
  try {
    const st = checkedStat(fd, p);
    if (st.size > max) return { over: true, size: st.size };
    return { bytes: readFd(fd, st.size), size: st.size, st };
  } finally { fs.closeSync(fd); }
}

function listDir(dir) {
  try { checkSourceDir(dir); } catch (e) {
    if (e.code === 'ENOENT') return null;
    throw new Fault(String(e.message));
  }
  try { return fs.readdirSync(dir, { withFileTypes: true }); } catch (e) { throw new Fault(`${path.basename(dir)}: ${e.code}`); }
}

function errLine(rootDir, code, scope, rc) {
  try {
    const fd = fs.openSync(path.join(rootDir, 'ingest.err'), O.O_WRONLY | O.O_CREAT | O.O_APPEND | O.O_NOFOLLOW, 0o600);
    try { fs.writeSync(fd, `${now()} ${code} ${scope} ${rc}\n`); } finally { fs.closeSync(fd); }
  } catch { }
}

function rotateErr(rootDir) {
  const p = path.join(rootDir, 'ingest.err');
  try {
    if (fs.lstatSync(p).size > 64 * KB) fs.renameSync(p, path.join(rootDir, 'ingest.err.1'));
  } catch { }
}

export function docScope(docArg) {
  if (typeof docArg !== 'string' || !docArg) return null;
  return `queue:${path.resolve(docArg)}`;
}

export function repoId(repoDir, env = process.env) {
  const git = (...args) => {
    const clean = Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith('GIT_')));
    const r = spawnSync('git', ['-C', repoDir, ...args], { encoding: 'utf8', env: clean, timeout: 5000 });
    return r.status === 0 ? r.stdout : '';
  };
  let id = env.GH_REPO ? parseRepo(env.GH_REPO) : null;
  if (!id && !env.GH_REPO) {
    const resolved = git('config', '--get-regexp', '^remote\\..*\\.gh-resolved$').split('\n').filter(Boolean).sort();
    if (resolved.length) {
      const [k, ...rest] = resolved[0].split(' ');
      const v = rest.join(' ').trim();
      const name = k.slice('remote.'.length, -'.gh-resolved'.length);
      id = v === 'base' ? parseRepo(git('config', '--get', `remote.${name}.url`)) : parseRepo(v);
    } else id = parseRepo(git('config', '--get', 'remote.origin.url'));
  }
  if (id) return id;
  let real = repoDir;
  try { real = fs.realpathSync(repoDir); } catch { }
  return `unknown:${sha(real).slice(0, 12)}`;
}

export function parseRecord(bytes) {
  const bad = { state: 'unknown', malformed: 1 };
  if (!bytes || bytes.length > REC_MAX) return bad;
  let v;
  try { v = JSON.parse(Buffer.from(bytes).toString('utf8')); } catch { return bad; }
  if (!v || typeof v !== 'object' || Array.isArray(v)) return bad;
  const out = { malformed: 0 };
  const s = v.state;
  if (s === undefined || s === null || s === false) out.state = 'none';
  else if (typeof s === 'string' && KNOWN_STATES.includes(s)) out.state = s;
  else { out.state = 'unknown'; out.raw_state = typeof s === 'string' ? s : JSON.stringify(s); }
  if (typeof v.leg === 'string') out.leg = v.leg;
  if (typeof v.doc === 'string') out.doc = v.doc;
  if (v.lock_seen === true || v.lock_seen === 1) out.lock_seen = 1;
  else if (v.lock_seen === false || v.lock_seen === 0) out.lock_seen = 0;
  if (Number.isSafeInteger(v.lock_gone_sweeps)) out.lock_gone_sweeps = v.lock_gone_sweeps;
  return out;
}

export function heldNames(out) {
  if (typeof out !== 'string') return null;
  const lines = out.split('\n');
  if (lines[lines.length - 1] === '') lines.pop();
  const names = [];
  for (const line of lines) {
    const f = line.split('\t');
    if (f.length !== 5) return null;
    if (f[1] !== '-' && f[2] !== '-' && f[3] !== '-') for (const n of f[3].split(',')) if (n && !names.includes(n)) names.push(n);
  }
  return names;
}

export function validatePrRows(text, meta) {
  const fail = (reason) => ({ complete: 0, reason, rows: [] });
  if (num(meta.read_ok) !== 1) return fail('read-failed');
  if (typeof meta.repo_id !== 'string' || !/^[^/:\s]+\/[^/\s]+$/.test(meta.repo_id)) return fail('unknown-repo');
  const lines = text === '' ? [] : text.replace(/\n$/, '').split('\n');
  const limit = num(meta.limit);
  if (num(meta.rows) !== lines.length) return fail('row-count');
  if (limit === null || lines.length >= limit) return fail('at-limit');
  const rows = [];
  const seen = new Set();
  for (const line of lines) {
    const f = line.split('\t');
    if (f.length !== 10) return fail('fields');
    const [n, branch, draft, author, cross, updated, failing, head, created] = f;
    if (!/^[1-9]\d{0,9}$/.test(n) || seen.has(n)) return fail('number');
    seen.add(n);
    if (!branch || !author) return fail('empty');
    if (!['true', 'false'].includes(draft) || !['true', 'false'].includes(cross)) return fail('bool');
    if (!ISO_RE.test(updated) || !ISO_RE.test(created) || !Number.isFinite(Date.parse(updated)) || !Number.isFinite(Date.parse(created))) return fail('time');
    if (!/^\d+$/.test(failing)) return fail('failing');
    if (head !== '' && !/^[0-9a-f]{40}$/.test(head)) return fail('head');
    rows.push({ number: Number(n), branch, isDraft: draft === 'true', author, isCrossRepository: cross === 'true', updatedAt: updated, failing: Number(failing), head, createdAt: created });
  }
  return { complete: 1, reason: null, rows };
}

export function readEntry(dir) {
  const st = dbHooks.lstat(dir);
  if (st.isSymbolicLink() || !st.isDirectory()) throw new Fault('entry is not a directory');
  if (st.uid !== dbHooks.uid()) throw new Fault('entry is not owned by the uid');
  const get = (name, max, required) => {
    const r = readSmall(path.join(dir, name), max);
    if (!r) { if (required) throw new Fault(`entry lacks ${name}`); return ''; }
    if (r.over) throw new Fault(`${name} is over ${max} bytes`);
    return r.bytes.toString('utf8');
  };
  let meta;
  try { meta = JSON.parse(get('meta.json', 64 * KB, true)); } catch (e) { throw new Fault(`meta: ${e.message}`); }
  if (!meta || typeof meta !== 'object' || Array.isArray(meta)) throw new Fault('meta is not an object');
  for (const k of ['generation', 'lo', 'hi']) if (num(meta[k]) === null) throw new Fault(`meta.${k}`);
  for (const k of ['obs', 'repo_id', 'repo_dir', 'boot']) if (typeof meta[k] !== 'string' || !meta[k]) throw new Fault(`meta.${k}`);
  meta.doc = typeof meta.doc === 'string' ? meta.doc : '';
  if (!['ok', 'absent', 'error', 'none'].includes(meta.doc_read)) throw new Fault('meta.doc_read');
  const toks = (t) => t.split(/\s+/).filter(Boolean);
  return {
    meta,
    prsTsv: get('prs.tsv', ENTRY_FILE_MAX, false),
    queueLine: get('queue.line', 16 * KB, false).replace(/\n$/, ''),
    ownerKeys: toks(get('owner_keys', 256 * KB, false)),
    cloudKeys: toks(get('cloud_keys', 256 * KB, false)),
    tickUnowned: toks(get('tick_unowned', 256 * KB, false)),
  };
}

function digestDir(dir) {
  const h = crypto.createHash('sha256');
  const walk = (d, rel) => {
    for (const e of fs.readdirSync(d, { withFileTypes: true }).sort((a, b) => (a.name < b.name ? -1 : 1))) {
      const p = path.join(d, e.name), r = path.join(rel, e.name);
      if (e.isDirectory()) walk(p, r);
      else h.update(`${r}\0${sha(fs.readFileSync(p))}\n`);
    }
  };
  walk(dir, '');
  return h.digest('hex');
}

function writeNew(p, data) {
  const fd = fs.openSync(p, O.O_WRONLY | O.O_CREAT | O.O_EXCL | O.O_NOFOLLOW, 0o600);
  try { fs.writeSync(fd, data); fs.fchmodSync(fd, 0o600); } finally { fs.closeSync(fd); }
}

function mkdir700(p) {
  fs.mkdirSync(p, { mode: 0o700 });
  fs.chmodSync(p, 0o700);
}

export function purge(root, meta, { waitMs = 30000 } = {}) {
  const rootDir = typeof root === 'string' ? root : root.root;
  const t0 = Date.now();
  while (lockIngest(rootDir) !== 'ok') {
    if (Date.now() - t0 >= waitMs) return { deferred: true, deleted: 0 };
    sleepSync(100);
  }
  const g = Number(meta.generation);
  const disabled = !meta.enabled || meta.enabled === '0';
  let deleted = 0;
  const dir = path.join(rootDir, 'spool');
  for (const name of fs.readdirSync(dir)) {
    const m = name.match(/^(\d+)-.*\.(obs|tmp|drop)$/);
    if (!m) continue;
    const gen = Number(m[1]);
    if (disabled ? gen <= g : gen < g) { rmrf(path.join(dir, name)); deleted++; }
  }
  return { deferred: false, deleted };
}

function lockSpool(rootDir) {
  const p = path.join(rootDir, 'spool.lock');
  let fd;
  try { fd = fs.openSync(p, O.O_RDWR | O.O_CREAT | O.O_EXCL | O.O_NOFOLLOW, 0o600); fs.fchmodSync(fd, 0o600); } catch (e) {
    if (e.code !== 'EEXIST') throw new StateDbError('containment', `${p}: ${e.code}`);
    fd = fs.openSync(p, O.O_RDWR | O.O_NOFOLLOW);
  }
  const r = spawnSync('flock', ['-w', '1', '-E', '75', '3'], { stdio: ['ignore', 'ignore', 'ignore', fd] });
  if (r.status === 0) return fd;
  fs.closeSync(fd);
  return null;
}

function writeToken(p, line) {
  const fd = fs.openSync(p, O.O_WRONLY | O.O_TRUNC | O.O_NOFOLLOW);
  try { fs.writeSync(fd, line); fs.fsyncSync(fd); } finally { fs.closeSync(fd); }
}

function parseLine(buf, offset, slg) {
  const text = buf.toString('utf8');
  const subject = `se:${slg}:${offset}`;
  if (text.trim() === '') return { skip: true };
  let row;
  try { row = JSON.parse(text); } catch { return { diff: { subject, detail: 'unparsed' } }; }
  if (!row || typeof row !== 'object' || Array.isArray(row)) return { diff: { subject, detail: 'unparsed' } };
  if (row.event === 'merge') return { merge: row };
  if (row.result !== 'moved' || (row.event !== 'hold' && row.event !== 'hold-release')) return { skip: true };
  const isHold = row.event === 'hold';
  const key = typeof row.key === 'string' && KEY_RE.test(row.key) ? row.key.toUpperCase() : null;
  const ts = typeof row.ts === 'string' && ISO_RE.test(row.ts) && Number.isFinite(Date.parse(row.ts)) ? row.ts : null;
  if (!key || !ts) return { diff: { subject, detail: 'invalid-row' } };
  const line_sha = sha(buf);
  if (!isHold) return { release: { key, ts, line_sha, actor: typeof row.owner === 'string' && row.owner ? row.owner : 'ticket-hold' } };
  const owner = typeof row.owner === 'string' ? row.owner.trim() : '';
  const reason = typeof row.reason === 'string' ? row.reason.trim() : '';
  if (!owner || !reason) return { diff: { subject, detail: 'invalid-row' } };
  const flags = [];
  const body = { ticket: key, reason, owner, set_at: ts, line_sha };
  if (row.kind === undefined) body.kind = 'unspecified';
  else if (typeof row.kind === 'string' && HOLD_KINDS.includes(row.kind)) body.kind = row.kind;
  else { body.kind = 'unspecified'; flags.push('kind-invalid'); }
  if (row.on !== undefined) { if (typeof row.on === 'string' && /^[A-Z][A-Z0-9]*-[0-9]+$/.test(row.on)) body.on = row.on; else flags.push('on-invalid'); }
  if (row.thread !== undefined) { if (typeof row.thread === 'string' && /^[A-Za-z0-9][A-Za-z0-9:_.-]{0,95}$/.test(row.thread)) body.thread = row.thread; else flags.push('thread-invalid'); }
  let until = null;
  if (row.until !== undefined) {
    const d = typeof row.until === 'string' && /^\d{4}-\d\d-\d\d$/.test(row.until) ? Date.parse(`${row.until}T00:00:00Z`) : NaN;
    if (Number.isFinite(d) && iso(d).startsWith(row.until)) until = row.until;
    else flags.push('until-invalid');
  }
  if (until) { body.until_date = until; body.review_by = `${until}T23:59:59Z`; body.review_synthetic = 0; } else {
    body.review_by = iso(Date.parse(ts) + 7 * DAY).replace(/\.\d+Z$/, 'Z');
    body.review_synthetic = 1;
    flags.push('review-synthetic');
  }
  if (flags.length) body.flags = flags;
  return { hold: { key, ts, body, actor: owner } };
}

const EV = { actor: 'himmel-state', actor_role: 'ingest', trust: 'claim' };

export const SLICE_RE = /^[A-Za-z0-9][A-Za-z0-9._-]{0,31}$/;

function screenedMerges(root, events, diffs) {
  try {
    leakCheck(root, events.map((e) => JSON.stringify(e)).join('\n'));
    return events;
  } catch (e) {
    if (!diffs || e.code !== 'secret-found') throw e;
    if (events.length === 1) {
      diffs.push({ subject: events[0].source_key, detail: 'merge-secret' });
      return [];
    }
    const mid = Math.floor(events.length / 2);
    return screenedMerges(root, events.slice(0, mid), diffs).concat(screenedMerges(root, events.slice(mid), diffs));
  }
}

function mergeEvents(rows, slg, diffs) {
  const history = slg === null;
  const repositories = new Map(), selected = new Map();
  let primary;
  for (const { merge: m, offset, line, prior } of rows) {
    if (!m || typeof m.key !== 'string' || !KEY_RE.test(m.key) || m.key.length > 1024 ||
        !(num(m.pr) > 0) || typeof m.head !== 'string' || !/^[0-9a-f]{7,64}$/i.test(m.head)) continue;
    const ticket = m.key.toUpperCase(), number = num(m.pr), head = m.head.toLowerCase();
    const id = [ticket, number, head].join(':');
    const intent = m.stage === 'pre-merge';
    const pending = intent || m.stage === 'pre-jira';
    if (pending ? m.result !== 'pending' : !['moved', 'miss', 'deferred', 'noop', 'skip'].includes(m.result)) continue;
    if (!intent && !['yes', 'no'].includes(m.contract)) continue;
    const explicit = parseRepo(m.repo);
    if (m.repo !== undefined && (!explicit || explicit.length > 1024)) {
      if (history) throw new StateDbError('bad-body', 'invalid repository for ' + ticket + ' PR #' + number);
      if (!prior) diffs.push({ subject: 'se:' + slg + ':' + offset, detail: 'merge-invalid-repo' });
      continue;
    }
    if (explicit) repositories.set(id, repositories.has(id) && repositories.get(id) !== explicit ? false : explicit);
    if (prior || (intent && (!history || !['yes', 'no'].includes(m.contract)))) continue;
    const known = explicit ?? repositories.get(id);
    const repo = known ?? (primary ??= repoId(dbHooks.checkout()));
    if (!parseRepo(repo) || repo.length > 1024) {
      if (history) throw new StateDbError('bad-body', 'cannot resolve the repository of ' + ticket + ' PR #' + number);
      diffs.push({ subject: 'se:' + slg + ':' + offset, detail: known === false ? 'merge-ambiguous' : 'merge-invalid-repo' });
      continue;
    }
    const key = repo + ':' + id;
    if (selected.has(key) && (intent || !selected.get(key).intent)) continue;
    const body = { ticket, number, repo, sha: head, contract: m.contract };
    if (!known) body.repo_inferred = true;
    if (typeof m.slice === 'string' && SLICE_RE.test(m.slice)) body.slice = m.slice;
    if (m.contract === 'no') {
      const text = typeof m.remaining_text === 'string' ? m.remaining_text.replace(/[\s\u0000-\u001f\u007f]+/g, ' ').trim() : '';
      const kind = typeof m.remainder === 'string' && /^[a-z_-]{1,32}$/i.test(m.remainder) ? m.remainder : 'remaining';
      const chars = [...text];
      if (!chars.length) body.remaining = kind + ': text not recorded on the merge row; read PR #' + number;
      else body.remaining = chars.length < 10 ? text + ' (see PR #' + number + ')' : chars.slice(0, 500).join('');
    }
    const source_key = history ? 'bf:' + sha(line) : 'se:' + slg + ':' + offset;
    const event = { ...EV, kind: 'merge.recorded', subject: ticket, source: 'status-log', source_key, body };
    if (typeof m.ts === 'string' && ISO_RE.test(m.ts) && Number.isFinite(Date.parse(m.ts))) event.ts = m.ts;
    selected.set(key, { intent, event });
  }
  const events = Array.from(selected.values(), (v) => v.event);
  return events.length ? screenedMerges(resolveRoot(), events, diffs) : [];
}

export function mergeHistory(file) {
  const filter = path.join(HERE, '..', 'lib', 'merge-rows-effective.py');
  const r = spawnSync('python3', ['-I', filter, file], { encoding: 'utf8', maxBuffer: 512 * KB * KB });
  if (r.stderr) process.stderr.write(r.stderr);
  if (r.status !== 0) throw new StateDbError('bad-call', 'cannot read merge history');
  const rows = [];
  for (const line of r.stdout.split('\n')) {
    let merge;
    try { merge = JSON.parse(line); } catch { continue; }
    if (merge?.event === 'merge') rows.push({ merge, line });
  }
  return { events: mergeEvents(rows, null), incomplete: !!r.stderr };
}

function statusEvents(rows, slg, rebase, schema) {
  const events = [], diffs = [];
  for (const r of rows) {
    if (r.diff) { diffs.push(r.diff); continue; }
    const rb = rebase ? { rebase: true } : {};
    if (r.hold) events.push({ ...EV, actor: r.hold.actor, kind: 'ticket.held', subject: r.hold.key, ts: r.hold.ts, source: 'status-log', source_key: `se:${slg}:${r.offset}`, body: { ...r.hold.body, ...rb } });
    else if (r.release) events.push({ ...EV, actor: r.release.actor, kind: 'ticket.hold-released', subject: r.release.key, ts: r.release.ts, source: 'status-log', source_key: `se:${slg}:${r.offset}`, body: { ticket: r.release.key, line_sha: r.release.line_sha, ...rb } });
  }
  if (schema >= 3) {
    for (const event of mergeEvents(rows, slg, diffs)) events.push(event);
  }
  return { events, diffs };
}

const MERGED_FLOOR = '2026-12-30T21:08:00Z';
const MERGED_LIMIT = 100;

/** The tickets a pull request is about: the [KEY]s right after `type(scope):`, not a key mentioned later. */
export function titleTickets(title) {
  const run = String(title ?? '').match(/^\s*(?:revert\s+"?)*(?:[\w-]+(?:\([^)]*\))?!?:\s*)?((?:\[[A-Za-z][A-Za-z0-9]*-[0-9]+\]\s*)+)/i)?.[1] ?? '';
  return new Set(Array.from(run.matchAll(/\[([^\]]+)\]/g), (m) => m[1].toUpperCase()));
}

/** A merge completes its ticket unless the pull request says that a part is left. */
export function completesTicket(pr, ticket) {
  const text = `${pr.title ?? ''}\n${pr.body ?? ''}`;
  return titleTickets(pr.title).has(ticket) && !/^\s*revert\b/i.test(pr.title)
    && !/^[^\w\n]*completes[- ]ticket[^\w\n:]*:[^\w\n]*no\b/im.test(text)
    && (/^[^\w\n]*completes[- ]ticket[^\w\n:]*:[^\w\n]*yes\b/im.test(text) || !/^[^\w\n]*remaining[^\w\n:]*(?::|$)\W*(?!(?:none|nothing)(?: here| left)?\s*(?:[^\w\s]|$)(?!.*\b(?:but|except)\b))\w/im.test(text))
    && !new RegExp(`\\bpart\\s+of\\W+${ticket}\\b`, 'i').test(text);
}

/** Sets the ticket of each new merge right. What Jira refuses or cannot answer stays in `todo` for the next run. */
function settleTickets(run, repo, todo, save, list) {
  const started = Date.now();
  const jira = (...args) => {
    const r = run(process.execPath, [process.env.STATE_FEED_JIRA || path.join(HERE, '..', 'jira', 'dist', 'index.js'), ...args]);
    if (r.status !== 0 && !(args[0] === 'transition' && r.status === 3)) throw Object.assign(new Error(r.why), { refused: r.status === 4 });
    return r.out;
  };
  if (list.status !== 0) throw new StateDbError('bad-call', 'GitHub gave no list of open pull requests: ' + list.why);
  const open = new Set(JSON.parse(list.out).flatMap((pr) => [...titleTickets(pr.title)]));
  const settled = (ticket) => { delete todo[ticket]; save(); };
  for (const [ticket, merge] of Object.entries(todo)) {
    if (Date.now() - started > 40000) break;
    if (open.has(ticket)) continue;
    try {
      if (!merge.closed) {
        const { status, issuetype, labels } = JSON.parse(jira('get', ticket, '--json')).fields;
        const done = status.statusCategory.key === 'done';
        if ((done && !merge.closing) || issuetype.name === 'Epic' || labels.some((l) => l.startsWith('operator'))) { settled(ticket); continue; }
        if (!merge.completes) {
          const swept = run('bash', [process.env.STATE_FEED_TICKET_STATUS || path.join(HERE, '..', 'handover', 'chief-kit', 'worker-jira-status.sh'), ticket, '--event', 'sweep', '--repo', repo]);
          if (swept.status !== 0 || /^WARN /m.test(swept.err)) throw new Error(swept.why);
          settled(ticket);
          continue;
        }
        merge.closing = true;
        save();
        if (!done) jira('transition', ticket, 'Done', '--no-version');
        merge.closed = true;
        save();
      }
      const line = `Done with PR #${merge.number}.`;
      if (!merge.wrote || !jira('comments', ticket).includes(line)) {
        merge.wrote = true;
        save();
        jira('comment', ticket, line);
      }
      settled(ticket);
    } catch (e) {
      if (e.refused && !merge.closed) delete merge.closing;
      delete todo[ticket];
      todo[ticket] = merge;
      save();
      console.error(`WARN state-feed: ${ticket} is not settled after PR #${merge.number}, the next run tries again: ${e.message}`);
    }
  }
}

export function importGithubMerges(db, repoDir, cursorFile) {
  const meta = Object.fromEntries(db.prepare('SELECT key, value FROM meta').all().map((r) => [r.key, r.value]));
  if (meta.enabled !== '1' || Number(meta.schema_version) < 3) return 0;
  const repo = repoId(repoDir);
  if (!parseRepo(repo)) throw new StateDbError('bad-call', 'no GitHub repository for ' + repoDir);
  let cursors = {};
  try { cursors = JSON.parse(fs.readFileSync(cursorFile, 'utf8')) ?? {}; } catch (e) { if (e.code !== 'ENOENT' && e.name !== 'SyntaxError') throw e; }
  const cursor = cursors[repo] ?? {};
  const at = (s) => (typeof s === 'string' && ISO_RE.test(s) ? Date.parse(s) : NaN);
  const stamp = (ms) => new Date(ms).toISOString().replace(/\.\d+Z$/, 'Z');
  const started = Date.now();
  const since = at(cursor.since) || Date.parse(MERGED_FLOOR);
  const until = at(cursor.until) || null;
  const range = until ? `${stamp(since)}..${stamp(until)}` : `>=${stamp(since)}`;
  const gh = process.env.STATE_FEED_GH_READ || path.join(HERE, '..', 'lib', 'gh-read.sh');
  const run = (cmd, args) => {
    const r = spawnSync(cmd, args, { cwd: repoDir, encoding: 'utf8', timeout: 45000, maxBuffer: 8 * KB * KB, env: { ...process.env, GH_READ_NO_MAIN_FALLBACK: '1' } });
    return { status: r.status, out: r.stdout, err: r.stderr, why: String(r.stderr || r.error?.message || '').trim().split('\n').pop() || `exit ${r.status}` };
  };
  const project = process.env.WORKER_SESSION_JIRA_STATUS === '0' ? '' : process.env.JIRA_PROJECT_KEY;
  const openList = project && run(gh, ['pr', 'list', '--repo', repo, '--state', 'open', '--limit', '1000', '--json', 'title']);
  const r = run(gh, ['pr', 'list', '--repo', repo, '--state', 'merged', '--search', `merged:${range}`,
    '--limit', String(MERGED_LIMIT), '--json', 'number,title,body,mergeCommit,mergedAt,headRefName,headRefOid,isCrossRepository']);
  let prs = null;
  try { if (r.status === 0) prs = JSON.parse(r.out); } catch { }
  if (!Array.isArray(prs)) throw new StateDbError('bad-call', 'GitHub gave no list of merged pull requests: ' + r.why);
  const save = () => {
    fs.writeFileSync(`${cursorFile}.tmp`, JSON.stringify(cursors) + '\n', { mode: 0o600 });
    fs.renameSync(`${cursorFile}.tmp`, cursorFile);
  };
  cursors[repo] = cursor;
  cursor.settle_from ??= stamp(started);
  cursor.todo ??= {};
  const known = db.prepare('SELECT 1 x FROM merges WHERE repo=? AND number=?');
  const fresh = prs.filter((p) => at(p?.mergedAt) >= at(cursor.settle_from) && !known.get(repo, p.number)).sort((a, b) => at(a.mergedAt) - at(b.mergedAt));
  for (const pr of project ? fresh : []) {
    for (const ticket of titleTickets(pr.title)) if (ticket.startsWith(`${project}-`) && !(cursor.todo[ticket]?.at > pr.mergedAt)) cursor.todo[ticket] = { number: pr.number, at: pr.mergedAt, completes: completesTicket(pr, ticket) };
  }
  save();
  const { ids } = transact(db, (tx) => {
    for (const pr of prs) {
      const number = pr?.number, sha = String(pr?.mergeCommit?.oid ?? '').toLowerCase();
      if (!(Number.isInteger(number) && number > 0) || !/^[0-9a-f]{40}$/.test(sha)) continue;
      if (tx.get('SELECT 1 x FROM merges WHERE repo=? AND number=?', [repo, number])) continue;
      const keys = new Set(Array.from(String(pr.title ?? '').matchAll(/\[([A-Za-z][A-Za-z0-9]*-[0-9]+)\]/g), (m) => m[1].toUpperCase()));
      for (const ticket of keys) {
        const event = { ...EV, kind: 'merge.recorded', subject: ticket, source: 'github', source_key: `gh:${repo}#${number}:${ticket}`,
          body: { repo, number, ticket, sha, ...(completesTicket(pr, ticket) ? { contract: 'yes' } : { contract: 'no', remaining: `PR #${number} does not complete the ticket` }) } };
        if (at(pr.mergedAt)) event.ts = pr.mergedAt;
        tx.append(event);
      }
    }
  }, { rows: true });
  Object.assign(cursor, prs.length >= MERGED_LIMIT
    ? { since: stamp(since), until: stamp(since + Math.max(1000, Math.floor(((until ?? started) - since) / 2))) }
    : { since: stamp(until ?? Math.max(since, started - 3600000)), until: undefined });
  save();
  try { closeListed(repoDir, prs); }
  catch (e) { process.stderr.write(`tree-rows: merged pull requests closed no rows: ${e.message}\n`); }
  if (project && !until && !cursor.until && Object.keys(cursor.todo).length) settleTickets(run, repo, cursor.todo, save, openList);
  return ids.length;
}

const PULL_SLICES = 16;
const PULL_SLICE_MS = DAY / PULL_SLICES;
const PULL_MAX_OPEN_PAGES = 20;
const PULL_MAX_SLICE_PAGES = 10;
const PULL_LOOKUP_BATCH = 50;
const PULL_OPEN_FIELDS = 'totalCount pageInfo{hasNextPage endCursor}nodes{number title isDraft headRefOid mergeable commits(last:1){nodes{commit{oid statusCheckRollup{state}}}}}';
const PULL_QUERY = [
  `query($owner:String!,$name:String!,${Array.from({ length: PULL_SLICES }, (_, i) => `$m${i}:String!`).join(',')}){`,
  'repository(owner:$owner,name:$name){',
  `open:pullRequests(states:OPEN,first:100,orderBy:{field:CREATED_AT,direction:DESC}){${PULL_OPEN_FIELDS}}`,
  `openOld:pullRequests(states:OPEN,first:100,orderBy:{field:CREATED_AT,direction:ASC}){${PULL_OPEN_FIELDS}}`,
  'recentMerged:pullRequests(states:MERGED,first:100,orderBy:{field:UPDATED_AT,direction:DESC}){nodes{number title headRefOid mergedAt}}',
  'recentClosed:pullRequests(states:CLOSED,first:50,orderBy:{field:UPDATED_AT,direction:DESC}){nodes{number}}',
  '}',
  Array.from({ length: PULL_SLICES }, (_, i) => `m${i}:search(query:$m${i},type:ISSUE,first:100){pageInfo{hasNextPage endCursor}nodes{... on PullRequest{number title headRefOid mergedAt}}}`).join(''),
  '}',
].join('');
const PULL_OPEN_PAGE_QUERY = `query($owner:String!,$name:String!,$after:String!){repository(owner:$owner,name:$name){open:pullRequests(states:OPEN,first:100,after:$after,orderBy:{field:CREATED_AT,direction:DESC}){${PULL_OPEN_FIELDS}}}}`;
const PULL_MERGED_PAGE_QUERY = 'query($q:String!,$after:String!){search(query:$q,type:ISSUE,first:100,after:$after){pageInfo{hasNextPage endCursor}nodes{... on PullRequest{number title headRefOid mergedAt}}}}';

const PULL_ROLLUP = { SUCCESS: 'passed', FAILURE: 'failed', ERROR: 'failed', PENDING: 'running', EXPECTED: 'running' };
const PULL_MERGEABLE = new Set(['MERGEABLE', 'CONFLICTING', 'UNKNOWN']);
const PULL_FIELDS = ['repo', 'number', 'ticket', 'head', 'step', 'since', 'waits_for', 'hold_reason', 'checks', 'conflict', 'queued', 'merged_at'];

function pullTickets(title) {
  const head = [...titleTickets(title)];
  if (head.length) return head;
  return [...new Set(Array.from(String(title ?? '').matchAll(/\[([A-Za-z][A-Za-z0-9]*-[0-9]+)\]/g), (m) => m[1].toUpperCase()))];
}

function isQueuedHead(queueDir, number, head) {
  if (!queueDir) return false;
  let fd;
  try { fd = fs.openSync(path.join(queueDir, String(number)), O.O_RDONLY | O.O_NOFOLLOW | O.O_NONBLOCK); } catch { return false; }
  try {
    const st = dbHooks.fstat(fd);
    if (!st.isFile() || st.size > 256) return false;
    const text = readFd(fd, st.size).toString('utf8');
    return text.replace(/\r?\n$/, '') === head;
  } catch { return false; } finally { fs.closeSync(fd); }
}

function parseOpenNode(p) {
  if (!p || typeof p !== 'object') return null;
  const number = p.number;
  const head = typeof p.headRefOid === 'string' ? p.headRefOid.toLowerCase() : '';
  if (!Number.isSafeInteger(number) || number < 1) return null;
  if (!/^[0-9a-f]{40}$/.test(head)) return null;
  if (typeof p.title !== 'string' || typeof p.isDraft !== 'boolean') return null;
  if (!PULL_MERGEABLE.has(p.mergeable)) return null;
  if (!p.commits || !Array.isArray(p.commits.nodes) || p.commits.nodes.length !== 1) return null;
  const commit = p.commits.nodes[0]?.commit;
  if (!commit || typeof commit !== 'object') return null;
  if (commit.oid !== undefined && String(commit.oid).toLowerCase() !== head) return null;
  const rollup = commit.statusCheckRollup;
  let checks;
  if (rollup === null) {
    checks = 'none';
  } else if (rollup && typeof rollup === 'object' && Object.hasOwn(PULL_ROLLUP, rollup.state)) {
    checks = PULL_ROLLUP[rollup.state];
  } else {
    return null;
  }
  return { number, title: p.title, isDraft: p.isDraft, head, mergeable: p.mergeable, checks };
}

function parseMergedNode(p) {
  if (!p || typeof p !== 'object') return null;
  const number = p.number;
  const head = typeof p.headRefOid === 'string' ? p.headRefOid.toLowerCase() : '';
  const mergedAt = typeof p.mergedAt === 'string' && ISO_RE.test(p.mergedAt) ? p.mergedAt : '';
  const mergedMs = mergedAt ? Date.parse(mergedAt) : NaN;
  if (!Number.isSafeInteger(number) || number < 1 || !/^[0-9a-f]{40}$/.test(head) || typeof p.title !== 'string' || !Number.isFinite(mergedMs)) return null;
  return { number, title: p.title, head, mergedAt, mergedMs };
}

function runPullGraphql(gh, repoDir, env, args) {
  const r = spawnSync(gh, args, { cwd: repoDir, encoding: 'utf8', timeout: 45000, maxBuffer: 16 * KB * KB, env: { ...env, GH_READ_NO_MAIN_FALLBACK: '1' } });
  const why = String(r.stderr || r.error?.message || '').trim().split('\n').pop() || `exit ${r.status}`;
  if (r.status !== 0) throw new StateDbError('bad-call', 'GitHub gave no pull request status: ' + why);
  let resp;
  try { resp = JSON.parse(r.stdout); } catch { resp = null; }
  if (!resp || typeof resp !== 'object' || Array.isArray(resp) || (Array.isArray(resp.errors) && resp.errors.length > 0)) {
    throw new StateDbError('bad-call', 'GitHub gave a partial or invalid pull request status');
  }
  return resp;
}

function addOpenNodes(openMap, nodes) {
  const seen = new Set();
  for (const rawNode of nodes) {
    const node = parseOpenNode(rawNode);
    if (!node || seen.has(node.number)) return false;
    seen.add(node.number);
    if (!openMap.has(node.number)) openMap.set(node.number, node);
  }
  return true;
}

function addMergedNode(mergedMap, mergedOlder, rawNode, cutoffMs) {
  const node = parseMergedNode(rawNode);
  if (!node) return false;
  if (node.mergedMs < cutoffMs) mergedOlder.add(node.number);
  else if (!mergedMap.has(node.number)) mergedMap.set(node.number, node);
  return true;
}

function parsePullAnswer(resp, cutoffMs) {
  const repoObj = resp.data?.repository;
  const openConn = repoObj?.open;
  const openOldConn = repoObj?.openOld;
  const recentMergedConn = repoObj?.recentMerged;
  const recentClosedConn = repoObj?.recentClosed;
  if (!openConn || typeof openConn !== 'object' || !Array.isArray(openConn.nodes) || typeof openConn.pageInfo?.hasNextPage !== 'boolean') return null;
  if (!Number.isSafeInteger(openConn.totalCount) || openConn.totalCount < 0) return null;
  if (!openOldConn || typeof openOldConn !== 'object' || !Array.isArray(openOldConn.nodes)) return null;
  if (!recentMergedConn || typeof recentMergedConn !== 'object' || !Array.isArray(recentMergedConn.nodes)) return null;
  if (!recentClosedConn || typeof recentClosedConn !== 'object' || !Array.isArray(recentClosedConn.nodes)) return null;
  const openMap = new Map();
  if (!addOpenNodes(openMap, openConn.nodes) || !addOpenNodes(openMap, openOldConn.nodes)) return null;
  let openMore = null;
  if (!openConn.pageInfo.hasNextPage) {
    if (openMap.size < openConn.totalCount) return null;
  } else if (openMap.size < openConn.totalCount) {
    openMore = { cursor: openConn.pageInfo.endCursor, minTotal: openConn.totalCount };
  }
  const mergedMap = new Map();
  const mergedOlder = new Set();
  for (const rawNode of recentMergedConn.nodes) if (!addMergedNode(mergedMap, mergedOlder, rawNode, cutoffMs)) return null;
  const sliceMore = [];
  for (let i = 0; i < PULL_SLICES; i++) {
    const slice = resp.data?.[`m${i}`];
    if (!slice || typeof slice !== 'object' || !Array.isArray(slice.nodes) || typeof slice.pageInfo?.hasNextPage !== 'boolean') return null;
    for (const rawNode of slice.nodes) if (!addMergedNode(mergedMap, mergedOlder, rawNode, cutoffMs)) return null;
    if (slice.pageInfo.hasNextPage) sliceMore.push({ index: i, cursor: slice.pageInfo.endCursor });
  }
  const recentClosed = new Set();
  for (const rawNode of recentClosedConn.nodes) {
    if (!rawNode || typeof rawNode !== 'object' || !Number.isSafeInteger(rawNode.number) || rawNode.number < 1) return null;
    recentClosed.add(rawNode.number);
  }
  return { openMap, mergedMap, mergedOlder, recentClosed, openMore, sliceMore, stillOpen: new Set() };
}

function paginateOpenPulls(gh, repoDir, env, owner, name, parsed) {
  if (!parsed.openMore) return;
  let { cursor, minTotal } = parsed.openMore;
  let hasNext = true;
  for (let page = 0; page < PULL_MAX_OPEN_PAGES && hasNext; page++) {
    if (typeof cursor !== 'string' || !cursor) throw new StateDbError('bad-call', 'GitHub gave a partial or invalid pull request status');
    const resp = runPullGraphql(gh, repoDir, env, [
      'api', 'graphql', '-f', `query=${PULL_OPEN_PAGE_QUERY}`, '-f', `owner=${owner}`, '-f', `name=${name}`, '-f', `after=${cursor}`,
    ]);
    const conn = resp.data?.repository?.open;
    if (!conn || typeof conn !== 'object' || !Array.isArray(conn.nodes) || typeof conn.pageInfo?.hasNextPage !== 'boolean'
      || !Number.isSafeInteger(conn.totalCount) || conn.totalCount < 0 || !addOpenNodes(parsed.openMap, conn.nodes)) {
      throw new StateDbError('bad-call', 'GitHub gave a partial or invalid pull request status');
    }
    minTotal = Math.min(minTotal, conn.totalCount);
    hasNext = conn.pageInfo.hasNextPage;
    cursor = conn.pageInfo.endCursor;
  }
  if (hasNext || parsed.openMap.size < minTotal) throw new StateDbError('bad-call', 'GitHub gave a partial or invalid pull request status');
}

function paginateMergedSlices(gh, repoDir, env, sliceQueries, cutoffMs, parsed) {
  for (const item of parsed.sliceMore) {
    let cursor = item.cursor;
    let hasNext = true;
    for (let page = 0; page < PULL_MAX_SLICE_PAGES && hasNext; page++) {
      if (typeof cursor !== 'string' || !cursor) throw new StateDbError('bad-call', 'GitHub gave a partial or invalid pull request status');
      const resp = runPullGraphql(gh, repoDir, env, [
        'api', 'graphql', '-f', `query=${PULL_MERGED_PAGE_QUERY}`, '-f', `q=${sliceQueries[item.index]}`, '-f', `after=${cursor}`,
      ]);
      const search = resp.data?.search;
      if (!search || typeof search !== 'object' || !Array.isArray(search.nodes) || typeof search.pageInfo?.hasNextPage !== 'boolean') {
        throw new StateDbError('bad-call', 'GitHub gave a partial or invalid pull request status');
      }
      for (const rawNode of search.nodes) {
        if (!addMergedNode(parsed.mergedMap, parsed.mergedOlder, rawNode, cutoffMs)) {
          throw new StateDbError('bad-call', 'GitHub gave a partial or invalid pull request status');
        }
      }
      hasNext = search.pageInfo.hasNextPage;
      cursor = search.pageInfo.endCursor;
    }
    if (hasNext) throw new StateDbError('bad-call', 'GitHub gave a partial or invalid pull request status');
  }
}

function resolveMissingPulls(db, gh, repoDir, env, repo, owner, name, cutoffMs, parsed) {
  const knownMerged = new Set([
    ...db.prepare('SELECT number FROM merges WHERE lower(repo) = ?').all(repo).map((r) => r.number),
    ...db.prepare("SELECT number FROM prs WHERE lower(repo) = ? AND gh_state = 'merged'").all(repo).map((r) => r.number),
  ]);
  const openNums = db.prepare("SELECT json_extract(body, '$.number') AS number FROM rows WHERE type = 'pull' AND state = 'open' AND json_extract(body, '$.repo') = ?")
    .all(repo)
    .map((r) => r.number)
    .filter((n) => Number.isSafeInteger(n) && n > 0 && !parsed.openMap.has(n) && !parsed.mergedMap.has(n)
      && !parsed.mergedOlder.has(n) && !parsed.recentClosed.has(n) && !knownMerged.has(n));
  for (let i = 0; i < openNums.length; i += PULL_LOOKUP_BATCH) {
    const batch = openNums.slice(i, i + PULL_LOOKUP_BATCH);
    const fields = batch.map((n, j) => `p${j}:pullRequest(number:${n}){number state title headRefOid mergedAt}`).join('');
    const query = `query($owner:String!,$name:String!){repository(owner:$owner,name:$name){${fields}}}`;
    const resp = runPullGraphql(gh, repoDir, env, ['api', 'graphql', '-f', `query=${query}`, '-f', `owner=${owner}`, '-f', `name=${name}`]);
    const repoObj = resp.data?.repository;
    if (!repoObj || typeof repoObj !== 'object') throw new StateDbError('bad-call', 'GitHub gave a partial or invalid pull request status');
    for (let j = 0; j < batch.length; j++) {
      const n = batch[j];
      if (!Object.hasOwn(repoObj, `p${j}`)) throw new StateDbError('bad-call', 'GitHub gave a partial or invalid pull request status');
      const pr = repoObj[`p${j}`];
      if (pr === null) { parsed.recentClosed.add(n); continue; }
      if (!pr || typeof pr !== 'object') throw new StateDbError('bad-call', 'GitHub gave a partial or invalid pull request status');
      if (pr.state === 'MERGED') {
        if (!addMergedNode(parsed.mergedMap, parsed.mergedOlder, { ...pr, number: n }, cutoffMs)) {
          throw new StateDbError('bad-call', 'GitHub gave a partial or invalid pull request status');
        }
      } else if (pr.state === 'CLOSED') {
        parsed.recentClosed.add(n);
      } else if (pr.state === 'OPEN') {
        parsed.stillOpen.add(n);
      } else {
        throw new StateDbError('bad-call', 'GitHub gave a partial or invalid pull request status');
      }
    }
  }
}

function holdForPull(number, tickets, ticketHolds, queueHolds) {
  let other = null;
  for (const ticket of tickets) {
    const h = ticketHolds.get(ticket);
    if (!h) continue;
    if (h.operator) return h;
    if (!other) other = h;
  }
  if (other) return other;
  if (queueHolds.has(String(number)) || tickets.some((t) => queueHolds.has(t))) return { operator: false, reason: '' };
  return null;
}

function pullStep(pr, conflict, queued, hold) {
  if (hold) return hold.operator ? ['Waiting for you', 'you', hold.reason] : ['On hold', 'chief', hold.reason];
  if (pr.isDraft) return ['Draft', 'agent', ''];
  if (conflict === 'yes') return ['Clashes with main', 'agent', ''];
  if (pr.checks === 'failed') return ['A check failed', 'agent', ''];
  if (queued === 'yes') return ['Queued to merge', 'merge program', ''];
  if (pr.checks === 'passed') return ['Checks passed', 'chief', ''];
  return ['Checks running', 'agent', ''];
}

function leftOutPulls(R, changes, scan) {
  if (!changes.length) return [];
  try {
    scan(R, changes.map((c) => `${JSON.stringify({ data: c.data })}\n`).join(''));
    return [];
  } catch (e) {
    if (e.code !== 'secret-found') throw e;
    if (changes.length === 1) return changes;
    const half = changes.length >> 1;
    return [...leftOutPulls(R, changes.slice(0, half), scan), ...leftOutPulls(R, changes.slice(half), scan)];
  }
}

export function importGithubPulls(db, repoDir, { root = null, scan = leakCheck, env = process.env } = {}) {
  let meta;
  try {
    meta = Object.fromEntries(db.prepare('SELECT key, value FROM meta').all().map((r) => [r.key, r.value]));
  } catch (e) {
    if (/no such table/i.test(String(e?.message))) return 0;
    throw e;
  }
  if (meta.enabled !== '1' || Number(meta.schema_version) < 2) return 0;
  const repo = repoId(repoDir, env);
  if (!parseRepo(repo)) throw new StateDbError('bad-call', 'no GitHub repository for ' + repoDir);
  const [owner, name] = repo.split('/');
  const ts = now();
  const nowMs = Date.parse(ts);
  const cutoffMs = nowMs - DAY;
  const stamp = (ms) => new Date(ms).toISOString().replace(/\.\d+Z$/, 'Z');
  const args = ['api', 'graphql', '-f', `query=${PULL_QUERY}`, '-f', `owner=${owner}`, '-f', `name=${name}`];
  const sliceQueries = [];
  for (let i = 0; i < PULL_SLICES; i++) {
    const from = stamp(cutoffMs + i * PULL_SLICE_MS);
    const to = stamp(cutoffMs + (i + 1) * PULL_SLICE_MS);
    const range = i === PULL_SLICES - 1 ? `>=${from}` : `${from}..${to}`;
    const q = `repo:${owner}/${name} is:pr is:merged merged:${range}`;
    sliceQueries.push(q);
    args.push('-f', `m${i}=${q}`);
  }
  const gh = env.STATE_FEED_GH_READ || path.join(HERE, '..', 'lib', 'gh-read.sh');
  const parsed = parsePullAnswer(runPullGraphql(gh, repoDir, env, args), cutoffMs);
  if (!parsed) throw new StateDbError('bad-call', 'GitHub gave a partial or invalid pull request status');
  paginateOpenPulls(gh, repoDir, env, owner, name, parsed);
  paginateMergedSlices(gh, repoDir, env, sliceQueries, cutoffMs, parsed);
  resolveMissingPulls(db, gh, repoDir, env, repo, owner, name, cutoffMs, parsed);
  const queueDir = env.HIMMEL_MERGE_QUEUE_DIR || '';
  const R = root ?? resolveRoot({ env });
  let written = 0;
  transact(db, (tx) => {
    const latestRow = tx.get(
      "SELECT max(e.ts) AS ts FROM events e JOIN rows r ON r.event_id = e.id WHERE r.type = 'pull' AND json_extract(r.body, '$.repo') = ?",
      [repo],
    );
    const latestMs = latestRow?.ts ? Date.parse(latestRow.ts) : NaN;
    if (Number.isFinite(latestMs) && latestMs > nowMs) return;
    const ticketHolds = new Map();
    for (const h of tx.all('SELECT ticket, kind, reason FROM ticket_holds WHERE released_event IS NULL ORDER BY event_id')) {
      ticketHolds.set(String(h.ticket).toUpperCase(), { operator: h.kind === 'operator', reason: h.reason });
    }
    const queueHolds = new Set(
      tx.all("SELECT h.name FROM queue_holds h JOIN queue_docs d ON d.doc = h.doc WHERE d.state = 'active' AND lower(d.repo) = ?", [repo])
        .map((h) => String(h.name).toUpperCase()),
    );
    const prTickets = new Map();
    for (const row of tx.all("SELECT number, ticket FROM prs WHERE lower(repo) = ? AND ticket IS NOT NULL AND ticket != ''", [repo])) {
      prTickets.set(row.number, String(row.ticket).toUpperCase());
    }
    const dbQueued = new Set(
      tx.all("SELECT pr, head FROM merge_queue WHERE lower(repo) = ? AND state IN ('intent', 'in_flight', 'unknown')", [repo])
        .map((row) => `${row.pr}:${String(row.head).toLowerCase()}`),
    );
    const dbMerged = new Set([
      ...tx.all('SELECT number FROM merges WHERE lower(repo) = ?', [repo]).map((row) => row.number),
      ...tx.all("SELECT number FROM prs WHERE lower(repo) = ? AND gh_state = 'merged'", [repo]).map((row) => row.number),
    ]);
    const goneMerged = new Set(
      tx.all("SELECT json_extract(body, '$.number') AS number FROM rows WHERE type = 'pull' AND state = 'gone' AND json_extract(body, '$.repo') = ?", [repo])
        .map((row) => row.number),
    );
    const have = new Map(
      tx.all("SELECT id, state, body, event_id FROM rows WHERE type = 'pull' AND state IN ('open', 'merged') AND json_extract(body, '$.repo') = ? ORDER BY event_id", [repo])
        .map((row) => {
          const body = JSON.parse(row.body);
          return [body.number, { ...row, body }];
        }),
    );
    const wanted = new Map();
    for (const p of parsed.openMap.values()) wanted.set(p.number, { kind: 'open', pr: p });
    for (const p of parsed.mergedMap.values()) wanted.set(p.number, { kind: 'merged', pr: p });
    const changes = [];
    for (const [number, entry] of [...wanted].sort((a, b) => a[0] - b[0])) {
      const cur = have.get(number);
      if (entry.kind === 'open' && (cur?.state === 'merged' || goneMerged.has(number))) continue;
      const p = entry.pr;
      const tickets = pullTickets(p.title);
      const dbTicket = prTickets.get(number);
      if (dbTicket && !tickets.includes(dbTicket)) tickets.push(dbTicket);
      const ticket = tickets[0] ?? '';
      let state;
      let rawData;
      if (entry.kind === 'merged') {
        state = 'merged';
        const since = cur && cur.body.step === 'Merged' && cur.body.head === p.head ? cur.body.since : p.mergedAt;
        rawData = {
          repo, number, ticket, head: p.head, step: 'Merged', since,
          waits_for: '', hold_reason: '', checks: 'none', conflict: 'no', queued: 'no', merged_at: p.mergedAt,
        };
      } else {
        state = 'open';
        const conflict = p.mergeable === 'CONFLICTING'
          ? 'yes'
          : p.mergeable === 'MERGEABLE'
            ? 'no'
            : cur && cur.body.head === p.head
              ? cur.body.conflict
              : 'no';
        const queued = dbQueued.has(`${number}:${p.head}`) || isQueuedHead(queueDir, number, p.head) ? 'yes' : 'no';
        const hold = holdForPull(number, tickets, ticketHolds, queueHolds);
        const [step, waitsFor, holdReason] = pullStep(p, conflict, queued, hold);
        const since = cur && cur.body.step === step && cur.body.head === p.head ? cur.body.since : ts;
        rawData = {
          repo, number, ticket, head: p.head, step, since,
          waits_for: waitsFor, hold_reason: holdReason, checks: p.checks, conflict, queued, merged_at: '',
        };
      }
      const data = clean(rawData, 'data', 'row');
      if (!cur) changes.push({ kind: 'row.open', state, data });
      else if (cur.state !== state || PULL_FIELDS.some((k) => cur.body[k] !== data[k])) changes.push({ kind: 'row.set', cur, state, data });
    }
    for (const [number, cur] of [...have].sort((a, b) => a[0] - b[0])) {
      if (wanted.has(number)) continue;
      if (cur.state === 'merged') {
        const mergedMs = Date.parse(cur.body.merged_at);
        if (Number.isFinite(mergedMs) && mergedMs >= cutoffMs) continue;
        changes.push({ kind: 'row.close', cur, state: 'gone' });
        continue;
      }
      if (parsed.stillOpen.has(number)) continue;
      const wasMerged = !parsed.recentClosed.has(number) && (parsed.mergedOlder.has(number) || dbMerged.has(number));
      changes.push({ kind: 'row.close', cur, state: wasMerged ? 'gone' : 'closed' });
    }
    if (!changes.length) return;
    const pullEvent = (c, next) => {
      const id = c.cur?.id ?? `p-${next}`;
      const body = c.kind === 'row.open'
        ? { id, type: 'pull', state: c.state, data: c.data }
        : c.kind === 'row.close'
          ? { id, prev: c.cur.event_id, state: c.state }
          : { id, prev: c.cur.event_id, state: c.state, data: c.data };
      const source_key = rowKey(c.kind === 'row.open' ? { id, prev: 0, state: 'open' } : body);
      return [{ ts, kind: c.kind, subject: id, actor: 'himmel-state', actor_role: 'cron', trust: 'exec', source: 'row', source_key, body }];
    };
    const samePull = (cur, state, data) => Boolean(cur && cur.state === state && PULL_FIELDS.every((k) => cur.body[k] === data[k]));
    let kept = changes;
    try {
      appendScannedRows(R, tx, kept, pullEvent, scan);
    } catch (e) {
      if (e.code !== 'secret-found') throw e;
      const flagged = new Set(leftOutPulls(R, changes, scan));
      const candidates = changes.flatMap((c) => {
        if (!flagged.has(c)) return [c];
        if (!c.data?.hold_reason) return [c];
        const data = { ...c.data, hold_reason: '' };
        return samePull(c.cur, c.state, data) ? [] : [{ ...c, data }];
      });
      const stillFlagged = new Set(leftOutPulls(R, candidates, scan));
      for (const c of stillFlagged) process.stderr.write(`pull-rows: left out PR #${c.data?.number ?? c.cur?.body?.number ?? '?'}: flagged by the secret scan\n`);
      kept = candidates.filter((c) => !stillFlagged.has(c));
      if (!kept.length) return;
      appendScannedRows(R, tx, kept, pullEvent, scan);
    }
    written = kept.length;
  }, { rows: true });
  return written;
}

function splitLines(buf, base, slg) {
  const rows = [];
  let start = 0;
  for (;;) {
    const nl = buf.indexOf(10, start);
    if (nl < 0) break;
    const r = parseLine(buf.subarray(start, nl), base + start, slg);
    if (!r.skip) rows.push({ ...r, offset: base + start });
    start = nl + 1;
  }
  return rows;
}

export function rebaseStatusLog(db, reason) {
  const R = resolveRoot();
  const file = readSmall(R.sources.statusLog, 512 * KB * KB);
  if (!file || file.over) throw new StateDbError('bad-call', 'the status log cannot be read for a rebase');
  const bytes = file.bytes;
  const lastNl = bytes.lastIndexOf(10);
  const body = bytes.subarray(0, lastNl + 1);
  let out;
  transact(db, (tx) => {
    const slg = Number(tx.get("SELECT value FROM meta WHERE key='status_log_generation'")?.value ?? 1) + 1;
    const pool = new Map();
    for (const r of tx.all("SELECT json_extract(body,'$.line_sha') s FROM events WHERE kind IN ('ticket.held','ticket.hold-released')")) pool.set(r.s, (pool.get(r.s) ?? 0) + 1);
    const rows = splitLines(body, 0, slg);
    const count = new Map();
    for (const r of rows) { const s = r.hold?.body.line_sha ?? r.release?.line_sha; if (s) count.set(s, (count.get(s) ?? 0) + 1); }
    let matched = 0, ambiguous = 0;
    const fresh = [];
    for (const r of rows) {
      const s = r.hold?.body.line_sha ?? r.release?.line_sha;
      if (!s) { fresh.push(r); continue; }
      if (count.get(s) > 1) ambiguous++;
      if ((pool.get(s) ?? 0) > 0) { pool.set(s, pool.get(s) - 1); matched++; } else fresh.push(r);
    }
    const { events, diffs } = statusEvents(fresh, slg, true, Number(tx.get("SELECT value FROM meta WHERE key='schema_version'").value));
    tx.append({ ...EV, actor_role: 'system', trust: 'system', kind: 'ingest.rebase', subject: 'status-log', source: 'state', body: { source: 'status-log', reason, status_log_generation: slg, matched, ambiguous, history: 'unverified' } });
    tx.append({ ...EV, actor_role: 'system', trust: 'system', kind: 'ingest.cursor-generation', subject: 'status-log', source: 'state', source_key: `cg:${slg}`, body: { status_log_generation: slg } });
    for (const e of events) tx.append(e);
    for (const d of diffs) tx.append({ ...EV, kind: 'shadow.diff', subject: d.subject, source: 'status-log', source_key: `d:${d.subject}`, body: { class: 'd', subject: d.subject, detail: d.detail } });
    tx.cache('INSERT INTO cursor(source,log_generation,dev_ino,offset,prefix_sha,verified) VALUES (?,?,?,?,?,?) ON CONFLICT(source) DO UPDATE SET log_generation=excluded.log_generation, dev_ino=excluded.dev_ino, offset=excluded.offset, prefix_sha=excluded.prefix_sha, verified=excluded.verified',
      ['status-log', slg, `${file.st.dev}:${file.st.ino}`, body.length, sha(body), now()]);
    out = { status_log_generation: slg, matched, ambiguous, imported: events.length };
  }, { lifecycle: true });
  return out;
}

const VC = { actor: 'himmel-state', actor_role: 'system', trust: 'system', kind: 'version.count' };
const feedKey = (at) => `version-count:feed:${at.slice(0, 13)}`;

export function versionCountDue(db) {
  return db.prepare("SELECT value FROM meta WHERE key='enabled'").get()?.value === '1'
    && !db.prepare('SELECT 1 x FROM events WHERE source_key=?').get(feedKey(now()));
}

function appendVersionCounts(db, root, events) {
  for (const t0 = Date.now(); lockIngest(root) !== 'ok';) {
    if (Date.now() - t0 >= 30000) throw new StateDbError('busy', 'an ingest is running; no version count was written');
    Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 100);
  }
  return transact(db, (tx) => {
    if (tx.get("SELECT value FROM meta WHERE key='enabled'")?.value !== '1') throw new StateDbError('disabled', 'state is disabled');
    for (const e of events) tx.append(e);
  }, { lifecycle: true }).ids.length;
}

export function recordVersionCount(db, root, { version, ...counts }) {
  const at = now();
  return appendVersionCounts(db, root, [{ ...VC, subject: version, source: 'jira-mirror', source_key: feedKey(at), body: { version, at, ...counts } }]);
}

const TREND_ROW = /^(\d{4}-\d\d-\d\d)[T ](\d\d:\d\d(?::\d\d(?:\.\d{1,3})?)?)(?:Z|\+00:?00)?\t(\d+)\t(\d+)\t(\d+)$/;

export function importVersionCounts(db, root, version, text) {
  const events = [], seen = new Map();
  for (const [i, line] of text.split(/\r?\n/).entries()) {
    if (!line || (i === 0 && line === 'at_utc\tcame_in\tdone\topen')) continue;
    const m = TREND_ROW.exec(line);
    const ms = m ? Date.parse(`${m[1]}T${m[2]}Z`) : NaN;
    if (!Number.isFinite(ms) || !iso(ms).startsWith(m[1])) throw new StateDbError('bad-body', `line ${i + 1} of the trend file is not a time and three counts; nothing was imported`);
    const at = iso(ms), [came_in, done, open] = m.slice(3).map(Number);
    const row = `${at}:${came_in}:${done}:${open}`, nth = (seen.get(row) ?? 0) + 1;
    seen.set(row, nth);
    events.push({ ...VC, subject: version, source: 'trend-file', source_key: `version-count:trend-file:${version}:${row}:${nth}`, body: { version, at, came_in, done, open } });
  }
  return { lines: events.length, added: appendVersionCounts(db, root, events) };
}

function ensureSnapDir(rootDir) {
  const d = path.join(rootDir, 'snap');
  if (!isDir(d)) throw new StateDbError('containment', 'snap/ is missing');
  return d;
}

function runHeld(snapDoc, snapDir) {
  const r = spawnSync('bash', [hooks.orphan, '--held', '--doc', snapDoc], {
    encoding: 'utf8', timeout: 5000, env: { ...process.env, TICKET_STATUS_STATE_DIR: snapDir }, stdio: ['ignore', 'pipe', 'ignore'],
  });
  if (r.status !== 0) return { ok: false };
  const names = heldNames(r.stdout);
  return names === null ? { ok: false } : { ok: true, names };
}

function buildSnapshot(snapRoot, e, rows, workersDir, run) {
  const { meta } = e.entry;
  const dir = path.join(snapRoot, `${meta.obs}.${run}`);
  mkdir700(dir);
  let total = 0;
  const fail = (why) => { rmrf(dir); return { unassessable: why }; };
  const prs = rows.map((r) => ({ number: r.number, headRefName: r.branch, isCrossRepository: r.isCrossRepository, author: { login: r.author } }));
  const prsJson = JSON.stringify(prs);
  writeNew(path.join(dir, 'prs.json'), prsJson);
  const docMd = `## Live state\n${e.entry.queueLine}\n`;
  writeNew(path.join(dir, 'doc.md'), docMd);
  total += prsJson.length + docMd.length;
  mkdir700(path.join(dir, 'workers'));
  const records = new Map();
  const keys = [...new Set(rows.map((r) => ticketOf(r.branch)).filter(Boolean))].sort();
  let wlist = null;
  try { wlist = listDir(workersDir); } catch { return fail('workers-fault'); }
  for (const key of keys) {
    if (wlist === null) { records.set(key, null); continue; }
    let rec;
    try { rec = readSmall(path.join(workersDir, `${key}.json`), REC_MAX); } catch { return fail('record-fault'); }
    if (!rec) { records.set(key, null); continue; }
    if (rec.over) return fail('record-too-big');
    total += rec.bytes.length;
    if (total > SNAP_MAX) return fail('snapshot-too-big');
    writeNew(path.join(dir, 'workers', `${key}.json`), rec.bytes);
    records.set(key, rec.bytes);
  }
  return { dir, sha: digestDir(dir), records };
}

function recordBody(key, parsed) {
  const b = { key, state: parsed.state, record_present: 1, malformed: parsed.malformed };
  for (const k of ['raw_state', 'leg', 'doc', 'lock_seen', 'lock_gone_sweeps']) if (parsed[k] !== undefined) b[k] = parsed[k];
  return b;
}

function ticketRecordEvent(tx, key, parsed, ts, source) {
  const cur = tx.get('SELECT state, raw_state, malformed, leg, doc, lock_seen, lock_gone_sweeps, record_present FROM tickets WHERE key=?', [key]);
  let body;
  if (parsed === null) {
    if (!cur || cur.record_present === 0) return false;
    body = { key, state: 'none', record_present: 0, malformed: 0 };
  } else {
    body = recordBody(key, parsed);
    if (cur && cur.record_present === 1 && cur.state === body.state && cur.raw_state === (body.raw_state ?? null) && cur.malformed === body.malformed
      && cur.leg === (body.leg ?? null) && cur.doc === (body.doc ?? null) && cur.lock_seen === (body.lock_seen ?? null) && cur.lock_gone_sweeps === (body.lock_gone_sweeps ?? null)) return false;
  }
  tx.append({ ...EV, kind: 'ticket.record', subject: key, ts, source, body });
  return true;
}

function applyPopulation(tx, repo, rows, ts) {
  const have = new Map(tx.all('SELECT number, branch, author, head, gh_state, is_draft, is_fork FROM prs WHERE repo=?', [repo]).map((r) => [r.number, r]));
  const seen = new Set();
  for (const r of rows) {
    seen.add(r.number);
    const cur = have.get(r.number);
    const fork = r.isCrossRepository ? 1 : 0, draft = r.isDraft ? 1 : 0;
    if (cur && cur.gh_state === 'open' && cur.branch === r.branch && cur.author === r.author && cur.is_fork === fork && cur.is_draft === draft && (cur.head ?? '') === r.head) continue;
    const body = { repo, number: r.number, branch: r.branch, author: r.author, is_draft: draft, is_fork: fork, created_at: r.createdAt, gh_state: 'open' };
    if (r.head) body.head = r.head;
    tx.append({ ...EV, trust: 'exec', kind: 'pr.seen', subject: `${repo}#${r.number}`, ts, source: 'tick', body });
  }
  for (const [n, cur] of have) if (cur.gh_state === 'open' && !seen.has(n)) tx.append({ ...EV, trust: 'exec', kind: 'pr.gone', subject: `${repo}#${n}`, ts, source: 'tick', body: { repo, number: n } });
}

function applyDoc(tx, doc, repo, names, ts) {
  const cur = tx.get('SELECT repo, state FROM queue_docs WHERE doc=?', [doc]);
  if (!cur || cur.repo !== repo) tx.append({ ...EV, trust: 'exec', kind: 'queue.doc', subject: `queue:${doc}`, ts, source: 'tick', body: { doc, repo, state: cur?.state ?? 'active' } });
  const have = tx.all('SELECT name FROM queue_holds WHERE doc=?', [doc]).map((r) => r.name);
  for (const n of names) if (!have.includes(n)) tx.append({ ...EV, trust: 'exec', kind: 'queue.held', subject: `queue:${doc}`, ts, source: 'tick', body: { doc, name: n } });
  for (const n of have) if (!names.includes(n)) tx.append({ ...EV, trust: 'exec', kind: 'queue.unheld', subject: `queue:${doc}`, ts, source: 'tick', body: { doc, name: n } });
}

const setWindow = (tx, scope, obs, lo, hi) => tx.cache('INSERT INTO scope_obs(scope,obs,lo,hi) VALUES (?,?,?,?) ON CONFLICT(scope) DO UPDATE SET obs=excluded.obs, lo=excluded.lo, hi=excluded.hi', [scope, obs, lo, hi]);

const SOURCE_ORDER = ['status-log', 'workers', 'holds-register', 'jira-mirror'];

export function run({ db, root, budgetMs = 120000, shareMs = 10000, assess = {} } = {}) {
  const R = resolveRoot();
  const rootDir = typeof root === 'string' ? root : root?.root ?? R.root;
  if (rootDir !== R.root) throw new StateDbError('containment', `${rootDir} is not the resolved root`);
  const A = { pair() {}, preScan() {}, afterScan() {}, onScopes() {}, observation: () => 'stopped', mirror() {}, ...assess };
  const out = { run: null, kind: 'incremental', outcome: null, inputsComplete: 0, selected: 0, discarded: {}, drops: 0, skips: 0, staleAssessments: 0, maxTxnMs: 0, maxLockMs: 0, maxBodyMs: 0, maxCommitMs: 0, busyMs: 0 };
  if (lockIngest(rootDir) !== 'ok') return { ...out, busy: true };

  const meta0 = Object.fromEntries(db.prepare('SELECT key, value FROM meta').all().map((r) => [r.key, r.value]));
  if (meta0.enabled !== '1') {
    purge(rootDir, { generation: Number(meta0.generation ?? 0), enabled: '0' });
    return { ...out, outcome: 'disabled' };
  }
  const g = Number(meta0.generation);
  const runId = `${Date.parse(now())}-${process.pid}-${crypto.randomBytes(4).toString('hex')}`;
  out.run = runId;
  const t0 = performance.now();
  const spool = path.join(rootDir, 'spool');
  const snapRoot = ensureSnapDir(rootDir);
  const fence = { generation: g, run: runId };
  const created = new Set();
  let inputsOk = true, budgetHit = false, changed = false, fromZero = false, epochNew = false;
  const discard = (why) => { out.discarded[why] = (out.discarded[why] ?? 0) + 1; };

  const T = (build) => {
    const r = transact(db, build, { fence });
    out.maxTxnMs = Math.max(out.maxTxnMs, r.txnMs);
    out.maxLockMs = Math.max(out.maxLockMs, r.lockMs);
    out.maxBodyMs = Math.max(out.maxBodyMs, r.bodyMs);
    out.maxCommitMs = Math.max(out.maxCommitMs, r.commitMs);
    if (r.skipped) throw new Stop(r.skipped);
    if (r.ids.length) changed = true;
    return r;
  };
  const dbRows = (sql, p = []) => db.prepare(sql).all(...p);
  const pendingNames = () => new Set(dbRows('SELECT snap FROM pending_assess').map((r) => path.basename(r.snap)));
  const myWitness = () => witness();
  const startedWith = () => ({ at: now(), w: myWitness() });

  try {
    acquireLease(db, runId);
  } catch (e) {
    if (e instanceof StateDbError) errLine(rootDir, e.code, '-', e.exitCode);
    throw e;
  }

  try {
    seam('after-lease');
    rotateErr(rootDir);
    const keep = pendingNames();
    for (const n of fs.readdirSync(snapRoot)) if (!keep.has(n)) rmrf(path.join(snapRoot, n));

    T((tx) => {
      if (!tx.get("SELECT 1 x FROM cache_meta WHERE key='epoch'")) { tx.cache("INSERT INTO cache_meta(key,value) VALUES ('epoch',?)", [now()]); epochNew = true; }
    });

    for (const r of dbRows("SELECT DISTINCT o.obs FROM ingest_obs o WHERE NOT EXISTS (SELECT 1 FROM ingest_obs a WHERE a.obs=o.obs AND a.phase='applied') AND NOT EXISTS (SELECT 1 FROM pending_assess p WHERE p.obs=o.obs)")) {
      rmrf(path.join(spool, `${r.obs.split('-')[0]}-${r.obs}.obs`));
    }
    const abandoned = dbRows("SELECT DISTINCT o.obs FROM ingest_obs o WHERE o.phase='applied' AND NOT EXISTS (SELECT 1 FROM pending_assess p WHERE p.obs=o.obs)");
    if (abandoned.length) {
      T((tx) => { for (const a of abandoned) tx.cache("UPDATE ingest_obs SET phase='discarded', why='abandoned' WHERE obs=? AND phase='applied'", [a.obs]); });
      for (const a of abandoned) { rmrf(path.join(spool, `${a.obs.split('-')[0]}-${a.obs}.obs`)); discard('abandoned'); }
    }

    recoverPending();
    markers();
    for (const s of SOURCE_ORDER) source(s);
    observations();
    finish('complete');
  } catch (e) {
    if (!(e instanceof Stop)) throw e;
    out.outcome = 'stopped';
    const keepNow = pendingNames();
    for (const p of created) if (!keepNow.has(path.basename(p))) rmrf(p);
    try { db.prepare("UPDATE ingest_runs SET ended=?, outcome='stopped' WHERE run=?").run(now(), runId); } catch { }
  } finally {
    try { releaseLease(db, runId); } catch { }
  }
  return out;

  function finish() {
    const ms = Math.round(performance.now() - t0);
    out.kind = epochNew || fromZero ? 'initial' : 'incremental';
    out.outcome = budgetHit ? 'budget-hit' : out.selected === 0 && !changed ? 'empty' : 'complete';
    out.inputsComplete = inputsOk && !budgetHit ? 1 : 0;
    T((tx) => {
      tx.cache('UPDATE ingest_runs SET ended=?, kind=?, outcome=?, inputs_complete=?, ms=?, selected=?, discarded=?, drops=?, stale_assessments=?, max_txn_ms=?, busy_ms=? WHERE run=?',
        [now(), out.kind, out.outcome, out.inputsComplete, ms, out.selected, JSON.stringify(out.discarded), out.drops, out.staleAssessments, Math.round(out.maxTxnMs), Math.round(out.busyMs), runId]);
      tx.cache('INSERT INTO cache_meta(key,value) VALUES (?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value',
        [`txn:${runId}`, JSON.stringify({ max_lock_ms: Math.round(out.maxLockMs), max_body_ms: Math.round(out.maxBodyMs), max_commit_ms: Math.round(out.maxCommitMs) })]);
    });
    prune();
  }

  function prune() {
    const cutoff = iso(Date.parse(now()) - 30 * DAY);
    const skipTokens = new Set();
    for (const n of fs.readdirSync(spool)) {
      if (!SKIP_RE.test(n)) continue;
      try { const r = readSmall(path.join(spool, n), 256); if (r && !r.over) skipTokens.add(r.bytes.toString('utf8').trim()); } catch { }
    }
    const oldObs = dbRows('SELECT DISTINCT obs FROM ingest_obs WHERE lo < ?', [cutoff]).filter((r) => !exists(path.join(spool, `${r.obs.split('-')[0]}-${r.obs}.obs`))).map((r) => r.obs);
    const oldRuns = dbRows('SELECT run FROM ingest_runs WHERE started < ? AND run <> ?', [cutoff, runId])
      .filter((r) => !dbRows('SELECT id FROM skip_seen WHERE run=?', [r.run]).some((s) => skipTokens.has(s.id))).map((r) => r.run);
    if (!oldObs.length && !oldRuns.length) return;
    T((tx) => {
      for (const o of oldObs) tx.cache('DELETE FROM ingest_obs WHERE obs=?', [o]);
      for (const r of oldRuns) { tx.cache('DELETE FROM skip_seen WHERE run=?', [r]); tx.cache('DELETE FROM ingest_runs WHERE run=?', [r]); tx.cache('DELETE FROM cache_meta WHERE key=?', [`txn:${r}`]); }
    });
  }

  function discardRows(tx, e, why, scopes) {
    const lo = iso(e.lo);
    for (const s of scopes) {
      tx.cache("INSERT OR IGNORE INTO ingest_obs(obs,scope,run,lo,phase,why,ok,complete,rows,skipped,ms) VALUES (?,?,?,?,'discarded',?,0,0,?,?,0)", [e.obs, s, runId, lo, why, num(e.meta?.rows) ?? 0, why]);
    }
  }

  function scopesOf(e) { return [e.prsScope, ...(e.queueScope ? [e.queueScope] : [])]; }

  function entryName(obs) { return path.join(spool, `${obs.split('-')[0]}-${obs}.obs`); }

  function recoverPending() {
    for (const row of dbRows('SELECT * FROM pending_assess ORDER BY lo, obs')) {
      const edir = entryName(row.obs);
      let ent = null, ok = row.generation === g && isDir(row.snap) && isDir(edir);
      if (ok) { try { ent = readEntry(edir); } catch { ok = false; } }
      if (ok) { try { ok = digestDir(row.snap) === row.snap_sha; } catch { ok = false; } }
      if (ok) {
        const win = dbRows('SELECT lo FROM scope_obs WHERE scope=?', [`queue:${row.doc}`])[0];
        if (win && win.lo > row.lo) ok = false;
      }
      if (!ok) { staleOut(row.obs, row.snap, edir); continue; }
      const e = describe(edir, ent);
      const prs = validatePrRows(ent.prsTsv, ent.meta);
      const hand = handoff(e, prs, { dir: row.snap, sha: row.snap_sha }, JSON.parse(row.db_unowned), true);
      conclude(hand, e, row.snap, edir);
    }
  }

  function staleOut(obs, snap, edir) {
    T((tx) => {
      tx.cache('DELETE FROM pending_assess WHERE obs=?', [obs]);
      tx.cache("UPDATE ingest_obs SET phase='discarded', why='assessment-stale' WHERE obs=? AND phase='applied'", [obs]);
    });
    out.staleAssessments++;
    discard('assessment-stale');
    if (snap) rmrf(snap);
    rmrf(edir);
  }

  function conclude(hand, e, snap, edir) {
    const verdict = A.observation(hand);
    if (verdict === 'fenced' || verdict === 'stopped') throw new Stop('fenced');
    if (verdict === 'published') {
      if (snap) rmrf(snap);
      rmrf(edir);
      return;
    }
    staleOut(e.obs, snap ?? '', edir);
  }

  function describe(dir, entry) {
    const m = entry.meta;
    const doc = m.doc_read === 'none' ? null : docScope(m.doc)?.slice(6) ?? null;
    return { dir, entry, meta: m, obs: m.obs, lo: num(m.lo), hi: num(m.hi), gen: num(m.generation), repo: m.repo_id, doc,
      prsScope: `prs:${m.repo_id}`, queueScope: doc ? `queue:${doc}` : null };
  }

  function handoff(e, prs, snap, dbUnowned, recovered = false) {
    const m = e.meta;
    return {
      obs: e.obs, run: runId, doc: e.doc, repo: e.repo, repoDir: m.repo_dir, snapDir: snap?.dir ?? null, snapSha: snap?.sha ?? null,
      dbUnowned, lo: e.lo, boot: m.boot, mono0: num(m.mono0), mono1: num(m.mono1), mono2: num(m.mono2),
      prsComplete: !!prs.complete, queueComplete: !!snap, tickUnowned: e.entry.tickUnowned, ownerKeys: e.entry.ownerKeys,
      cloudKeys: e.entry.cloudKeys, grace: num(m.grace), generation: g, unassessable: !snap, recovered,
    };
  }

  function markers() {
    const hold = lockSpool(rootDir);
    if (hold === null) { inputsOk = false; out.busyMs += 1000; return; }
    let plan;
    try {
      const names = fs.readdirSync(spool);
      let F = null;
      for (const n of names) { const m = n.match(ENTRY_RE); if (m) F = Math.max(F ?? 0, Number(m[3])); }
      const w = myWitness();
      const holdAt = now();
      let claimedLeft = names.includes('overflow.claimed');
      let claimedNow = null;
      if (!claimedLeft && names.includes('overflow')) claimedNow = claimOverflow(w);
      plan = { names: fs.readdirSync(spool), F, w, holdAt, claimedNow, leftover: claimedLeft };
    } finally { fs.closeSync(hold); }
    importMarkers(plan);
    if (plan.leftover && exists(path.join(spool, 'overflow'))) {
      const hold2 = lockSpool(rootDir);
      if (hold2 === null) { inputsOk = false; return; }
      let plan2;
      try {
        const names = fs.readdirSync(spool);
        let F = null;
        for (const n of names) { const m = n.match(ENTRY_RE); if (m) F = Math.max(F ?? 0, Number(m[3])); }
        const w = myWitness();
        claimOverflow(w);
        plan2 = { names: fs.readdirSync(spool), F, w, holdAt: now(), leftover: true };
      } finally { fs.closeSync(hold2); }
      importMarkers(plan2, true);
    }
  }

  function claimOverflow() {
    const plain = path.join(spool, 'overflow'), claimed = path.join(spool, 'overflow.claimed');
    const createdAt = iso(fs.lstatSync(plain).mtimeMs);
    fs.renameSync(plain, claimed);
    const claimedAt = now();
    seam('after-claim');
    const id = crypto.randomBytes(16).toString('hex');
    writeToken(claimed, `${id} ${createdAt} ${claimedAt}\n`);
    return id;
  }

  function importMarkers(plan, onlyOverflow = false) {
    const { names, F, w, holdAt } = plan;
    const Fiso = F === null ? null : iso(F);
    const enable = dbRows("SELECT ts FROM events WHERE kind='state.enable' AND json_extract(body,'$.generation')=? ORDER BY id DESC LIMIT 1", [g])[0]?.ts ?? null;
    if (names.includes('overflow.claimed')) {
      const p = path.join(spool, 'overflow.claimed');
      let r = readSmall(p, 4 * KB);
      let line = r && !r.over ? r.bytes.toString('utf8') : '';
      if (!TOKEN_OVERFLOW.test(line)) {
        line = `${crypto.randomBytes(16).toString('hex')} - ${now()}\n`;
        writeToken(p, line);
      }
      seam('after-claim-line');
      const [id, createdAt, claimedAt] = line.trim().split(' ');
      const lo = later(createdAt === '-' ? null : createdAt, enable) ?? holdAt;
      let hi = later(later(lo, claimedAt), later(now(), Fiso));
      hi = later(lo, hi);
      T((tx) => {
        const r2 = tx.append({ ...EV, actor_role: 'system', trust: 'system', kind: 'ingest.dropped', subject: 'ingest', ts: lo, source: 'ingest', source_key: `overflow:${id}`, body: { covers: [lo, hi], reason: 'overflow', overflow: true, id, witness: w } });
        if (!r2.duplicate) out.drops++;
      });
      seam('after-marker-commit');
      rmrf(p);
    }
    if (onlyOverflow) return;
    for (const n of names.filter((x) => x.endsWith('.drop')).sort()) {
      const m = n.match(/^(\d+)-(.+)\.drop$/);
      if (!m) continue;
      const gen = Number(m[1]);
      const p = path.join(spool, n);
      if (gen < g) { rmrf(p); discard('wrong-generation'); continue; }
      if (gen > g) continue;
      let d = {};
      try { const r = readSmall(p, 64 * KB); if (r && !r.over) d = JSON.parse(r.bytes.toString('utf8')); } catch { d = {}; }
      if (d === null || typeof d !== 'object') d = {};
      const at = typeof d.at === 'string' && ISO_RE.test(d.at) ? d.at : typeof d.at === 'number' && Number.isFinite(d.at) ? iso(d.at) : holdAt;
      const scopes = Array.isArray(d.scopes) ? d.scopes.filter((s) => typeof s === 'string' && s && s.length <= 1024).slice(0, 256) : [];
      const reason = typeof d.reason === 'string' && d.reason ? d.reason.slice(0, 64) : 'drop';
      const end = later(at, Fiso);
      const dw = wit(d.boot, d.mono) ?? w;
      T((tx) => {
        if (scopes.length) A.onScopes(tx, scopes, reason, at, end, dw);
        const body = { covers: [at, end], reason, id: m[2], at, witness: dw };
        if (scopes.length) body.scopes = scopes; else body.overflow = true;
        const r2 = tx.append({ ...EV, actor_role: 'system', trust: 'system', kind: 'ingest.dropped', subject: 'ingest', ts: at, source: 'ingest', source_key: `drop:${m[1]}-${m[2]}`, body });
        if (!r2.duplicate) out.drops++;
      });
      seam('after-marker-commit');
      rmrf(p);
    }
    for (const n of names.filter((x) => SKIP_RE.test(x)).sort()) {
      const p = path.join(spool, n);
      let r;
      try { r = readSmall(p, 256); } catch { continue; }
      if (!r || r.over) continue;
      let line = r.bytes.toString('utf8');
      if (!TOKEN_SKIP.test(line)) { line = `${crypto.randomBytes(16).toString('hex')}\n`; writeToken(p, line); }
      const id = line.trim();
      T((tx) => {
        if (tx.get('SELECT 1 x FROM skip_seen WHERE id=?', [id])) return;
        tx.cache('INSERT INTO skip_seen(id,run,at) VALUES (?,?,?)', [id, runId, now()]);
        tx.cache('UPDATE ingest_runs SET skips=COALESCE(skips,0)+1 WHERE run=?', [runId]);
        out.skips++;
      });
      seam('after-marker-commit');
      rmrf(p);
    }
  }

  function source(name) {
    const start = performance.now();
    const t = startedWith();
    const share = () => performance.now() - start > shareMs;
    try {
      if (name === 'status-log') statusLog(t, share);
      else if (name === 'workers') workers(t, share);
      else if (name === 'holds-register') holdsRegister(t, share);
      else mirror(t);
    } catch (e) {
      if (e instanceof Stop) throw e;
      const benign = e instanceof Fault || (e instanceof StateDbError && e.code === 'containment') || /^E[A-Z0-9]+$/.test(e?.code ?? '');
      if (!benign) throw e;
      inputsOk = false;
      errLine(rootDir, 'source-fault', name, 1);
      const scope = name === 'jira-mirror' ? `jira-mirror:${process.env.JIRA_PROJECT_KEY || 'HIMMEL'}` : name;
      failSource(scope, t);
    }
  }

  function failSource(scope, t) {
    const cls = SOURCE_SCOPES[scope] ?? 'c';
    const w = myWitness();
    const at = now();
    T((tx) => { A.pair(tx, cls, scope, false, at, w); });
    void t;
  }

  function statusLog(t, share) {
    const logPath = R.sources.statusLog;
    const cur = dbRows("SELECT * FROM cursor WHERE source='status-log'")[0] ?? null;
    const slg = Number(dbRows("SELECT value FROM meta WHERE key='status_log_generation'")[0]?.value ?? 1);
    const hasGen = !!dbRows("SELECT 1 x FROM events WHERE kind='ingest.cursor-generation' AND json_extract(body,'$.status_log_generation')=? LIMIT 1", [slg])[0];
    const disc = (reason, detail) => {
      inputsOk = false;
      const subject = `status-log:${reason === 'cursor-lost' ? 'cursor-lost' : 'discontinuity'}`;
      const w = myWitness();
      const at = now();
      T((tx) => {
        tx.append({ ...EV, actor_role: 'system', trust: 'system', kind: 'ingest.discontinuity', subject: 'status-log', source: 'ingest', source_key: `disc:${slg}:${reason}`, body: { source: 'status-log', reason, ...(detail ? { detail } : {}) } });
        tx.append({ ...EV, actor_role: 'system', trust: 'system', kind: 'shadow.diff', subject, source: 'ingest', source_key: `d:${subject}`, body: { class: 'd', subject, since: at, detail: reason } });
        A.pair(tx, 'd', 'status-log', false, at, w);
      });
    };
    let fd;
    try { fd = openNoFollow(logPath); } catch (e) {
      if (e.code !== 'ENOENT') throw e;
      if (cur) disc('missing', 'log-missing'); else if (hasGen) disc('cursor-lost');
      return;
    }
    try {
      checkSourceDir(path.dirname(logPath));
      const st = checkedStat(fd, logPath);
      if (!cur && hasGen) return disc('cursor-lost');
      const hash = crypto.createHash('sha256');
      const buf = Buffer.alloc(CHUNK);
      let base = 0;
      if (cur) {
        if (cur.dev_ino.split(':')[1] !== String(st.ino)) return disc('replaced');
        if (st.size < cur.offset) return disc('truncated');
        let pos = 0;
        while (pos < cur.offset) {
          const n = fs.readSync(fd, buf, 0, Math.min(CHUNK, cur.offset - pos), pos);
          if (n === 0) return disc('truncated');
          hash.update(buf.subarray(0, n));
          pos += n;
        }
        if (hash.copy().digest('hex') !== cur.prefix_sha) return disc('prefix-changed');
        base = cur.offset;
      } else fromZero = true;
      let carry = Buffer.alloc(0);
      let rows = [];
      let partial = false, pos = base;
      for (;;) {
        const n = fs.readSync(fd, buf, 0, CHUNK, pos);
        if (n === 0) break;
        pos += n;
        const data = Buffer.concat([carry, buf.subarray(0, n)]);
        const nl = data.lastIndexOf(10);
        if (nl >= 0) {
          const whole = data.subarray(0, nl + 1);
          hash.update(whole);
          for (const r of splitLines(whole, base, slg)) rows.push(r);
          base += whole.length;
          carry = Buffer.from(data.subarray(nl + 1));
        } else carry = Buffer.from(data);
        if (share()) { partial = pos < st.size; break; }
      }
      seam('after-read');
      const schema = Number(dbRows("SELECT value FROM meta WHERE key='schema_version'")[0].value);
      if (schema >= 3 && cur?.offset && rows.some(({ merge: m }) => m && m.repo === undefined && m.stage !== 'pre-merge' && m.contract)) {
        const prefix = readFd(fd, cur.offset);
        if (sha(prefix) !== cur.prefix_sha) return disc('prefix-changed');
        const earlier = splitLines(prefix, 0, slg).filter((r) => r.merge?.repo).map((r) => ({ ...r, prior: true }));
        rows = earlier.concat(rows);
        if (share()) partial = true;
      }
      const { events, diffs } = statusEvents(rows, slg, false, schema);
      const next = { dev_ino: `${st.dev}:${st.ino}`, offset: base, prefix_sha: hash.copy().digest('hex') };
      const first = !cur;
      const w = t.w;
      const r = T((tx) => {
        const c2 = tx.get("SELECT dev_ino, offset, prefix_sha FROM cursor WHERE source='status-log'");
        const slg2 = Number(tx.get("SELECT value FROM meta WHERE key='status_log_generation'")?.value ?? 1);
        if (slg2 !== slg || (cur ? !c2 || c2.offset !== cur.offset || c2.prefix_sha !== cur.prefix_sha || c2.dev_ino !== cur.dev_ino : !!c2)) return;
        if (first) tx.append({ ...EV, actor_role: 'system', trust: 'system', kind: 'ingest.cursor-generation', subject: 'status-log', source: 'ingest', source_key: `cg:${slg}`, body: { status_log_generation: slg } });
        for (const e of events) tx.append(e);
        for (const d of diffs) tx.append({ ...EV, kind: 'shadow.diff', subject: d.subject, source: 'status-log', source_key: `d:${d.subject}`, body: { class: 'd', subject: d.subject, since: t.at, detail: d.detail } });
        tx.cache('INSERT INTO cursor(source,log_generation,dev_ino,offset,prefix_sha,verified) VALUES (?,?,?,?,?,?) ON CONFLICT(source) DO UPDATE SET log_generation=excluded.log_generation, dev_ino=excluded.dev_ino, offset=excluded.offset, prefix_sha=excluded.prefix_sha, verified=excluded.verified',
          ['status-log', slg, next.dev_ino, next.offset, next.prefix_sha, now()]);
        if (!partial) A.pair(tx, 'd', 'status-log', true, t.at, w);
        return true;
      });
      void r;
      if (partial) { budgetHit = true; inputsOk = false; }
    } finally { fs.closeSync(fd); }
  }

  function workers(t, share) {
    const dir = R.sources.workers;
    const list = listDir(dir);
    const parsed = new Map();
    let partial = false;
    for (const ent of list ?? []) {
      if (!WORKER_RE.test(ent.name)) continue;
      if (parsed.size && share()) { partial = true; break; }
      const key = ent.name.slice(0, -5).toUpperCase();
      let rec;
      try { rec = readSmall(path.join(dir, ent.name), REC_MAX); } catch { throw new Fault(`${ent.name} is not readable as a record`); }
      if (rec === null) continue;
      parsed.set(key, rec.over ? { state: 'unknown', malformed: 1 } : parseRecord(rec.bytes));
    }
    seam('after-read');
    const scan = partial ? null : A.preScan('workers');
    T((tx) => {
      for (const [key, p] of [...parsed].sort()) ticketRecordEvent(tx, key, p, t.at, 'workers');
      if (!partial) {
        for (const r of tx.all('SELECT key FROM tickets WHERE record_present=1 ORDER BY key')) if (!parsed.has(r.key)) ticketRecordEvent(tx, r.key, null, t.at, 'workers');
        const set = tx.all('SELECT key, state, raw_state, malformed, record_present FROM tickets ORDER BY key');
        A.afterScan(tx, 'workers', set, t.at, t.w, scan);
        A.pair(tx, 'b', 'workers', true, t.at, t.w);
      }
    });
    if (partial) { budgetHit = true; inputsOk = false; }
  }

  function holdsRegister(t, share) {
    const dir = R.sources.holds;
    const slugs = listDir(dir);
    const found = new Map();
    let partial = false;
    for (const s of slugs ?? []) {
      if (s.name.startsWith('%00') || !s.isDirectory()) {
        if (s.isSymbolicLink() && !s.name.startsWith('%00') && fs.statSync(path.join(dir, s.name), { throwIfNoEntry: false })?.isDirectory()) throw new Fault(`${s.name} is a symlinked slug`);
        continue;
      }
      if (found.size && share()) { partial = true; break; }
      const sdir = path.join(dir, s.name);
      const files = listDir(sdir);
      for (const f of files ?? []) {
        if (f.name.startsWith('%00')) continue;
        if (!f.isFile()) throw new Fault(`${s.name}/${f.name} is not a regular file`);
        let r;
        try { r = readSmall(path.join(sdir, f.name), 64 * KB); } catch { throw new Fault(`${s.name}/${f.name} is not readable`); }
        if (r === null) continue;
        found.set(`${s.name}\0${f.name}`, holdBody(s.name, f.name, r.over ? null : r.bytes));
      }
    }
    seam('after-read');
    const scan = partial ? null : A.preScan('holds-register');
    T((tx) => {
      const have = new Map(tx.all('SELECT slug, name, kind, ticket, label, doc, source, pr, granted_at, grantor, session, bytes_sha FROM holds').map((r) => [`${r.slug}\0${r.name}`, r]));
      for (const [k, b] of [...found].sort()) {
        const cur = have.get(k);
        if (cur && sameHold(cur, b)) continue;
        tx.append({ ...EV, kind: 'hold.row', subject: `${b.slug}/${b.name}`, ts: t.at, source: 'holds', body: b });
      }
      if (!partial) {
        for (const [k, cur] of have) if (!found.has(k)) tx.append({ ...EV, kind: 'hold.gone', subject: `${cur.slug}/${cur.name}`, ts: t.at, source: 'holds', body: { slug: cur.slug, name: cur.name } });
        const set = tx.all('SELECT slug, name, kind FROM holds ORDER BY slug, name');
        A.afterScan(tx, 'holds-register', set, t.at, t.w, scan);
        A.pair(tx, 'g', 'holds-register', true, t.at, t.w);
      }
    });
    if (partial) { budgetHit = true; inputsOk = false; }
  }

  function mirror(t) {
    const project = process.env.JIRA_PROJECT_KEY || 'HIMMEL';
    const scope = `jira-mirror:${project}`;
    const read = readMirror(R.sources.mirror, project, snapRoot, runId, t);
    if (read.status === 'fault') throw new Fault(read.reason);
    if (read.status === 'deferred') { inputsOk = false; errLine(rootDir, 'source-deferred', scope, 0); return; }
    T((tx) => { A.mirror(tx, { ...read, scope, witness: t.w, at: t.at }); });
  }

  function observations() {
    const g0 = performance.now();
    void g0;
    const listed = fs.readdirSync(spool).filter((n) => n.endsWith('.obs')).sort();
    const entries = [];
    for (const n of listed) {
      const m = n.match(ENTRY_RE);
      if (!m) continue;
      const gen = Number(m[1]);
      const dir = path.join(spool, n);
      if (gen < g) { rmrf(dir); discard('wrong-generation'); continue; }
      if (gen > g) continue;
      let entry;
      try { entry = readEntry(dir); } catch { rmrf(dir); discard('malformed'); continue; }
      if (`${entry.meta.generation}-${entry.meta.obs}.obs` !== n || num(entry.meta.generation) !== gen) { rmrf(dir); discard('malformed'); continue; }
      if (dbRows('SELECT 1 x FROM ingest_obs WHERE obs=? LIMIT 1', [entry.meta.obs])[0] || dbRows('SELECT 1 x FROM pending_assess WHERE obs=?', [entry.meta.obs])[0]) continue;
      entries.push(describe(dir, entry));
    }
    const groups = new Map();
    for (const e of entries) {
      const k = e.queueScope ?? e.prsScope;
      if (!groups.has(k)) groups.set(k, []);
      groups.get(k).push(e);
    }
    const epoch = Date.parse(dbRows("SELECT value FROM cache_meta WHERE key='epoch'")[0]?.value ?? '') || 0;
    const selected = [], dropped = [];
    for (const [k, list] of groups) {
      list.sort((a, b) => a.lo - b.lo || (a.obs < b.obs ? -1 : 1));
      const newest = list.pop();
      for (const o of list) dropped.push([o, 'superseded']);
      const win = dbRows('SELECT hi FROM scope_obs WHERE scope=?', [k])[0];
      if ((win && newest.lo <= win.hi) || newest.lo < epoch) dropped.push([newest, 'stale']);
      else selected.push(newest);
    }
    if (dropped.length) {
      T((tx) => { for (const [e, why] of dropped) discardRows(tx, e, why, scopesOf(e)); });
      for (const [e, why] of dropped) { rmrf(e.dir); discard(why); }
    }
    const remaining = budgetMs - 4 * shareMs - (performance.now() - t0);
    const cap = Math.max(1, Math.floor(remaining / PER_ENTRY_MS));
    const lastOk = (e) => dbRows("SELECT last_ok FROM assessment WHERE class='a' AND scope=?", [e.queueScope ?? e.prsScope])[0]?.last_ok ?? '';
    const chosen = [...selected].sort((a, b) => (lastOk(a) < lastOk(b) ? -1 : lastOk(a) > lastOk(b) ? 1 : a.lo - b.lo)).slice(0, cap);
    if (chosen.length < selected.length) budgetHit = true;
    chosen.sort((a, b) => a.lo - b.lo || (a.obs < b.obs ? -1 : 1));
    for (const e of chosen) { out.selected++; processEntry(e); }
  }

  function processEntry(e) {
    const m = e.meta;
    const t1 = performance.now();
    const loIso = iso(e.lo);
    const prs = validatePrRows(e.entry.prsTsv, m);
    const wLow = wit(m.boot, m.mono0);
    const wPrFail = () => wit(m.boot, m.mono1) ?? myWitness();
    let snap = null, names = null, docFailure = null;
    const unassessable = { why: null };
    if (e.queueScope) {
      if (m.doc_read !== 'ok') docFailure = { why: `doc-${m.doc_read}`, w: wit(m.boot, m.mono2) ?? myWitness() };
      else if (!prs.complete) docFailure = { why: 'prs-incomplete', w: wPrFail() };
      else {
        snap = buildSnapshot(snapRoot, e, prs.rows, R.sources.workers, runId);
        if (snap.unassessable) { unassessable.why = snap.unassessable; snap = null; } else {
          created.add(snap.dir);
          const held = runHeld(path.join(snap.dir, 'doc.md'), snap.dir);
          if (held.ok) names = held.names; else docFailure = { why: 'held-failed', w: myWitness() };
        }
      }
    }
    if (docFailure?.why === 'held-failed' && snap) { rmrf(snap.dir); created.delete(snap.dir); snap = null; }
    seam('after-read');
    if (!inputsOkFor(e, prs, docFailure, unassessable)) inputsOk = false;
    let dbUnowned = null, skippedRecheck = false;
    T((tx) => {
      if (tx.get('SELECT 1 x FROM ingest_obs WHERE obs=?', [e.obs]) || tx.get('SELECT 1 x FROM pending_assess WHERE obs=?', [e.obs])) { skippedRecheck = true; return; }
      const win = tx.get('SELECT hi FROM scope_obs WHERE scope=?', [e.queueScope ?? e.prsScope]);
      if (win && e.lo <= win.hi) { discardRows(tx, e, 'stale', scopesOf(e)); skippedRecheck = true; discard('stale'); return; }
      A.onScopes(tx, scopesOf(e), 'observed', loIso, null, wLow ?? myWitness());
      const repoWin = tx.get('SELECT hi FROM scope_obs WHERE scope=?', [e.prsScope]);
      const real = !!prs.complete && (!repoWin || e.lo > repoWin.hi);
      const records = snap && !docFailure ? snap.records : null;
      if (records && !docFailure) {
        for (const [key, bytes] of records) ticketRecordEvent(tx, key, bytes === null ? null : parseRecord(bytes), loIso, 'tick-snapshot');
        applyDoc(tx, e.doc, e.repo, names, loIso);
        setWindow(tx, e.queueScope, e.obs, e.lo, e.hi);
      }
      if (real) { applyPopulation(tx, e.repo, prs.rows, loIso); setWindow(tx, e.prsScope, e.obs, e.lo, e.hi); }
      if (!repoWin || e.lo > repoWin.hi) A.pair(tx, 'a', e.prsScope, !!prs.complete, loIso, prs.complete ? (wLow ?? myWitness()) : wPrFail());
      const phase = { prs: 'assessed', queue: 'applied', why: null };
      if (e.queueScope) {
        if (docFailure) {
          A.pair(tx, 'a', e.queueScope, false, loIso, docFailure.w);
          phase.queue = 'discarded'; phase.why = docFailure.why;
        } else if (unassessable.why) {
          phase.queue = 'discarded'; phase.why = unassessable.why;
        } else {
          dbUnowned = tx.scoped((s) => {
            applyDoc(s, e.doc, e.repo, names, loIso);
            for (const [key, bytes] of records) ticketRecordEvent(s, key, bytes === null ? null : parseRecord(bytes), loIso, 'tick-snapshot');
            if (prs.complete) applyPopulation(s, e.repo, prs.rows, loIso);
            return s.all('SELECT number FROM v_unowned_open_prs WHERE doc=? ORDER BY number', [e.doc]).map((r) => r.number);
          });
          tx.cache('INSERT INTO pending_assess(obs,doc,generation,lo,db_unowned,snap,snap_sha,created) VALUES (?,?,?,?,?,?,?,?)',
            [e.obs, e.doc, g, e.lo, JSON.stringify(dbUnowned), snap.dir, snap.sha, now()]);
        }
      }
      const ms = Math.round(performance.now() - t1);
      tx.cache('INSERT INTO ingest_obs(obs,scope,run,lo,phase,why,ok,complete,rows,skipped,ms) VALUES (?,?,?,?,?,?,?,?,?,?,?)',
        [e.obs, e.prsScope, runId, loIso, phase.prs, null, prs.complete ? 1 : 0, prs.complete ? 1 : 0, num(m.rows) ?? 0, prs.reason, ms]);
      if (e.queueScope) {
        tx.cache('INSERT INTO ingest_obs(obs,scope,run,lo,phase,why,ok,complete,rows,skipped,ms) VALUES (?,?,?,?,?,?,?,?,?,?,?)',
          [e.obs, e.queueScope, runId, loIso, phase.queue, phase.why, docFailure ? 0 : 1, docFailure || unassessable.why ? 0 : 1, names?.length ?? 0, phase.why, ms]);
      }
    });
    if (skippedRecheck) { if (snap) { rmrf(snap.dir); created.delete(snap.dir); } rmrf(e.dir); return; }
    if (!e.queueScope || docFailure) {
      if (snap) { rmrf(snap.dir); created.delete(snap.dir); }
      if (docFailure) discard(docFailure.why);
      rmrf(e.dir);
      return;
    }
    if (unassessable.why) {
      discard('unassessable');
      conclude({ ...handoff(e, prs, null, null), unassessable: true, reason: unassessable.why }, e, null, e.dir);
      return;
    }
    seam('between-txn');
    conclude(handoff(e, prs, snap, dbUnowned), e, snap.dir, e.dir);
  }

  function inputsOkFor(e, prs, docFailure, unassessable) {
    return !!prs.complete && !docFailure && !unassessable.why;
  }
}

function holdBody(slug, name, bytes) {
  const base = { slug, name };
  if (bytes === null) return { ...base, kind: 'bad', bytes_sha: sha('') };
  const text = bytes.toString('utf8');
  const g = name.match(/\.grant\.([A-Za-z][A-Za-z0-9]*-[0-9]+)$/);
  if (g) {
    const f = text.replace(/\n$/, '').split('\t');
    if (f.length === 4 && f[0] === 'granted' && ISO_RE.test(f[1]) && f[2]) {
      const b = { ...base, kind: 'grant', ticket: g[1].toUpperCase(), granted_at: f[1], grantor: f[2] };
      if (f[3]) b.session = f[3];
      return b;
    }
    return { ...base, kind: 'bad', bytes_sha: sha(bytes) };
  }
  const f = text.replace(/\n$/, '').split('\t');
  if ((text.match(/\n/g) ?? []).length <= 1 && f.length === 5 && KEY_RE.test(f[0]) && ['brief', 'claim', 'pr'].includes(f[3])) {
    const b = { ...base, kind: 'row', ticket: f[0].toUpperCase(), label: f[1], doc: f[2], source: f[3] };
    if (f[4] !== '') b.pr = f[4];
    return b;
  }
  return { ...base, kind: 'bad', bytes_sha: sha(bytes) };
}

function sameHold(cur, b) {
  const f = ['kind', 'ticket', 'label', 'doc', 'source', 'pr', 'granted_at', 'grantor', 'session', 'bytes_sha'];
  return f.every((k) => (cur[k] ?? null) === (b[k] ?? null));
}

const FM_LABELS = /^labels:\s*(\[.*\])\s*$/m;
const FM_CATEGORY = /^statusCategory:\s*(.*)$/m;

function readMirror(mroot, project, snapRoot, run, t) {
  const fault = (reason) => ({ status: 'fault', reason });
  const defer = (reason) => ({ status: 'deferred', reason });
  let copyDir = null;
  try {
    let dir;
    try { dir = checkSourceDir(mroot); } catch (e) { return fault(e.code === 'ENOENT' ? 'missing-root' : String(e.message)); }
    const cursorPath = path.join(dir, '.cursor.json');
    let first;
    try { first = openChecked(cursorPath, 64 * KB); } catch (e) { return fault(e.code === 'ENOENT' ? 'missing-cursor' : String(e.message)); }
    let cur;
    try { cur = JSON.parse(first.bytes.toString('utf8')); } catch { return fault('cursor-unparseable'); }
    if (!cur || typeof cur !== 'object' || cur.project !== project) return fault('cursor-project');
    if (!Number.isInteger(cur.total) || cur.total < 0) return fault('cursor-total');
    const sync = typeof cur.lastSync === 'string' ? Date.parse(cur.lastSync) : NaN;
    const nowMs = Date.parse(now());
    if (!Number.isFinite(sync) || sync > nowMs + 5 * 60000 || nowMs - sync > 24 * 3600000) return fault('cursor-lastSync');
    copyDir = path.join(snapRoot, `mirror.${run}`);
    mkdir700(copyDir);
    writeNew(path.join(copyDir, '.cursor.json'), first.bytes);
    if (!mirrorState) return fault('mirrorState-unavailable');
    const state = mirrorState(copyDir, project);
    if (state.complete === 'none') return fault('cursor-unreadable');
    if (state.complete !== 'yes') return defer('cursor-incomplete');
    const snapshot = () => {
      let ents;
      try { ents = fs.readdirSync(dir, { withFileTypes: true }); } catch (e) { throw new Fault(`mirror root: ${e.code}`); }
      const out = new Map();
      for (const e of ents) {
        if (!/^[A-Z][A-Z0-9_]*-[0-9]+\.md$/.test(e.name) || !e.name.startsWith(`${project}-`)) continue;
        const st = dbHooks.lstat(path.join(dir, e.name));
        if (!st.isFile()) throw new Fault(`${e.name} is not a regular file`);
        out.set(e.name, `${st.dev}:${st.ino}:${st.size}:${st.mtimeMs}`);
      }
      return out;
    };
    const l1 = snapshot();
    if (l1.size !== cur.total) return defer('count-differs');
    const held = [], done = [];
    for (const name of [...l1.keys()].sort()) {
      let r;
      try { r = openChecked(path.join(dir, name), KB * KB); } catch (e) { if (e.code === 'ENOENT') return defer('file-vanished'); return fault(String(e.message)); }
      if (r.ident.mtimeMs > sync) return defer('file-newer-than-cursor');
      const text = r.bytes.toString('utf8');
      const fm = text.match(/^---\n([\s\S]*?)\n---/);
      if (!fm) return fault(`${name}: no front matter`);
      const lm = fm[1].match(FM_LABELS);
      let labels;
      try { labels = lm ? JSON.parse(lm[1]) : null; } catch { labels = null; }
      if (!Array.isArray(labels)) return fault(`${name}: labels`);
      const cm = fm[1].match(FM_CATEGORY);
      let cat = null;
      if (cm) { try { cat = JSON.parse(cm[1]); } catch { cat = cm[1].trim(); } }
      const key = name.slice(0, -3);
      if (labels.includes('held')) held.push(key);
      if (cat === 'Done') done.push(key);
    }
    hooks.mirrorMid(dir);
    const l2 = snapshot();
    if (l2.size !== l1.size || [...l1].some(([k, v]) => l2.get(k) !== v)) return defer('listing-changed');
    let second;
    try { second = openChecked(cursorPath, 64 * KB); } catch { return defer('cursor-changed'); }
    if (!second.bytes.equals(first.bytes) || second.ident.devIno !== first.ident.devIno) return defer('cursor-changed');
    void t;
    return { status: 'complete', project, lastSync: cur.lastSync, held, done, files: l1.size, names: [...l2.keys()].map((n) => n.slice(0, -3)) };
  } catch (e) {
    if (e instanceof Fault) return fault(e.message);
    if (e instanceof StateDbError) return fault(e.message);
    throw e;
  } finally { if (copyDir) rmrf(copyDir); }
}
