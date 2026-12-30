// Bulk-call bridge fixtures. Dummy key and a stub claude only: no provider call, no real
// credential. Breaks caught: a worker or relay launching the call on its own authority, a tool grant wider than
// Read/Glob/Grep (or one that can spawn), a non-Haiku model or an over-ceiling budget, a site outside the asked
// files kept, a tool denial hidden behind rc=0, a reply that is not the JSON object kept, a cancel that leaves
// the call running, a refused launch that skips the alert or the subscription fallback.
import { test as nodeTest } from 'node:test';
import { shard } from './testlib-shard.mjs';
const test = shard(nodeTest);
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { chmodSync, existsSync, mkdirSync, mkdtempSync, linkSync, readdirSync, readFileSync, rmSync, symlinkSync, watch, writeFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { tmpdir, userInfo } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const BRIDGE = join(HERE, 'bulk-call.sh');
const T = mkdtempSync(join(tmpdir(), 'bulk-call-'));
mkdirSync(join(userInfo().homedir, 'himmel_tmp'), { recursive: true, mode: 0o700 });
const DISK = mkdtempSync(join(userInfo().homedir, 'himmel_tmp', 'bulk-call-test-'));
const SCRATCH = join(DISK, `claude-${process.getuid()}`);
const made = [];
mkdirSync(SCRATCH, { recursive: true, mode: 0o700 });
chmodSync(SCRATCH, 0o700);
process.on('exit', () => { rmSync(T, { recursive: true, force: true }); rmSync(DISK, { recursive: true, force: true }); for (const d of made) rmSync(d, { recursive: true, force: true }); });
const DUMMY = 'sk-ant-dummy-not-a-real-key-0000';
const FLOCK = spawnSync('sh', ['-c', 'command -v flock']).status === 0 ? 'flock' : join(HERE, '../lib/flock-fallback/flock');
let nextId = process.pid * 10;

const STUB = `#!/bin/bash
[ -z "\${STUB_IGNORE_TERM:-}" ] || trap '' TERM
echo called >> "$STUB_LOG"
echo "args=$*" > "$STUB_ENV"
echo "cwd=$PWD" >> "$STUB_ENV"
echo "key_present=$([ -n "\${ANTHROPIC_API_KEY:-}" ] && echo 1 || echo 0)" >> "$STUB_ENV"
while [ -n "\${STUB_HOLD:-}" ] && [ -e "$STUB_HOLD" ]; do sleep 0.05; done
printf '%s' "$STUB_OUT"
exit "\${STUB_RC:-0}"
`;

const result = (text, extra = {}) => JSON.stringify({ type: 'result', subtype: 'success', is_error: false,
  total_cost_usd: 0.004242, result: text, permission_denials: [], ...extra });

function fixture() {
  const dir = mkdtempSync(join(T, 'case-'));
  const now = Math.floor(Date.now() / 1000);
  const state = join(dir, 'ledger.json');
  const config = { version: 1, ledger_path: state, accounts: {
    A: { organization_id: 'org-a', cycle_id: 'cycle-a', cap_usd: '1.00', key_id: 'key-a', reset_at: '2099-01-01T00:00:00Z' },
    B: { organization_id: 'org-b', cycle_id: 'cycle-b', cap_usd: '2.00', key_id: 'key-b', reset_at: '2099-01-01T00:00:00Z' },
  } };
  const snapshot = { version: 1, accounts: Object.fromEntries(['A', 'B'].map((account) => [account, {
    organization_id: config.accounts[account].organization_id, cycle_id: config.accounts[account].cycle_id,
    grant_usd: '2.00', remaining_usd: '2.00', reconciled_spent_usd: '0',
    starts_at: now - 1000, expires_at: now + 3600, observed_at: now,
    source: 'operator-console-snapshot', exclusive_org: true, discrepancy: false,
  }])) };
  const p = { config: join(dir, 'config.json'), snapshot: join(dir, 'snapshot.json'), state,
    stub: join(dir, 'claude-stub'), log: join(dir, 'stub.log'), env: join(dir, 'stub.env'), ps: join(dir, 'ps'),
    cls: join(dir, 'class.md'), paths: join(dir, 'paths.txt'), hold: join(dir, 'hold'),
    a: join(dir, 'a.sh'), b: join(dir, 'b.sh'), alert: join(dir, 'alert-stub'), alertLog: join(dir, 'alert.log') };
  writeFileSync(p.config, JSON.stringify(config));
  writeFileSync(p.snapshot, JSON.stringify(snapshot));
  writeFileSync(p.stub, STUB, { mode: 0o700 });
  writeFileSync(p.ps, '#!/bin/bash\nexit 0\n', { mode: 0o700 });
  writeFileSync(p.alert, `#!/bin/bash\necho "type=$TG_NOTIFICATION_TYPE msg=$TG_MESSAGE" >> '${p.alertLog}'\n`, { mode: 0o700 });
  writeFileSync(p.cls, 'An unquoted variable expansion in a test: [ $x = y ].\n');
  writeFileSync(p.a, 'echo one\n[ $x = y ]\n');
  writeFileSync(p.b, 'echo two\n');
  writeFileSync(p.paths, `${p.a}\n${p.b}\n`);
  const id = `t${nextId++}`;
  const env = { PATH: process.env.PATH, HOME: dir, TMPDIR: dir, HIMMEL_TMP_ROOT: DISK, USER_SLUG: 'tuser',
    HIMMEL_API_CREDIT_CONFIG: p.config, HIMMEL_API_CREDIT_SNAPSHOT: p.snapshot,
    HIMMEL_API_CREDIT_STATE: state, HIMMEL_API_LANE: 'on', HIMMEL_API_ACCOUNT: 'A',
    HIMMEL_API_KEY_ID: 'key-a', ANTHROPIC_API_KEY: DUMMY, HIMMEL_API_CLAUDE_BIN: p.stub,
    STUB_LOG: p.log, STUB_ENV: p.env, STUB_OUT: result(JSON.stringify({ sites: [{ file: p.a, line: 2, why: 'unquoted $x' }] })),
    HIMMEL_FLEET_CAP: '4', HIMMEL_FLEET_SLOTS: join(dir, 'slots'), FLEET_PS_CMD: p.ps, FLEET_PROC: dir,
    CADENCE_USAGE_LEDGER: join(dir, 'bank-ledger'), CADENCE_USAGE_SKIP_REFRESH: '1',
    CADENCE_USAGE_CACHE: join(dir, 'native-cache.json'),
    HIMMEL_API_ALERT_CMD: p.alert, HIMMEL_API_ALERT_DIR: join(dir, 'alerts') };
  writeFileSync(env.CADENCE_USAGE_CACHE, JSON.stringify({ five_hour: { utilization: 100 }, seven_day: { utilization: 100 } }));
  const args = ['--task-id', id, '--class-file', p.cls, '--paths-file', p.paths,
    '--model', 'claude-haiku-5-5', '--max-budget-usd', '0.05'];
  made.push(join(SCRATCH, `bulk-${id}`), join(SCRATCH, `bulk-${id}.lock`));
  const read = (out) => (out && existsSync(out) ? JSON.parse(readFileSync(out, 'utf8')) : null);
  const run = (over = args, extra = {}) => {
    const r = spawnSync('bash', [BRIDGE, ...over], { env: { ...env, ...extra }, encoding: 'utf8' });
    const out = r.stdout.trim();
    return { ...r, art: read(out), artPath: out };
  };
  const ledger = () => JSON.parse(readFileSync(state, 'utf8'));
  return { dir, id, p, env, args, run, read, ledger, called: () => existsSync(p.log) };
}

test('an OK call: sites kept, cost and model in the artifact, grant is Read,Glob,Grep only, bulk kind', () => {
  const f = fixture();
  const r = f.run(f.args, { HIMMEL_API_TOOLS: 'Bash,Write', HIMMEL_API_KIND: 'judge' });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.art.status, 'OK');
  assert.deepEqual(r.art.sites, [{ file: f.p.a, line: 2, why: 'unquoted $x' }]);
  assert.equal(r.art.site_count, 1);
  assert.equal(r.art.cost_usd, '0.004242');
  assert.equal(r.art.model, 'claude-haiku-5-5');
  assert.doesNotMatch(r.art.reason, /nothing was checked/);
  const seen = readFileSync(f.p.env, 'utf8');
  assert.match(seen, /--tools Read,Glob,Grep /);
  assert.match(seen, /--allowedTools Read,Glob,Grep /);
  assert.match(seen, /--strict-mcp-config/);
  assert.doesNotMatch(seen.slice(seen.indexOf(' --model ')), /Bash|Write|Edit|Agent|Task/);
  assert.match(seen, /--permission-mode dontAsk/);
  assert.match(seen, /--model claude-haiku-5-5/);
  assert.match(seen, /--max-budget-usd 0\.05/);
  assert.doesNotMatch(seen, /^cwd=.*himmel(?!_tmp)/m);
  assert.match(readFileSync(join(f.dir, 'launches.jsonl'), 'utf8'), /"kind":"bulk"/);
});

test('trusted dispatch: a console worker or a relay is refused before any call', () => {
  for (const v of ['HIMMEL_CONSOLE_LEG', 'HIMMEL_CONSOLE_RELAY']) {
    const f = fixture();
    const r = f.run(f.args, { [v]: '1' });
    assert.equal(r.status, 4, `${v}: ${r.stderr}`);
    assert.match(r.stderr, /refusing/);
    assert.equal(f.called(), false);
    assert.equal(existsSync(join(f.dir, 'ledger.json')), false);
  }
});

test('argument policy: model tier, budget ceiling, paths and class file are refused before any call', () => {
  const f = fixture();
  const swap = (flag, val) => f.args.map((a, i) => (f.args[i - 1] === flag ? val : a));
  const cases = [
    swap('--model', 'claude-opus-5-6'), swap('--model', 'claude-sonnet-5-5'),
    swap('--max-budget-usd', '0.06'), swap('--max-budget-usd', '0'), swap('--max-budget-usd', '-1'),
    swap('--task-id', '../x'), [...f.args, '--timeout', '0'],
    [...f.args, '--bogus', 'x'],
  ];
  for (const a of cases) {
    const r = f.run(a);
    assert.equal(r.status, 2, `${a.join(' ')}: ${r.stderr}`);
  }
  const rel = join(f.dir, 'rel.txt');
  writeFileSync(rel, 'relative/path.sh\n');
  assert.equal(f.run(swap('--paths-file', rel)).status, 2);
  const dots = join(f.dir, 'dots.txt');
  writeFileSync(dots, `${f.dir}/../${f.dir.split('/').pop()}/a.sh\n`);
  assert.equal(f.run(swap('--paths-file', dots)).status, 2);
  const link = join(f.dir, 'link.sh');
  symlinkSync(f.p.a, link);
  writeFileSync(rel, `${link}\n`);
  assert.equal(f.run(swap('--paths-file', rel)).status, 2);
  writeFileSync(rel, `${join(f.dir, 'missing.sh')}\n`);
  assert.equal(f.run(swap('--paths-file', rel)).status, 2);
  writeFileSync(rel, '');
  assert.equal(f.run(swap('--paths-file', rel)).status, 2);
  writeFileSync(rel, Array.from({ length: 41 }, () => f.p.a).join('\n'));
  assert.equal(f.run(swap('--paths-file', rel)).status, 2);
  assert.equal(f.called(), false);
});

test('a site naming a file that was not asked about is INVALID and no site is kept', () => {
  const f = fixture();
  const out = result(JSON.stringify({ sites: [{ file: f.p.a, line: 2, why: 'ok' }, { file: '/etc/passwd', line: 1, why: 'x' }] }));
  const r = f.run(f.args, { STUB_OUT: out });
  assert.equal(r.status, 3);
  assert.equal(r.art.status, 'INVALID');
  assert.deepEqual(r.art.sites, []);
});

test('a reply that is not the JSON object, or has a bad line, is INVALID', () => {
  const why = (r) => `${r.art?.status}/${r.status}: ${r.art?.reason} | ${r.stderr}`;
  for (const text of ['I found a site in a.sh line 2.', JSON.stringify({ nope: 1 }),
    JSON.stringify({ sites: [{ file: '/x', line: 0, why: '' }] })]) {
    const f = fixture();
    const r = f.run(f.args, { STUB_OUT: result(text) });
    assert.equal(r.art?.status, 'INVALID', `${text}: ${why(r)}`);
    assert.equal(r.status, 3, why(r));
  }
  const f = fixture();
  const bad = result(JSON.stringify({ sites: [{ file: f.p.a, line: 1.5, why: '' }] }));
  const r = f.run(f.args, { STUB_OUT: bad });
  assert.equal(r.art?.status, 'INVALID', why(r));
});

test('a fenced JSON reply is accepted; an empty sites array is a valid answer', () => {
  const f = fixture();
  const fenced = result(`\`\`\`json\n${JSON.stringify({ sites: [{ file: f.p.b, line: 1, why: 'w' }] })}\n\`\`\``);
  const r = f.run(f.args, { STUB_OUT: fenced });
  assert.equal(r.art.status, 'OK');
  assert.equal(r.art.site_count, 1);
  const g = fixture();
  const e = g.run(g.args, { STUB_OUT: result('{"sites":[]}') });
  assert.equal(e.status, 0);
  assert.equal(e.art.site_count, 0);
});

test('a tool denial is DENIED whatever the exit code, and no site is kept', () => {
  const f = fixture();
  const out = result(JSON.stringify({ sites: [{ file: f.p.a, line: 2, why: 'x' }] }), { permission_denials: [{ tool_name: 'Bash' }] });
  const r = f.run(f.args, { STUB_OUT: out });
  assert.equal(r.status, 3);
  assert.equal(r.art.status, 'DENIED');
  assert.deepEqual(r.art.sites, []);
});

test('a claude error result keeps its cost but is ERROR with no sites', () => {
  const f = fixture();
  const r = f.run(f.args, { STUB_OUT: result('', { is_error: true, subtype: 'error_max_budget_usd' }), STUB_RC: '1' });
  assert.equal(r.status, 3);
  assert.equal(r.art.status, 'ERROR');
  assert.equal(r.art.cost_usd, '0.004242');
  assert.deepEqual(r.art.sites, []);
});

test('with HIMMEL_API_FALLBACK=on, an invalid account is refused, sends no alert (not the eval), then the same call runs once on the subscription with no key', () => {
  const f = fixture();
  const r = f.run(f.args, { HIMMEL_API_ACCOUNT: 'E', HIMMEL_API_FALLBACK: 'on' });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.art.status, 'OK');
  assert.equal(readFileSync(f.p.log, 'utf8'), 'called\n');
  const seen = readFileSync(f.p.env, 'utf8');
  assert.match(seen, /^key_present=0$/m);
  assert.match(seen, /--permission-mode dontAsk/);
  assert.match(seen, /--tools Read,Glob,Grep /);
  assert.ok(!existsSync(f.p.alertLog), 'a bulk refusal raised an alert');
});

test('a refused launch with HIMMEL_API_FALLBACK unset sends no alert (the bulk kind is not the eval) and never runs on the subscription', () => {
  const f = fixture();
  f.run(f.args, { HIMMEL_API_ACCOUNT: 'E' });
  assert.ok(!existsSync(f.p.log), 'the subscription ran');
  assert.ok(!existsSync(f.p.alertLog), 'a bulk refusal raised an alert');
});

test('a lane off by design sends no refused alert for the bulk kind', () => {
  const f = fixture();
  const r = f.run(f.args, { HIMMEL_API_LANE: '' });
  assert.ok(!existsSync(f.p.log), 'the subscription ran');
  assert.equal(r.art.status, 'REFUSED');
  assert.ok(!existsSync(f.p.alertLog), 'a lane-off refusal raised an alert');
});

test('a timed-out call is TIMEOUT and its reservation is settled in the ledger', () => {
  const f = fixture();
  writeFileSync(f.p.hold, '');
  const bin = join(f.dir, 'bin');
  mkdirSync(bin);
  const sleep = spawnSync('bash', ['-c', 'type -P sleep'], { encoding: 'utf8' }).stdout.trim();
  writeFileSync(join(bin, 'sleep'), `#!/bin/bash
if [ "$1" = 2 ]; then
  for _ in {1..600}; do [ -s "$STUB_LOG" ] && break; "$REAL_SLEEP" 0.1; done
fi
exec "$REAL_SLEEP" "$@"
`, { mode: 0o700 });
  const r = f.run([...f.args, '--timeout', '2'], {
    STUB_HOLD: f.p.hold, QMD_KILL_GRACE_SECS: '60',
    PATH: `${bin}:${f.env.PATH}`, REAL_SLEEP: sleep,
  });
  assert.ok(f.called(), 'the limit ended before the call started');
  assert.equal(r.status, 3, r.stderr);
  assert.equal(r.art.status, 'TIMEOUT');
  const jobs = Object.values(f.ledger().accounts.A.jobs);
  assert.equal(jobs.length, 1);
  assert.equal(jobs[0].status, 'settled');
  assert.equal(jobs[0].actual_usd, '0.000000');
});

test('--cancel stops a running call: CANCELLED, the stub is gone, the reservation is settled', async () => {
  const f = fixture();
  writeFileSync(f.p.hold, '');
  const child = spawn('bash', [BRIDGE, ...f.args, '--timeout', '60'], { env: { ...f.env, STUB_HOLD: f.p.hold }, stdio: ['ignore', 'pipe', 'pipe'] });
  let out = '';
  child.stdout.on('data', (d) => { out += d; });
  const closed = new Promise((res) => child.on('close', (code) => res(code)));
  for (let i = 0; i < 100 && !existsSync(f.p.log); i++) await new Promise((r) => setTimeout(r, 100));
  assert.ok(existsSync(f.p.log), 'the call never started');
  const c = spawnSync('bash', [BRIDGE, '--cancel', f.id], { env: f.env, encoding: 'utf8' });
  assert.equal(c.status, 0, c.stderr);
  const code = await closed;
  assert.equal(code, 3);
  assert.equal(f.read(out.trim()).status, 'CANCELLED');
  const jobs = Object.values(f.ledger().accounts.A.jobs);
  assert.equal(jobs[0].status, 'settled');
  const gone = spawnSync('pgrep', ['-f', f.p.stub]);
  assert.notEqual(gone.status, 0, 'the stub claude is still running');
  assert.equal(spawnSync('bash', [BRIDGE, '--cancel', f.id], { env: f.env, encoding: 'utf8' }).status, 3);
});

test('--cancel waits for a slow settle: a loaded box does not lose the reservation to the KILL', async () => {
  const f = fixture();
  const slow = join(f.dir, 'slow-bin');
  mkdirSync(slow);
  writeFileSync(join(slow, 'node'), `#!/bin/bash\nfor a in "$@"; do [ "$a" != settle ] || sleep 3; done\nexec "${process.execPath}" "$@"\n`, { mode: 0o700 });
  const env = { ...f.env, PATH: `${slow}:${f.env.PATH}`, STUB_HOLD: f.p.hold };
  writeFileSync(f.p.hold, '');
  const child = spawn('bash', [BRIDGE, ...f.args, '--timeout', '60'], { env, stdio: ['ignore', 'pipe', 'pipe'] });
  let out = '';
  child.stdout.on('data', (d) => { out += d; });
  const closed = new Promise((res) => child.on('close', (code) => res(code)));
  for (let i = 0; i < 100 && !existsSync(f.p.log); i++) await new Promise((r) => setTimeout(r, 100));
  assert.ok(existsSync(f.p.log), 'the call never started');
  assert.equal(spawnSync('bash', [BRIDGE, '--cancel', f.id], { env, encoding: 'utf8' }).status, 0);
  assert.equal(await closed, 3);
  assert.equal(f.read(out.trim()).status, 'CANCELLED');
  assert.equal(Object.values(f.ledger().accounts.A.jobs)[0].status, 'settled');
});

test('--cancel keeps the settle alive when the TERM to the call group lands again mid-settle', async () => {
  const f = fixture();
  const late = join(f.dir, 'late-bin');
  mkdirSync(late);
  const sent = join(f.dir, 'group-term-sent');
  writeFileSync(join(late, 'node'), `#!/bin/bash\nif [[ " $* " == *" settle "* ]]; then\n  [ "$(ps -o pgid= -p $$ | tr -d ' ')" != "$PPID" ] || { kill -TERM -- "-$PPID"; : > "${sent}"; }\n  sleep 0.5\nfi\nexec "${process.execPath}" "$@"\n`, { mode: 0o700 });
  const env = { ...f.env, PATH: `${late}:${f.env.PATH}`, STUB_HOLD: f.p.hold };
  writeFileSync(f.p.hold, '');
  const child = spawn('bash', [BRIDGE, ...f.args, '--timeout', '60'], { env, stdio: ['ignore', 'pipe', 'pipe'] });
  let out = '';
  child.stdout.on('data', (d) => { out += d; });
  const closed = new Promise((res) => child.on('close', (code) => res(code)));
  for (let i = 0; i < 100 && !existsSync(f.p.log); i++) await new Promise((r) => setTimeout(r, 100));
  assert.ok(existsSync(f.p.log), 'the call never started');
  assert.equal(spawnSync('bash', [BRIDGE, '--cancel', f.id], { env, encoding: 'utf8' }).status, 0);
  assert.equal(await closed, 3);
  assert.equal(f.read(out.trim()).status, 'CANCELLED');
  assert.ok(existsSync(sent), 'the second TERM was never sent to the call group');
  assert.equal(Object.values(f.ledger().accounts.A.jobs)[0].status, 'settled');
});

test('--cancel keeps the settle alive when the call already ended and the TERM lands after it', async () => {
  const f = fixture();
  const post = join(f.dir, 'post-bin');
  const mark = join(f.dir, 'post-call');
  const groupPidFile = join(f.dir, 'group-sentinel.pid');
  mkdirSync(post);
  writeFileSync(join(post, 'node'), `#!/bin/bash\nif [[ " $* " == *outcome.mjs* ]]; then\n  hold='setTimeout(() => {}, 60000)'\n  "${process.execPath}" -e "$hold" >/dev/null 2>&1 &\n  tree_sentinel=$!\n  ( "${process.execPath}" -e "$hold" >/dev/null 2>&1 & echo $! > "${groupPidFile}" )\n  group_sentinel=$(cat "${groupPidFile}")\n  : > "${mark}"\n  wait $tree_sentinel\n  for _ in $(seq 1200); do\n    st=$(ps -o stat= -p $group_sentinel 2>/dev/null | cut -c1)\n    [ -n "$st" ] && [ "$st" != Z ] || break\n    sleep 0.05\n  done\nfi\nexec "${process.execPath}" "$@"\n`, { mode: 0o700 });
  const env = { ...f.env, PATH: `${post}:${f.env.PATH}` };
  const child = spawn('bash', [BRIDGE, ...f.args, '--timeout', '60'], { env, stdio: ['ignore', 'pipe', 'pipe'] });
  let out = '';
  child.stdout.on('data', (d) => { out += d; });
  const closed = new Promise((res) => child.on('close', (code) => res(code)));
  for (let i = 0; i < 600 && !existsSync(mark); i++) await new Promise((r) => setTimeout(r, 100));
  assert.ok(existsSync(mark), 'the call never reached its result read');
  assert.equal(spawnSync('bash', [BRIDGE, '--cancel', f.id], { env, encoding: 'utf8' }).status, 0);
  assert.equal(await closed, 3);
  assert.equal(f.read(out.trim()).status, 'CANCELLED');
  assert.equal(Object.values(f.ledger().accounts.A.jobs)[0].status, 'settled');
});

test('a symlink, FIFO or directory at the lock path is refused, never opened', () => {
  for (const kind of ['symlink', 'fifo', 'directory']) {
    const f = fixture();
    const lock = join(SCRATCH, `bulk-${f.id}.lock`);
    const target = join(f.dir, 'victim');
    writeFileSync(target, 'keep me\n');
    if (kind === 'symlink') symlinkSync(target, lock);
    else if (kind === 'fifo') assert.equal(spawnSync('mkfifo', [lock]).status, 0);
    else mkdirSync(lock);
    const r = spawnSync('bash', [BRIDGE, ...f.args], { env: f.env, encoding: 'utf8', timeout: 20000, killSignal: 'SIGKILL' });
    assert.equal(r.status, 2, `${kind}: ${r.stderr}`);
    assert.match(r.stderr, /lock path/, kind);
    assert.equal(readFileSync(target, 'utf8'), 'keep me\n', kind);
    assert.equal(f.called(), false, kind);
    rmSync(lock, { recursive: true, force: true });
  }
});

test('a hard link at the lock path is opened without truncating its other name', () => {
  const f = fixture();
  const lock = join(SCRATCH, `bulk-${f.id}.lock`);
  const target = join(DISK, `victim-${f.id}`);
  writeFileSync(target, 'keep me\n');
  linkSync(target, lock);
  const r = spawnSync('bash', [BRIDGE, ...f.args], { env: f.env, encoding: 'utf8', timeout: 20000, killSignal: 'SIGKILL' });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(readFileSync(target, 'utf8'), 'keep me\n');
});

test('the call does not inherit the task lock: it frees as soon as the parent is killed', async () => {
  const f = fixture();
  writeFileSync(f.p.hold, '');
  const child = spawn('bash', [BRIDGE, ...f.args, '--timeout', '60'], { env: { ...f.env, STUB_HOLD: f.p.hold }, stdio: 'ignore' });
  try {
    const closed = new Promise((res) => child.on('close', res));
    await Promise.race([seen(f.dir, f.p.log), closed]);
    assert.equal(f.called(), true);
    child.kill('SIGKILL');
    await closed;
    const probe = spawnSync('bash', ['-c', 'exec 9<"$1"; "$2" -n 9', '_', join(SCRATCH, `bulk-${f.id}.lock`), FLOCK]);
    assert.equal(probe.status, 0, 'the orphaned call still holds the lock');
  } finally {
    rmSync(f.p.hold, { force: true });
  }
});

test('the same task id cannot run twice at once', async () => {
  const f = fixture();
  writeFileSync(f.p.hold, '');
  const child = spawn('bash', [BRIDGE, ...f.args, '--timeout', '60'], { env: { ...f.env, STUB_HOLD: f.p.hold }, stdio: 'ignore' });
  for (let i = 0; i < 100 && !existsSync(f.p.log); i++) await new Promise((r) => setTimeout(r, 100));
  const second = f.run(f.args);
  assert.equal(second.status, 2);
  assert.match(second.stderr, /already running/);
  spawnSync('bash', [BRIDGE, '--cancel', f.id], { env: f.env });
  await new Promise((res) => child.on('close', res));
});

test('--cancel reaches a claude that ignores TERM (KILL after the grace)', async () => {
  const f = fixture();
  writeFileSync(f.p.hold, '');
  const child = spawn('bash', [BRIDGE, ...f.args, '--timeout', '60'], { env: { ...f.env, STUB_HOLD: f.p.hold, STUB_IGNORE_TERM: '1' }, stdio: 'ignore' });
  for (let i = 0; i < 100 && !existsSync(f.p.log); i++) await new Promise((r) => setTimeout(r, 100));
  assert.ok(existsSync(f.p.log), 'the call never started');
  assert.equal(spawnSync('bash', [BRIDGE, '--cancel', f.id], { env: f.env }).status, 0);
  await new Promise((res) => child.on('close', res));
  assert.notEqual(spawnSync('pgrep', ['-f', f.p.stub]).status, 0, 'the TERM-ignoring stub survived the cancel');
});

test('--cancel never signals a reused pid: a stale pid file with a free lock is no running task', () => {
  const f = fixture();
  const bystander = spawn('sleep', ['30'], { stdio: 'ignore' });
  mkdirSync(join(SCRATCH, `bulk-${f.id}`), { recursive: true });
  writeFileSync(join(SCRATCH, `bulk-${f.id}`, 'pid'), `${bystander.pid}\n`);
  writeFileSync(join(SCRATCH, `bulk-${f.id}.lock`), '');
  const c = spawnSync('bash', [BRIDGE, '--cancel', f.id], { env: f.env, encoding: 'utf8' });
  const alive = spawnSync('kill', ['-0', String(bystander.pid)]).status === 0;
  bystander.kill('SIGKILL');
  assert.equal(c.status, 3);
  assert.ok(alive, 'the unrelated process was signalled');
});

const seen = (dir, path) => new Promise((r) => {
  const w = watch(dir, () => { if (existsSync(path)) { w.close(); r(); } });
  if (existsSync(path)) { w.close(); r(); }
});

test('--cancel stops the real lock holder and never signals the pid in the pid file, even one with the lock file open', async () => {
  const f = fixture();
  writeFileSync(f.p.hold, '');
  const child = spawn('bash', [BRIDGE, ...f.args, '--timeout', '60'], { env: { ...f.env, STUB_HOLD: f.p.hold }, stdio: ['ignore', 'pipe', 'pipe'] });
  let out = '';
  child.stdout.on('data', (d) => { out += d; });
  const closed = new Promise((res) => child.on('close', (code) => res(code)));
  let bystander;
  try {
    await Promise.race([closed, seen(f.dir, f.p.log)]);
    assert.ok(existsSync(f.p.log), 'the call never started');
    await Promise.race([closed, seen(join(SCRATCH, `bulk-${f.id}`), join(SCRATCH, `bulk-${f.id}`, 'pid'))]);
    bystander = spawn('bash', ['-c', 'exec 9<"$1"; echo up; exec cat', '_', join(SCRATCH, `bulk-${f.id}.lock`)], { stdio: ['pipe', 'pipe', 'ignore'] });
    await new Promise((r) => bystander.stdout.once('data', r));
    writeFileSync(join(SCRATCH, `bulk-${f.id}`, 'pid'), `${bystander.pid}\n`);
    const c = spawnSync('bash', [BRIDGE, '--cancel', f.id], { env: f.env, encoding: 'utf8' });
    assert.equal(c.status, 0, c.stderr);
    assert.equal(await closed, 3);
    assert.equal(f.read(out.trim()).status, 'CANCELLED');
    const survived = await new Promise((r) => {
      bystander.once('exit', () => r(false));
      bystander.stdout.once('data', () => r(true));
      bystander.stdin.on('error', () => {});
      bystander.stdin.write('ping\n');
    });
    assert.ok(survived, 'the process named by the pid file was signalled');
  } finally {
    bystander?.kill('SIGKILL');
    rmSync(f.p.hold, { force: true });
    child.kill('SIGTERM');
  }
});

test('task id foo.lock is refused, so it never removes the live lock of task foo', async () => {
  const f = fixture();
  const lock = join(SCRATCH, `bulk-${f.id}.lock`);
  const holder = spawn(FLOCK, [lock, 'sh', '-c', 'echo held; exec sleep 30'], { stdio: ['ignore', 'pipe', 'ignore'], detached: true });
  try {
    await new Promise((r, fail) => {
      holder.stdout.once('data', r);
      holder.once('close', () => fail(new Error('the lock holder exited before holding the lock')));
    });
    for (const id of [`${f.id}.lock`, `${f.id}.LOCK`]) {
      const r = f.run(f.args.map((a) => (a === f.id ? id : a)));
      assert.equal(r.status, 2, `${id}: ${r.stderr}`);
      assert.equal(spawnSync(FLOCK, ['-n', lock, 'true']).status, 1, `${id}: the live lock of ${f.id} was lost`);
      assert.equal(spawnSync('bash', [BRIDGE, '--cancel', id], { env: f.env }).status, 2, `--cancel ${id}`);
    }
    assert.equal(f.called(), false);
  } finally {
    try { process.kill(-holder.pid, 'SIGKILL'); } catch (e) { if (e.code !== 'ESRCH') throw e; }
  }
});

test('--cancel refuses a FIFO, a file or a symlink already at the cancel request path, without blocking', async () => {
  const f = fixture();
  const holder = spawn(FLOCK, [join(SCRATCH, `bulk-${f.id}.lock`), 'sh', '-c', 'echo held; exec sleep 30'], { stdio: ['ignore', 'pipe', 'ignore'], detached: true });
  try {
    await new Promise((r, fail) => {
      holder.stdout.once('data', r);
      holder.once('close', () => fail(new Error('the lock holder exited before holding the lock')));
    });
    mkdirSync(join(SCRATCH, `bulk-${f.id}`), { recursive: true });
    writeFileSync(join(SCRATCH, `bulk-${f.id}`, 'run.id'), 'run-1\n');
    const req = join(SCRATCH, `bulk-${f.id}`, 'cancel.run-1');
    const plant = {
      fifo: () => assert.equal(spawnSync('mkfifo', [req]).status, 0),
      file: () => writeFileSync(req, ''),
      'symlink to a directory': () => symlinkSync(f.dir, req),
    };
    for (const [kind, make] of Object.entries(plant)) {
      make();
      const c = spawnSync('bash', [BRIDGE, '--cancel', f.id], { env: f.env, encoding: 'utf8', timeout: 20000 });
      assert.equal(c.status, 3, `${kind}: ${c.stderr}`);
      assert.match(c.stderr, /cannot request cancel/, kind);
      rmSync(req);
    }
  } finally {
    try { process.kill(-holder.pid, 'SIGKILL'); } catch (e) { if (e.code !== 'ESRCH') throw e; }
  }
});

test('--cancel aimed at one run never cancels a same-id run that starts between the lock probe and the request', () => {
  const f = fixture();
  const bin = join(f.dir, 'retry-flock');
  const work = join(SCRATCH, `bulk-${f.id}`);
  mkdirSync(bin);
  mkdirSync(work, { recursive: true });
  writeFileSync(join(SCRATCH, `bulk-${f.id}.lock`), '');
  writeFileSync(join(work, 'run.id'), 'run-1\n');
  writeFileSync(join(bin, 'flock'), `#!/bin/sh\necho run-2 > '${join(work, 'run.id')}'\nexit 1\n`, { mode: 0o700 });
  const c = spawnSync('bash', [BRIDGE, '--cancel', f.id], { env: { ...f.env, PATH: `${bin}:${f.env.PATH}` }, encoding: 'utf8' });
  assert.equal(c.status, 3, c.stderr);
  assert.match(c.stderr, /already finishing/);
  assert.equal(existsSync(join(work, 'cancel.run-2')), false);
});

test('--cancel with the lock held and no run id (starting or finishing) refuses and leaves no request', () => {
  const f = fixture();
  const bin = join(f.dir, 'held-flock');
  const work = join(SCRATCH, `bulk-${f.id}`);
  mkdirSync(bin);
  mkdirSync(work, { recursive: true });
  writeFileSync(join(SCRATCH, `bulk-${f.id}.lock`), '');
  writeFileSync(join(bin, 'flock'), '#!/bin/sh\nexit 1\n', { mode: 0o700 });
  const c = spawnSync('bash', [BRIDGE, '--cancel', f.id], { env: { ...f.env, PATH: `${bin}:${f.env.PATH}` }, encoding: 'utf8' });
  assert.equal(c.status, 3, c.stderr);
  assert.match(c.stderr, /has no active run/);
  assert.deepEqual(readdirSync(work), []);
});

test('a cancel after the publish commit point is refused, never reported as sent', () => {
  const f = fixture();
  const bin = join(f.dir, 'publish-bin');
  const said = join(f.dir, 'late-cancel');
  mkdirSync(bin);
  writeFileSync(join(bin, 'node'), `#!/bin/bash\nif [[ " $* " == *"bulk-result.mjs artifact "* ]]; then bash '${BRIDGE}' --cancel ${f.id} >'${said}' 2>&1; echo "rc=$?" >>'${said}'; fi\nexec "${process.execPath}" "$@"\n`, { mode: 0o700 });
  const r = f.run(f.args, { PATH: `${bin}:${f.env.PATH}` });
  assert.equal(r.art.status, 'OK', r.stderr);
  assert.match(readFileSync(said, 'utf8'), /has no active run\nrc=3/);
});

test('a cancel that lands before dispatch never starts the call', () => {
  const f = fixture();
  const bin = join(f.dir, 'early-bin');
  const work = join(SCRATCH, `bulk-${f.id}`);
  mkdirSync(bin);
  writeFileSync(join(bin, 'cat'), `#!/bin/bash\n[ "$1" != '${f.p.cls}' ] || mkdir "${work}/cancel.$(/bin/cat '${work}/run.id')"\nexec /bin/cat "$@"\n`, { mode: 0o700 });
  const r = f.run(f.args, { PATH: `${bin}:${f.env.PATH}` });
  assert.equal(r.art?.status, 'CANCELLED', r.stderr);
  assert.ok(!f.called(), 'the call was started');
});

test('a cancel that lands while the result is parsed publishes CANCELLED and no sites', () => {
  const f = fixture();
  const bin = join(f.dir, 'parse-bin');
  const work = join(SCRATCH, `bulk-${f.id}`);
  mkdirSync(bin);
  writeFileSync(join(bin, 'node'), `#!/bin/bash\n[[ " $* " != *"bulk-result.mjs parse "* ]] || mkdir "${work}/cancel.$(cat '${work}/run.id')"\nexec "${process.execPath}" "$@"\n`, { mode: 0o700 });
  const r = f.run(f.args, { PATH: `${bin}:${f.env.PATH}` });
  assert.equal(r.status, 3, r.stderr);
  assert.equal(r.art.status, 'CANCELLED');
  assert.deepEqual(r.art.sites, []);
});

test('--cancel refuses when the lock probe itself fails, and leaves no cancel request', () => {
  const f = fixture();
  const bin = join(f.dir, 'broken-flock');
  mkdirSync(bin);
  mkdirSync(join(SCRATCH, `bulk-${f.id}`), { recursive: true });
  writeFileSync(join(SCRATCH, `bulk-${f.id}.lock`), '');
  writeFileSync(join(SCRATCH, `bulk-${f.id}`, 'run.id'), 'run-1\n');
  for (const rc of [2, 127]) {
    writeFileSync(join(bin, 'flock'), `#!/bin/sh\nexit ${rc}\n`, { mode: 0o700 });
    const c = spawnSync('bash', [BRIDGE, '--cancel', f.id], { env: { ...f.env, PATH: `${bin}:${f.env.PATH}` }, encoding: 'utf8' });
    assert.equal(c.status, 3, c.stderr);
    assert.match(c.stderr, new RegExp(`cannot probe lock for task .*rc=${rc}`));
    assert.equal(existsSync(join(SCRATCH, `bulk-${f.id}`, 'cancel.run-1')), false);
  }
});

test('trusted dispatch: a console worker or relay cannot cancel a running call either', async () => {
  const f = fixture();
  writeFileSync(f.p.hold, '');
  const child = spawn('bash', [BRIDGE, ...f.args, '--timeout', '60'], { env: { ...f.env, STUB_HOLD: f.p.hold }, stdio: 'ignore' });
  for (let i = 0; i < 100 && !existsSync(f.p.log); i++) await new Promise((r) => setTimeout(r, 100));
  assert.ok(existsSync(f.p.log), 'the call never started');
  for (const v of ['HIMMEL_CONSOLE_LEG', 'HIMMEL_CONSOLE_RELAY']) {
    const c = spawnSync('bash', [BRIDGE, '--cancel', f.id], { env: { ...f.env, [v]: '1' }, encoding: 'utf8' });
    assert.equal(c.status, 4, `${v}: ${c.stderr}`);
  }
  assert.equal(spawnSync('pgrep', ['-f', f.p.stub]).status, 0, 'the call was stopped by a refused cancel');
  assert.equal(spawnSync('bash', [BRIDGE, '--cancel', f.id], { env: f.env }).status, 0);
  await new Promise((res) => child.on('close', res));
});

test('a sites file that cannot be read back is ERROR, never an empty OK', () => {
  const f = fixture();
  const out = join(f.dir, 'art.json');
  const r = spawnSync('node', [join(HERE, 'bulk-result.mjs'), 'artifact', out, 'status=OK', 'task_id=x', '--sites', join(f.dir, 'missing.json')], { encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  const a = JSON.parse(readFileSync(out, 'utf8'));
  assert.equal(a.status, 'ERROR');
  assert.equal(a.site_count, 0);
});

const OAI_KEY = 'sk-test-dummy-00000000000000000000';
const GEM_KEY = 'AIzaSyDUMMYDUMMYDUMMYDUMMYDUMMY0000000';
const USAGE = { promptTokenCount: 1000, cachedContentTokenCount: 200, candidatesTokenCount: 400, thoughtsTokenCount: 100, totalTokenCount: 1500 };
const oaiAnswer = (text) => ({ id: 'resp_1', model: 'gpt-6-luna', status: 'completed',
  output: [{ type: 'message', content: [{ type: 'output_text', text }] }],
  usage: { input_tokens: 1000, input_tokens_details: { cached_tokens: 200 }, output_tokens: 500, output_tokens_details: { reasoning_tokens: 0 } } });
const gemAnswer = (text) => ({ candidates: [{ content: { role: 'model', parts: [{ text }] }, finishReason: 'STOP' }],
  usageMetadata: USAGE, modelVersion: 'gemini-3.1-flash-lite', responseId: 'resp_1' });
const PROVIDERS = [
  { kind: 'openai', model: 'gpt-6-luna', key: OAI_KEY, cost: '0.000332', other: 'sk-live-abcdefghijklmnop1234', answer: oaiAnswer,
    path: '/v1/responses', prompt: (body) => body.input, bearer: (h) => h.authorization === `Bearer ${OAI_KEY}` },
  { kind: 'openai', model: 'gpt-5.4-mini', key: OAI_KEY, cost: '0.002865', other: 'sk-live-abcdefghijklmnop1234', answer: oaiAnswer,
    path: '/v1/responses', prompt: (body) => body.input, bearer: (h) => h.authorization === `Bearer ${OAI_KEY}` },
  { kind: 'gemini', model: 'gemini-3.1-flash-lite', key: GEM_KEY, cost: '0.000955', other: 'AIzaSyOTHERotherOTHERother1234567', answer: gemAnswer,
    path: '/v1beta/models/gemini-3.1-flash-lite:generateContent', prompt: (body) => body.contents[0].parts[0].text,
    bearer: (h) => h['x-goog-api-key'] === GEM_KEY },
];

async function providerFixture(spec, { cap = '1.000000', responder, hold = false, text } = {}) {
  const f = fixture();
  const sub = join(f.dir, spec.kind);
  mkdirSync(sub);
  mkdirSync(join(f.dir, '.claude', 'himmel'), { recursive: true });
  writeFileSync(join(f.dir, '.claude', 'himmel', '.env'), '');
  const ledgerPath = join(sub, 'ledger.json');
  const config = join(sub, 'config.json');
  writeFileSync(config, JSON.stringify({ version: 1, ledger_path: ledgerPath, ...(spec.kind === 'gemini' ? { enforce_budget: true } : {}),
    accounts: { A: { organization_id: 'org-test', cycle_id: 'c1', cap_usd: cap } } }));
  const keyFile = join(sub, 'key-A.env');
  writeFileSync(keyFile, `${spec.kind === 'openai' ? 'OPENAI_API_KEY' : 'GEMINI_API_KEY'}=${spec.key}\n`);
  chmodSync(keyFile, 0o600);
  const answerText = text ?? JSON.stringify({ sites: [{ file: f.p.a, line: 2, why: 'unquoted $x' }] });
  const requests = [];
  let respond = responder;
  const server = createServer((req, res) => {
    let raw = '';
    req.on('data', (c) => { raw += c; });
    req.on('end', () => {
      requests.push({ method: req.method, url: req.url, headers: req.headers, body: raw ? JSON.parse(raw) : null });
      if (hold) return;
      const [status, payload] = respond ? respond(requests.at(-1), requests) : [200, spec.answer(answerText)];
      res.writeHead(status, { 'Content-Type': 'application/json' });
      res.end(typeof payload === 'string' ? payload : JSON.stringify(payload));
    });
  });
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  const port = server.address().port;
  const env = { ...f.env, ANTHROPIC_API_KEY: '', HIMMEL_API_ACCOUNT: '', HIMMEL_API_KEY_ID: '', HIMMEL_GEMINI_POLL_MS: '20' };
  if (spec.kind === 'openai') Object.assign(env, { HIMMEL_OPENAI_ACCOUNT: 'A', HIMMEL_OPENAI_CREDIT_CONFIG: config, HIMMEL_OPENAI_BASE_URL: `http://127.0.0.1:${port}/v1` });
  else Object.assign(env, { HIMMEL_GEMINI_ACCOUNT: 'A', HIMMEL_GEMINI_CREDIT_CONFIG: config, HIMMEL_GEMINI_BASE_URL: `http://127.0.0.1:${port}/v1beta` });
  const args = f.args.map((a) => (a === 'claude-haiku-5-5' ? spec.model : a));
  const run = (over = args, extra = {}) => new Promise((resolve) => {
    const child = spawn('bash', [BRIDGE, ...over], { env: { ...env, ...extra }, stdio: ['ignore', 'pipe', 'pipe'] });
    let stdout = '', stderr = '';
    child.stdout.on('data', (c) => { stdout += c; });
    child.stderr.on('data', (c) => { stderr += c; });
    child.on('close', (status) => resolve({ status, stdout, stderr, art: f.read(stdout.trim()), artPath: stdout.trim() }));
  });
  const ledger = () => JSON.parse(readFileSync(ledgerPath, 'utf8'));
  const close = () => { server.closeAllConnections(); server.close(); };
  return { ...f, args, run, requests, ledger, close, env, setResponder: (fn) => { respond = fn; }, workErr: (r) => join(dirname(r.artPath), 'err.txt') };
}
async function withProvider(spec, opts, fn) {
  const p = await providerFixture(spec, opts);
  try { await fn(p); } finally { p.close(); }
}

for (const spec of PROVIDERS) {
  test(`${spec.kind}: --model ${spec.model} keeps the validated sites with no claude call and no Anthropic key`, () => withProvider(spec, {}, async (p) => {
    assert.equal(p.env.ANTHROPIC_API_KEY, '');
    const r = await p.run();
    assert.equal(r.status, 0, r.stderr);
    assert.equal(r.art.status, 'OK');
    assert.deepEqual(r.art.sites, [{ file: p.p.a, line: 2, why: 'unquoted $x' }]);
    assert.equal(r.art.model, spec.model);
    assert.equal(r.art.cost_usd, spec.cost);
    assert.equal(p.called(), false, 'the claude stub ran');
    assert.equal(p.requests.length, 1);
    assert.equal(p.requests[0].url, spec.path);
    assert.ok(spec.bearer(p.requests[0].headers), 'the call carried its own key');
    const sent = spec.prompt(p.requests[0].body);
    assert.match(sent, /An unquoted variable expansion in a test/);
    assert.ok(sent.includes(p.p.a) && sent.includes(p.p.b));
    assert.match(sent, /You have no tools/);
    assert.match(r.art.reason, /empty list means nothing was checked/);
    assert.doesNotMatch(sent, /Read, Glob and Grep/);
    const jobs = Object.values(p.ledger().accounts.A.jobs);
    assert.equal(jobs.length, 1);
    assert.equal(jobs[0].status, 'settled');
    assert.equal(jobs[0].actual_usd, spec.cost);
  }));

  test(`${spec.kind}: ${spec.model} a site outside the asked files is INVALID and no site is kept`, () => withProvider(spec, {
    text: JSON.stringify({ sites: [{ file: '/etc/passwd', line: 1, why: 'x' }] }) }, async (p) => {
    const r = await p.run();
    assert.equal(r.status, 3);
    assert.equal(r.art.status, 'INVALID');
    assert.deepEqual(r.art.sites, []);
  }));

  test(`${spec.kind}: ${spec.model} a refused launch never falls back to the subscription, even with HIMMEL_API_FALLBACK=on`, () => withProvider(spec, {}, async (p) => {
    const r = await p.run(p.args, { HIMMEL_API_LANE: '', HIMMEL_API_FALLBACK: 'on' });
    assert.equal(r.status, 3, r.stderr);
    assert.equal(r.art.status, 'REFUSED');
    assert.match(r.art.reason, /api lane is OFF/);
    assert.equal(p.called(), false, 'the subscription ran');
    assert.equal(p.requests.length, 0);
  }));

  test(`${spec.kind}: ${spec.model} a budget over the account cap or too small for the prompt is REFUSED before any request`, async () => {
    await withProvider(spec, { cap: '0.010000' }, async (p) => {
      const r = await p.run();
      assert.equal(r.status, 3, r.stderr);
      assert.equal(r.art.status, 'REFUSED');
      assert.match(r.art.reason, /ledger/);
      assert.equal(p.requests.length, 0);
    });
    await withProvider(spec, {}, async (p) => {
      const r = await p.run(p.args.map((a) => (a === '0.05' ? '0.00001' : a)));
      assert.equal(r.status, 3, r.stderr);
      assert.equal(r.art.status, 'REFUSED');
      assert.match(r.art.reason, /budget too small/);
      assert.equal(p.requests.length, 0);
    });
  });

  test(`${spec.kind}: ${spec.model} a call past its timeout is TIMEOUT, keeps no site and leaves its reservation marked unknown`, () => withProvider(spec, { hold: true }, async (p) => {
    const r = await p.run([...p.args, '--timeout', '2']);
    assert.equal(r.status, 3, r.stderr);
    assert.equal(r.art.status, 'TIMEOUT');
    assert.deepEqual(r.art.sites, []);
    const jobs = Object.values(p.ledger().accounts.A.jobs);
    assert.equal(jobs.length, 1);
    assert.equal(jobs[0].status, 'unknown');
  }));

  test(`${spec.kind}: ${spec.model} a provider error that echoes the key is redacted in the artifact and the error file`, () => withProvider(spec, {
    responder: () => [500, { error: { message: `upstream rejected ${spec.key} and ${spec.other}` } }] }, async (p) => {
    const r = await p.run();
    assert.equal(r.status, 3, r.stderr);
    assert.equal(r.art.status, 'ERROR');
    assert.deepEqual(r.art.sites, []);
    const err = readFileSync(p.workErr(r), 'utf8');
    assert.match(err, /\[redacted\]/);
    for (const text of [err, JSON.stringify(r.art), r.stderr, r.stdout]) {
      assert.ok(!text.includes(spec.key), 'the key reached an output');
      assert.ok(!text.includes(spec.other), 'a key-shaped token reached an output');
    }
  }));
}

test('gemini-3.8-flash routes to the Gemini launcher and is REFUSED there as unpriced, with no request and no subscription fallback', () => withProvider(PROVIDERS[2], {}, async (p) => {
  const r = await p.run(p.args.map((a) => (a === PROVIDERS[2].model ? 'gemini-3.8-flash' : a)), { HIMMEL_API_FALLBACK: 'on' });
  assert.equal(r.status, 3, r.stderr);
  assert.equal(r.art.status, 'REFUSED');
  assert.match(r.art.reason, /no price for model gemini-3\.8-flash/);
  assert.equal(p.requests.length, 0);
  assert.equal(p.called(), false);
}));

test('an unknown provider, or a model outside the bulk tier of a known one, is refused before any call', () => {
  const f = fixture();
  const swap = (val) => f.args.map((a, i) => (f.args[i - 1] === '--model' ? val : a));
  for (const model of ['grok-4', 'mistral-small', 'gpt-6.2-sol', 'gpt-6-astra', 'gemini-4-carbon', 'gemini-3.1-pro', 'gpt-6-luna/x', 'GPT-6-luna']) {
    const r = f.run(swap(model));
    assert.equal(r.status, 2, `${model}: ${r.stderr}`);
  }
  assert.equal(f.called(), false);
});

const BATCH_SPEC = PROVIDERS[2];
const batchResponder = (answers) => {
  let polls = 0;
  return (req) => {
    if (req.method === 'POST' && req.url.endsWith(':batchGenerateContent')) return [200, { name: 'batches/b1', metadata: { state: 'BATCH_STATE_PENDING' } }];
    if (req.method === 'GET' && req.url === '/v1beta/batches/b1') {
      polls += 1;
      if (polls < 2) return [200, { name: 'batches/b1', done: false, metadata: { state: 'BATCH_STATE_RUNNING' } }];
      return [200, { name: 'batches/b1', done: true, metadata: { state: 'BATCH_STATE_SUCCEEDED' },
        response: { inlinedResponses: { inlinedResponses: answers.map((text, i) => (typeof text === 'object' ? { metadata: { key: `p${i + 1}` }, error: { message: text.error } } : { metadata: { key: `p${i + 1}` }, response: gemAnswer(text) })) } } }];
    }
    return [404, { error: { message: 'not found' } }];
  };
};

test('gemini batch kind: one Batch job, one request per listed file, sites merged and settled at the batch rate', async () => {
  const p = await providerFixture(BATCH_SPEC);
  try {
    p.setResponder(batchResponder([JSON.stringify({ sites: [{ file: p.p.a, line: 2, why: 'one' }] }), JSON.stringify({ sites: [] })]));
    const r = await p.run([...p.args, '--kind', 'batch']);
    assert.equal(r.status, 0, r.stderr);
    assert.equal(r.art.status, 'OK');
    assert.deepEqual(r.art.sites, [{ file: p.p.a, line: 2, why: 'one' }]);
    assert.equal(r.art.cost_usd, '0.001000');
    assert.equal(p.called(), false);
    const create = p.requests.find((q) => q.method === 'POST');
    assert.equal(create.url, `/v1beta/models/${BATCH_SPEC.model}:batchGenerateContent`);
    const reqs = create.body.batch.input_config.requests.requests;
    assert.equal(reqs.length, 2);
    assert.ok(reqs[0].request.contents[0].parts[0].text.includes(p.p.a) && !reqs[0].request.contents[0].parts[0].text.includes(p.p.b));
    assert.ok(reqs[1].request.contents[0].parts[0].text.includes(p.p.b));
    const jobs = Object.values(p.ledger().accounts.A.jobs);
    assert.equal(jobs.length, 1);
    assert.equal(jobs[0].status, 'settled');
    assert.equal(jobs[0].actual_usd, '0.001000');
  } finally { p.close(); }
});

test('gemini batch kind: a request that failed, or a site naming another request\'s file, keeps no site', async () => {
  const cases = { fail: 'INVALID', 'other-file': 'INVALID', 'request-error': 'ERROR' };
  for (const [bad, expected] of Object.entries(cases)) {
    const p = await providerFixture(BATCH_SPEC);
    try {
      const answersFor = {
        fail: [JSON.stringify({ sites: [{ file: p.p.a, line: 2, why: 'earlier answer' }] }), 'not json at all'],
        'other-file': [JSON.stringify({ sites: [{ file: p.p.b, line: 1, why: 'wrong file for this request' }] }), JSON.stringify({ sites: [] })],
        'request-error': [JSON.stringify({ sites: [{ file: p.p.a, line: 2, why: 'earlier answer' }] }), { error: 'the request failed' }],
      }[bad];
      p.setResponder(batchResponder(answersFor));
      const r = await p.run([...p.args, '--kind', 'batch']);
      assert.equal(r.status, 3, `${bad}: ${r.stderr}`);
      assert.equal(r.art.status, expected, bad);
      assert.deepEqual(r.art.sites, []);
    } finally { p.close(); }
  }
});

function fdSpy(f) {
  const bin = join(f.dir, 'fd-spy');
  const leaks = join(f.dir, 'leaks');
  mkdirSync(bin);
  for (const name of ['cat', 'chmod', 'date', 'head', 'mkdir', 'node', 'pgrep', 'rm', 'sed', 'sleep', 'tail']) {
    const real = spawnSync('sh', ['-c', `command -v ${name}`], { encoding: 'utf8' }).stdout.trim();
    writeFileSync(join(bin, name), `#!/bin/bash\n[ ! /dev/fd/9 -ef '${join(SCRATCH, `bulk-${f.id}.lock`)}' ] || echo "${name} $*" >> '${leaks}'\nexec '${real}' "$@"\n`, { mode: 0o700 });
  }
  return { PATH: `${bin}:${process.env.PATH}`, leaked: () => (existsSync(leaks) ? readFileSync(leaks, 'utf8') : '') };
}

test('no command the bridge runs inherits the task lock: single, refused, cancelled and batch calls', async () => {
  for (const extra of [{}, { HIMMEL_API_ACCOUNT: 'E' }]) {
    const f = fixture();
    const spy = fdSpy(f);
    f.run(f.args, { ...extra, PATH: spy.PATH });
    assert.equal(spy.leaked(), '', JSON.stringify(extra));
  }
  const f = fixture();
  const spy = fdSpy(f);
  writeFileSync(f.p.hold, '');
  const child = spawn('bash', [BRIDGE, ...f.args, '--timeout', '60'], { env: { ...f.env, PATH: spy.PATH, STUB_HOLD: f.p.hold, STUB_IGNORE_TERM: '1' }, stdio: 'ignore' });
  const closed = new Promise((res) => child.on('close', res));
  await Promise.race([seen(f.dir, f.p.log), closed]);
  assert.equal(spawnSync('bash', [BRIDGE, '--cancel', f.id], { env: f.env }).status, 0);
  await closed;
  assert.equal(spy.leaked(), '', 'cancel');
  const p = await providerFixture(BATCH_SPEC);
  try {
    p.setResponder(batchResponder([JSON.stringify({ sites: [] }), JSON.stringify({ sites: [] })]));
    const batchSpy = fdSpy(p);
    const r = await p.run([...p.args, '--kind', 'batch'], { PATH: batchSpy.PATH });
    assert.equal(r.status, 0, r.stderr);
    assert.equal(batchSpy.leaked(), '', 'batch');
  } finally { p.close(); }
});

test('a non-Claude OK with an empty sites list says its sites are unverified and nothing was checked',() => withProvider(PROVIDERS[0], { text: JSON.stringify({ sites: [] }) }, async (p) => {
  const r = await p.run();
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.art.status, 'OK');
  assert.equal(r.art.site_count, 0);
  assert.match(r.art.reason, /sites are unverified and an empty list means nothing was checked/);
}));

test('the batch kind needs a Gemini flash model and a known kind', () => {
  const f = fixture();
  assert.equal(f.run([...f.args, '--kind', 'batch']).status, 2);
  assert.equal(f.run([...f.args, '--kind', 'stream']).status, 2);
  assert.equal(f.called(), false);
});
