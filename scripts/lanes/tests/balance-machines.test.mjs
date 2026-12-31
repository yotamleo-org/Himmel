// Promise: a malformed registry is accepted, the busier machine is picked over an idle one, or a full fleet is not refused.
import test, { after } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { auditImbalance, pick, validateMachines } from '../balance-machines.mjs';

const CLI = fileURLToPath(new URL('../balance-machines.mjs', import.meta.url));
const dirs = [];
after(() => { for (const d of dirs) rmSync(d, { recursive: true, force: true }); });
const m = (id, over = {}) => ({ id, environmentId: `env-${id}`, os: 'linux', arch: 'x86_64', maxSlots: 4, capabilities: ['node', 'shell'], quotaPool: `pool-${id}`, enabled: true, ...over });
const fleet = () => [m('linux'), m('mac', { os: 'macos', arch: 'arm64', capabilities: ['node', 'shell', 'macos-tart'] })];

test('valid registry passes; malformed entries are named', () => {
  assert.deepEqual(validateMachines({ machines: fleet() }).errors, []);
  const bad = validateMachines([m('a', { maxSlots: 0, os: 'bsd', capabilities: ['warp'], enabled: 'yes' }), m('a')]);
  const text = bad.errors.join('\n');
  for (const s of ['maxSlots', 'os must', 'unknown capability "warp"', 'enabled', 'duplicate id']) assert.match(text, new RegExp(s));
  assert.equal(validateMachines({}).errors.length, 1);
});

test('capability filter needs all capabilities and enabled', () => {
  const f = fleet();
  assert.equal(pick(f, { capabilities: ['macos-tart'] }).machine.id, 'mac');
  assert.match(pick(f, { capabilities: ['gcp'] }).error, /no machine/);
  f[1].enabled = false;
  assert.match(pick(f, { capabilities: ['macos-tart'] }).error, /no machine/);
});

test('offline machines are skipped', () => {
  const r = pick(fleet(), { capabilities: ['node'], occupancy: { linux: { offline: true } } });
  assert.equal(r.machine.id, 'mac');
});

test('lower utilization wins; quota pool breaks ties; id breaks the rest', () => {
  const f = fleet();
  assert.equal(pick(f, { capabilities: ['node'], occupancy: { linux: { activeSlots: 3 }, mac: { activeSlots: 0 } }, quota: { 'pool-linux': 29, 'pool-mac': 8 } }).machine.id, 'mac');
  assert.equal(pick(f, { capabilities: ['node'], quota: { 'pool-linux': 29, 'pool-mac': 8 } }).machine.id, 'mac');
  assert.equal(pick(f, { capabilities: ['node'], quota: { 'pool-linux': 5, 'pool-mac': 8 } }).machine.id, 'linux');
  assert.equal(pick(f, { capabilities: ['node'] }).machine.id, 'linux');
});

test('full fleet refuses; pin respects eligibility', () => {
  const full = { linux: { activeSlots: 4 }, mac: { activeSlots: 4 } };
  assert.match(pick(fleet(), { capabilities: ['node'], occupancy: full }).error, /all offline or full/);
  assert.equal(pick(fleet(), { capabilities: ['node'], pin: 'mac' }).machine.id, 'mac');
  assert.match(pick(fleet(), { capabilities: ['node'], pin: 'mac', occupancy: full }).error, /pinned/);
  assert.match(pick(fleet(), { pin: 'ghost' }).error, /not in the registry/);
});

test('audit-imbalance names the idle machine', () => {
  const msg = auditImbalance(fleet(), { occupancy: { linux: { activeSlots: 3 } } });
  assert.match(msg, /linux is 3\/4 full while capable machine mac sits idle/);
  assert.equal(auditImbalance(fleet(), { occupancy: { linux: { activeSlots: 2 } } }), null);
  assert.equal(auditImbalance(fleet(), { occupancy: { linux: { activeSlots: 3 }, mac: { offline: true } } }), null);
  const split = [{ ...fleet()[0], capabilities: ['linux-bwrap'] }, { ...fleet()[1], capabilities: ['node'] }];
  assert.equal(auditImbalance(split, { capabilities: ['node'], occupancy: { linux: { activeSlots: 3 } } }), null);
});

test('CLI exit codes', () => {
  const dir = mkdtempSync(join(tmpdir(), 'bm-')); dirs.push(dir);
  const cfg = join(dir, 'm.json');
  const run = (...a) => spawnSync('node', [CLI, ...a], { encoding: 'utf8' });
  writeFileSync(cfg, JSON.stringify(fleet()));
  assert.equal(run('validate', '--config', cfg).status, 0);
  const occ = join(dir, 'o.json');
  writeFileSync(occ, JSON.stringify({ linux: { activeSlots: 3 } }));
  const p = run('pick', '--config', cfg, '--capability', 'node', '--occupancy-json', occ);
  assert.equal(p.status, 0);
  assert.equal(p.stdout.trim(), 'mac');
  assert.equal(run('pick', '--config', cfg, '--audit-imbalance', '--occupancy-json', occ).status, 4);
  assert.equal(run('status', '--config', cfg, '--occupancy-json', occ).status, 0);
  assert.equal(run('pick', '--config', cfg, '--occupancy-json', occ).status, 2);
  const nul = join(dir, 'null.json');
  writeFileSync(nul, 'null');
  assert.equal(run('pick', '--config', cfg, '--capability', 'node', '--occupancy-json', nul).status, 2);
  assert.equal(run('status', '--config', cfg, '--json', '--audit-imbalance', '--occupancy-json', join(dir, 'none-busy.json')).status, 2);
  writeFileSync(join(dir, 'none-busy.json'), '{}');
  const bal = run('status', '--config', cfg, '--json', '--audit-imbalance', '--occupancy-json', join(dir, 'none-busy.json'));
  assert.equal(bal.status, 0);
  assert.deepEqual(JSON.parse(bal.stdout), { balanced: true });
  writeFileSync(cfg, '[{"id":1}]');
  assert.equal(run('validate', '--config', cfg).status, 2);
  assert.match(run('validate', '--config', cfg).stderr, /invalid machine list.*balance-machines.mjs init-example/i);
  const missing = run('validate', '--config', join(dir, 'nope.json'));
  assert.equal(missing.status, 2);
  assert.match(missing.stderr, /missing machine list.*balance-machines.mjs init-example/i);
});

test('malformed occupancy and quota are refused with exit 2 naming the key', () => {
  const dir = mkdtempSync(join(tmpdir(), 'bm-')); dirs.push(dir);
  const cfg = join(dir, 'm.json');
  writeFileSync(cfg, JSON.stringify(fleet()));
  const run = (flag, doc, ...more) => {
    const f = join(dir, `${flag.slice(2)}.json`);
    writeFileSync(f, JSON.stringify(doc));
    return spawnSync('node', [CLI, ...more, '--config', cfg, flag, f], { encoding: 'utf8' });
  };
  const occ = [
    { linux: { activeSlots: 'lots' } }, { linux: { activeSlots: null } }, { linux: { activeSlots: -3 } },
    { linux: { activeSlots: 1.5 } }, { linux: { active: 4 } }, { linux: { activeSlots: 0, offline: 'true' } },
    { linux: null }, { linux: 4 }, { linux: { activeSlots: '4/4' } },
  ];
  for (const doc of occ) {
    for (const more of [['pick', '--capability', 'node'], ['pick', '--audit-imbalance'], ['status', '--audit-imbalance']]) {
      const r = run('--occupancy-json', doc, ...more);
      assert.equal(r.status, 2, JSON.stringify([doc, more]));
      assert.match(r.stderr, /occupancy linux:/);
    }
  }
  for (const doc of [{ pa: null }, { pa: 'high' }, { pa: { pct: 99 } }, { pa: -1 }]) {
    for (const more of [['pick', '--capability', 'node'], ['pick', '--audit-imbalance']]) {
      const r = run('--quota-json', doc, ...more);
      assert.equal(r.status, 2, JSON.stringify([doc, more]));
      assert.match(r.stderr, /quota pa:/);
    }
  }
});

test('running through a symlink still runs main', () => {
  const dir = mkdtempSync(join(tmpdir(), 'bm-')); dirs.push(dir);
  const link = join(dir, 'link.mjs');
  symlinkSync(CLI, link);
  const r = spawnSync('node', [link, 'bogus'], { encoding: 'utf8' });
  assert.equal(r.status, 2);
});

test('importing the module from stdin does not throw', () => {
  const r = spawnSync('node', ['--input-type=module', '-'], { input: `import { pick } from ${JSON.stringify(new URL('file://' + CLI).href)}; console.log(typeof pick);`, encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stdout.trim(), 'function');
});
