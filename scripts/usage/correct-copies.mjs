#!/usr/bin/env node
// scripts/usage/correct-copies.mjs - run by hand: a usage store that counted copied calls keeps each call in one session file (docs/internals/usage-records.md, "Correcting stored copies").
//   correct-copies.mjs --store DIR --projects DIR [--until YYYY-MM-DD] [--apply]     without --apply it prints the figures per day and writes nothing in the store; --until leaves later days as they are
//   correct-copies.mjs --store DIR --undo DIR/before-copies-<time>     puts the states, the checkpoint and the length of records.jsonl back; exit 0 done, 1 refused or failed (the reason is on stderr)
import { createHash } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { appendFileSync, copyFileSync, cpSync, existsSync, mkdirSync, readFileSync, readdirSync, realpathSync, renameSync, rmSync, rmdirSync, statSync, truncateSync, writeFileSync } from 'node:fs';
import { basename, dirname, join, resolve } from 'node:path';
import { isMain } from '../lib/is-main.mjs';
import { collectionLock } from '../where-are-we/lib/runtime.mjs';
import { callRank, isCopied, madeFirst } from './copied-calls.mjs';
import { chunkLines, recount, uncount } from './phase-call-state.mjs';
import { posixCksum } from './window-pass.mjs';

const EMIT_JQ = readFileSync(new URL('./phase-emit.jq', import.meta.url), 'utf8');
const STATE_NAME = /^(\d+_\d+)_.*\.json$/;
const SESSIONS_PER_JQ = 500;
const json = (path) => JSON.parse(readFileSync(path, 'utf8'));
const sizeOf = (path) => statSync(path, { throwIfNoEntry: false })?.size ?? 0;
const sha256 = (path) => createHash('sha256').update(readFileSync(path)).digest('hex');
const add = (map, key, value) => (map.get(key) ?? map.set(key, []).get(key)).push(value);
const letSignalsIn = () => new Promise((done) => { setImmediate(done); });
const names = (dir) => {
  try { return readdirSync(dir); } catch (e) { if (e.code === 'ENOENT' || e.code === 'ENOTDIR') return []; throw e; }
};
function parsed(line) {
  try { return JSON.parse(line); } catch { return null; }
}

function openStore(dir) {
  const store = resolve(dir);
  const file = realpathSync(join(store, 'records.jsonl'));
  const beside = (leaf) => join(dirname(file), leaf);
  const states = join(store, 'phase-cost-state');
  const p = { store, file, states, emitted: join(states, 'emitted'), checkpoint: join(store, 'build-checkpoint.json'),
    lock: beside('.lock'), commit: beside('.commit'), staging: beside('.commit.new'), retired: beside('.commit.done') };
  for (const need of [p.emitted, p.checkpoint]) if (!existsSync(need)) throw new Error(`${need} is missing; run usage-compute.sh first`);
  if (existsSync(`${file}.journal.json`)) throw new Error('an interrupted compaction is pending; run usage-compute.sh first');
  return p;
}

function takeLock(p) {
  try { mkdirSync(p.lock); } catch (e) {
    if (e.code !== 'EEXIST') throw e;
    throw new Error(`store locked: ${p.lock} (remove it with rm -r if no run is active)`);
  }
  const pid = join(p.lock, 'pid');
  process.on('exit', () => {
    rmSync(p.staging, { recursive: true, force: true });
    rmSync(pid, { force: true });
    rmdirSync(p.lock);
  });
  for (const signal of ['SIGINT', 'SIGTERM', 'SIGHUP']) process.on(signal, () => process.exit(130));
  writeFileSync(pid, `${process.pid}\n`);
  collectionLock(p.file, undefined, { busy: 'store collect lock busy' });
}

function put(from, to) {
  const next = join(dirname(to), `.${basename(to)}.new`);
  copyFileSync(from, next);
  renameSync(next, to);
}

function applyCommit(p) {
  const append = join(p.commit, 'append.jsonl');
  const base = Number(readFileSync(join(p.commit, 'base'), 'utf8'));
  if (existsSync(join(p.commit, 'undo')) && sizeOf(p.file) > base) truncateSync(p.file, base);
  const written = sizeOf(p.file) - base;
  if (written < 0 || written > sizeOf(append)) throw new Error(`${p.file} does not fit the pending commit; refusing to apply ${p.commit}`);
  appendFileSync(p.file, readFileSync(append).subarray(written));
  for (const [dir, to] of [['states', p.states], ['emitted', p.emitted]]) {
    for (const name of names(join(p.commit, dir))) put(join(p.commit, dir, name), join(to, name));
  }
  put(join(p.commit, 'checkpoint.json'), p.checkpoint);
  if (existsSync(join(p.commit, 'copies-counted-until'))) put(join(p.commit, 'copies-counted-until'), join(p.store, 'copies-counted-until'));
  renameSync(p.commit, p.retired);
  rmSync(p.retired, { recursive: true });
}

function settleStoppedRun(p) {
  const halfBackups = names(p.store).filter((n) => /^before-copies-.*\.part$/.test(n)).map((n) => join(p.store, n));
  for (const left of [p.staging, p.retired, ...halfBackups]) rmSync(left, { recursive: true, force: true });
  if (!existsSync(p.commit)) return;
  applyCommit(p);
  console.log('applied the commit a stopped run left');
}

function transcripts(projects) {
  const files = new Map();
  const present = new Map();
  const found = (rel, unit) => {
    const session = basename(rel, '.jsonl');
    files.set(`${posixCksum(rel)}|${session}`, rel);
    present.set(`${unit ?? session}|${session}`, rel);
  };
  for (const slug of names(projects)) {
    for (const entry of names(join(projects, slug))) {
      if (entry.endsWith('.jsonl')) found(`${slug}/${entry}`);
      else for (const sub of names(join(projects, slug, entry, 'subagents'))) if (sub.endsWith('.jsonl')) found(`${slug}/${entry}/subagents/${sub}`, entry);
    }
  }
  return { files, present };
}

async function readStates(p, { files, present }, until) {
  const states = [];
  const holders = new Map();
  let oldFormat = 0;
  for (const name of names(p.states).filter((n) => STATE_NAME.test(n)).sort()) {
    await letSignalsIn();
    const s = json(join(p.states, name));
    if (s.schema !== 2) { oldFormat += 1; continue; }
    const { session, parent } = s.meta;
    const state = { name, session, parent, unit: parent ?? session, off: s.off, rel: files.get(`${STATE_NAME.exec(name)[1]}|${session}`),
      calls: Object.values(s.agg).reduce((sum, a) => sum + a.calls, 0) };
    states.push(state);
    for (const key in s.seen) {
      if (!/^[mr]:/.test(key) || !s.seen[key].attr) continue;
      add(holders, key, state);
      if (until && s.seen[key].attr.slice(0, until.length) > until) (state.later ??= new Set()).add(key);
    }
  }
  markMovedFiles(states, present);
  const parents = new Map();
  for (const s of states) if (s.parent !== null) parents.set(s.session, (parents.get(s.session) ?? new Set()).add(s.parent));
  const twice = new Set([...parents].filter(([, of]) => of.size > 1).map(([session]) => session));
  for (const s of states) s.leftOut = s.parent !== null && twice.has(s.session);
  if (states.length && !states.some((s) => s.rel)) throw new Error('no state belongs to a transcript under --projects; is it the right folder?');
  return { states, holders, oldFormat, namesTwice: twice.size };
}

const rowKey = (r) => `${r.day}|${r.session}|${r.phase}${(r.account ?? 'unknown') === 'unknown' ? '' : `|${r.account}`}`;
async function readRows(p) {
  const latest = new Map();
  const helperSessions = new Map();
  let n = 0;
  for (const [line] of chunkLines(p.file, sizeOf(p.file))) {
    if ((n += 1) % 10000 === 0) await letSignalsIn();
    if (!/"kind":"(phase-cost|route-call)"/.test(line)) continue;
    const r = parsed(line);
    if (r?.kind === 'phase-cost') latest.set(rowKey(r), line);
    if (r?.kind === 'route-call' && r.call === 'helper' && r.tool_use_id) helperSessions.set(r.tool_use_id, (helperSessions.get(r.tool_use_id) ?? new Set()).add(r.session));
  }
  let copiedRoutes = 0;
  for (const sessions of helperSessions.values()) copiedRoutes += sessions.size - 1;
  return { latest, copiedRoutes };
}

function markMovedFiles(states, present) {
  const sameFile = new Map();
  for (const s of states) add(sameFile, `${s.unit}|${s.session}`, s);
  for (const same of sameFile.values()) {
    const gone = same.filter((s) => !s.rel).sort((a, b) => b.off - a.off);
    for (const s of gone.length < same.length ? gone : gone.slice(1)) s.closed = true;
    if (gone.length === same.length) gone[0].nowAt = present.get(`${gone[0].unit}|${gone[0].session}`);
  }
}

function markClosedStates(states, latest) {
  const bySession = new Map();
  for (const s of states) if (!s.closed) add(bySession, s.session, s);
  const inRows = new Map();
  for (const line of latest.values()) {
    const r = JSON.parse(line);
    inRows.set(r.session, (inRows.get(r.session) ?? 0) + r.calls);
  }
  const sum = (list) => list.reduce((n, s) => n + s.calls, 0);
  for (const [session, group] of bySession) {
    const stored = inRows.get(session) ?? 0;
    const closed = stored !== sum(group) && stored === sum(group.filter((s) => s.rel));
    for (const s of group) s.closed = closed && !s.rel;
  }
  return bySession;
}

function ownCalls(projects, state, wanted) {
  const path = join(projects, state.rel ?? state.nowAt);
  const held = new Set();
  let first = Infinity;
  for (const [line] of chunkLines(path, Math.min(sizeOf(path), state.off))) {
    if (!line.includes('"type":"assistant"')) continue;
    const r = parsed(line);
    if (r?.type !== 'assistant' || !r.message?.usage) continue;
    const key = r.message.id ? `m:${r.message.id}` : `r:${r.requestId}`;
    if (isCopied(r)) { if (state.later?.has(key)) state.waits = true; continue; }
    first = Math.min(first, Date.parse(r.timestamp) || Infinity);
    if (wanted.has(key)) held.add(key);
  }
  state.rank = callRank({ copy: false, sub: state.parent !== null, first, born: statSync(path).birthtimeMs, path });
  return held;
}

function ownCallsOfMovingFile(projects, state, keys) {
  for (let tries = 0; state.rel ?? state.nowAt; tries += 1) {
    try { return ownCalls(projects, state, keys); } catch (e) {
      if (e.code !== 'ENOENT') throw e;
      state.rel = undefined;
      state.nowAt = tries < 3 ? transcripts(projects).present.get(`${state.unit}|${state.session}`) : undefined;
    }
  }
  return [];
}

async function planLosses(projects, holders, states, owed) {
  const wanted = new Map();
  const shared = [...holders].map(([key, list]) => [key, list.filter((s) => !s.closed && !s.leftOut)]).filter(([, list]) => list.length > 1);
  for (const [key, list] of shared) for (const s of list) if (s.rel ?? s.nowAt) wanted.set(s, (wanted.get(s) ?? new Set()).add(key));
  const original = new Map();
  for (const [state, keys] of wanted) {
    await letSignalsIn();
    for (const key of ownCallsOfMovingFile(projects, state, keys)) if (!original.has(key) || madeFirst(state.rank, original.get(key).rank)) original.set(key, state);
  }
  const losses = new Map();
  const heirs = new Map();
  let calls = 0;
  for (const [key, list] of shared) {
    const owner = original.get(key) ?? list.find((s) => !s.rel && !s.nowAt) ?? list.find((s) => s.rel) ?? list[0];
    const wait = (s) => s.later?.has(key) || (!original.has(key) && owner.later?.has(key));
    const others = list.filter((s) => s !== owner);
    for (const s of others.filter(wait)) s.waits = true;
    const losers = others.filter((s) => !wait(s));
    if (!losers.length) continue;
    calls += 1;
    if (!original.has(key)) heirs.set(key, owner);
    for (const s of losers) add(losses, s, key);
  }
  const changed = new Set([...owed, ...[...losses.keys()].map((s) => s.unit)]);
  for (const s of states.filter((x) => x.later && changed.has(x.unit) && !wanted.has(x))) {
    await letSignalsIn();
    ownCallsOfMovingFile(projects, s, new Set());
  }
  return { losses, heirs, calls, changed };
}

const forRows = ({ meta, agg, role, fp }) => JSON.stringify({ meta, agg, role, fp });
function rowsOf(sessions, stateLines, latest) {
  const inBatch = ([key]) => sessions.has(key.split('|')[1]);
  const stored = Object.fromEntries([...latest].filter(inBatch));
  const program = `input as $e | [$e] as $em | ${EMIT_JQ} | .rows[] | [ekey, tojson]`;
  const r = spawnSync('jq', ['-nc', program], { input: `${JSON.stringify(stored)}\n${stateLines.join('\n')}\n`, encoding: 'utf8', maxBuffer: 2 ** 30 });
  if (r.status !== 0) throw new Error(`jq could not build the rows: ${r.error?.message ?? r.stderr.slice(0, 500)}`);
  return r.stdout.split('\n').filter(Boolean).map((l) => JSON.parse(l)).filter(inBatch);
}

const tokens = ({ usage }) => Object.values(usage).reduce((sum, n) => sum + n, 0);
const isFuller = (a, b) => (tokens(a) - tokens(b) || a.nano - b.nano) > 0;
async function fullestCopies(p, { losses, heirs }) {
  const fullest = new Map();
  for (const [state, keys] of losses) {
    const named = keys.filter((key) => heirs.has(key));
    if (!named.length) continue;
    await letSignalsIn();
    const { seen } = json(join(p.states, state.name));
    for (const key of named) if (!fullest.has(key) || isFuller(seen[key], fullest.get(key))) fullest.set(key, seen[key]);
  }
  return fullest;
}

async function correctStates(p, plan, bySession, latest, keep) {
  const { losses, heirs } = plan;
  const corrected = new Map();
  const namedPerDay = new Map();
  const fullest = await fullestCopies(p, plan);
  const inherits = new Map();
  for (const [key, copy] of fullest) {
    add(inherits, heirs.get(key), key);
    const day = copy.attr.split('|')[0];
    namedPerDay.set(day, (namedPerDay.get(day) ?? 0) + 1);
  }
  for (const state of new Set([...losses.keys(), ...inherits.keys()])) {
    await letSignalsIn();
    const s = json(join(p.states, state.name));
    const lost = losses.get(state) ?? [];
    const raised = (inherits.get(state) ?? []).filter((key) => isFuller(fullest.get(key), s.seen[key]));
    if (!lost.length && !raised.length) continue;
    for (const key of lost) uncount(s, key);
    for (const key of raised) recount(s, key, fullest.get(key));
    corrected.set(state, forRows(s));
    keep(state.name, `${JSON.stringify(s)}\n`);
  }
  const sessions = [...new Set([...corrected.keys()].map((s) => s.session))];
  const rows = [];
  for (let i = 0; i < sessions.length; i += SESSIONS_PER_JQ) {
    await letSignalsIn();
    const batch = new Set(sessions.slice(i, i + SESSIONS_PER_JQ));
    const needed = new Set();
    for (const session of batch) for (const s of bySession.get(session)) for (const t of [s, ...(bySession.get(s.parent) ?? [])]) if (!t.closed) needed.add(t);
    const stateLines = [...needed].map((s) => corrected.get(s) ?? forRows(json(join(p.states, s.name))));
    for (const row of rowsOf(batch, stateLines, latest)) rows.push(row);
  }
  return { rows, namedPerDay };
}

function report(latest, rows, namedPerDay) {
  const days = new Map();
  for (const [side, map] of [['before', latest], ['after', new Map([...latest, ...rows])]]) {
    for (const line of map.values()) {
      const r = JSON.parse(line);
      if (!days.has(r.day)) days.set(r.day, { before: [0, 0, 0], after: [0, 0, 0] });
      [r.calls, r.cache_read, r.usd ?? 0].forEach((v, i) => { days.get(r.day)[side][i] += v; });
    }
  }
  const changed = new Set(rows.map(([key]) => key.split('|')[0]));
  return [...changed].sort().map((day) => {
    const { before, after } = days.get(day);
    return `${day}  calls ${before[0]} -> ${after[0]}  cache-read ${before[1]} -> ${after[1]}  usd ${before[2].toFixed(2)} -> ${after[2].toFixed(2)}  decided by name ${namedPerDay.get(day) ?? 0}`;
  });
}

const owedTickets = ({ units = {} }) => Object.keys(units).filter((unit) => units[unit].ticket_waits);
function markTickets({ units = {} }, changed, states) {
  const readable = new Set(states.filter((s) => s.rel ?? s.nowAt).map((s) => s.unit));
  const waiting = new Set(states.filter((s) => s.waits).map((s) => s.unit));
  const count = { again: 0, held: 0 };
  for (const unit of changed) {
    if (!readable.has(unit) || !units[unit]) continue;
    const { ticket_waits: _, ...entry } = units[unit];
    units[unit] = waiting.has(unit) ? { ...entry, ticket_waits: true } : { ...entry, fp: '' };
    count[waiting.has(unit) ? 'held' : 'again'] += 1;
  }
  return count;
}

const isBusy = (p) => existsSync(p.lock) || existsSync(p.commit);
function standOf(p) {
  const { ino, mtimeMs } = statSync(p.checkpoint);
  return `${ino} ${mtimeMs} ${sizeOf(p.file)}`;
}

function emittedName(p, unit) {
  const name = existsSync(join(p.emitted, `${unit}.json`)) ? `${unit}.json` : names(p.emitted).find((n) => n.startsWith(`_${posixCksum(unit)}_`));
  if (!name) throw new Error(`no emitted map for the session ${unit}`);
  return name;
}

function stageRows(p, rows, checkpoint) {
  const units = new Map();
  for (const [key, line] of rows) { const r = JSON.parse(line); add(units, r.parent ?? r.session, [key, line]); }
  for (const [unit, changed] of units) {
    const name = emittedName(p, unit);
    writeFileSync(join(p.staging, 'emitted', name), `${JSON.stringify({ ...json(join(p.emitted, name)), ...Object.fromEntries(changed) })}\n`);
  }
  writeFileSync(join(p.staging, 'append.jsonl'), rows.map(([, line]) => `${line}\n`).join(''));
  writeFileSync(join(p.staging, 'checkpoint.json'), `${JSON.stringify(checkpoint)}\n`);
  writeFileSync(join(p.staging, 'base'), `${sizeOf(p.file)}\n`);
}

function keepOldStore(p, comparison) {
  const backup = join(p.store, `before-copies-${new Date().toISOString().replace(/[-:.]/g, '')}`);
  const part = `${backup}.part`;
  const bytes = sizeOf(p.file);
  mkdirSync(part);
  cpSync(p.states, join(part, 'phase-cost-state'), { recursive: true });
  copyFileSync(p.checkpoint, join(part, 'build-checkpoint.json'));
  writeFileSync(join(part, 'comparison.txt'), comparison.join('\n') + '\n');
  if (existsSync(join(p.staging, 'copies-counted-until'))) copyFileSync(join(p.store, 'copies-counted-until'), join(part, 'copies-counted-until'));
  writeFileSync(join(part, 'records.bytes'), `${bytes}\n`);
  writeFileSync(join(part, 'after.json'), `${JSON.stringify({ bytes: bytes + sizeOf(join(p.staging, 'append.jsonl')), checkpoint: sha256(join(p.staging, 'checkpoint.json')) })}\n`);
  renameSync(part, backup);
  return backup;
}

async function correct(p, projects, apply, until) {
  if (!statSync(projects, { throwIfNoEntry: false })?.isDirectory()) throw new Error(`--projects is not a directory: ${projects}`);
  const stand = standOf(p);
  if (apply) { takeLock(p); settleStoppedRun(p); } else if (isBusy(p)) throw new Error('a run is active or was stopped in this store; try again after the next usage-compute.sh run');
  const { states, holders, oldFormat, namesTwice } = await readStates(p, transcripts(projects), until);
  const { latest, copiedRoutes } = await readRows(p);
  const bySession = markClosedStates(states, latest);
  const checkpoint = json(p.checkpoint);
  const plan = await planLosses(projects, holders, states, owedTickets(checkpoint));
  const byName = plan.heirs.size;
  if (apply) for (const dir of ['states', 'emitted']) mkdirSync(join(p.staging, dir), { recursive: true });
  const keep = apply ? (name, text) => writeFileSync(join(p.staging, 'states', name), text) : () => {};
  const corrected = await correctStates(p, plan, bySession, latest, keep);
  const { namedPerDay } = corrected;
  const rows = corrected.rows.filter(([key]) => !until || key.split('|')[0] <= until);
  const { again, held } = markTickets(checkpoint, plan.changed, states);
  if (!apply && (isBusy(p) || standOf(p) !== stand)) throw new Error('a usage-compute.sh run wrote to the store meanwhile; nothing is shown, try again when it has ended');
  if (until) console.log(`days after ${until} are left as they are`);
  console.log(`route-call rows that repeat a helper's tool id in another session, left as they are: ${copiedRoutes}`);
  if (oldFormat) console.log(`states in the old format, left as they are: ${oldFormat}`);
  if (namesTwice) console.log(`helper names under two parents, left as they are: ${namesTwice}`);
  console.log(`calls decided by name: ${byName}${byName ? '; the sums are right, the session may be the wrong one' : ''}`);
  let coverage;
  const marker = join(p.store, 'copies-counted-until');
  if (states.length && !oldFormat && !namesTwice && existsSync(marker)) {
    const [last, covered = '0000-00-00'] = readFileSync(marker, 'utf8').trim().split('\n');
    const through = until && until < last ? until : last;
    if (through > covered) coverage = [last, through].join('\n') + '\n';
  }
  if (plan.losses.size === 0 && !again && !coverage) { console.log(`no call${until ? ` up to ${until}` : ''} is counted in more than one session file: nothing to do`); return; }
  const comparison = report(latest, rows, namedPerDay);
  for (const line of comparison) console.log(line);
  console.log(`calls counted in more than one session file: ${plan.calls}, taken out of ${plan.losses.size} files; ${rows.length} rows change (days without a change are not listed)`);
  console.log(`ticket totals: ${again} sessions are read again by the next usage-compute.sh run`);
  if (held) console.log(`ticket totals: ${held} sessions wait, because they also hold copied calls after ${until}`);
  if (!apply) { console.log('nothing was written; --apply makes the change'); return; }
  stageRows(p, rows, checkpoint);
  if (coverage) writeFileSync(join(p.staging, 'copies-counted-until'), coverage);
  const backup = keepOldStore(p, comparison);
  renameSync(p.staging, p.commit);
  applyCommit(p);
  console.log(`done; to take it back before the next usage-compute.sh run: --undo ${backup}`);
}

function undo(p, backup) {
  const after = json(join(backup, 'after.json'));
  const before = { bytes: Number(readFileSync(join(backup, 'records.bytes'), 'utf8')), checkpoint: sha256(join(backup, 'build-checkpoint.json')) };
  takeLock(p);
  settleStoppedRun(p);
  if (![before.bytes, after.bytes].includes(sizeOf(p.file)) || ![before.checkpoint, after.checkpoint].includes(sha256(p.checkpoint))) {
    throw new Error('usage-compute.sh has written to the store since then; nothing was taken back');
  }
  for (const [dir, from] of [['states', 'phase-cost-state'], ['emitted', 'phase-cost-state/emitted']]) {
    mkdirSync(join(p.staging, dir), { recursive: true });
    for (const name of names(join(backup, from)).filter((n) => n.endsWith('.json'))) copyFileSync(join(backup, from, name), join(p.staging, dir, name));
  }
  copyFileSync(join(backup, 'build-checkpoint.json'), join(p.staging, 'checkpoint.json'));
  if (existsSync(join(backup, 'copies-counted-until'))) copyFileSync(join(backup, 'copies-counted-until'), join(p.staging, 'copies-counted-until'));
  for (const [name, text] of [['append.jsonl', ''], ['base', `${before.bytes}\n`], ['undo', '']]) writeFileSync(join(p.staging, name), text);
  renameSync(p.staging, p.commit);
  applyCommit(p);
  console.log(`the store is as it was before ${basename(backup)}`);
}

async function main(argv) {
  const a = {};
  for (let i = 0; i < argv.length; i += 1) {
    const name = /^--(store|projects|undo|until|apply)$/.exec(argv[i])?.[1];
    if (!name || (name !== 'apply' && !argv[i + 1])) throw new Error(`unusable argument ${argv[i]}`);
    a[name] = name === 'apply' ? true : argv[(i += 1)];
  }
  if (!a.store || Boolean(a.undo) === Boolean(a.projects) || (a.undo && (a.apply || a.until))) throw new Error('usage: --store DIR --projects DIR [--until YYYY-MM-DD] [--apply] | --store DIR --undo DIR');
  if (a.until && !/^\d{4}-\d\d-\d\d$/.test(a.until)) throw new Error(`--until takes a day as YYYY-MM-DD, not ${a.until}`);
  const p = openStore(a.store);
  if (a.undo) undo(p, resolve(a.undo)); else await correct(p, resolve(a.projects), Boolean(a.apply), a.until);
}

if (isMain(import.meta.url)) {
  main(process.argv.slice(2)).catch((e) => {
    console.error(`correct-copies: ${e.message}`);
    process.exitCode = 1;
  });
}
