import { existsSync, readFileSync, realpathSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

export const OSES = ['linux', 'macos'];
export const ARCHES = ['x86_64', 'arm64'];
export const CAPABILITIES = ['linux-bwrap', 'macos-tart', 'vbox-vm', 'boat', 'gcp', 'node', 'python', 'shell'];
export const FULL_RATIO = 0.75;

const USAGE = [
  'usage: balance-machines.mjs validate [--config <path>]',
  '       balance-machines.mjs pick --capability <c>... (required unless --audit-imbalance) [--occupancy-json <f|->] [--quota-json <f|->] [--pin <id>] [--json] [--audit-imbalance]; without --audit-imbalance it needs --occupancy-json or --threads-file',
  '       balance-machines.mjs status [--occupancy-json <f|->] [--json] [--audit-imbalance]',
  '       balance-machines.mjs init-example',
  'live occupancy: --threads-file <f|-> replaces --occupancy-json; {"environmentId":"<default for threads without one>","threads":[{"status":"running","settled":false}],"environments":[{"environmentId":"..","connected":false}]} or a bare thread array',
  'occupancy: {"<id>":{"activeSlots":<int>=0,"offline":<bool>}}; quota: {"<pool>":<number>=0}; a malformed entry exits 2',
  'exit: 0 ok, 2 invalid config, input or usage, 3 nothing to pick, 4 imbalance',
].join('\n');

export const defaultConfigPath = (env = process.env) => env.HIMMEL_MACHINES_CONFIG || join(env.HOME || homedir(), '.himmel', 'machines.json');

export function validateMachines(doc) {
  const errors = [];
  const list = Array.isArray(doc) ? doc : doc?.machines;
  if (!Array.isArray(list)) return { machines: [], errors: ['config must be an array or {"machines":[...]}'] };
  if (list.length === 0) errors.push('machines list is empty');
  const seen = new Set();
  const seenEnv = new Set();
  list.forEach((m, i) => {
    const at = `machines[${i}]${m && typeof m.id === 'string' ? ` (${m.id})` : ''}`;
    if (!m || typeof m !== 'object' || Array.isArray(m)) return errors.push(`${at}: must be an object`);
    const str = (k, optional) => {
      if (m[k] === undefined && optional) return;
      if (typeof m[k] !== 'string' || !m[k].trim()) errors.push(`${at}: ${k} must be a non-empty string`);
    };
    str('id'); str('environmentId'); str('quotaPool'); str('projectId', true); str('sshHost', true); str('sshAlias', true); str('repoPath', true);
    if (typeof m.sshAlias === 'string' && !/^[A-Za-z0-9_][A-Za-z0-9._-]*$/.test(m.sshAlias)) errors.push(`${at}: sshAlias must be a plain ssh host name`);
    if (typeof m.repoPath === 'string' && !/^\/[A-Za-z0-9._/-]+$/.test(m.repoPath)) errors.push(`${at}: repoPath must be an absolute path without spaces`);
    if (m.busyAt !== undefined && !(Number.isFinite(m.busyAt) && m.busyAt >= 0)) errors.push(`${at}: busyAt must be a non-negative number`);
    if (typeof m.id === 'string') {
      if (seen.has(m.id)) errors.push(`${at}: duplicate id`);
      seen.add(m.id);
    }
    if (typeof m.environmentId === 'string') {
      if (seenEnv.has(m.environmentId)) errors.push(`${at}: duplicate environmentId`);
      seenEnv.add(m.environmentId);
    }
    if (!OSES.includes(m.os)) errors.push(`${at}: os must be one of ${OSES.join('|')}`);
    if (!ARCHES.includes(m.arch)) errors.push(`${at}: arch must be one of ${ARCHES.join('|')}`);
    if (!Number.isInteger(m.maxSlots) || m.maxSlots < 1) errors.push(`${at}: maxSlots must be a positive integer`);
    if (!Array.isArray(m.capabilities)) errors.push(`${at}: capabilities must be an array`);
    else for (const c of m.capabilities) if (!CAPABILITIES.includes(c)) errors.push(`${at}: unknown capability ${JSON.stringify(c)}`);
    if (typeof m.enabled !== 'boolean') errors.push(`${at}: enabled must be a boolean`);
  });
  return { machines: errors.length ? [] : list, errors };
}

export function loadMachines(path = defaultConfigPath()) {
  if (!existsSync(path)) return { machines: [], missing: true, errors: [`config not found: ${path}`] };
  let doc;
  try { doc = JSON.parse(readFileSync(path, 'utf8')); } catch { return { machines: [], errors: ['cannot read the file as JSON'] }; }
  return validateMachines(doc);
}

export function listError({ missing, errors }) {
  const reason = missing ? 'Missing machine list' : `Invalid machine list: ${errors[0]}`;
  return `${reason.replace(/[\r\n]+/g, ' ')}. For an example run node scripts/lanes/balance-machines.mjs init-example`;
}

const slotsOf = (occ, id) => Math.max(0, Number(occ?.[id]?.activeSlots) || 0);
const offlineOf = (occ, id) => occ?.[id]?.offline === true;
const quotaOf = (quota, pool) => (Number.isFinite(Number(quota?.[pool])) ? Number(quota[pool]) : 0);

export function validateInputs(occupancy, quota) {
  const errors = [];
  for (const [id, e] of Object.entries(occupancy)) {
    if (!e || typeof e !== 'object' || Array.isArray(e)) { errors.push(`occupancy ${id}: must be an object`); continue; }
    for (const [k, v] of Object.entries(e)) {
      if (k === 'activeSlots') { if (!Number.isInteger(v) || v < 0) errors.push(`occupancy ${id}: activeSlots must be a non-negative integer`); }
      else if (k === 'offline') { if (typeof v !== 'boolean') errors.push(`occupancy ${id}: offline must be a boolean`); }
      else errors.push(`occupancy ${id}: unknown field ${JSON.stringify(k)}`);
    }
  }
  for (const [pool, v] of Object.entries(quota)) {
    if (typeof v !== 'number' || !Number.isFinite(v) || v < 0) errors.push(`quota ${pool}: must be a non-negative number`);
  }
  return errors;
}

export const ACTIVE_STATUSES = ['preparing', 'starting', 'running'];
export const T3_STATUSES = [...ACTIVE_STATUSES, 'idle', 'queued', 'waiting', 'completed', 'interrupted', 'failed', 'cancelled', 'rolled_back'];
const WORKING_TASKS = ['command', 'background_task'];

export const EXAMPLE_REGISTRY = {
  machines: [
    { id: 'linux-1', environmentId: 'env-linux-1', projectId: 'proj-1', sshAlias: 'linux-1', repoPath: '/srv/himmel', busyAt: 0.75, os: 'linux', arch: 'x86_64', maxSlots: 4, capabilities: ['linux-bwrap', 'node', 'shell', 'gcp'], quotaPool: 'pool-a', enabled: true },
    { id: 'mac-1', environmentId: 'env-mac-1', projectId: 'proj-1', sshAlias: 'mac-1', repoPath: '/srv/himmel', os: 'macos', arch: 'arm64', maxSlots: 3, capabilities: ['macos-tart', 'node', 'shell', 'boat'], quotaPool: 'pool-b', enabled: true },
  ],
};

export function occupancyFromThreads(machines, doc, { strict = false } = {}) {
  const errors = [];
  const threads = Array.isArray(doc) ? doc : doc?.threads;
  const envs = Array.isArray(doc) || doc?.environments === undefined ? [] : doc?.environments;
  const defaultEnv = Array.isArray(doc) ? undefined : doc?.environmentId;
  if (!Array.isArray(threads)) return { occupancy: {}, errors: ['threads snapshot must be an array or {"threads":[...]}'] };
  if (!Array.isArray(envs)) errors.push('environments must be an array');
  const byEnv = new Map(machines.map((m) => [m.environmentId, m.id]));
  const occupancy = Object.fromEntries(machines.map((m) => [m.id, { activeSlots: 0 }]));
  threads.forEach((t, i) => {
    const at = `threads[${i}]`;
    if (!t || typeof t !== 'object' || Array.isArray(t)) return errors.push(`${at}: must be an object`);
    const env = t.environmentId ?? defaultEnv;
    if (typeof env !== 'string' || !env.trim()) errors.push(`${at}: environmentId must be a non-empty string`);
    if (typeof t.status !== 'string' || !t.status.trim()) errors.push(`${at}: status must be a non-empty string`);
    if (t.settled !== undefined && typeof t.settled !== 'boolean') errors.push(`${at}: settled must be a boolean`);
    else if (strict && !T3_STATUSES.includes(t.status)) errors.push(`${at}: unknown status ${JSON.stringify(t.status)}`);
    const tasks = t.pendingBackgroundTasks ?? [];
    if (!Array.isArray(tasks)) return errors.push(`${at}: pendingBackgroundTasks must be an array`);
    const id = byEnv.get(env);
    const working = ACTIVE_STATUSES.includes(t.status) || (strict && t.status === 'queued') || tasks.some((b) => WORKING_TASKS.includes(b?.kind));
    if (id && working && t.settled !== true) occupancy[id].activeSlots += 1;
  });
  if (Array.isArray(envs)) envs.forEach((e, i) => {
    const at = `environments[${i}]`;
    if (!e || typeof e !== 'object' || Array.isArray(e)) return errors.push(`${at}: must be an object`);
    if (typeof e.environmentId !== 'string' || !e.environmentId.trim()) errors.push(`${at}: environmentId must be a non-empty string`);
    if (typeof e.connected !== 'boolean') errors.push(`${at}: connected must be a boolean`);
    const id = byEnv.get(e.environmentId);
    if (id && e.connected === false) occupancy[id].offline = true;
    if (strict && e.connected === true && e.complete !== true) errors.push(`${at}: complete must be true`);
  });
  if (strict && Array.isArray(envs)) for (const m of machines) if (m.enabled && !envs.some((e) => e?.environmentId === m.environmentId)) errors.push(`${m.id}: no environments row`);
  return { occupancy: errors.length ? {} : occupancy, errors };
}

export function rows(machines, occ = {}, quota = {}) {
  return machines.map((m) => {
    const activeSlots = slotsOf(occ, m.id);
    return { ...m, activeSlots, offline: offlineOf(occ, m.id), ratio: activeSlots / m.maxSlots, quotaPct: quotaOf(quota, m.quotaPool) };
  });
}

export function pick(machines, { capabilities = [], occupancy = {}, quota = {}, pin } = {}) {
  const all = rows(machines, occupancy, quota);
  const capable = all.filter((r) => r.enabled && capabilities.every((c) => r.capabilities.includes(c)));
  const live = capable.filter((r) => !r.offline && r.activeSlots < r.maxSlots);
  if (pin !== undefined) {
    const r = all.find((x) => x.id === pin);
    if (!r) return { error: `pinned machine ${pin} is not in the registry` };
    if (!live.includes(r)) return { error: `pinned machine ${pin} is disabled, offline, full or lacks ${capabilities.join(',')}` };
    return { machine: r, pinned: true };
  }
  if (live.length === 0) return { error: `no machine can take ${capabilities.join(',') || 'any work'}: ${capable.length} capable, all offline or full` };
  live.sort((a, b) => a.ratio - b.ratio || a.quotaPct - b.quotaPct || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0));
  return { machine: live[0], pinned: false };
}

export function auditImbalance(machines, { capabilities = [], occupancy = {}, quota = {} } = {}) {
  const all = rows(machines, occupancy, quota).filter((r) => r.enabled && !r.offline);
  for (const full of all.filter((r) => r.ratio >= FULL_RATIO && capabilities.every((c) => r.capabilities.includes(c)))) {
    const need = capabilities.length ? capabilities : full.capabilities;
    const idle = all.find((r) => r.id !== full.id && r.activeSlots === 0 && need.every((c) => r.capabilities.includes(c)));
    if (idle) return `imbalance: ${full.id} is ${full.activeSlots}/${full.maxSlots} full while capable machine ${idle.id} sits idle at 0/${idle.maxSlots}`;
  }
  return null;
}

function readJsonArg(v) {
  if (v === undefined) return {};
  const doc = JSON.parse(readFileSync(v === '-' ? 0 : v, 'utf8'));
  if (!doc || typeof doc !== 'object' || Array.isArray(doc)) throw new Error('must be a JSON object keyed by machine id or pool');
  return doc;
}

export function parseArgs(argv) {
  const o = { capabilities: [], flags: new Set() };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (['--config', '--occupancy-json', '--threads-file', '--quota-json', '--pin', '--capability'].includes(a)) {
      if (i + 1 >= argv.length) throw new Error(`${a} needs a value`);
      const v = argv[++i];
      if (a === '--capability') o.capabilities.push(v); else o[a.slice(2)] = v;
    } else if (a === '--json' || a === '--audit-imbalance') o.flags.add(a);
    else throw new Error(`unknown argument ${a}`);
  }
  return o;
}

export function main(argv, out = (s) => process.stdout.write(`${s}\n`), err = (s) => process.stderr.write(`${s}\n`)) {
  const [cmd, ...rest] = argv;
  let o;
  try { o = parseArgs(rest); } catch (e) { err(e.message); return 2; }
  if (cmd === 'init-example') { out(JSON.stringify(EXAMPLE_REGISTRY, null, 2)); return 0; }
  if (!['validate', 'pick', 'status'].includes(cmd)) { err(USAGE); return 2; }
  const cfg = o.config || defaultConfigPath();
  const config = loadMachines(cfg);
  if (config.errors.length) { err(listError(config)); return 2; }
  const { machines } = config;
  if (cmd === 'validate') { out(`ok: ${machines.length} machines (${cfg})`); return 0; }
  let occupancy, quota;
  if (o['threads-file'] !== undefined && o['occupancy-json'] !== undefined) { err('bad input json: --threads-file and --occupancy-json are mutually exclusive'); return 2; }
  if ([o['threads-file'], o['occupancy-json'], o['quota-json']].filter((v) => v === '-').length > 1) { err('bad input json: only one input may read stdin'); return 2; }
  let threadErrors = [];
  try {
    if (o['threads-file'] !== undefined) {
      const doc = JSON.parse(readFileSync(o['threads-file'] === '-' ? 0 : o['threads-file'], 'utf8'));
      ({ occupancy, errors: threadErrors } = occupancyFromThreads(machines, doc));
    } else occupancy = readJsonArg(o['occupancy-json']);
    quota = readJsonArg(o['quota-json']);
  } catch (e) { err(`bad input json: ${e.message}`); return 2; }
  if (threadErrors.length) { for (const e of threadErrors) err(`bad input json: ${e}`); return 2; }
  const bad = validateInputs(occupancy, quota);
  if (bad.length) { for (const e of bad) err(`bad input json: ${e}`); return 2; }
  for (const c of o.capabilities) if (!CAPABILITIES.includes(c)) { err(`unknown capability ${c}`); return 2; }
  const json = o.flags.has('--json');
  if (o.flags.has('--audit-imbalance')) {
    const msg = auditImbalance(machines, { capabilities: o.capabilities, occupancy, quota });
    if (msg) { err(msg); return 4; }
    out(json ? JSON.stringify({ balanced: true }) : 'balanced');
    return 0;
  }
  if (cmd === 'status') {
    const r = rows(machines, occupancy, quota);
    if (json) out(JSON.stringify(r));
    else for (const m of r) out(`${m.id}\t${m.os}/${m.arch}\t${m.enabled ? (m.offline ? 'offline' : 'up') : 'disabled'}\t${m.activeSlots}/${m.maxSlots}\tquota ${m.quotaPct}%\t${m.capabilities.join(',')}`);
    return 0;
  }
  if (!o.capabilities.length) { err('pick needs at least one --capability'); return 2; }
  if (o['threads-file'] === undefined && o['occupancy-json'] === undefined) { err('pick needs --threads-file or --occupancy-json'); return 2; }
  const res = pick(machines, { capabilities: o.capabilities, occupancy, quota, pin: o.pin });
  if (res.error) { err(res.error); return 3; }
  out(json ? JSON.stringify(res.machine) : res.machine.id);
  return 0;
}

const isMain = () => { try { return realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url)); } catch { return false; } };
if (isMain()) process.exitCode = main(process.argv.slice(2));
