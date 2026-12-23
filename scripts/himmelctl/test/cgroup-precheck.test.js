'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const scratchDirs = [];
process.on('exit', () => scratchDirs.forEach((d) => fs.rmSync(d, { recursive: true, force: true })));
function scratch(prefix) {
  const d = fs.mkdtempSync(path.join(os.tmpdir(), prefix));
  scratchDirs.push(d);
  return d;
}

const BIN = path.join(__dirname, '..', 'bin.js');
const G = 1024 ** 3;
const M = 1024 ** 2;

function ctl(args) {
  const dir = scratch('cgroup-precheck-');
  const env = Object.assign({}, process.env, { HOME: dir });
  delete env.HIMMEL_CGROUP_VALUES;
  const r = spawnSync(process.execPath, [BIN, 'cgroup', 'precheck'].concat(args), { env, encoding: 'utf8' });
  return { code: r.status, all: r.stdout + r.stderr };
}

function run(current, swap, args = []) {
  const show = path.join(scratch('cgroup-precheck-'), 'show.txt');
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

function runUnit(stage, unit, text, args = []) {
  const show = path.join(scratch('cgroup-precheck-'), 'show.txt');
  fs.writeFileSync(show, text);
  return ctl(['--stage', stage, unit, '--show-from', show].concat(args));
}

const cronShow = (policy, current = 0, swap = 0) => `Id=cronie.service\nMemoryCurrent=${current}\nMemorySwapCurrent=${swap}\nOOMPolicy=${policy}\n`;

test('precheck_refuses_OP_7_while_cronie_runs_OOMPolicy_stop', () => {
  const r = runUnit('2', 'cronie.service', cronShow('stop'));
  assert.equal(r.code, 1);
  assert.match(r.all, /^REFUSED: cronie\.service OOMPolicy is stop, the fence needs continue \(run OP-10 first\)/);
  assert.equal(runUnit('2', 'cronie.service', cronShow('kill')).code, 1);
});

test('precheck_passes_OP_7_under_OOMPolicy_continue_and_still_applies_the_margins', () => {
  assert.deepEqual(runUnit('2', 'cronie.service', cronShow('continue')), { code: 0, all: 'PASS\n' });
  const r = runUnit('2', 'cronie.service', cronShow('continue', 11 * G + 1));
  assert.equal(r.code, 1);
  assert.match(r.all, /MemoryCurrent \d+ is within 1073741824 of the new MemoryHigh 12884901888/);
});

test('precheck_refuses_OP_7_when_OOMPolicy_is_absent_from_the_show_output', () => {
  const r = runUnit('2', 'cronie.service', 'Id=cronie.service\nMemoryCurrent=0\nMemorySwapCurrent=0\n');
  assert.equal(r.code, 1);
  assert.match(r.all, /^REFUSED: cronie\.service OOMPolicy is unreadable/);
});

test('precheck_applies_the_margins_to_OP_6_himmel_ui_and_asks_nothing_about_the_policy', () => {
  const ui = (cur) => `Id=himmel-ui.service\nMemoryCurrent=${cur}\nMemorySwapCurrent=0\n`;
  assert.equal(runUnit('2', 'himmel-ui.service', ui(512 * M)).code, 0);
  const r = runUnit('2', 'himmel-ui.service', ui(512 * M + 1));
  assert.equal(r.code, 1);
  assert.match(r.all, /^REFUSED: himmel-ui\.service MemoryCurrent \d+ is within 1073741824 of the new MemoryHigh 1610612736/);
});

test('precheck_applies_the_margins_to_OP_8_the_T3_ceiling_in_stage_3', () => {
  const t3 = (cur, swap) => `Id=app-t3code.slice\nMemoryCurrent=${cur}\nMemorySwapCurrent=${swap}\n`;
  assert.equal(runUnit('3', 'app-t3code.slice', t3(33 * G, 6 * G - 512 * M)).code, 0);
  assert.match(runUnit('3', 'app-t3code.slice', t3(33 * G + 1, 0)).all, /MemoryCurrent \d+ is within 1073741824 of the new MemoryHigh 36507222016/);
  assert.match(runUnit('3', 'app-t3code.slice', t3(0, 6 * G - 512 * M + 1)).all, /MemorySwapCurrent \d+ is within 536870912 of the new MemorySwapMax 6442450944/);
});
