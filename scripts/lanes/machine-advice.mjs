import { spawn } from 'node:child_process';
import { accessSync, constants, realpathSync } from 'node:fs';
import { createRequire } from 'node:module';
import { cpus, homedir, loadavg } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { FULL_RATIO, listError, loadMachines, occupancyFromThreads } from './balance-machines.mjs';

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

const census = `import json, os, sqlite3, subprocess, sys
from pathlib import Path
home = Path(os.environ.get("T3CODE_HOME") or Path.home() / ".t3")
db = Path(os.environ.get("T3_USERDATA") or home / "userdata") / "statev2.sqlite"
if db.is_symlink() or not db.is_file():
    sys.exit(1)
con = sqlite3.connect(db.absolute().as_uri() + "?mode=ro", uri=True)
ids = {r[0] for r in con.execute("""
    SELECT thread_id FROM orchestration_v2_projection_threads
    WHERE deleted_at IS NULL AND archived_at IS NULL
      AND json_extract(payload_json, '$.settledOverride') IS NOT 'settled'
      AND (json_extract(payload_json, '$.settledOverride') IS NOT NULL
           OR coalesce(json_extract(payload_json, '$.settledAt'), '') = '')
""")}
if not ids:
    print('{"threads":[]}')
    sys.exit(0)
root, = con.execute("SELECT workspace_root FROM projection_projects WHERE deleted_at IS NULL AND workspace_root <> '' LIMIT 1").fetchone()
con.close()
os.environ["T3_SEND_PROJECT"] = os.path.expanduser(root)
acp = os.access(os.getenv("T3_ACP_MCP_NODE", ""), os.X_OK) and os.access(os.getenv("T3_ACP_MCP_ENTRYPOINT", ""), os.R_OK)
if not os.getenv("T3_SEND_BIN") and not acp and not os.access(Path.home() / ".t3/bin/t3", os.X_OK):
    os.environ["T3_SEND_BIN"] = "t3"
    os.environ["T3_USERDATA"] = str(db.parent)
args = ["bash", sys.argv[1], "--census", "--also", ",".join(ids)]
rows = json.loads(subprocess.check_output(args))["threads"]
if ids.difference(t["threadId"] for t in rows):
    sys.exit(1)
print(json.dumps({"threads": [{"status": t["status"], "updatedAt": t["updatedAt"],
    "settled": t["state"] == "settled", "pendingBackgroundTasks": [{"kind": b["kind"]} for b in t["pendingBackgroundTasks"]]}
    for t in rows]}))`;

function listing(out) {
  try { return { threads: JSON.parse(out).threads }; } catch { return { error: 'the listing is not JSON' }; }
}

async function readLocal() {
  const script = fileURLToPath(new URL('../t3/thread-list.sh', import.meta.url));
  const { out, error } = await run('python3', ['-I', '-c', census, script], READ_TIMEOUT_MS);
  return error ? { error: `cannot read local threads (${error})` } : listing(out);
}

export async function readRemote(m, timeoutMs = READ_TIMEOUT_MS) {
  if (!m.sshAlias || !m.repoPath) return { error: 'sshAlias or repoPath is missing' };
  const command = `export PATH="/opt/homebrew/bin:$PATH"
echo "$(cat "\${T3CODE_HOME:-$HOME/.t3}/userdata/environment-id") $(date +%s)";env LC_ALL=C uptime; getconf _NPROCESSORS_ONLN
python3 -I - ${m.repoPath}/scripts/t3/thread-list.sh <<'PY'
${census}
PY`;
  const { out, error } = await run('ssh', ['-o', 'BatchMode=yes', '-o', 'ConnectTimeout=2', m.sshAlias, command], timeoutMs);
  if (error) return { error: error.startsWith('no answer') ? error : `no answer (${error})` };
  const [head, up, cpuLine, ...rest] = out.split('\n');
  const [, id, clock] = /^(\S+) (\d+)$/.exec(head) ?? [];
  if (id !== m.environmentId) return { error: 'its ssh name does not lead to this T3 environment' };
  const load = Number(/load averages?: *([0-9.]+)/.exec(up)?.[1]);
  const cpuCount = Number(cpuLine);
  if (!Number.isFinite(load) || !(cpuCount > 0)) return { error: 'its load cannot be read' };
  return { load, cpuCount, now: Number(clock) * 1000, ...listing(rest.join('\n')) };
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
  const starts = reading.threads.filter((t) => !t.settled && ['preparing', 'starting'].includes(t.status)).map((t) => (typeof t.updatedAt === 'string' ? Date.parse(t.updatedAt) : NaN));
  if (starts.some(Number.isNaN)) return { state: 'unknown', why: 'a start has no readable updatedAt' };
  const stuck = starts.some((at) => now - at > STUCK_MS);
  const seen = { active, load: Math.round(reading.load), cpus: reading.cpuCount };
  if (stuck) return { ...seen, state: 'stuck', why: 'a start has not got going for more than 10 minutes' };
  if (active >= m.maxSlots) return { ...seen, state: 'full' };
  if (!(reading.load / reading.cpuCount < (m.busyAt ?? FULL_RATIO))) return { ...seen, state: 'busy' };
  return { ...seen, state: 'free' };
}

export async function survey(machines, self, { read = readRemote, local = readLocal, links = readLinks, now, load = loadavg()[0], cpuCount = cpus().length } = {}) {
  const linked = machines.some((m) => m.enabled && m.environmentId !== self) ? links() : null;
  return Promise.all(machines.map(async (m) => {
    const row = { id: m.id, os: m.os, arch: m.arch, environmentId: m.environmentId, projectId: m.projectId, maxSlots: m.maxSlots, capabilities: m.capabilities };
    if (m.environmentId === self) row.here = true;
    if (!m.enabled) return { ...row, state: 'off' };
    if (row.here) return { ...row, ...judge(m, { ...await local(), load, cpuCount }, now) };
    const [list, reading] = await Promise.all([linked, read(m)]);
    const why = linkFault(m, list);
    return { ...row, ...(why ? { state: 'unknown', why } : judge(m, reading, now)) };
  }));
}

function describe(row) {
  const count = row.active === undefined ? '' : `${row.active} of ${row.maxSlots} places taken, `;
  const state = row.state === 'free' && !NEEDS.every((c) => row.capabilities.includes(c)) ? 'needs node and shell' : row.state;
  return `${row.id}: ${count}${row.why ?? state}`;
}

export function advise(rows) {
  const here = rows.find((r) => r.here) ?? null;
  const free = rows.filter((r) => r.state === 'free' && NEEDS.every((c) => r.capabilities.includes(c)));
  free.sort((a, b) => a.active / a.maxSlots - b.active / b.maxSlots || (a.here ? -1 : b.here ? 1 : a.id.localeCompare(b.id)));
  const choice = here && free[0];
  const why = here ? rows.map(describe).join(' / ') : 'this computer is not in the machine registry';
  return { machine: choice?.id ?? null, move: choice && !choice.here ? choice : null, here, rows, why };
}

export async function main(argv, out = (s) => process.stdout.write(`${s}\n`), err = (s) => process.stderr.write(`${s}\n`)) {
  const args = argv.at(-1) === '--json' ? argv.slice(0, -1) : argv;
  if (args.length > 1 || (args.length && !['advise', 'list'].includes(args[0]))) {
    err('usage: machine-advice.mjs [--json] (advise and list also return JSON)');
    return 2;
  }
  const print = (answer) => {
    const action = answer.machine ? `Use ${answer.machine}` : 'No recommendation';
    out(argv.length ? JSON.stringify(answer) : `${action}. ${answer.why}`.replace(/[\r\n]+/g, ' '));
  };
  const unavailable = (why) => print({ machine: null, move: null, here: null, rows: [], why });
  const config = loadMachines();
  if (config.errors.length) {
    unavailable(listError(config));
    return config.missing ? 0 : 2;
  }
  let self;
  try { self = t3Binding().actual; } catch (e) { unavailable(e.message); return 2; }
  if (args[0] !== 'list' && !config.machines.some((m) => m.environmentId === self)) unavailable('this computer is not in the machine registry');
  else print(advise(await survey(config.machines, self)));
  return 0;
}

const isMain = () => { try { return realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url)); } catch { return false; } };
if (isMain()) process.exitCode = await main(process.argv.slice(2));
