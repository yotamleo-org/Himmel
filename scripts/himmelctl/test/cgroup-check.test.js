'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const cgroup = require('../lib/cgroup.js');

const scratchDirs = [];
process.on('exit', () => scratchDirs.forEach((d) => fs.rmSync(d, { recursive: true, force: true })));
function scratch(prefix) {
  const d = fs.mkdtempSync(path.join(os.tmpdir(), prefix));
  scratchDirs.push(d);
  return d;
}
const BIN = path.join(__dirname, '..', 'bin.js');

function home() {
  const dir = scratch('cgroup-check-');
  const env = Object.assign({}, process.env, {
    HOME: dir,
    HIMMEL_CGROUP_STATE_DIR: path.join(dir, 'state'),
    HIMMEL_CGROUP_CAPTURE_DIR: path.join(dir, 'captures'),
  });
  delete env.HIMMEL_CGROUP_VALUES;
  return { dir, env };
}

function show(blocks) {
  return Object.entries(blocks)
    .map(([unit, props]) => [`Id=${unit}`].concat(Object.entries(props).map(([k, v]) => `${k}=${v}`)).join('\n'))
    .join('\n\n') + '\n';
}

function ctl(h, args, showText) {
  const argv = [BIN, 'cgroup'].concat(args);
  if (showText !== undefined) {
    const f = path.join(h.dir, `show-${Math.random().toString(36).slice(2)}.txt`);
    fs.writeFileSync(f, showText);
    argv.push('--show-from', f);
  }
  const r = spawnSync(process.execPath, argv, { env: h.env, encoding: 'utf8' });
  return { code: r.status, out: r.stdout, err: r.stderr };
}

const OP1_ZERO = show({
  'user.slice': { MemoryLow: '0' },
  'user-1000.slice': { MemoryLow: '0' },
  'user@1000.service': { MemoryLow: '0', MainPID: '812', NRestarts: '0' },
});
const OP1_SET = show({
  'user.slice': { MemoryLow: '16106127360' },
  'user-1000.slice': { MemoryLow: '16106127360' },
  'user@1000.service': { MemoryLow: '16106127360', MainPID: '812', NRestarts: '0' },
});

test('check_forward_pass_when_live_equals_profile', () => {
  const h = home();
  assert.equal(ctl(h, ['capture', '--stage', '1a', '--step', 'OP-1'], OP1_ZERO).code, 0);
  const r = ctl(h, ['check', '--stage', '1a', '--step', 'OP-1'], OP1_SET);
  assert.equal(r.code, 0, r.out + r.err);
  assert.equal(r.out.trim(), 'PASS');
});

test('check_mismatch_prints_FAIL_unit_property_want_got_and_exits_1', () => {
  const h = home();
  ctl(h, ['capture', '--stage', '1a', '--step', 'OP-1'], OP1_ZERO);
  const live = show({
    'user.slice': { MemoryLow: '16106127360' },
    'user-1000.slice': { MemoryLow: '0' },
    'user@1000.service': { MemoryLow: '16106127360', MainPID: '812', NRestarts: '0' },
  });
  const r = ctl(h, ['check', '--stage', '1a', '--step', 'OP-1'], live);
  assert.equal(r.code, 1);
  assert.deepEqual(r.out.trim().split('\n'), ['FAIL user-1000.slice MemoryLow 16106127360 0']);
});

test('check_normalises_sizes_so_14G_equals_its_bytes', () => {
  assert.equal(cgroup.normalize('MemoryLow', '14G'), '15032385536');
  assert.equal(cgroup.normalize('MemoryLow', '15032385536'), '15032385536');
  assert.equal(cgroup.normalize('MemoryLow', '15G'), '16106127360');
  assert.equal(cgroup.normalize('MemoryMax', 'infinity'), 'infinity');
  assert.equal(cgroup.normalize('MemoryHigh', '1536M'), '1610612736');
});

test('check_rollback_compares_with_the_forward_capture_not_the_profile', () => {
  const h = home();
  ctl(h, ['capture', '--stage', '1a', '--step', 'OP-1'], OP1_ZERO);
  const back = ctl(h, ['check', '--stage', '1a', '--step', 'OP-1', '--rollback'], OP1_ZERO);
  assert.equal(back.code, 0, back.out);
  assert.equal(back.out.trim(), 'PASS');
  const stuck = ctl(h, ['check', '--stage', '1a', '--step', 'OP-1', '--rollback'], OP1_SET);
  assert.equal(stuck.code, 1);
  assert.match(stuck.out, /^FAIL user\.slice MemoryLow 0 16106127360$/m);
});

test('check_rollback_without_a_capture_refuses', () => {
  const h = home();
  const r = ctl(h, ['check', '--stage', '1a', '--step', 'OP-1', '--rollback'], OP1_ZERO);
  assert.equal(r.code, 1);
  assert.match(r.out + r.err, /REFUSED: no capture for stage 1a step OP-1/);
});

test('capture_of_a_service_holds_MainPID_and_NRestarts', () => {
  const h = home();
  ctl(h, ['capture', '--stage', '1a', '--step', 'OP-1'], OP1_ZERO);
  const f = path.join(h.dir, 'captures');
  const file = fs.readdirSync(f).find((n) => /1a/.test(n) && /OP-1/.test(n));
  const cap = JSON.parse(fs.readFileSync(path.join(f, file), 'utf8'));
  assert.equal(cap.units['user@1000.service'].MainPID, '812');
  assert.equal(cap.units['user@1000.service'].NRestarts, '0');
  assert.equal(cap.units['user.slice'].MainPID, undefined, 'a slice has no pid to record');
});

test('check_fails_when_a_services_MainPID_or_NRestarts_changed', () => {
  const h = home();
  ctl(h, ['capture', '--stage', '1a', '--step', 'OP-1'], OP1_ZERO);
  const pid = show({
    'user.slice': { MemoryLow: '16106127360' },
    'user-1000.slice': { MemoryLow: '16106127360' },
    'user@1000.service': { MemoryLow: '16106127360', MainPID: '999', NRestarts: '0' },
  });
  const a = ctl(h, ['check', '--stage', '1a', '--step', 'OP-1'], pid);
  assert.equal(a.code, 1);
  assert.match(a.out, /^FAIL user@1000\.service MainPID 812 999$/m);
  const nr = show({
    'user.slice': { MemoryLow: '16106127360' },
    'user-1000.slice': { MemoryLow: '16106127360' },
    'user@1000.service': { MemoryLow: '16106127360', MainPID: '812', NRestarts: '3' },
  });
  const b = ctl(h, ['check', '--stage', '1a', '--step', 'OP-1'], nr);
  assert.equal(b.code, 1);
  assert.match(b.out, /^FAIL user@1000\.service NRestarts 0 3$/m);
});

test('rollback_check_also_fails_on_a_changed_MainPID', () => {
  const h = home();
  ctl(h, ['capture', '--stage', '1a', '--step', 'OP-1'], OP1_ZERO);
  const after = show({
    'user.slice': { MemoryLow: '0' },
    'user-1000.slice': { MemoryLow: '0' },
    'user@1000.service': { MemoryLow: '0', MainPID: '5', NRestarts: '0' },
  });
  const r = ctl(h, ['check', '--stage', '1a', '--step', 'OP-1', '--rollback'], after);
  assert.equal(r.code, 1);
  assert.match(r.out, /^FAIL user@1000\.service MainPID 812 5$/m);
});

test('check_unknown_stage_or_step_refuses', () => {
  const h = home();
  assert.equal(ctl(h, ['check', '--stage', '9', '--step', 'OP-1'], OP1_ZERO).code, 1);
  const r = ctl(h, ['check', '--stage', '1a', '--step', 'OP-99'], OP1_ZERO);
  assert.equal(r.code, 1);
  assert.match(r.out + r.err, /REFUSED: stage 1a has no step OP-99/);
});

test('live_reader_calls_systemctl_user_for_a_user_step_and_plain_systemctl_for_a_system_step', () => {
  const h = home();
  const bin = path.join(h.dir, 'bin');
  fs.mkdirSync(bin);
  fs.writeFileSync(path.join(bin, 'systemctl'), `#!/bin/sh\necho "$@" >>"${h.dir}/calls.log"\nprintf 'Id=user.slice\\nMemoryLow=0\\n\\nId=user-1000.slice\\nMemoryLow=0\\n\\nId=user@1000.service\\nMemoryLow=0\\nMainPID=1\\nNRestarts=0\\n'\n`, { mode: 0o755 });
  h.env.PATH = `${bin}:${process.env.PATH}`;
  const r = spawnSync(process.execPath, [BIN, 'cgroup', 'capture', '--stage', '1a', '--step', 'OP-1'], { env: h.env, encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  const calls = fs.readFileSync(path.join(h.dir, 'calls.log'), 'utf8');
  assert.match(calls, /^show -p Id -p MemoryLow -p MainPID -p NRestarts -- user\.slice user-1000\.slice user@1000\.service$/m);
  assert.doesNotMatch(calls, /--user/);
  const u = spawnSync(process.execPath, [BIN, 'cgroup', 'capture', '--stage', '1a', '--step', 'OP-2'], { env: h.env, encoding: 'utf8' });
  assert.match(fs.readFileSync(path.join(h.dir, 'calls.log'), 'utf8'), /^--user show .* -- app\.slice\b/m, u.stderr);
});

test('parseShow_reads_blocks_by_Id', () => {
  const got = cgroup.parseShow('Id=a.slice\nMemoryLow=0\n\nId=b.service\nMainPID=7\nNRestarts=1\n');
  assert.deepEqual(got, { 'a.slice': { MemoryLow: '0' }, 'b.service': { MainPID: '7', NRestarts: '1' } });
});

test('capture_refuses_a_show_output_that_lacks_a_unit_of_the_step', () => {
  const h = home();
  const wrongStep = show({ 'app.slice': { MemoryLow: '0' } });
  const r = ctl(h, ['capture', '--stage', '1a', '--step', 'OP-1'], wrongStep);
  assert.equal(r.code, 1);
  assert.match(r.err, /REFUSED: the show output has no block for user\.slice/);
  assert.equal(fs.existsSync(path.join(h.dir, 'captures')), false, 'nothing was captured');
});

test('capture_refuses_a_show_output_that_has_the_Id_but_not_the_properties', () => {
  const h = home();
  const idOnly = 'Id=user.slice\n\nId=user-1000.slice\n\nId=user@1000.service\n';
  const r = ctl(h, ['capture', '--stage', '1a', '--step', 'OP-1'], idOnly);
  assert.equal(r.code, 1);
  assert.match(r.err, /REFUSED: the show output has no MemoryLow for user\.slice/);
});

test('check_fails_when_the_value_was_already_at_the_target_before_the_step', () => {
  const h = home();
  ctl(h, ['capture', '--stage', '1a', '--step', 'OP-1'], OP1_SET);
  const r = ctl(h, ['check', '--stage', '1a', '--step', 'OP-1'], OP1_SET);
  assert.equal(r.code, 1);
  assert.match(r.out, /^FAIL user\.slice MemoryLow 16106127360 <already-set>$/m);
});

test('check_without_a_capture_refuses_even_for_a_step_with_no_service', () => {
  const h = home();
  const r = ctl(h, ['check', '--stage', '1a', '--step', 'OP-2'], show({ 'app.slice': { MemoryLow: '13958643712' } }));
  assert.equal(r.code, 1);
  assert.match(r.err, /REFUSED: no capture for stage 1a step OP-2/);
});

const G = 1024 ** 3;
const block = (unit, cls, high, max, swap, low) => `Id=${unit}\nMemoryHigh=${high}\nMemoryMax=${max}\nMemorySwapMax=${swap}\nMemoryLow=${low}\n\nId=${unit}\nWardenClass=${cls}\n`;
const worker = (unit, capped = true) => (capped ? block(unit, 'worker', 12 * G, 16 * G, 2 * G, 0) : block(unit, 'worker', 'infinity', 'infinity', 'infinity', 0));
const chief = (unit, low = 3 * G) => block(unit, 'chief', 'infinity', 'infinity', 'infinity', low);

function op3e(shows, rollback = false, dir = scratch('cgroup-check-1b-')) {
  const file = path.join(dir, 'show.txt');
  fs.writeFileSync(file, shows.join('\n'));
  const o = { env: { HOME: dir, HIMMEL_CGROUP_STATE_DIR: path.join(dir, 'state') }, showFrom: file, rollback };
  return { dir, capture: () => cgroup.capture('1b', 'OP-3e', o), check: () => cgroup.check('1b', 'OP-3e', o) };
}

test('check_OP_3e_passes_on_capped_workers_and_protected_chiefs', () => {
  const c = op3e([worker('t3code-a.scope'), chief('t3code-c.scope')]);
  c.capture();
  assert.equal(c.check().code, 0, c.check().stdout);
});

test('check_OP_3e_fails_on_one_uncapped_worker_scope', () => {
  const c = op3e([worker('t3code-a.scope'), worker('t3code-b.scope', false), chief('t3code-c.scope')]);
  c.capture();
  const r = c.check();
  assert.equal(r.code, 1);
  assert.match(r.stdout, /^FAIL t3code-b\.scope MemoryMax /m);
  assert.doesNotMatch(r.stdout, /t3code-a\.scope/);
});

test('check_OP_3e_fails_on_one_unprotected_chief_scope', () => {
  const c = op3e([worker('t3code-a.scope'), chief('t3code-c.scope', 0)]);
  c.capture();
  assert.match(c.check().stdout, /^FAIL t3code-c\.scope MemoryLow /m);
});

test('check_OP_3e_fails_when_no_scope_is_classified', () => {
  const c = op3e(['']);
  c.capture();
  assert.match(c.check().stdout, /^FAIL .*no classified scope/);
});

test('check_OP_3e_rollback_compares_with_the_uncapped_capture', () => {
  const before = op3e([worker('t3code-a.scope', false), chief('t3code-c.scope')]);
  before.capture();
  const still = op3e([worker('t3code-a.scope'), chief('t3code-c.scope')], true, before.dir);
  assert.match(still.check().stdout, /^FAIL t3code-a\.scope MemoryMax infinity /m);
  const back = op3e([worker('t3code-a.scope', false), chief('t3code-c.scope')], true, before.dir);
  assert.equal(back.check().code, 0, back.check().stdout);
});

test('check_OP_3e_rollback_fails_on_a_worker_capped_after_the_capture', () => {
  const before = op3e([chief('t3code-c.scope')]);
  before.capture();
  const late = op3e([chief('t3code-c.scope'), worker('t3code-n.scope')], true, before.dir);
  assert.match(late.check().stdout, /^FAIL t3code-n\.scope MemoryMax infinity /m);
});

test('check_OP_3e_rollback_skips_a_captured_scope_that_has_exited', () => {
  const before = op3e([worker('t3code-a.scope', false), chief('t3code-c.scope')]);
  before.capture();
  const after = op3e([chief('t3code-c.scope')], true, before.dir);
  assert.equal(after.check().code, 0, after.check().stdout);
});

test('check_OP_3e_ignores_a_classified_scope_that_has_exited', () => {
  const c = op3e([worker('t3code-a.scope'), 'Id=t3code-gone.scope\nWardenClass=worker\n']);
  c.capture();
  assert.equal(c.check().code, 0, c.check().stdout);
});
