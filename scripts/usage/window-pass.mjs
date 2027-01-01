#!/usr/bin/env node
// scripts/usage/window-pass.mjs - reads every transcript of one usage-compute.sh window in one process.
//   plan: unit, rel, state key, saved schema (0 = none), saved offset per transcript. read: links the transcripts for attribution, folds their new bytes into states, writes the route-call facts; prints how many it read.
import { existsSync, mkdirSync, readFileSync, readdirSync, statSync, symlinkSync, writeFileSync, openSync, readSync, closeSync } from 'node:fs';
import { basename, dirname, join } from 'node:path';
import { loadPrices } from '../lanes/model-price.mjs';
import { isMain } from '../lib/is-main.mjs';
import { isCopied } from './copied-calls.mjs';
import { InputError, applyChunk, chunkLines, dayFormatter, loadIntervals, loadState } from './phase-call-state.mjs';

const NEWLINE = 10;
const isObject = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
const or = (v, fallback) => (v === undefined || v === null || v === false ? fallback : v);
const isFile = (p) => statSync(p, { throwIfNoEntry: false })?.isFile() ?? false;
const isDir = (p) => statSync(p, { throwIfNoEntry: false })?.isDirectory() ?? false;
const lines = (path) => readFileSync(path, 'utf8').split('\n').filter((l) => l !== '');
const json = (path) => JSON.parse(readFileSync(path, 'utf8'));
function parsed(line) {
  try { return JSON.parse(line); } catch { return undefined; }
}
function jsonOr(path, fallback) {
  try { return json(path); } catch { return fallback; }
}
const isGone = (path) => !statSync(path, { throwIfNoEntry: false });
function unlessGone(path, read, fallback) {
  try { return read(); } catch (e) {
    if (isGone(path)) return fallback;
    throw e;
  }
}

const CRC = Uint32Array.from({ length: 256 }, (_, i) => {
  let c = i << 24;
  for (let k = 0; k < 8; k++) c = c & 0x80000000 ? (c << 1) ^ 0x04c11db7 : c << 1;
  return c >>> 0;
});
export function posixCksum(text) {
  const bytes = Buffer.from(text, 'utf8');
  let c = 0;
  const step = (b) => { c = ((c << 8) ^ CRC[((c >>> 24) ^ b) & 0xff]) >>> 0; };
  for (const b of bytes) step(b);
  for (let n = bytes.length; n > 0; n = Math.floor(n / 256)) step(n & 0xff);
  return `${~c >>> 0}_${bytes.length}`;
}

function plan({ names, states }) {
  return lines(names).map((line) => {
    const [unit, rel, tail] = line.split('\t');
    const key = `${posixCksum(rel)}_${tail}`;
    const path = join(states, `${key}.json`);
    let saved = [0, 0];
    if (isFile(path)) {
      const s = jsonOr(path, null);
      if (!isObject(s)) throw new Error(`cannot read the saved state of ${rel}`);
      saved = [or(s.schema, 1), or(s.off, 0)];
    }
    return `${[unit, rel, key, ...saved].join('\t')}\n`;
  }).join('');
}

function endOfLastWholeLine(path, from, size) {
  const fd = openSync(path, 'r');
  try {
    const buf = Buffer.allocUnsafe(64 * 1024);
    for (let end = size; end > from;) {
      const start = Math.max(from, end - buf.length);
      const n = readSync(fd, buf, 0, end - start, start);
      const endsInCrashPadding = end === size && n > 0 && buf[n - 1] === 0;
      if (endsInCrashPadding) return size;
      const at = buf.subarray(0, n).lastIndexOf(NEWLINE);
      if (at !== -1) return start + at + 1;
      end = start;
    }
    return from;
  } finally { closeSync(fd); }
}

function firstPromptClass(path, size) {
  for (const [line] of chunkLines(path, size)) {
    if (!line.includes('"type":"user"')) continue;
    const r = parsed(line);
    if (!isObject(r) || r.type !== 'user') return '';
    const content = r.message?.content;
    const text = typeof content === 'string' ? content : or((Array.isArray(content) ? content : []).find((b) => b?.type === 'text')?.text, '');
    if (typeof text !== 'string') return '';
    if (text.startsWith('[critic-first-pass]') || text.startsWith('Read ./review-prompt.md')) return 'critic';
    return text.startsWith('You are the release manager') ? 'release-mgr' : 'none';
  }
  return '';
}

function transcriptMeta(path, fp) {
  const dir = dirname(path);
  const sub = basename(dir) === 'subagents';
  return {
    session: basename(path, '.jsonl'),
    parent: sub ? basename(dirname(dir)) : null,
    agent_type: sub ? String(or(jsonOr(path.replace(/\.jsonl$/, '.meta.json'), null)?.agentType, '')) : '',
    fp,
  };
}

const SHORT_PATH_STATE = /^\d+_\d+_\.json$/;
const sumsOf = (rows, fields) => fields.map((f) => rows.reduce((sum, r) => sum + r[f], 0)).join(' ');
const sumsOfRows = (rows) => sumsOf(rows, ['calls', 'in', 'out', 'cache_read', 'cc_5m', 'cc_1h']);
const sumsOfState = ({ agg }) => sumsOf(Object.values(agg), ['calls', 'i', 'o', 'cr', 'c5', 'c1']);
const nanoOfRows = (rows) => Math.round(rows.reduce((sum, r) => sum + (r.usd ?? 0), 0) * 1e9);
const nanoOfState = ({ agg }) => Object.values(agg).reduce((sum, a) => sum + a.nano, 0);
function keysOfDeletedFiles(states, namesOf, emitted, { unit, ukey, files }) {
  const path = join(emitted, `${ukey}.json`);
  if (!isFile(path)) return [];
  const have = new Set(files.map((f) => basename(f.rel, '.jsonl')));
  const counted = Object.values(json(path)).map((row) => JSON.parse(row)).filter((r) => r.calls !== 0 && !have.has(r.session));
  return [...new Set(counted.map((r) => r.session))].flatMap((session) => {
    const end = `${`${session}.jsonl`.replace(/[^A-Za-z0-9._-]/g, '_').slice(-60)}.json`;
    const rows = counted.filter((r) => r.session === session);
    const [sums, nano] = [sumsOfRows(rows), nanoOfRows(rows)];
    const fits = (state) => (sumsOfState(state) !== sums ? 0 : nanoOfState(state) !== nano ? 1 : 2);
    const saved = namesOf().filter((name) => name.endsWith(end) || SHORT_PATH_STATE.test(name)).map((name) => ({ name, ...json(join(states, name)) }))
      .filter(({ schema, meta }) => schema === 2 && meta.session === session && (meta.parent ?? session) === unit);
    const last = saved.sort((a, b) => fits(b) - fits(a) || b.off - a.off || (a.name < b.name ? -1 : 1))[0];
    return last ? [`${last.name.slice(0, -'.json'.length)}\n`] : [];
  });
}

function foldStates({ projects, launches, files, pending, states, emitted, intervals, 'out-states': outStates, 'out-keys': outKeys }, units) {
  const roles = json(launches);
  const held = new Set(lines(pending));
  const keys = [];
  let names;
  const namesOf = () => (names ??= isDir(states) ? readdirSync(states) : []);
  for (const u of units) if (!held.has(u.unit)) keys.push(...keysOfDeletedFiles(states, namesOf, emitted, u));
  let shared;
  let read = 0;
  for (const line of lines(files)) {
    const [unit, rel, key, schema, saved] = line.split('\t');
    const path = join(projects, rel);
    const stat = held.has(unit) ? undefined : statSync(path, { throwIfNoEntry: false });
    if (!stat?.isFile()) {
      if (!held.has(unit) && schema === '2') keys.push(`${key}\n`);
      continue;
    }
    keys.push(`${key}\n`);
    const { size } = stat;
    let next;
    const replay = schema === '0' || schema === '1' || (schema === '2' && size < Number(saved));
    const start = replay ? 0 : Number(saved);
    if (size <= start) continue;
    try {
      const end = endOfLastWholeLine(path, start, size);
      if (end <= start) continue;
      shared ??= { prices: loadPrices(), fmt: dayFormatter(), intervals: loadIntervals(intervals) };
      const state = loadState(replay ? null : join(states, `${key}.json`));
      const meta = transcriptMeta(path, state.fp ? '' : firstPromptClass(path, size));
      const role = meta.parent ? null : roles[meta.session]?.role;
      next = applyChunk(state, { chunk: path, base: start, start, end, meta, role, ...shared });
    } catch (e) {
      if (isGone(path)) continue;
      throw new Error(`phase-cost pass failed on ${path} (exit ${e instanceof InputError ? e.exit : 1}): ${e.message}`);
    }
    writeFileSync(join(outStates, `${key}.json`), `${JSON.stringify(next)}\n`);
    read += 1;
  }
  writeFileSync(outKeys, keys.join(''));
  return read;
}

const isTurn = (r) => isObject(r) && isObject(r.message) && r.message.model !== '<synthetic>';
function lastTurn(assistantLines) {
  const r = assistantLines.slice(-40).map(parsed).findLast((v) => isTurn(v) && or(v.message.model, null) !== null);
  return r ? { m: r.message.model, e: or(r.effort, or(r.perTurnEffort, null)), ts: or(r.timestamp, '') } : null;
}
function callCounts(assistantLines) {
  const usage = new Map();
  for (const r of assistantLines.map(parsed)) if (isTurn(r) && (r.message.id ?? null) !== null) usage.set(r.message.id, or(r.message.usage, {}));
  if (usage.size === 0) return { n: null, o: null };
  const prompt = (u) => or(u.input_tokens, 0) + or(u.cache_read_input_tokens, 0) + or(u.cache_creation_input_tokens, 0);
  return { n: usage.size, o: [...usage.values()].filter((u) => prompt(u) > 100000).length };
}
function assistantLinesOf(path) {
  const kept = [];
  for (const [line] of chunkLines(path, statSync(path).size)) if (line.includes('"type":"assistant"')) kept.push(line);
  return kept;
}

function helperRun(base, use, agent) {
  const unjoined = { eff: null, meta_type: '', n: null, o: null };
  if (typeof agent !== 'string' || !/^[A-Za-z0-9_-]+$/.test(agent)) return unjoined;
  const transcript = join(base, `agent-${agent}.jsonl`);
  const meta = jsonOr(join(base, `agent-${agent}.meta.json`), null);
  if (!isObject(meta) || !isFile(transcript) || typeof use.id !== 'string' || meta.toolUseId !== use.id) return unjoined;
  const turns = unlessGone(transcript, () => assistantLinesOf(transcript), null);
  if (turns === null) return unjoined;
  return { eff: lastTurn(turns), meta_type: or(meta.agentType, ''), ...callCounts(turns) };
}

function routeFactsOf(path, unit) {
  const turns = [];
  const uses = [];
  const agents = new Map();
  let first = '';
  for (const [line] of chunkLines(path, statSync(path).size)) {
    first ||= /"timestamp":"([^"]*)"/.exec(line)?.[1] ?? '';
    if (line.includes('"type":"assistant"')) {
      turns.push(line);
      if (turns.length > 40) turns.shift();
    }
    if (!/"name":"(Agent|Task)"|"agentId"/.test(line)) continue;
    const r = parsed(line);
    if (!isObject(r) || !Array.isArray(r.message?.content)) continue;
    for (const b of r.message.content.filter(isObject)) {
      if (r.type === 'assistant' && !isCopied(r) && b.type === 'tool_use' && (b.name === 'Agent' || b.name === 'Task')) {
        uses.push({ id: b.id ?? null, st: or(b.input?.subagent_type, null), model: or(b.input?.model, null), effort: or(b.input?.effort, null), ts: or(r.timestamp, '') });
      }
      if (b.type === 'tool_result' && isObject(r.toolUseResult) && (r.toolUseResult.agentId ?? null) !== null) agents.set(b.tool_use_id, r.toolUseResult.agentId);
    }
  }
  const base = join(path.replace(/\.jsonl$/, ''), 'subagents');
  const calls = uses.map((use) => ({ ...use, ...helperRun(base, use, agents.get(use.id)) }));
  return `${JSON.stringify({ session: unit, first, top: lastTurn(turns), calls })}\n`;
}

function routeFacts(projects, { unit, files }) {
  const rel = files.find((f) => !f.sub)?.rel;
  const path = rel === undefined ? null : join(projects, rel);
  if (path === null || !isFile(path)) return '';
  return unlessGone(path, () => routeFactsOf(path, unit), '');
}

function linkTranscripts(projects, shim, units) {
  units.forEach(({ unit, files }, i) => {
    for (const { rel, sub, j } of files) {
      const dir = join(shim, `u${i}-${j}`, ...(sub ? [unit, 'subagents'] : []));
      if (!existsSync(dir)) mkdirSync(dir, { recursive: true });
      symlinkSync(join(projects, rel), join(dir, basename(rel)));
    }
  });
}

function readWindow(a) {
  const units = json(a.units);
  linkTranscripts(a.projects, a.shim, units);
  const read = foldStates(a, units);
  writeFileSync(a['out-routes'], units.map((u) => routeFacts(a.projects, u)).join(''));
  return `${read}\n`;
}

function planAndRead(a) {
  const planned = plan(a);
  writeFileSync(a.files, planned);
  const legacy = planned.split('\n').some((l) => l.split('\t')[3] === '1');
  return legacy ? 'legacy\n' : readWindow(a);
}

const READ_ARGS = ['projects', 'launches', 'units', 'files', 'pending', 'states', 'emitted', 'intervals', 'shim', 'out-states', 'out-keys', 'out-routes'];
const COMMANDS = {
  window: [planAndRead, ['names', ...READ_ARGS]],
  read: [readWindow, READ_ARGS],
};
function main([command, ...argv]) {
  const [run, wanted] = COMMANDS[command] ?? [];
  if (!run) throw new Error(`window-pass: unknown command ${command}`);
  const a = {};
  for (let i = 0; i < argv.length; i += 2) a[argv[i].replace(/^--/, '')] = argv[i + 1];
  for (const k of wanted) if (!a[k]) throw new Error(`window-pass ${command}: --${k} is required`);
  return run(a);
}

if (isMain(import.meta.url)) {
  try {
    process.stdout.write(main(process.argv.slice(2)));
  } catch (e) {
    console.error(e.message);
    process.exitCode = 1;
  }
}
