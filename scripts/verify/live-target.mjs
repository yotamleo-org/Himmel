#!/usr/bin/env node
/*
# standalone-cli: chief — see which machine a change needs
usage: live-target.mjs route --key <KEY>... [--changed-file <path>...] [--recorded <target>] [--pick] [--json] */
import { spawnSync } from 'node:child_process';
import { readFileSync, statSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const NAMES = ['sandbox', 'container', 'full_vm', 'tart', 'microvm', 'boat'];
const RECORDABLE = ['sandbox', 'container', 'microvm', 'full_vm'];
const USAGE = 'usage: live-target.mjs route --key <KEY>... [--changed-file <path>...] [--recorded <target>] [--pick] [--json]';

class Fail extends Error {
  constructor(code, message) {
    super(message);
    this.code = code;
  }
}
const fail = (code, message) => { throw new Fail(code, message); };

function parseArgs(argv) {
  const [verb, ...rest] = argv;
  if (verb !== 'route') fail(2, USAGE);
  const o = { keys: [], changed: [], recorded: null, pick: false, json: false };
  for (let i = 0; i < rest.length; i++) {
    const a = rest[i];
    if (a === '--pick') o.pick = true;
    else if (a === '--json') o.json = true;
    else if (a === '--key' || a === '--changed-file' || a === '--recorded') {
      const v = rest[++i];
      if (v === undefined || v.startsWith('--')) fail(2, `${a} needs a value`);
      if (a === '--key') o.keys.push(v);
      else if (a === '--changed-file') o.changed.push(v);
      else o.recorded = v;
    } else fail(2, `unknown argument ${a}\n${USAGE}`);
  }
  if (o.keys.length === 0) fail(2, `at least one --key is needed\n${USAGE}`);
  for (const k of o.keys) if (!/^[A-Z][A-Z0-9]*-[0-9]+$/.test(k)) fail(2, `not a ticket key: ${k}`);
  for (const p of o.changed) if (p === '' || p.includes('\n')) fail(2, 'a changed path is empty or holds a newline');
  for (const p of o.changed) if (p.startsWith('/') || p.split('/').some((s) => s === '.' || s === '..' || s === '')) fail(2, `a changed path is not a plain repo-relative path: ${p}`);
  o.keys = [...new Set(o.keys)];
  o.changed = [...new Set(o.changed)];
  return o;
}

function loadTable() {
  const bad = (why) => fail(5, `live-targets.json: ${why}`);
  let t;
  try { t = JSON.parse(readFileSync(join(HERE, 'live-targets.json'), 'utf8')); } catch (e) { return bad(`cannot read (${e.message})`); }
  const obj = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
  if (!obj(t) || t.schema !== 1) bad('schema is not 1');
  if (!obj(t.targets)) bad('targets is missing');
  for (const n of Object.keys(t.targets)) if (!NAMES.includes(n)) bad(`unknown target ${n}`);
  for (const n of NAMES) {
    const r = t.targets[n];
    if (!obj(r) || !Number.isFinite(r.rank)) bad(`target ${n} has no rank`);
    if (n === 'sandbox') {
      if (r.rank !== 0 || r.backend !== undefined) bad('sandbox must have rank 0 and no backend');
      continue;
    }
    for (const f of ['backend', 'capability']) if (typeof r[f] !== 'string' || r[f] === '') bad(`target ${n} has no ${f}`);
    if (!(r.profile === null || (typeof r.profile === 'string' && r.profile !== ''))) bad(`target ${n} has a bad profile`);
    if (!['observe', 'enforce'].includes(r.gate)) bad(`target ${n} has gate ${JSON.stringify(r.gate)}`);
    if (typeof r.loop !== 'boolean' || typeof r.billed !== 'boolean') bad(`target ${n} needs boolean loop and billed`);
    if (r.gate === 'enforce' && !r.loop) bad(`target ${n} is enforced but has no loop`);
  }
  if (!Array.isArray(t.floor) || t.floor.length === 0) bad('floor is missing');
  for (const row of t.floor) {
    if (!obj(row) || typeof row.prefix !== 'string' || row.prefix === '') bad('a floor row has no prefix');
    if (!NAMES.includes(row.target) || row.target === 'sandbox') bad(`a floor row names target ${JSON.stringify(row.target)}`);
    if (row.always !== undefined && typeof row.always !== 'boolean') bad('a floor row has a bad always');
  }
  return t;
}

const matches = (row, path, darwin) => {
  if (row.prefix === '@darwin') return darwin.has(path);
  return row.prefix.endsWith('/') ? path.startsWith(row.prefix) : path === row.prefix;
};

function runtimePaths(paths) {
  const r = spawnSync('bash', [join(HERE, '..', 'evidence', 'required.sh'), 'runtime', ...paths], { encoding: 'utf8' });
  if (r.error || r.status !== 0) fail(4, `required.sh runtime failed (${r.error ? r.error.message : `exit ${r.status}`})`);
  return new Set(r.stdout.split('\n').filter(Boolean));
}

function darwinPaths(paths) {
  let tsv;
  try { tsv = readFileSync(join(HERE, 'paths.tsv'), 'utf8'); } catch (e) { return fail(4, `cannot read paths.tsv (${e.message})`); }
  const hit = new Set();
  for (const line of tsv.split('\n')) {
    const [cls, ere, ...extra] = line.replace(/\r$/, '').split('\t');
    if (cls !== 'darwin') {
      if (cls.trim().toLowerCase().startsWith('darwin')) fail(4, `paths.tsv: the first field of a darwin row must be exactly darwin: ${line}`);
      continue;
    }
    if (!ere || extra.length) fail(4, `paths.tsv: a darwin row is not two columns: ${line}`);
    const r = spawnSync('grep', ['-E', '-n', '-e', ere], { input: `${paths.join('\n')}\n`, encoding: 'utf8' });
    if (r.status !== 0 && r.status !== 1) fail(4, `paths.tsv: bad pattern ${ere}`);
    for (const l of r.stdout.split('\n').filter(Boolean)) hit.add(paths[Number(l.split(':')[0]) - 1]);
  }
  return hit;
}

function recordedTarget(key) {
  const r = spawnSync(process.execPath, [join(HERE, '..', 'state', 'himmel-state.mjs'), 'proof', 'list', key], { encoding: 'utf8', timeout: 30000 });
  if (r.error || r.status !== 0) fail(4, `proof list ${key} failed (${r.error ? r.error.message : `exit ${r.status}`})`);
  const text = r.stdout.trim();
  if (text === '') fail(4, `proof list ${key} printed nothing: the station has no state database (himmel-state.mjs enable)`);
  let rows;
  try { rows = JSON.parse(text); } catch { return fail(4, `proof list ${key} did not print JSON`); }
  if (!Array.isArray(rows)) fail(4, `proof list ${key} did not print a list`);
  if (rows.length === 0) return 'sandbox';
  const row = rows.find((x) => x && x.ticket === key);
  if (!row || !RECORDABLE.includes(row.proof_target)) fail(4, `proof list ${key} has an unknown proof target`);
  return row.proof_target;
}

function pickMachine(row, env) {
  const registry = env.HIMMEL_MACHINES_CONFIG || join(env.HOME || homedir(), '.himmel', 'machines.json');
  try { statSync(registry); } catch (e) {
    if (e.code !== 'ENOENT') fail(4, `cannot read the machine registry (${e.message})`);
    return row.capability === 'vbox-vm' ? 'local' : null;
  }
  const r = spawnSync(process.execPath, [join(HERE, '..', 'lanes', 'balance-machines.mjs'), 'pick', '--capability', row.capability, '--occupancy-json', '-', '--json'], { encoding: 'utf8', env, input: '{}' });
  if (r.error) fail(4, `balance-machines.mjs pick failed (${r.error.message})`);
  if (r.status === 3) return null;
  if (r.status !== 0) fail(4, `balance-machines.mjs pick exited ${r.status}`);
  let id;
  try { id = JSON.parse(r.stdout).id; } catch { return fail(4, 'balance-machines.mjs pick printed no JSON'); }
  if (typeof id !== 'string' || id === '') fail(4, 'balance-machines.mjs pick printed no machine id');
  return id;
}

function route(o, env) {
  const table = loadTable();
  const result = { keys: o.keys, kept: [], required: [] };
  if (o.changed.length === 0) return { result, code: 0 };
  const runtime = runtimePaths(o.changed);
  const always = (p) => table.floor.some((row) => row.always && matches(row, p, new Set()));
  result.kept = o.changed.filter((p) => runtime.has(p) || always(p));
  if (result.kept.length === 0) return { result, code: 0 };

  const darwin = table.floor.some((row) => row.prefix === '@darwin') ? darwinPaths(result.kept) : new Set();
  const found = new Map();
  for (const p of result.kept) {
    const row = table.floor.find((r) => matches(r, p, darwin));
    if (!row) continue;
    if (!found.has(row.target)) found.set(row.target, []);
    found.get(row.target).push(p);
  }
  const rows = [];
  const add = (name, reason) => {
    const t = table.targets[name];
    rows.push({ target: name, backend: t.backend, capability: t.capability, profile: t.profile, gate: t.gate, loop: t.loop, reason, machine: null });
  };
  for (const [name, paths] of found) add(name, `path floor: ${paths[0]}${paths.length > 1 ? ` and ${paths.length - 1} more` : ''}`);

  const top = Math.max(0, ...[...found.keys()].map((n) => table.targets[n].rank));
  let best = null;
  for (const key of o.keys) {
    const name = o.recorded ?? recordedTarget(key);
    if (!NAMES.includes(name)) fail(4, `unknown recorded target ${name}`);
    if (!best || table.targets[name].rank > table.targets[best.name].rank) best = { name, key };
  }
  if (best && table.targets[best.name].rank > top) add(best.name, `recorded ${best.name} for ${best.key}`);
  result.required = rows;

  let code = 0;
  if (o.pick) {
    for (const row of result.required) {
      row.machine = pickMachine(row, env);
      if (row.machine === null) code = 3;
    }
  }
  return { result, code };
}

function show(result, json) {
  if (json) return JSON.stringify(result);
  if (result.required.length === 0) return 'none';
  return result.required.map((r) => [r.target, `backend=${r.backend}`, `capability=${r.capability}`, `profile=${r.profile}`, `gate=${r.gate}`, `loop=${r.loop}`, `machine=${r.machine}`, r.reason].join('\t')).join('\n');
}

try {
  const o = parseArgs(process.argv.slice(2));
  const { result, code } = route(o, process.env);
  process.stdout.write(`${show(result, o.json)}\n`);
  process.exitCode = code;
} catch (e) {
  if (!(e instanceof Fail)) throw e;
  process.stderr.write(`live-target: ${e.message}\n`);
  process.exitCode = e.code;
}
