// Cutover appends line events directly. Later moves use `himmel-state row line`.
import { spawnSync } from 'node:child_process';
import { pointerThere, showOrder, switchOrder } from './chief-order.mjs';
import { StateDbError } from './db.mjs';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const CLI = path.join(HERE, 'himmel-state.mjs');
const PRIORITY = path.join(HERE, '../handover/chief-kit/priority.sh');
const PLACES = ['front', 'behind', 'parked'];
const USAGE = [
  'usage: node scripts/state/lines.mjs shift --front|--behind|--park|--drop <line id | what> --by <who> --why <words> [--tickets K,K] [--owner <thread>] [--back <line id>] [--state <sentence>] [--runs <wait>]',
  '       node scripts/state/lines.mjs state <line id> <sentence> --by <who> [--branch <name>] [--why <words>] [--owner <thread>] [--runs <wait>]',
  '       <thread> is a UUID, an mcp: id or a thread: id; <wait> is now, merged:KEY, ended:<thread> or word:<who>. --behind and --park need a wait other than now.',
  '       node scripts/state/lines.mjs log | at <time> | import-lines --by <who> --owner <who>',
  '       node scripts/state/lines.mjs drift [--doc <chief doc>] [--bucket <handover bucket>] [--next <successor doc>]',
  '       node scripts/state/lines.mjs show | dispatch | cutover <work-dir> --by <who> --owner <default> | rollback <work-dir> --by <who>',
].join('\n');
const MOVES = { '--front': 'front', '--behind': 'behind', '--park': 'parked', '--drop': 'dropped' };
const FLAGS = ['--by', '--why', '--tickets', '--owner', '--back', '--state', '--branch', '--runs', '--role', '--threads', '--prs', '--merged', '--repo', '--doc', '--bucket', '--next'];

const THREAD = String.raw`(?:[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}|(?:mcp|thread):[A-Za-z0-9._:%-]+)`;
const OWNER = new RegExp(`^${THREAD}$`);
const WAIT = new RegExp(`^(?:now|merged:[A-Z][A-Z0-9]*-[0-9]+|ended:${THREAD}|word:\\S+)$`);

class Stop extends Error {
  constructor(message, code = 2) { super(message); this.code = code; }
}
const usage = () => { throw new Stop(USAGE); };

function parse(args) {
  const opts = {}, words = [];
  for (let i = 0; i < args.length; i++) {
    const a = args[i];
    if (!a.startsWith('--')) { words.push(a); continue; }
    const value = args[++i];
    if (!value) usage();
    if (a in MOVES) { if (opts.place) usage(); opts.place = MOVES[a]; words.push(value); }
    else if (FLAGS.includes(a)) opts[a.slice(2)] = value;
    else usage();
  }
  return { opts, words };
}

function run(command, args, input) {
  const r = spawnSync(command, args, { input, encoding: 'utf8', maxBuffer: 16 * 1024 * 1024 });
  if (r.status !== 0) throw new Stop((r.stderr || r.error?.message || 'the command failed').trim(), r.status ?? 1);
  return r.stdout;
}
const rows = (op) => JSON.parse(run(process.execPath, [CLI, 'row', op, JSON.stringify({ type: 'line' })]));
const write = (opts, body) => JSON.parse(run(process.execPath, [CLI, 'row', 'line', JSON.stringify({ actor: opts.by, role: opts.role ?? 'chief', ...body })]));

const lineText = (l) => `${l.rank}. ${l.id} ${l.what}${l.tickets ? ` (${l.tickets})` : ''}${l.sentence ? `: ${l.sentence}` : ''}`;
function orderText(lines) {
  return PLACES.flatMap((place) => {
    const here = lines.filter((l) => l.place === place).sort((a, b) => a.rank - b.rank);
    return here.length ? [`${place}:`, ...here.map((l) => `  ${lineText(l)}`)] : [];
  }).join('\n') || 'no lines';
}
const current = () => rows('list').map((r) => ({ id: r.id, place: r.state, ...r.body, owner: r.owner }));

export function orderAt(log, time) {
  const lines = new Map();
  for (const w of log) {
    if (Date.parse(w.ts) > time) break;
    for (const c of w.changes) lines.set(c.id, { id: c.id, ...c.after });
  }
  return [...lines.values()];
}

function lineFields(opts) {
  if (opts.owner && !OWNER.test(opts.owner)) throw new Stop(`--owner is a thread id, never a role: ${opts.owner}`);
  if (opts.runs && !WAIT.test(opts.runs)) throw new Stop(`--runs is now, merged:KEY, ended:<thread> or word:<who>: ${opts.runs}`);
  return Object.fromEntries(['branch', 'owner', 'runs'].filter((key) => opts[key]).map((key) => [key, opts[key]]));
}

function shift({ opts, words }) {
  const [target] = words;
  if (words.length !== 1 || !opts.place || !opts.by || !opts.why) usage();
  const id = /^l-[0-9]+$/.test(target) ? target : undefined;
  if (!id && !opts.owner) usage();
  if ((opts.place === 'behind' || opts.place === 'parked') && (!opts.runs || opts.runs === 'now')) {
    throw new Stop('a line behind or parked names what it waits for: --runs merged:KEY, ended:<thread> or word:<who>');
  }
  const data = { place: opts.place, why: opts.why, ...(id ? {} : { what: target }), ...lineFields(opts) };
  if (opts.tickets) data.tickets = opts.tickets;
  if (opts.state) data.sentence = opts.state;
  if (opts.place === 'front' || opts.place === 'behind') data.rank = '1';
  return write(opts, { ...(id ? { id } : {}), ...(opts.back ? { back: opts.back } : {}), data });
}

export function toImport(buckets) {
  return buckets.map((b) => ({ what: b.title, tickets: b.waves.flat().join(','), place: b.hold ? 'parked' : 'front' }));
}

function importLines({ opts }) {
  if (!opts.by || !opts.owner) usage();
  const record = JSON.parse(run('bash', [PRIORITY, 'export-json']));
  const buckets = record.overlay?.buckets ?? [];
  if (!buckets.length) throw new Stop('the fill order has no overlay to import', 1);
  const data = toImport(buckets).map(({ tickets, ...line }) => ({
    ...line, owner: opts.owner, why: 'imported from the fill order', ...(tickets ? { tickets } : {}),
  }));
  try {
    run(process.execPath, [CLI, 'row', 'line', '-'], JSON.stringify({ actor: opts.by, role: opts.role ?? 'chief', data }));
  } catch (e) {
    throw new Stop(`${e.message}\nBuckets not imported: ${buckets.map((b) => b.id).join(', ')}`, e.code);
  }
}

const STALE_MS = 3 * 60 * 60 * 1000;

function closed(key) {
  const file = path.join(os.homedir(), '.himmel', 'state', 'jira-mirror', key.split('-')[0], `${key}.md`);
  let text;
  try { text = fs.readFileSync(file, 'utf8'); } catch (e) {
    if (e.code === 'ENOENT') return null;
    throw e;
  }
  return /^statusCategory: "Done"$/m.test(text.split('\n---\n')[0]);
}

const HOUR_MS = 60 * 60 * 1000, DAY_MS = 24 * HOUR_MS;
const THREAD_ID = /^(mcp|thread):|^[0-9a-f]{8}-[0-9a-f]{4}-/;
const keysOf = (l) => (l.tickets ?? '').split(',').filter(Boolean);
const names = (text, key) => new RegExp(`\\b${key}\\b`, 'i').test(text);

const oneLine = (text) => String(text).replace(/\s+/g, ' ').trim().slice(0, 120);

/** null where the file cannot be read or parsed: the finding then says which source was not checked. */
function readable(read) {
  try { return read(); } catch { return null; }
}

function dropped(doc, next) {
  const read = (file) => fs.readFileSync(file, 'utf8');
  const main = readable(() => read(doc)), kept = readable(() => read(next));
  if (main === null || kept === null) return null;
  const live = /^## Live state$([\s\S]*?)(?=^## |(?![\s\S]))/m.exec(main)?.[1] ?? '';
  const handoff = doc.replace(/\.md$/, '-HANDOFF.md'), held = `${live}\n${fs.existsSync(handoff) ? readable(() => read(handoff)) ?? '' : ''}`;
  return [...new Set(held.match(/\b[A-Z][A-Z0-9]*-\d+\b/g))].filter((key) => closed(key) === false && !names(kept, key));
}

export function drift(lines, log, now, { threads, prs, ahead, onMain, waits, said, undated, lost, unread }) {
  const found = unread.map((what) => `not checked: ${what} cannot be read`), live = lines.filter((l) => PLACES.includes(l.place));
  const open = new Set(threads?.map((t) => t.threadId)), running = threads?.filter((t) => t.state === 'running') ?? [];
  const manned = (l) => running.some((t) => t.threadId === l.owner || keysOf(l).includes(t.ticket));
  const lastWrite = (l, when) => log.findLast((w) => w.changes.some((c) => c.id === l.id && when(c)));
  if (!threads) found.push('not checked: the thread list cannot be read');
  if (!prs) found.push('not checked: the open pull requests cannot be read');
  const byId = new Map(threads?.map((t) => [t.threadId, t]));
  const leads = (t) => t.role === 'chief' || t.role === 'sub-chief';
  const onLine = (t) => live.some((l) => t.threadId === l.owner || keysOf(l).includes(t.ticket) || t.title.toLowerCase().includes(l.what.toLowerCase()));
  const covered = (t, seen = new Set()) => {
    if (!t || leads(t) || seen.has(t.threadId)) return false;
    seen.add(t.threadId);
    return onLine(t) || covered(byId.get(t.parent), seen);
  };
  for (const t of running) {
    if (leads(t) || t.role === 'judge' || /\breader\b/i.test(t.title) || covered(t)) continue;
    found.push(`outside: ${oneLine(t.title)} (${t.threadId}) is on no line`);
  }
  for (const l of live) {
    const keys = keysOf(l), done = keys.filter((k) => closed(k) === true), name = `${l.id} ${l.what}`;
    for (const k of keys.filter((k) => closed(k) === null)) found.push(`not checked: ${name}: ${k} is not in the local Jira copy`);
    if (done.length) found.push(`dead ticket: ${name}${done.length === keys.length ? ': every ticket is closed (' : ' names closed '}${done.join(',')}${done.length === keys.length ? ')' : ''}`);
    if (threads && THREAD_ID.test(l.owner ?? '') && !open.has(l.owner)) found.push(`settled owner: ${name}: ${l.owner} is not an open thread of this project`);
    if (l.place === 'front') {
      const spoke = Number.isFinite(Date.parse(l.sentence_at)) ? l.sentence_at : lastWrite(l, (c) => !c.before || c.before.sentence !== c.after.sentence)?.ts;
      if (spoke && now - Date.parse(spoke) > STALE_MS) found.push(`old state: ${name}: no new sentence since ${spoke}`);
      const moved = lastWrite(l, (c) => !c.before || c.before.place !== c.after.place || c.before.owner !== c.after.owner);
      const asked = prs?.some((p) => keys.some((k) => names(`${p.headRefName} ${p.title}`, k)) || p.headRefName === l.branch);
      const seen = threads?.filter((t) => t.threadId === l.owner || keysOf(l).includes(t.ticket)).map((t) => t.updatedAt ?? 0) ?? [];
      if (threads && prs && !manned(l) && !asked && moved && now - Math.max(Date.parse(moved.ts), ...seen) > HOUR_MS) found.push(`nobody on it: ${name}: no running agent and no open pull request`);
    } else if (l.branch && threads && prs && !manned(l) && !prs.some((p) => p.headRefName === l.branch)) {
      const work = ahead(l.branch);
      if (work === null) found.push(`lying: ${name}: branch ${l.branch} is not known here`);
      else if (work.unsure) found.push(`not checked: ${name}: whether branch ${l.branch} was merged`);
      else if (work.count && now - work.last > DAY_MS) found.push(`lying: ${name}: branch ${l.branch} has commits, no pull request and no agent for a day`);
    }
  }
  for (const w of waits) {
    const { taker, head } = w.metadata ?? {};
    if (!threads || !head || !THREAD_ID.test(taker ?? '') || open.has(taker)) continue;
    if (typeof head !== 'string') found.push(`not checked: ${oneLine(w.text)}: ${taker} is settled and drift cannot tell whether its patch is on main`);
    else {
      const there = onMain(head);
      if (there === null) found.push(`not checked: ${oneLine(w.text)}: ${taker} is settled and whether ${head} is on main`);
      else if (!there) found.push(`no taker: ${oneLine(w.text)}: ${taker} is settled and ${head} is not on main`);
    }
  }
  const recorded = Math.max(0, ...log.map((w) => Date.parse(w.ts)));
  const late = said.filter((ts) => Date.parse(ts) > recorded).sort().at(-1);
  if (late) found.push(`old record: a SHIFT or GOAL word of ${late} is newer than the record`);
  if (undated) found.push(`not checked: ${undated} SHIFT or GOAL words in the chief doc carry no date`);
  for (const key of lost) found.push(`not carried: ${key} is open, in the old chief's files and not in the successor's doc`);
  return found;
}

function tried(command, args, options) {
  const r = spawnSync(command, args, { encoding: 'utf8', maxBuffer: 16 * 1024 * 1024, ...options });
  return r.status === 0 ? r.stdout : null;
}
const json = (text) => (text === null ? null : JSON.parse(text));

function facts(opts) {
  const repo = opts.repo ?? path.resolve(HERE, '../..'), unread = [];
  const read = (file) => fs.readFileSync(file, 'utf8');
  const git = (...args) => tried('git', ['-C', repo, ...args]);
  const source = (what, get, none) => {
    const got = readable(get);
    if (got === null && what) unread.push(what);
    return got ?? none;
  };
  const threads = source(null, () => json(opts.threads ? read(opts.threads) : tried('bun', [path.join(HERE, 'drift-threads.ts'), process.env.HIMMEL_REPO || repo])), null);
  const prs = source(null, () => json(opts.prs ? read(opts.prs) : tried('gh', ['pr', 'list', '--state', 'open', '--limit', '500', '--json', 'headRefName,title'], { cwd: repo })), null);
  // Asks about the one commit, so the age of its merge does not matter; null = the question got no answer.
  const landed = (oid, tipOnly) => readable(() => {
    if (opts.merged) return JSON.parse(read(opts.merged)).some((p) => p.headRefOid.startsWith(oid));
    const asked = spawnSync('gh', ['api', `repos/{owner}/{repo}/commits/${oid}/pulls`, '--jq', '[.[] | select(.merged_at != null) | .head.sha]'], { cwd: repo, encoding: 'utf8' });
    // GitHub answers 422 for a commit it has never seen, so that one was never merged there.
    if (asked.status !== 0) return asked.stderr?.includes('(HTTP 422)') ? false : null;
    const heads = JSON.parse(asked.stdout);
    return tipOnly ? heads.includes(oid) : heads.length > 0;
  });
  const waits = opts.bucket ? source('the owed ledger', () => JSON.parse(run('bash', [path.join(HERE, '../handover/chief-kit/owe.sh'), 'list', '--bucket', opts.bucket, '--json'])).filter((w) => w.kind === 'step'), []) : [];
  const words = opts.doc ? source('the chief doc', () => [...read(opts.doc).matchAll(/\b(?:SHIFT|GOAL)\b +(?:(\d{4}-\d\d-\d\dT[\d:.]+(?:Z|[+-]\d\d:?\d\d)?)|\d\d:\d\d)/g)].map((m) => m[1] ?? null), []) : [];
  const said = words.filter(Boolean), undated = words.length - said.length;
  const main = git('rev-parse', '--verify', '--quiet', 'origin/main') !== null;
  if (!main) unread.push('origin/main');
  const ahead = (branch) => {
    if (path.isAbsolute(branch)) return fs.existsSync(branch) ? { count: 1, last: fs.statSync(branch).mtimeMs } : null;
    if (!main) return { count: 0, last: 0 };
    const out = git('log', '--format=%ct', `origin/main..${branch}`);
    if (out === null) return null;
    const times = out.split('\n').filter(Boolean);
    if (times.length) {
      const tip = git('rev-parse', branch)?.trim(), gone = tip ? landed(tip, true) : null;
      if (gone !== false) return { count: 0, last: 0, unsure: gone === null };
    }
    return { count: times.length, last: times.length ? Number(times[0]) * 1000 : 0 };
  };
  const lost = opts.doc && opts.next ? source('the chief doc or the successor doc', () => dropped(opts.doc, opts.next), []) : [];
  const onMain = (head) => {
    if (!main) return null;
    const full = git('rev-parse', '--verify', '--quiet', `${head}^{commit}`)?.trim() || head;
    return git('merge-base', '--is-ancestor', full, 'origin/main') !== null || landed(full, false);
  };
  return { threads, prs, waits, said, undated, lost, unread, ahead, onMain };
}

export function main(argv) {
  const [verb, ...rest] = argv, asked = parse(rest), { opts, words } = asked;
  if (verb === 'dispatch') {
    if (rest.length) usage();
    console.log(JSON.stringify(pointerThere(process.env) ? showOrder({ onlySwitched: true }) : null));
    return;
  }
  if (verb === 'show' || verb === 'cutover' || verb === 'rollback') {
    if (verb === 'show') {
      if (rest.length) usage();
    } else {
      if (words.length !== 1 || !opts.by?.trim() || (opts.role && opts.role !== 'chief') || (verb === 'cutover' && !opts.owner?.trim())) usage();
      if (Object.entries(opts).some(([k, v]) => !['by', 'role', 'owner'].includes(k) || v.startsWith('--') || v !== v.trim())) usage();
      switchOrder(verb, words[0], opts);
    }
    console.log(JSON.stringify(showOrder()));
    return;
  }
  if (verb === 'shift') shift(asked);
  else if (verb === 'state') {
    const [id, sentence] = words;
    if (words.length !== 2 || !opts.by) usage();
    write(opts, { id, data: { sentence, why: opts.why ?? 'state update', ...lineFields(opts) } });
  } else if (verb === 'import-lines') importLines(asked);
  else if (verb === 'drift') {
    if (words.length) usage();
    if (pointerThere(process.env) && showOrder({ onlySwitched: true }) === null) {
      console.log('not checked: a file owns the order of work, and drift reads the lines of the database');
      return;
    }
    for (const finding of drift(current(), rows('log'), Date.parse(process.env.HIMMEL_STATE_NOW ?? '') || Date.now(), facts(opts))) console.log(finding);
    return;
  }
  else if (verb === 'log') {
    if (rest.length) usage();
    for (const w of rows('log')) console.log(`${w.ts} ${w.actor}: ${w.why} [${w.changes.map((c) => `${c.id} ${c.before ? `${c.before.place} ${c.before.rank}` : 'new'} -> ${c.after.place} ${c.after.rank}`).join(', ')}]`);
    return;
  } else if (verb === 'at') {
    const time = words.length === 1 ? Date.parse(words[0]) : NaN;
    if (Number.isNaN(time)) usage();
    console.log(orderText(orderAt(rows('log'), time)));
    return;
  } else usage();
  console.log(orderText(current()));
}

if (process.argv[1] && fs.existsSync(process.argv[1]) && import.meta.url === pathToFileURL(fs.realpathSync(process.argv[1])).href) {
  try { main(process.argv.slice(2)); } catch (e) {
    if (!(e instanceof Stop || e instanceof StateDbError)) throw e;
    console.error(e.message);
    process.exit(e instanceof Stop ? e.code : e.exitCode);
  }
}
