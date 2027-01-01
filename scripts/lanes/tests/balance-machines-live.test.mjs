// Promise: a live T3 thread listing is miscounted into machine occupancy, a malformed snapshot or registry is accepted, or route.mjs machine changes how route.mjs behaves without it.
import './lib/hermetic-config.mjs';
import test, { after } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { EXAMPLE_REGISTRY, occupancyFromThreads, pick, validateMachines } from '../balance-machines.mjs';

const CLI = fileURLToPath(new URL('../balance-machines.mjs', import.meta.url));
const ROUTE = fileURLToPath(new URL('../route.mjs', import.meta.url));
const m = (id, over = {}) => ({ id, environmentId: `env-${id}`, os: 'linux', arch: 'x86_64', maxSlots: 4, capabilities: ['node', 'shell'], quotaPool: `pool-${id}`, enabled: true, ...over });
const fleet = () => [m('linux'), m('mac', { os: 'macos', arch: 'arm64', capabilities: ['node', 'shell', 'macos-tart'] })];
const th = (env, status = 'running', extra = {}) => ({ environmentId: env, status, ...extra });
const dirs = [];
after(() => { for (const d of dirs) rmSync(d, { recursive: true, force: true }); });
const scratch = (cfg, files = {}) => {
  const dir = mkdtempSync(join(tmpdir(), 'bm-'));
  dirs.push(dir);
  const paths = { cfg: join(dir, 'm.json') };
  writeFileSync(paths.cfg, JSON.stringify(cfg));
  for (const [k, v] of Object.entries(files)) { paths[k] = join(dir, `${k}.json`); writeFileSync(paths[k], typeof v === 'string' ? v : JSON.stringify(v)); }
  return paths;
};

test('occupancyFromThreads counts active, unsettled threads per registry machine (real T3 status and settled fields)', () => {
  const r = occupancyFromThreads(fleet(), { threads: [th('env-linux'), th('env-linux', 'starting'), th('env-linux', 'preparing'), th('env-linux', 'waiting'), th('env-linux', 'completed'), th('env-linux', 'idle'), th('env-linux', 'running', { settled: true }), th('env-mac'), th('env-other')] });
  assert.deepEqual(r.errors, []);
  assert.deepEqual(r.occupancy, { linux: { activeSlots: 3 }, mac: { activeSlots: 1 } });
  assert.deepEqual(occupancyFromThreads(fleet(), []).occupancy.mac, { activeSlots: 0 });
});

test('a listing from one environment takes the envelope environmentId (real thread rows carry none)', () => {
  const r = occupancyFromThreads(fleet(), { environmentId: 'env-mac', threads: [{ status: 'running', settled: false }, { status: 'idle' }, th('env-linux')] });
  assert.deepEqual(r.errors, []);
  assert.deepEqual(r.occupancy, { linux: { activeSlots: 1 }, mac: { activeSlots: 1 } });
});

test('strict refuses what an automatic caller must not trust', () => {
  const env = (id, over = {}) => ({ environmentId: `env-${id}`, connected: true, complete: true, ...over });
  const strict = (threads, environments) => occupancyFromThreads(fleet(), { threads, environments }, { strict: true }).errors.join();
  assert.equal(strict([th('env-mac', 'queued')], [env('linux'), env('mac')]), '');
  assert.match(strict([], [env('linux')]), /mac: no environments row/);
  assert.match(strict([], [env('linux'), env('mac', { complete: undefined })]), /environments\[1\]: complete/);
  assert.match(strict([th('env-mac', 'dreaming')], [env('linux'), env('mac')]), /unknown status "dreaming"/);
});

test('disconnected environments become offline', () => {
  const r = occupancyFromThreads(fleet(), { threads: [], environments: [{ environmentId: 'env-linux', connected: false }, { environmentId: 'env-mac', connected: true }] });
  assert.deepEqual(r.occupancy, { linux: { activeSlots: 0, offline: true }, mac: { activeSlots: 0 } });
  assert.equal(pick(fleet(), { capabilities: ['node'], occupancy: r.occupancy }).machine.id, 'mac');
});

test('malformed thread snapshots name the field', () => {
  const cases = [
    [{}, /threads snapshot/], [null, /threads snapshot/], [[null], /threads\[0\]: must be an object/],
    [[{ status: 'running' }], /threads\[0\]: environmentId/], [[{ environmentId: 'e' }], /threads\[0\]: status/],
    [[th('e', 'running', { settled: 'no' })], /settled/],
    [[th(' ')], /threads\[0\]: environmentId/], [[th('e', ' ')], /threads\[0\]: status/],
    [{ threads: [], environments: {} }, /environments must be an array/],
    [{ threads: [], environments: null }, /environments must be an array/],
    [{ threads: [], environments: [{ environmentId: 'env-linux' }] }, /environments\[0\]: connected/],
    [{ threads: [], environments: [{ environmentId: ' ', connected: true }] }, /environments\[0\]: environmentId/],
  ];
  for (const [doc, re] of cases) {
    const r = occupancyFromThreads(fleet(), doc);
    assert.match(r.errors.join('\n'), re, JSON.stringify(doc));
    assert.deepEqual(r.occupancy, {});
  }
});

test('CLI --threads-file feeds pick, status and audit; bad input exits 2 with empty stdout', () => {
  const p = scratch(fleet(), { busy: [th('env-linux'), th('env-linux'), th('env-linux')], bad: [{ environmentId: 'env-linux' }], junk: '{not json' });
  const run = (...a) => spawnSync('node', [CLI, ...a, '--config', p.cfg], { encoding: 'utf8' });
  assert.equal(run('pick', '--capability', 'node', '--threads-file', p.busy).stdout.trim(), 'mac');
  assert.match(run('status', '--threads-file', p.busy).stdout, /linux\t.*\t3\/4/);
  assert.equal(run('status', '--audit-imbalance', '--threads-file', p.busy).status, 4);
  for (const f of [p.bad, p.junk]) {
    const r = run('pick', '--capability', 'node', '--threads-file', f);
    assert.equal(r.status, 2);
    assert.equal(r.stdout, '');
    assert.match(r.stderr, /bad input json/);
  }
  assert.equal(run('pick', '--capability', 'node', '--threads-file', p.busy, '--occupancy-json', p.busy).status, 2);
  const stdin = spawnSync('node', [CLI, 'pick', '--capability', 'node', '--config', p.cfg, '--threads-file', '-'], { input: JSON.stringify([th('env-linux')]), encoding: 'utf8' });
  assert.equal(stdin.stdout.trim(), 'mac');
  const twice = spawnSync('node', [CLI, 'pick', '--capability', 'node', '--config', p.cfg, '--threads-file', '-', '--quota-json', '-'], { input: '[]', encoding: 'utf8' });
  assert.equal(twice.status, 2);
});

test('registry accepts sshAlias and the init-example template validates', () => {
  assert.deepEqual(validateMachines([m('a', { sshAlias: 'box' })]).errors, []);
  assert.match(validateMachines([m('a', { sshAlias: '' })]).errors.join(), /sshAlias/);
  assert.match(validateMachines([m('a'), m('b', { environmentId: 'env-a', enabled: false })]).errors.join(), /duplicate environmentId/);
  for (const [k, v] of [['sshAlias', '-oProxyCommand=x'], ['repoPath', '/a b'], ['repoPath', '/a;id'], ['repoPath', 'rel'], ['busyAt', -1]]) assert.match(validateMachines([m('a', { [k]: v })]).errors.join(), new RegExp(k));
  assert.deepEqual(validateMachines([m('a', { sshAlias: 'mac-1', repoPath: '/srv/himmel', busyAt: 0.75 })]).errors, []);
  assert.deepEqual(validateMachines(EXAMPLE_REGISTRY).errors, []);
  const r = spawnSync('node', [CLI, 'init-example'], { encoding: 'utf8' });
  assert.equal(r.status, 0);
  assert.deepEqual(JSON.parse(r.stdout), EXAMPLE_REGISTRY);
});

test('HIMMEL_MACHINES_CONFIG selects the registry when --config is absent', () => {
  const p = scratch(fleet(), { t: [th('env-linux')] });
  const r = spawnSync('node', [CLI, 'pick', '--capability', 'node', '--threads-file', p.t], { encoding: 'utf8', env: { ...process.env, HIMMEL_MACHINES_CONFIG: p.cfg } });
  assert.equal(r.stdout.trim(), 'mac');
  const none = spawnSync('node', [CLI, 'validate'], { encoding: 'utf8', env: { ...process.env, HIMMEL_MACHINES_CONFIG: join(p.cfg, '..', 'absent.json') } });
  assert.equal(none.status, 2);
  assert.equal(none.stdout, '');
});

test('route.mjs machine picks through the registry and fails closed', () => {
  const p = scratch(fleet(), { t: [th('env-linux')], bad: [1] });
  const run = (...a) => spawnSync('node', [ROUTE, 'machine', ...a], { encoding: 'utf8' });
  const ok = run('pick', '--config', p.cfg, '--capability', 'node', '--threads-file', p.t);
  assert.equal(ok.status, 0, ok.stderr);
  assert.equal(ok.stdout.trim(), 'mac');
  assert.equal(JSON.parse(run('pick', '--config', p.cfg, '--capability', 'macos-tart', '--threads-file', p.t, '--json').stdout).id, 'mac');
  assert.equal(run('pick', '--config', p.cfg, '--capability', 'gcp', '--threads-file', p.t).status, 3);
  assert.equal(run('pick', '--config', p.cfg, '--capability', 'node').status, 2);
  assert.equal(run('--config', p.cfg, 'machine', 'pick', '--capability', 'node', '--threads-file', p.t).status, 2);
  const bad = run('pick', '--config', p.cfg, '--capability', 'node', '--threads-file', p.bad);
  assert.equal(bad.status, 2);
  assert.equal(bad.stdout, '');
});

test('route.mjs without the machine command ignores the registry', () => {
  const env = { ...process.env, HIMMEL_ROUTE_TABLE: '', HIMMEL_MACHINES_CONFIG: join(tmpdir(), 'bm-absent', 'machines.json') };
  const r = spawnSync('node', [ROUTE, 'bogus'], { encoding: 'utf8', env });
  assert.equal(r.status, 2);
  assert.match(r.stderr, /usage: route\.mjs <ask\|verify/);
  assert.equal(spawnSync('node', [ROUTE, 'routes'], { encoding: 'utf8', env }).status, 0);
});
