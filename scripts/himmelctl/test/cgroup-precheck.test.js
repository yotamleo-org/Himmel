'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const BIN = path.join(__dirname, '..', 'bin.js');
const G = 1024 ** 3;
const M = 1024 ** 2;

function ctl(args) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cgroup-precheck-'));
  const env = Object.assign({}, process.env, { HOME: dir });
  delete env.HIMMEL_CGROUP_VALUES;
  const r = spawnSync(process.execPath, [BIN, 'cgroup', 'precheck'].concat(args), { env, encoding: 'utf8' });
  return { code: r.status, all: r.stdout + r.stderr };
}

function run(current, swap, args = []) {
  const show = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'cgroup-precheck-')), 'show.txt');
  fs.writeFileSync(show, `Id=himmel-batch.slice\nMemoryCurrent=${current}\nMemorySwapCurrent=${swap}\n`);
  return ctl(['--stage', '1a', 'himmel-batch.slice', '--show-from', show].concat(args));
}

test('precheck_passes_below_the_margins', () => {
  assert.deepEqual(run(13 * G, 4 * G - 512 * M), { code: 0, all: 'PASS\n' });
  assert.equal(run('[not set]', '[not set]').code, 0);
});

test('precheck_refuses_within_1G_of_the_new_MemoryHigh', () => {
  const r = run(13 * G + 1, 0);
  assert.equal(r.code, 1);
  assert.match(r.all, /^REFUSED: himmel-batch\.slice MemoryCurrent \d+ is within 1073741824 of the new MemoryHigh 15032385536/);
});

test('precheck_refuses_within_512M_of_the_new_MemorySwapMax', () => {
  const r = run(0, 4 * G - 512 * M + 1);
  assert.equal(r.code, 1);
  assert.match(r.all, /MemorySwapCurrent \d+ is within 536870912 of the new MemorySwapMax 4294967296/);
});

test('precheck_uses_the_profile_margins', () => {
  assert.equal(run(1000 * M, 0, ['--profile', 'vm']).code, 0);
  assert.equal(run(1350 * M, 0, ['--profile', 'vm']).code, 1);
});

test('precheck_refuses_an_unreadable_usage_and_a_unit_the_stage_does_not_cap', () => {
  assert.equal(run('nonsense', 0).code, 1);
  const r = ctl(['--stage', '1a', 'app.slice']);
  assert.equal(r.code, 1);
  assert.match(r.all, /^REFUSED: stage 1a sets no memory limit on app\.slice/);
});
