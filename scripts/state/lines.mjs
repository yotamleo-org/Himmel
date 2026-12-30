// Cutover appends line events directly. Later moves use `himmel-state row line`.
import { spawnSync } from 'node:child_process';
import { pointerThere, showOrder, switchOrder } from './chief-order.mjs';
import { StateDbError } from './db.mjs';
import fs from 'node:fs';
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
  '       node scripts/state/lines.mjs heading <sentence> --by <who> --why <words>',
  '       node scripts/state/lines.mjs log | at <time> | import-lines --by <who> --owner <who>',
  '       node scripts/state/lines.mjs show | dispatch | cutover <work-dir> --by <who> --owner <default> | rollback <work-dir> --by <who>',
].join('\n');
const MOVES = { '--front': 'front', '--behind': 'behind', '--park': 'parked', '--drop': 'dropped' };
const FLAGS = ['--by', '--why', '--tickets', '--owner', '--back', '--state', '--branch', '--runs', '--role'];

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
const current = () => rows('list').map((r) => ({ id: r.id, place: r.state, ...r.body }));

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

/** After a write, a read that fails is said as such and does not end as a failed command. */
function readBack(print, made) {
  try { console.log(print()); } catch (e) {
    const said = made?.existing ? 'Nothing needed changing, but the order could not be read.' : 'The change is saved, but the order could not be read.';
    console.error(`${e.message}\n${said} Do not run it again; look first with: node scripts/state/lines.mjs log`);
  }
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
  let made;
  if (verb === 'shift') made = shift(asked);
  else if (verb === 'state') {
    const [id, sentence] = words;
    if (words.length !== 2 || !opts.by) usage();
    made = write(opts, { id, data: { sentence, why: opts.why ?? 'state update', ...lineFields(opts) } });
  } else if (verb === 'heading') {
    if (words.length !== 1 || !opts.by || !opts.why) usage();
    run(process.execPath, [CLI, 'row', 'heading', JSON.stringify({ actor: opts.by, role: opts.role ?? 'chief', data: { text: words[0], why: opts.why } })]);
    console.log(`heading: ${words[0]}`);
  } else if (verb === 'import-lines') importLines(asked);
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
  readBack(() => orderText(current()), made);
}

if (process.argv[1] && fs.existsSync(process.argv[1]) && import.meta.url === pathToFileURL(fs.realpathSync(process.argv[1])).href) {
  try { main(process.argv.slice(2)); } catch (e) {
    if (!(e instanceof Stop || e instanceof StateDbError)) throw e;
    console.error(e.message);
    process.exit(e instanceof Stop ? e.code : e.exitCode);
  }
}
