'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const cgroup = require('../lib/cgroup.js');
const BIN = path.join(__dirname, '..', 'bin.js');
const VALUES = path.join(__dirname, '..', '..', 'station-ops', 'cgroup', 'values.json');

function home() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cgroup-print-'));
  const env = Object.assign({}, process.env, { HOME: dir, HIMMEL_CGROUP_STATE_DIR: path.join(dir, 'state') });
  delete env.HIMMEL_CGROUP_VALUES;
  return { dir, env };
}

function ctl(h, args, extraEnv) {
  const r = spawnSync(process.execPath, [BIN, 'cgroup'].concat(args), { env: Object.assign({}, h.env, extraEnv || {}), encoding: 'utf8' });
  return { code: r.status, out: r.stdout, err: r.stderr, all: r.stdout + r.stderr };
}

function harnessRecord(h, stage, over) {
  const sha = cgroup.shapeSha(stage, cgroup.loadValues());
  return cgroup.writeRecord(Object.assign({
    stage, shapeSha: sha, vm: 'himmel-ar-1', systemdVersion: '255', forwardOk: true, rollbackOk: true, leftoverFiles: [],
  }, over || {}), { env: h.env });
}

test('print_without_a_record_refuses_with_the_shape_sha', () => {
  const h = home();
  const sha = cgroup.shapeSha('1a', cgroup.loadValues());
  const r = ctl(h, ['print', '--stage', '1a']);
  assert.equal(r.code, 1);
  assert.equal(r.all.trim(), `REFUSED: no VM rehearsal for stage 1a shape ${sha}`);
});

test('print_takes_only_the_four_station_stages', () => {
  const h = home();
  for (const s of ['1a-suite', 'selftest', '1c', '4', '0', 'x']) {
    const r = ctl(h, ['print', '--stage', s]);
    assert.equal(r.code, 1, s);
    assert.equal(r.all.trim(), `REFUSED: not a station stage ${s}`, s);
  }
  assert.deepEqual(cgroup.STATION_STAGES, ['1a', '1b', '2', '3']);
});

test('print_1a_suite_refuses_even_with_a_record_the_real_harness_code_wrote_for_it', () => {
  const h = home();
  const file = harnessRecord(h, '1a-suite');
  assert.ok(fs.existsSync(file), 'the record exists');
  const r = ctl(h, ['print', '--stage', '1a-suite']);
  assert.equal(r.code, 1);
  assert.equal(r.all.trim(), 'REFUSED: not a station stage 1a-suite');
});

test('print_accepts_a_record_written_by_writeRecord_and_every_rollback_ends_in_check_rollback', () => {
  const h = home();
  harnessRecord(h, '1a');
  const r = ctl(h, ['print', '--stage', '1a']);
  assert.equal(r.code, 0, r.all);
  assert.match(r.out, /^himmelctl cgroup capture --stage 1a --step OP-1$/m);
  assert.match(r.out, / && sudo systemctl set-property user\.slice MemoryLow=14G( |$)/m);
  assert.match(r.out, / && systemctl --user set-property app\.slice MemoryLow=13G( |$)/m);
  assert.match(r.out, /^himmelctl cgroup check --stage 1a --step OP-1$/m);
  const blocks = r.out.split(/^# rollback /m).slice(1);
  assert.ok(blocks.length >= 2, 'one rollback block per step');
  for (const b of blocks) {
    const lines = b.split('\n').filter((l) => l && !l.startsWith('#'));
    assert.match(lines[lines.length - 1], /^himmelctl cgroup check --stage 1a --step OP-\d+e? --rollback$/);
  }
});

test('print_step_filter_prints_only_that_step', () => {
  const h = home();
  harnessRecord(h, '1a');
  const r = ctl(h, ['print', '--stage', '1a', '--step', 'OP-2']);
  assert.equal(r.code, 0, r.all);
  assert.doesNotMatch(r.out, /--step OP-1\b/);
  assert.match(r.out, /--step OP-2\b/);
});

test('writeRecord_refuses_a_failed_rehearsal_so_no_record_stands', () => {
  const h = home();
  assert.throws(() => harnessRecord(h, '1a', { rollbackOk: false }), /rollback_ok/);
  assert.throws(() => harnessRecord(h, '1a', { forwardOk: false }), /forward_ok/);
  assert.throws(() => harnessRecord(h, '1a', { leftoverFiles: ['/etc/systemd/system.control/x.d/50-A.conf'] }), /leftover/);
  assert.throws(() => harnessRecord(h, '1a', { shapeSha: 'f'.repeat(64) }), /shape/);
  assert.equal(ctl(h, ['print', '--stage', '1a']).code, 1);
});

test('print_refuses_a_hand_edited_record_that_says_rollback_failed', () => {
  const h = home();
  const file = harnessRecord(h, '1a');
  const rec = JSON.parse(fs.readFileSync(file, 'utf8'));
  rec.rollback_ok = false;
  fs.writeFileSync(file, JSON.stringify(rec));
  const r = ctl(h, ['print', '--stage', '1a']);
  assert.equal(r.code, 1);
  assert.match(r.all, /^REFUSED: no VM rehearsal for stage 1a shape [0-9a-f]{64}$/m);
});

test('an_edited_template_changes_shape_sha_and_print_refuses', () => {
  const h = home();
  harnessRecord(h, '1a');
  assert.equal(ctl(h, ['print', '--stage', '1a']).code, 0);
  const edited = JSON.parse(fs.readFileSync(VALUES, 'utf8'));
  edited.templates['1a'].steps[0].units.push('extra.slice');
  const file = path.join(h.dir, 'edited.json');
  fs.writeFileSync(file, JSON.stringify(edited));
  const before = cgroup.shapeSha('1a', cgroup.loadValues());
  const after = cgroup.shapeSha('1a', cgroup.loadValues(file));
  assert.notEqual(before, after);
  const r = ctl(h, ['print', '--stage', '1a'], { HIMMEL_CGROUP_VALUES: file });
  assert.equal(r.code, 1);
  assert.equal(r.all.trim(), `REFUSED: no VM rehearsal for stage 1a shape ${after}`);
});

test('an_edited_profile_value_changes_shape_sha_too', () => {
  const edited = JSON.parse(fs.readFileSync(VALUES, 'utf8'));
  const op = Object.keys(edited.profiles.station.values)[0];
  const unit = Object.keys(edited.profiles.station.values[op])[0];
  const prop = Object.keys(edited.profiles.station.values[op][unit])[0];
  edited.profiles.station.values[op][unit][prop] = '1';
  const file = path.join(os.tmpdir(), `cgroup-edit-${process.pid}.json`);
  fs.writeFileSync(file, JSON.stringify(edited));
  try {
    const stage = Object.keys(edited.templates).find((s) => JSON.stringify(edited.templates[s]).includes(`"${op}"`));
    assert.notEqual(cgroup.shapeSha(stage, cgroup.loadValues()), cgroup.shapeSha(stage, cgroup.loadValues(file)));
  } finally {
    fs.unlinkSync(file);
  }
});

test('shape_sha_is_hex_stable_and_independent_of_key_order', () => {
  const v = cgroup.loadValues();
  const a = cgroup.shapeSha('2', v);
  assert.match(a, /^[0-9a-f]{64}$/);
  assert.equal(a, cgroup.shapeSha('2', cgroup.loadValues()));
  const reordered = JSON.parse(JSON.stringify(v), (k, val) => (val && typeof val === 'object' && !Array.isArray(val)
    ? Object.fromEntries(Object.entries(val).reverse()) : val));
  assert.equal(a, cgroup.shapeSha('2', reordered));
  assert.notEqual(cgroup.shapeSha('2', v), cgroup.shapeSha('3', v));
});

test('a_stage_with_no_steps_can_have_no_record_so_print_refuses_it', () => {
  const h = home();
  assert.deepEqual(cgroup.loadValues().templates['1b'].steps, []);
  assert.throws(() => harnessRecord(h, '1b'), /no steps/);
  assert.equal(ctl(h, ['print', '--stage', '1b']).code, 1);
});

test('values_file_holds_only_class_values_profiles_templates_and_shape_sha_keys', () => {
  assert.deepEqual(Object.keys(cgroup.loadValues()).sort(), ['class_values', 'profiles', 'shape_sha', 'templates']);
  assert.deepEqual(Object.keys(cgroup.loadValues().profiles).sort(), ['station', 'vm']);
});

test('cgroup_without_a_verb_exits_2_with_usage', () => {
  const h = home();
  const r = ctl(h, []);
  assert.equal(r.code, 2);
  assert.match(r.err, /usage: himmelctl cgroup <print\|capture\|check>/);
});

test('stage_2_template_records_the_cronie_settings_the_harness_must_find', () => {
  const t = cgroup.loadValues().templates['2'];
  assert.deepEqual(t.requires.cronie, { OOMPolicy: 'stop', Restart: 'on-failure', RestartUSec: '30s', KillMode: 'process', DropInPaths: '' });
  assert.equal(t.requires.os_id, 'arch');
});

test('every_forward_block_starts_with_a_guard_that_no_override_file_exists_yet', () => {
  const p = cgroup.plan('1a', {});
  assert.equal(p.steps[0].forward.length, 1, 'guard and every set-property are one && chain, so a pasted block stops at a failed guard');
  assert.equal(p.steps[0].forward[0], 'test ! -e /etc/systemd/system.control/user.slice.d/50-MemoryLow.conf && test ! -e /etc/systemd/system.control/user-1000.slice.d/50-MemoryLow.conf && test ! -e /etc/systemd/system.control/user@1000.service.d/50-MemoryLow.conf && sudo systemctl set-property user.slice MemoryLow=14G && sudo systemctl set-property user-1000.slice MemoryLow=14G && sudo systemctl set-property user@1000.service MemoryLow=14G');
  assert.equal(p.steps[0].guard, 'test ! -e /etc/systemd/system.control/user.slice.d/50-MemoryLow.conf && test ! -e /etc/systemd/system.control/user-1000.slice.d/50-MemoryLow.conf && test ! -e /etc/systemd/system.control/user@1000.service.d/50-MemoryLow.conf');
  const two = cgroup.plan('2', {});
  const dropin = two.steps.find((s) => s.kind === 'dropin');
  assert.match(dropin.forward[0], /^test ! -e \/etc\/systemd\/system\/cronie\.service\.d\/50-himmel-oompolicy\.conf && printf /);
});

test('the_station_uid_is_part_of_the_shape_sha', () => {
  const v = cgroup.loadValues();
  const other = JSON.parse(JSON.stringify(v));
  other.profiles.station.uid = 1001;
  assert.notEqual(cgroup.shapeSha('1a', v), cgroup.shapeSha('1a', other));
});

test('writeRecord_refuses_a_record_without_vm_or_systemd_version', () => {
  const h = home();
  assert.throws(() => harnessRecord(h, '1a', { vm: '' }), /vm and systemd version/);
  assert.throws(() => harnessRecord(h, '1a', { systemdVersion: undefined }), /vm and systemd version/);
});
