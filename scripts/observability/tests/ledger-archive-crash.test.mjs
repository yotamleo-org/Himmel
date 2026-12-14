// Promise: interrupted publication and recovery preserve every occurrence under writer contention.
import { after, test } from 'node:test';
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import fs from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { acquireIngestLock } from '../../telemetry/db.mjs';
import * as engine from '../ledger-archive.mjs';

const parent = process.env.HIMMEL_TMP_ROOT || join(process.env.HOME, 'himmel_tmp', 'archive-tests');
fs.mkdirSync(parent, { recursive: true });
const root = fs.realpathSync(fs.mkdtempSync(join(parent, 'archive-test-')));
after(() => fs.rmSync(root, { recursive: true, force: true }));
for (const name of ['home', 'tmp', 't3']) fs.mkdirSync(join(root, name));
Object.assign(process.env, { HOME: join(root, 'home'), HIMMEL_TMP_ROOT: root, TMPDIR: join(root, 'tmp'),
  SQLITE_TMPDIR: join(root, 'tmp'), HIMMEL_TELEMETRY_DB_DIR: join(root, 'store'), T3CODE_HOME: join(root, 't3'),
  HIMMEL_USAGE_STORE: join(root, 'usage'), HIMMEL_EVAL_RUNS_LEDGER: join(root, 'eval.jsonl'),
  CR_LEDGER: join(root, 'cr.jsonl'), RUN_HOOK_CHAIN_RUN_LOG: join(root, 'hooks.jsonl'),
  HIMMEL_LEDGER_REGISTRY: join(root, 'registry.json') });

const moduleUrl = new URL('../ledger-archive.mjs', import.meta.url).href;
const cli = fileURLToPath(new URL('../compact-ledgers.mjs', import.meta.url));
const python = fileURLToPath(new URL('../../eval/lib/eval_runs.py', import.meta.url));
const compute = fileURLToPath(new URL('../../usage/usage-compute.sh', import.meta.url));
const computeArgs = f => {
  const ledger = join(f.dir, 'empty-cr.jsonl');
  fs.writeFileSync(ledger, '');
  return [compute, '--store', f.dir, '--ledger', ledger];
};
const pause = ms => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);

function setup(t, usage = false, n = 6) {
  const dir = fs.realpathSync(fs.mkdtempSync(join(tmpdir(), 'ledger-crash-')));
  t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
  const path = join(dir, usage ? 'records.jsonl' : 'eval.jsonl');
  fs.writeFileSync(path, Array.from({ length: n }, (_, i) => JSON.stringify({ n: i % 2 }) + '\n').join(''));
  const id = usage ? 'usage-records' : 'eval-runs';
  const writer = usage ? 'scripts/usage/usage-compute.sh' : 'scripts/eval/lib/eval_runs.py';
  const rotation = usage ? 'key-latest-plus-window-zst' : 'baseline-preserving-zst';
  const registry = { ledgers: [{ id, writer, rotation, rotation_active: true, default_path: path, format: 'jsonl' }] };
  const registryFile = join(dir, 'registry.json');
  fs.writeFileSync(registryFile, JSON.stringify(registry));
  return { dir, path, id, writer, registry, registryFile, policyOverride: r => r.n === 1 };
}

function killAt(f, phase, op = 'compactLedger') {
  const p = spawnSync(process.execPath, ['--input-type=module', '-e', `
    import * as engine from ${JSON.stringify(moduleUrl)};
    engine[process.argv[3]]({...JSON.parse(process.argv[1]), maintenance:true, policyOverride:r=>r.n===1,
      onPhase(at) { if(at===process.argv[2]) process.kill(process.pid,'SIGKILL'); }});`, JSON.stringify(f), phase, op],
  { encoding: 'utf8' });
  assert.equal(p.signal, 'SIGKILL', phase + ' ' + p.stderr);
}
const logical = f => [...engine.readLogicalLedger(f)].map(r => [r.occurrenceId, r.ordinal, r.raw.toString()]);
const run = (f, op) => spawnSync(process.execPath, [cli, '--id', f.id, '--registry', f.registryFile, op, '--maintenance'], { encoding: 'utf8' });

test('staged manifest recovery survives SIGKILL around phase B and recovery fsyncs and renames', t => {
  for (const op of ['compactLedger', 'recoverLedger']) {
    const probe = setup(t), phases = [];
    logical(probe);
    if (op === 'recoverLedger') killAt(probe, 'after-journal');
    engine[op]({ ...probe, onPhase(at) { if (/fsync|rename/.test(at)) phases.push(at); } });
    assert.ok(phases.length >= 8);
    for (const phase of phases) {
      const f = setup(t), expected = logical(f);
      if (op === 'recoverLedger') killAt(f, 'after-journal');
      killAt(f, phase, op);
      const result = engine.recoverLedger(f);
      assert.deepEqual(logical(f), expected);
      assert.equal(fs.readFileSync(f.path, 'utf8'), result.generation ? '{"n":1}\n'.repeat(3) : expected.map(r => r[2]).join(''));
      assert.ok(!fs.readdirSync(f.dir).some(n => n.endsWith('.tmp') || n.endsWith('.next.json')));
    }
  }
  const f = setup(t);
  engine.compactLedger(f);
  killAt(f, 'before-rename-downgrade', 'downgradeManifest');
  assert.equal(engine.recoverLedger(f).v, 2);
});

test('staged manifest recovery refuses missing and corrupt journal dependencies before changing anything', t => {
  for (const damage of ['remove', 'corrupt']) for (const suffix of ['.hot.tmp', '.next.json', '.jsonl.zst', '.keep.zst']) {
    const f = setup(t, false, 1100);
    killAt(f, 'after-journal');
    const target = join(f.dir, fs.readdirSync(f.dir).find(n => n.endsWith(suffix)));
    if (damage === 'remove') fs.unlinkSync(target);
    else fs.appendFileSync(target, 'x');
    const state = () => fs.readdirSync(f.dir).map(n => [n, fs.readFileSync(join(f.dir, n))]);
    const before = state();
    assert.throws(() => engine.recoverLedger(f));
    assert.deepEqual(state(), before);
  }
});

const appendArgs = f => [python, 'append', '--ledger', f.path, '--eval', 'demo', '--source', 'fixture',
  '--config-json', '{}', '--metrics-json', '{"n":1}'];

test('lock protocol excludes Python append during phase B and releases before a slow read drains', async t => {
  const f = setup(t);
  let child;
  engine.compactLedger({ ...f, onPhase(at) {
    if (at !== 'phase-b') return;
    child = spawn('python3', appendArgs(f));
    pause(300);
    assert.equal(fs.readFileSync(f.path, 'utf8').trim().split('\n').length, 6);
  } });
  assert.ok(child);
  assert.equal((await once(child, 'exit'))[0], 0);
  assert.equal(logical(f).length, 7);
  const slow = setup(t, false, 100000);
  const reader = spawn(process.execPath, [cli, '--registry', slow.registryFile, '--id', slow.id, '--read']);
  await once(reader.stdout, 'readable');
  try { assert.equal(spawnSync('python3', appendArgs(slow), { timeout: 3000 }).status, 0); }
  finally { reader.kill('SIGKILL'); }
});

test('lock protocol refuses missing kernel helpers and respects usage and ingest lock order', t => {
  const f = setup(t, true);
  const original = process.env.PATH;
  process.env.PATH = f.dir;
  try { assert.throws(() => engine.ledgerLock(f.path), /flock|lock unavailable/); }
  finally { process.env.PATH = original; }
  assert.ok(!fs.existsSync(f.path + '.collect.lock.d'));
  const order = [];
  const outer = engine.ledgerLock(f.path);
  try {
    assert.throws(() => engine.ledgerLock(f.path, f), /lock busy/);
    assert.ok(!fs.existsSync(join(f.dir, '.lock')));
  } finally { outer.release(); }
  const ingest = acquireIngestLock();
  try {
    order.push('lock-ingest');
    const snapshot = engine.snapshotLedger({ ...f, onPhase(at) {
      order.push(at);
      if (at === 'lock-usage') {
        assert.ok(fs.existsSync(join(f.dir, '.lock/owner.json')));
        const probe = engine.ledgerLock(f.path);
        probe.release();
      }
    } });
    snapshot.close();
    engine.compactLedger(f);
  } finally { ingest.release(); }
  assert.deepEqual(order.filter(s => s.startsWith('lock-')), ['lock-ingest', 'lock-usage', 'lock-collect']);
});

test('deadline and orphan lock recovery require maintenance, dead owner and a free kernel fence', t => {
  const f = setup(t, true);
  const owner = join(f.dir, '.lock/owner.json');
  const op = '--recover-orphan-lock';
  const lock = engine.ledgerLock(f.path, f);
  try { assert.notEqual(run(f, op).status, 0); } finally { lock.release(); }
  killAt(f, 'after-journal');
  assert.equal(JSON.parse(fs.readFileSync(owner)).op, 'ledger-archive');
  const fd = fs.openSync(f.path + '.collect.lock', 'r+');
  try {
    assert.equal(spawnSync('perl', ['-e', 'open(L,"+<&=3") && flock(L,6) or die'], { stdio: ['ignore','ignore','pipe',fd] }).status, 0);
    assert.notEqual(run(f, op).status, 0);
  } finally { fs.closeSync(fd); }
  assert.equal(run(f, op).status, 0);
  assert.ok(!fs.existsSync(owner));
  assert.equal(logical(f).length, 6);
  killAt(f, 'phase-b');
  fs.writeFileSync(join(f.dir, 'sleep'), '#!/bin/sh\nexit 0\n', { mode: 0o700 });
  const result = spawnSync('bash', computeArgs(f), { cwd: f.dir,
    encoding: 'utf8', env: { ...process.env, PATH: f.dir + ':' + process.env.PATH, HIMMEL_LEDGER_REGISTRY: f.registryFile } });
  assert.match(result.stderr, /store locked/);
  assert.equal(run(f, op).status, 0);
  fs.mkdirSync(join(f.dir, '.lock'));
  assert.notEqual(run(f, op).status, 0);
});

test('deadline and orphan lock: blocked phase A permits appends, blocked phase B exits 75', async t => {
  const f = setup(t);
  const bin = join(f.dir, 'zstd');
  const zstd = spawnSync('sh', ['-c', 'command -v zstd'], { encoding: 'utf8' }).stdout.trim();
  fs.writeFileSync(bin, `#!/bin/sh
if [ "$1" = -c ]; then
  if [ -f "$HERE/first" ]; then exec sleep 30; fi
  touch "$HERE/first"
  while [ -d "$HERE" ] && [ ! -f "$HERE/go" ]; do sleep 0.02; done
fi
exec "${zstd}" "$@"
`, { mode: 0o700 });
  const p = spawn(process.execPath, [cli, '--apply', '--id', f.id, '--registry', f.registryFile],
    { env: { ...process.env, HERE: f.dir, PATH: f.dir + ':' + process.env.PATH }, timeout: 15000 });
  const done = once(p, 'exit');
  await t.waitFor(() => assert.ok(fs.existsSync(join(f.dir, 'first'))), { timeout: 5000 });
  const lock = engine.ledgerLock(f.path);
  try { fs.appendFileSync(f.path, '{}\n'); } finally { lock.release(); fs.writeFileSync(join(f.dir, 'go'), ''); }
  assert.equal((await done)[0], 75);
  assert.equal(logical(f).length, 7);
  assert.ok(!fs.readdirSync(f.dir).some(n => /\.tmp|\.zst|journal|\.next/.test(n)));
});

test('lock protocol: usage-compute waits for phase B and an append between phases becomes frame two', async t => {
  const f = setup(t, true);
  const old = logical(f);
  let child;
  engine.compactLedger({ ...f, onPhase(at) {
    if (at === 'before-archive') {
      const lock = engine.ledgerLock(f.path, f);
      try { fs.appendFileSync(f.path, '{"n":0}\n'); } finally { lock.release(); }
    }
    if (at === 'phase-b') {
      child = spawn('bash', computeArgs(f), { cwd: f.dir,
        env: { ...process.env, HIMMEL_LEDGER_REGISTRY: f.registryFile }, timeout: 10000 });
      pause(250);
      assert.ok(fs.existsSync(join(f.dir, '.lock/owner.json')));
    }
  } });
  assert.equal((await once(child, 'exit'))[0], 0);
  assert.deepEqual(logical(f).slice(0, 6), old);
  assert.equal(logical(f).length, 7);
  assert.equal(fs.readFileSync(f.path, 'utf8'), '{"n":1}\n'.repeat(3) + '{"n":0}\n');
});

test('streaming and decode: early return kills a decoder after partial output', async t => {
  const f = setup(t);
  engine.compactLedger(f);
  const old = process.env.PATH;
  const zstd = spawnSync('sh', ['-c', 'command -v zstd'], { encoding: 'utf8' }).stdout.trim();
  const pidFile = join(f.dir, 'pid');
  fs.writeFileSync(join(f.dir, 'zstd'), `#!/bin/sh
if [ "$1" = -dc ]; then
  echo $$ > "${pidFile}"
  "${zstd}" "$@"
  exec sleep 30
fi
exec "${zstd}" "$@"
`, { mode: 0o700 });
  process.env.PATH = f.dir + ':' + old;
  try {
    const iter = engine.readLogicalLedger(f, { pure: true });
    assert.equal(iter.next().value.record.n, 0);
    iter.return();
    const pid = Number(fs.readFileSync(pidFile, 'utf8'));
    await t.waitFor(() => assert.throws(() => process.kill(pid, 0), { code: 'ESRCH' }));
  } finally { process.env.PATH = old; }
});
