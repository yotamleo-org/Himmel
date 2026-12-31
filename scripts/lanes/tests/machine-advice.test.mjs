// Promise: the advice keeps a launch away from a machine that is full, stuck, busy, switched off, unreadable or not reachable for T3, and leaves it here when this machine has room.
import test, { after } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { advise, judge, survey } from '../machine-advice.mjs';

const CLI = fileURLToPath(new URL('../machine-advice.mjs', import.meta.url));
const HERE = '11111111-1111-4111-8111-111111111111';
const THERE = '22222222-2222-4222-8222-222222222222';
const NOW = Date.parse('2026-12-23T12:00:00Z');
const m = (id, environmentId, over = {}) => ({ id, environmentId, projectId: `p-${id}`, sshAlias: id, repoPath: '/srv/himmel', os: 'linux', arch: 'x86_64', maxSlots: 2, capabilities: ['node', 'shell'], quotaPool: id, enabled: true, ...over });
const row = (status, over = {}) => ({ status, updatedAt: '2026-12-23T11:59:00Z', pendingBackgroundTasks: [], ...over });
const read = (threads, load = 1) => async () => ({ threads, load, cpuCount: 4 });
const LINKED = [{ environmentId: THERE, status: 'reachable' }];
const busy = { local: read([]), now: NOW, load: 99, cpuCount: 4, links: async () => ({ list: LINKED }) };
const fleet = (over) => [m('here', HERE), m('there', THERE, over)];
const move = async (threads, opts = {}, over = {}) => advise(await survey(fleet(over), HERE, { ...busy, read: read(threads), ...opts })).move?.id ?? null;
const dirs = [];
after(() => { for (const d of dirs) rmSync(d, { recursive: true, force: true }); });

test('a busy machine hands the launch to a free one, a calm machine keeps it', async () => {
  assert.equal(await move([]), 'there');
  assert.equal(await move([row('running')]), 'there');
  assert.equal(await move([], { load: 1 }), null);
});

test('when every other machine is full, stuck, off or unreadable the launch stays', async () => {
  assert.equal(await move([row('running'), row('preparing')]), null);
  assert.equal(await move([row('running'), row('queued')]), null);
  assert.equal(await move([row('preparing', { updatedAt: '2026-12-23T11:45:00Z' })]), null);
  assert.equal(await move([], {}, { enabled: false }), null);
  assert.equal(await move([], { read: async () => ({ error: 'no answer' }) }), null);
  assert.equal(await move([], {}, { capabilities: ['shell'] }), null);
});

test('T3 decides which machines exist: one it does not list or cannot reach gets nothing', async () => {
  const state = async (links) => {
    const rows = await survey(fleet(), HERE, { ...busy, read: read([]), links: async () => links });
    assert.equal(advise(rows).move, null);
    return `${rows[1].state}: ${rows[1].why}`;
  };
  assert.equal(await state({ list: [] }), 'unknown: not linked in T3');
  assert.equal(await state({ list: [{ environmentId: HERE, status: 'reachable' }] }), 'unknown: not linked in T3');
  assert.equal(await state({ list: [{ environmentId: THERE, status: 'unreachable' }] }), 'unknown: T3 says unreachable');
  assert.equal(await state({ list: [{ environmentId: THERE }] }), 'unknown: T3 says undefined');
  assert.equal(await state({ error: 'no list' }), 'unknown: no list');
});

test('a machine at or above its own busyAt gets nothing, though it has a free place', async () => {
  assert.equal(await move([], { read: read([], 2.9) }), 'there');
  assert.equal(await move([], { read: read([], 3) }), null);
  assert.equal(await move([], { read: read([], 3) }, { busyAt: 2 }), 'there');
  assert.equal(judge(m('there', THERE), { threads: [], load: 3, cpuCount: 4 }, NOW).state, 'busy');
  assert.equal(judge(m('there', THERE), { threads: [] }, NOW).state, 'busy');
});

test('with every other machine switched off T3 is not asked', async () => {
  let asked = 0;
  await survey(fleet({ enabled: false }), HERE, { ...busy, links: async () => { asked += 1; return { list: [] }; } });
  assert.equal(asked, 0);
});

test('a reading that cannot be trusted is unknown, never free', () => {
  const there = m('there', THERE);
  assert.match(judge(there, { threads: [row('dreaming')] }, NOW).why, /unknown status "dreaming"/);
  assert.match(judge(there, { threads: [{ state: 'running' }] }, NOW).why, /status must be/);
  assert.match(judge(there, { threads: 'x' }, NOW).why, /must be an array/);
  assert.equal(judge(there, { threads: [row('dreaming')] }, NOW).state, 'unknown');
  for (const updatedAt of [null, undefined, 'x', 0]) assert.equal(judge(there, { threads: [row('preparing', { updatedAt })] }, NOW).state, 'unknown', String(updatedAt));
});

test('a row whose own command still runs takes one place, whatever its status', () => {
  const there = m('there', THERE, { maxSlots: 9 });
  const active = (...rows) => judge(there, { threads: rows }, NOW).active;
  assert.equal(active(row('waiting', { pendingBackgroundTasks: [{ kind: 'command', awaited: true }] })), 1);
  assert.equal(active(row('completed', { pendingBackgroundTasks: [{ kind: 'command' }] })), 1);
  assert.equal(active(row('failed', { pendingBackgroundTasks: [{ kind: 'command', awaited: true }] })), 1);
  assert.equal(active(row('waiting', { pendingBackgroundTasks: [{ kind: 'background_task' }] })), 1);
  assert.equal(active(row('running', { pendingBackgroundTasks: [{ kind: 'command' }, { kind: 'command' }] })), 1);
  assert.equal(active(row('waiting', { pendingBackgroundTasks: [{ kind: 'subagent' }, { kind: 'monitor', awaited: true }] })), 0);
});

function world(threads, { args = ['advise'], database = false, busyAt = 0, registry = true, exit = 0, up = ' 6:24  up  7:07, 2 users, load averages: 1.50 2.00 2.00', t3 = `echo '${JSON.stringify(LINKED)}'`, tail = '', files = {}, vars = {}, id = THERE, clock = '$(date +%s)' } = {}) {
  const dir = mkdtempSync(join(tmpdir(), 'ma-'));
  dirs.push(dir);
  mkdirSync(join(dir, '.t3', 'userdata'), { recursive: true });
  mkdirSync(join(dir, '.himmel'));
  mkdirSync(join(dir, 'bin'));
  mkdirSync(join(dir, '.t3', 'bin'));
  writeFileSync(join(dir, '.t3', 'userdata', 'environment-id'), `${HERE}\n`);
  if (registry) writeFileSync(join(dir, '.himmel', 'machines.json'), registry === 'broken' ? '{' : JSON.stringify([m('here', HERE, { busyAt }), m('there', THERE)]));
  writeFileSync(join(dir, 'list.json'), JSON.stringify({ threads }));
  writeFileSync(join(dir, 'bin', 'ssh'), `#!/bin/sh\necho "$@" >"${dir}/asked"\necho "${id} ${clock}"\necho '${up}'\necho 12\ncat "${dir}/list.json"\n${tail}\nexit ${exit}\n`);
  writeFileSync(join(dir, 'bin', 't3'), `#!/bin/sh
if [ "$1" = thread ]; then echo "Unrecognized flag: --unsettled"; exit 1; fi
echo "$@" >"${dir}/asked-t3"
${t3}\n`);
  chmodSync(join(dir, 'bin', 't3'), 0o755);
  chmodSync(join(dir, 'bin', 'ssh'), 0o755);
  for (const [name, text] of Object.entries(files)) writeFileSync(join(dir, name), text, { mode: 0o755 });
  const env = { ...process.env, HOME: dir, PATH: `${join(dir, 'bin')}:${process.env.PATH}` };
  for (const name of ['T3CODE_HOME', 'T3_USERDATA', 'T3_SEND_PROJECT', 'T3_SEND_BIN', 'T3_ACP_MCP_NODE', 'T3_ACP_MCP_ENTRYPOINT']) delete env[name];
  for (const [name, file] of Object.entries(vars)) env[name] = file.startsWith('/') ? file : join(dir, file);
  delete env.HIMMEL_MACHINES_CONFIG;
  if (database) {
    const userdata = join(dir, '.t3', 'userdata');
    const fixture = fileURLToPath(new URL('../../t3/fixtures/t3-state.py', import.meta.url));
    const made = spawnSync('python3', [fixture, 'make', userdata, database], { encoding: 'utf8' });
    assert.equal(made.status, 0, made.stderr);
    const sql = spawnSync('python3', ['-c', `import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.execute("UPDATE orchestration_v2_projection_runs SET status='running' WHERE thread_id IN ('far','done')")
con.execute("UPDATE orchestration_v2_projection_threads SET payload_json=json_set(payload_json,'$.settledOverride','settled') WHERE thread_id='done'")
con.commit()`, join(userdata, 'statev2.sqlite')]);
    assert.equal(sql.status, 0, String(sql.stderr));
  }
  const began = Date.now();
  const r = spawnSync('node', [CLI, ...args], { encoding: 'utf8', env });
  return { ...r, ms: Date.now() - began, ssh: existsSync(join(dir, 'asked')) ? readFileSync(join(dir, 'asked'), 'utf8') : '', asked: existsSync(join(dir, 'asked')) || existsSync(join(dir, 'asked-t3')), answer: r.stdout.startsWith('{') ? JSON.parse(r.stdout) : null };
}

test('the command reads the other machine over ssh and names it', () => {
  const r = world([row('running')]);
  assert.equal(r.answer.move.id, 'there');
  assert.equal(r.answer.move.environmentId, THERE);
  assert.equal(r.answer.move.projectId, 'p-there');
  assert.match(r.ssh, /thread-list\.sh/);
  assert.match(r.ssh, /--also/);
  assert.ok(r.ssh.includes('echo "$(cat "${T3CODE_HOME:-$HOME/.t3}/userdata/environment-id") $(date +%s)"'), r.ssh);
});

test('an ssh name that leads to another T3 environment gives no advice', () => {
  for (const id of [HERE, '']) {
    const r = world([], { id });
    assert.equal(r.answer.move, null);
    assert.equal(r.answer.rows[1].why, 'its ssh name does not lead to this T3 environment');
  }
});

test('the age of a start is measured on the clock of the machine it runs on', () => {
  const start = [row('preparing')];
  const at = Date.parse(start[0].updatedAt) / 1000;
  assert.equal(world(start, { clock: at + 60 }).answer.rows[1].state, 'free');
  assert.equal(world(start, { clock: at + 3600 }).answer.rows[1].state, 'stuck');
});

test('both censuses count running threads in two projects and exclude a settled run', () => {
  const r = world([], { database: 'two', busyAt: 1e9 });
  assert.equal(r.answer.here.active, 2);
  assert.equal(r.answer.here.state, 'full');
  assert.equal(r.answer.move.id, 'there');
  const ssh = `#!/bin/sh
echo "${THERE} $(date +%s)"
echo 'load average: 0.1'
echo 4
printf '%s\\n' "$6" | sed -n '/^python3 /,$p' | sed 's@/srv/himmel/@"$REPO"/@' | bash`;
  const remote = world([], { database: 'two', files: { 'bin/ssh': ssh }, vars: { REPO: fileURLToPath(new URL('../../../', import.meta.url)) } });
  assert.equal(remote.answer.rows[1].active, 2);
  assert.equal(remote.answer.machine, null);
});

test('plain and JSON advice compare both machines even with low local load', async () => {
  const local = [row('running', { projectId: 'one' }), row('running', { projectId: 'two' })];
  const remote = [...local, row('running', { settled: true }), row('starting', { settled: true })];
  const rows = await survey([m('here', HERE, { maxSlots: 3 }), m('there', THERE, { maxSlots: 8 })], HERE,
    { ...busy, load: 1, local: read(local), read: read(remote) });
  const result = advise(rows);
  assert.equal(result.machine, 'there');
  assert.match(result.why, /here.*2 of 3.*there.*2 of 8/);
  const plain = world([row('running')], { args: [], database: 'two', busyAt: 1e9 });
  assert.match(plain.stdout, /^Use there.*here.*2 of 2.*there.*1 of 2.*\n$/);
  const json = world([row('running')], { args: ['--json'], database: 'two', busyAt: 1e9 });
  assert.equal(json.answer.machine, 'there');
  assert.match(json.answer.why, /here.*2 of 2.*there.*1 of 2/);
});

test('missing and invalid machine lists give the example command without contacting anyone', () => {
  for (const registry of [false, 'broken']) {
    for (const args of [[], ['advise', '--json']]) {
      const r = world([], { registry, args });
      assert.equal(r.status, registry ? 2 : 0);
      assert.equal(r.asked, false);
      const line = args.length ? r.answer.why : r.stdout.trim();
      assert.match(line, registry ? /invalid machine list/i : /missing machine list/i);
      assert.match(line, /node scripts\/lanes\/balance-machines\.mjs init-example/);
      assert.doesNotMatch(line, /[\r\n]/);
    }
  }
});

test('a silent peer is named in the line even when this machine has low load', () => {
  assert.equal(advise([]).why, 'this computer is not in the machine registry');
  const r = world([], { args: [], database: 'working', busyAt: 1e9, exit: 4 });
  assert.match(r.stdout, /^Use here.*here.*1 of 2.*there.*no answer.*\n$/);
  assert.match(world([], { args: [], exit: 4 }).stdout, /^No recommendation.*there.*no answer.*\n$/);
  assert.equal(world([], { exit: 4 }).answer.move, null);
});

test('the command takes the load of either system from the same ssh answer', () => {
  const state = (up) => world([], { up }).answer.rows[1].state;
  assert.equal(state(' 06:24:12 up 15:40,  1 user,  load average: 8.99, 60.84, 68.55'), 'free');
  assert.equal(state(' 06:24:12 up 15:40,  1 user,  load average: 9.00, 0.84, 0.55'), 'busy');
  assert.equal(state(' 6:24  up  7:07, 2 users, load averages: 23.66 20.28 19.57'), 'busy');
  assert.equal(state('uptime: not found'), 'unknown');
});

test('T3 is found as thread-list.sh finds it, and the one on PATH comes last', () => {
  const good = `#!/bin/sh\necho '${JSON.stringify(LINKED)}'\n`;
  const other = "#!/bin/sh\necho '[]'\n";
  const moved = (files, vars = {}) => world([], { t3: "echo '[]'", files, vars }).answer.move?.id ?? null;
  assert.equal(moved({}), null);
  assert.equal(moved({ '.t3/bin/t3': good }), 'there');
  assert.equal(moved({ '.t3/bin/t3': other, sent: good }, { T3_SEND_BIN: 'sent' }), 'there');
  const acp = { T3_ACP_MCP_NODE: process.execPath, T3_ACP_MCP_ENTRYPOINT: 'entry.cjs' };
  const entry = `if (process.env.ELECTRON_RUN_AS_NODE === '1' && process.argv[2] === 'environment') console.log('${JSON.stringify(LINKED)}');`;
  assert.equal(moved({ '.t3/bin/t3': other, 'entry.cjs': entry }, acp), 'there');
  assert.equal(moved({ '.t3/bin/t3': good }, acp), 'there');
});

test('a list T3 cannot give moves nothing, and a hanging command does not hold the launch', () => {
  for (const t3 of ['exit 1', 'echo nothing', 'echo "{}"']) {
    const r = world([], { t3 });
    assert.equal(r.answer.move, null, t3);
    assert.match(r.answer.rows[1].why, /T3's machine list/, t3);
  }
  const hang = `exec node -e 'require("node:fs").watch(".")'`;
  const hung = world([], { t3: hang, tail: hang });
  assert.equal(hung.answer.move, null);
  assert.ok(hung.ms < 6000, `${hung.ms} ms`);
});
