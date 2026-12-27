import { spawn } from 'node:child_process';
import { accessSync, constants, existsSync, realpathSync } from 'node:fs';
import { createRequire } from 'node:module';
import { cpus, homedir, loadavg } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { FULL_RATIO, defaultConfigPath, loadMachines, occupancyFromThreads } from './balance-machines.mjs';

const { t3Binding } = createRequire(import.meta.url)('../lib/station-id.cjs');

export const NEEDS = ['node', 'shell'];
export const STUCK_MS = 10 * 60 * 1000;
export const READ_TIMEOUT_MS = 3000;
export const LIST_TIMEOUT_MS = 4500;

function run(cmd, argv, timeoutMs, env = process.env) {
  return new Promise((resolve) => {
    const child = spawn(cmd, argv, { env, stdio: ['ignore', 'pipe', 'ignore'] });
    let out = '';
    const timer = setTimeout(() => {
      child.kill('SIGTERM');
      child.stdout.destroy();
      child.unref();
      resolve({ error: `no answer in ${timeoutMs} ms` });
    }, timeoutMs);
    child.stdout.on('data', (d) => { out += d; });
    child.on('error', (e) => { clearTimeout(timer); resolve({ error: e.message }); });
    child.on('close', (code) => { clearTimeout(timer); resolve(code === 0 ? { out } : { error: `${cmd} exited ${code}` }); });
  });
}

const can = (path, mode) => { try { accessSync(path, mode); return true; } catch { return false; } };

export function t3Command(env = process.env) {
  if (env.T3_SEND_BIN) return { cmd: env.T3_SEND_BIN, args: [], env };
  if (can(env.T3_ACP_MCP_NODE, constants.X_OK) && can(env.T3_ACP_MCP_ENTRYPOINT, constants.R_OK)) return { cmd: env.T3_ACP_MCP_NODE, args: [env.T3_ACP_MCP_ENTRYPOINT], env: { ...env, ELECTRON_RUN_AS_NODE: '1' } };
  const own = join(env.HOME || homedir(), '.t3', 'bin', 't3');
  return { cmd: can(own, constants.X_OK) ? own : 't3', args: [], env };
}

export async function readLinks(timeoutMs = LIST_TIMEOUT_MS) {
  const t3 = t3Command();
  const { out, error } = await run(t3.cmd, [...t3.args, 'environment', 'list', '--json'], timeoutMs, t3.env);
  if (error) return { error: `T3's machine list: ${error}` };
  try {
    const list = JSON.parse(out);
    if (Array.isArray(list)) return { list };
  } catch { return { error: "T3's machine list is not JSON" }; }
  return { error: "T3's machine list is not an array" };
}

export async function readRemote(m, timeoutMs = READ_TIMEOUT_MS) {
  if (!m.sshAlias || !m.repoPath) return { error: 'sshAlias or repoPath is missing' };
  const { out, error } = await run('ssh', ['-o', 'BatchMode=yes', '-o', 'ConnectTimeout=2', m.sshAlias, `echo "$(cat "\${T3CODE_HOME:-$HOME/.t3}/userdata/environment-id") $(date +%s)";env LC_ALL=C uptime; getconf _NPROCESSORS_ONLN; bash ${m.repoPath}/scripts/t3/thread-list.sh --census`], timeoutMs);
  if (error) return { error };
  const [head, up, cpuLine, ...rest] = out.split('\n');
  const [, id, clock] = /^(\S+) (\d+)$/.exec(head) ?? [];
  if (id !== m.environmentId) return { error: 'its ssh name does not lead to this T3 environment' };
  const load = Number(/load averages?: *([0-9.]+)/.exec(up)?.[1]);
  const cpuCount = Number(cpuLine);
  if (!Number.isFinite(load) || !(cpuCount > 0)) return { error: 'its load cannot be read' };
  try { return { load, cpuCount, now: Number(clock) * 1000, threads: JSON.parse(rest.join('\n')).threads }; } catch { return { error: 'the listing is not JSON' }; }
}

function linkFault(m, { list, error }) {
  if (error) return error;
  const link = list.find((e) => e?.environmentId === m.environmentId);
  if (!link) return 'not linked in T3';
  return link.status === 'reachable' ? null : `T3 says ${link.status}`;
}

export function judge(m, reading, now = reading.now ?? Date.now()) {
  if (reading.error) return { state: 'unknown', why: reading.error };
  const doc = { environmentId: m.environmentId, threads: reading.threads, environments: [{ environmentId: m.environmentId, connected: true, complete: true }] };
  const { occupancy, errors } = occupancyFromThreads([m], doc, { strict: true });
  if (errors.length) return { state: 'unknown', why: errors[0] };
  const active = occupancy[m.id].activeSlots;
  const starts = reading.threads.filter((t) => ['preparing', 'starting'].includes(t.status)).map((t) => (typeof t.updatedAt === 'string' ? Date.parse(t.updatedAt) : NaN));
  if (starts.some(Number.isNaN)) return { state: 'unknown', why: 'a start has no readable updatedAt' };
  const stuck = starts.some((at) => now - at > STUCK_MS);
  const seen = { active, load: Math.round(reading.load), cpus: reading.cpuCount };
  if (stuck) return { ...seen, state: 'stuck', why: 'a start has not got going for more than 10 minutes' };
  if (active >= m.maxSlots) return { ...seen, state: 'full' };
  if (!(reading.load / reading.cpuCount < (m.busyAt ?? FULL_RATIO))) return { ...seen, state: 'busy' };
  return { ...seen, state: 'free' };
}

export async function survey(machines, self, { read = readRemote, links = readLinks, now, load = loadavg()[0], cpuCount = cpus().length } = {}) {
  const linked = machines.some((m) => m.enabled && m.environmentId !== self) ? links() : null;
  return Promise.all(machines.map(async (m) => {
    const row = { id: m.id, os: m.os, arch: m.arch, environmentId: m.environmentId, projectId: m.projectId, maxSlots: m.maxSlots, capabilities: m.capabilities };
    if (m.environmentId === self) return { ...row, state: load / cpuCount >= (m.busyAt ?? FULL_RATIO) ? 'busy' : 'calm', here: true, load: Math.round(load), cpus: cpuCount };
    if (!m.enabled) return { ...row, state: 'off' };
    const [list, reading] = await Promise.all([linked, read(m)]);
    const why = linkFault(m, list);
    return { ...row, ...(why ? { state: 'unknown', why } : judge(m, reading, now)) };
  }));
}

export function advise(rows) {
  const here = rows.find((r) => r.here);
  const free = rows.filter((r) => r.state === 'free' && NEEDS.every((c) => r.capabilities.includes(c)));
  free.sort((a, b) => a.active / a.maxSlots - b.active / b.maxSlots || (a.id < b.id ? -1 : 1));
  return { move: here?.state === 'busy' && free.length ? free[0] : null, here: here ?? null, rows, ...(here ? {} : { why: 'this computer is not in the machine registry' }) };
}

export async function main(argv, out = (s) => process.stdout.write(`${s}\n`), err = (s) => process.stderr.write(`${s}\n`)) {
  const cmd = argv[0];
  if (argv.length !== 1 || !['advise', 'list'].includes(cmd)) { err('usage: machine-advice.mjs advise|list'); return 2; }
  const path = defaultConfigPath();
  if (!existsSync(path)) { out(JSON.stringify({ move: null, here: null, rows: [], why: 'there is no machine registry' })); return 0; }
  const { machines, errors } = loadMachines(path);
  if (errors.length) { err(`invalid machine registry: ${errors[0]}`); return 2; }
  let self;
  try { self = t3Binding().actual; } catch (e) { err(e.message); return 2; }
  const here = machines.find((m) => m.environmentId === self);
  const calm = here && loadavg()[0] / cpus().length < (here.busyAt ?? FULL_RATIO);
  const skip = async () => ({ error: 'not read' });
  const ask = cmd === 'advise' && (!here || calm) ? { read: skip, links: skip } : {};
  out(JSON.stringify(advise(await survey(machines, self, ask))));
  return 0;
}

const isMain = () => { try { return realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url)); } catch { return false; } };
if (isMain()) process.exitCode = await main(process.argv.slice(2));
