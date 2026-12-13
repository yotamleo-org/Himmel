'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const cgroup = require('../lib/cgroup.js');
const BIN = path.join(__dirname, '..', 'bin.js');
const FIX = path.join(__dirname, '..', '..', 'config-ui', 'tests', 'fixtures', 'cgroup-samples');
const HOUR = 3600000;
const G = 1024 ** 3;

function home() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cgroup-gate-'));
  const env = Object.assign({}, process.env, { HOME: dir, HIMMEL_CGROUP_STATE_DIR: path.join(dir, 'state') });
  for (const k of ['HIMMEL_CGROUP_VALUES', 'HIMMEL_CGROUP_SAMPLES', 'HIMMEL_CGROUP_EVENTS_LEDGER']) delete env[k];
  fs.mkdirSync(path.join(dir, '.himmel'), { recursive: true });
  return { dir, env, samples: path.join(dir, '.himmel', 'cgroup-samples.jsonl'), events: path.join(dir, '.himmel', 'cgroup-events.jsonl') };
}

const iso = (ms) => new Date(ms).toISOString();
const write = (file, rows) => fs.writeFileSync(file, rows.map((r) => JSON.stringify(r)).join('\n') + (rows.length ? '\n' : ''));

function samples(now, o = {}) {
  const rows = [];
  for (let t = now - (o.hours || 49) * HOUR; t <= now; t += 10 * 60000) {
    if (o.hole && t > o.hole[0] && t < o.hole[1]) continue;
    rows.push({ ts: iso(t), boot_id: 'b', batch_capped: Boolean(o.capped), psi: {}, groups: { 'himmel-batch.slice': { cgroup_id: 1, current: o.batch || G, oom_kill: 0, oom_group_kill: 0 } } });
  }
  return rows;
}

function runs(now, n, over = {}) {
  const rows = [];
  for (let i = 0; i < n; i++) rows.push(Object.assign({ ts: iso(now - 40 * HOUR + i * 1000), unit: `himmel-batch-suite-${i}.scope`, class: 'suite', cause: 'scoped', peak_bytes: G }, over));
  return rows;
}

function ctl(h, args) {
  const r = spawnSync(process.execPath, [BIN, 'cgroup'].concat(args), { env: h.env, encoding: 'utf8' });
  return { code: r.status, out: r.stdout, err: r.stderr, all: r.stdout + r.stderr };
}

function setup(o = {}) {
  const h = home();
  const now = Date.now();
  write(h.samples, samples(now, o));
  write(h.events, o.events ? o.events(now) : runs(now, 120));
  return { h, now };
}

function record(h) {
  cgroup.writeRecord({ stage: '1a', shapeSha: cgroup.shapeSha('1a', cgroup.loadValues()), vm: 'himmel-ar-1', systemdVersion: '255', forwardOk: true, rollbackOk: true, leftoverFiles: [] }, { env: h.env });
}

test('gate_1a_passes_on_48h_of_rows_and_prints_its_numbers_on_one_line', () => {
  const { h } = setup();
  const r = ctl(h, ['gate', '--stage', '1a']);
  assert.equal(r.code, 0, r.all);
  assert.equal(r.out.trim().split('\n').length, 1);
  assert.match(r.out, new RegExp(`^PASS .*scoped=120 .*suite_cap=${8 * G} slots=6`));
});

test('gate_1a_prints_a_larger_suite_cap_and_fewer_slots_for_a_large_peak', () => {
  const { h } = setup({ events: (now) => runs(now, 120, { peak_bytes: 6 * G }) });
  const r = ctl(h, ['gate', '--stage', '1a']);
  assert.match(r.out, new RegExp(`suite_cap=${9 * G} slots=2`));
});

const failing = [
  ['a_20_minute_gap', () => ({ hole: [Date.now() - 10 * HOUR, Date.now() - 10 * HOUR + 20 * 60000 + 1] }), /^FAIL gap of \d+ min/],
  ['under_48_hours_of_rows', () => ({ hours: 12 }), /^FAIL gap of \d+ min/],
  ['fewer_than_100_scoped_rows_with_a_peak', () => ({ events: (n) => runs(n, 99) }), /^FAIL 99 scoped runs with a peak/],
  ['under_95_percent_scoped', () => ({ events: (n) => runs(n, 100).concat(runs(n, 20, { cause: 'unscoped', peak_bytes: undefined })) }), /^FAIL scoped share 0\.83/],
  ['a_batch_sample_above_12G', () => ({ batch: 13 * G }), /^FAIL himmel-batch\.slice at 13958643712/],
];
for (const [name, opts, re] of failing) {
  test(`gate_1a_fails_on_${name}`, () => {
    const { h } = setup(opts());
    const r = ctl(h, ['gate', '--stage', '1a']);
    assert.equal(r.code, 1, r.all);
    assert.match(r.out, re);
  });
}

test('gate_fails_on_the_gap_fixture_and_on_no_rows_at_all', () => {
  const h = home();
  assert.equal(ctl(h, ['gate', '--stage', '1a']).out.trim(), 'FAIL no sample rows');
  fs.copyFileSync(path.join(FIX, 'gap.jsonl'), h.samples);
  const r = cgroup.gate('1a', { env: h.env, now: Date.parse('2026-12-13T10:20:00Z') });
  assert.equal(r.code, 1);
  assert.match(r.stdout, /^FAIL gap of/);
});

test('a_batch_oom_kill_delta_with_no_row_prints_unrecorded', () => {
  const { h, now } = setup();
  const rows = samples(now, { capped: true });
  for (const r of rows.slice(-3)) r.groups['himmel-batch.slice'].oom_kill = 1;
  write(h.samples, rows);
  const r = ctl(h, ['gate', '--stage', '1a']);
  assert.equal(r.code, 0, r.all);
  assert.match(r.out, / unrecorded=1\b/);
  assert.match(ctl(h, ['gate', '--stage', '1a-enforce']).out, /^FAIL unrecorded=1\b/);
});

test('gate_1a_fails_when_no_sample_holds_the_batch_slice', () => {
  const { h, now } = setup();
  write(h.samples, samples(now).map((r) => Object.assign(r, { groups: {} })));
  const r = ctl(h, ['gate', '--stage', '1a']);
  assert.equal(r.code, 1, r.all);
  assert.match(r.out, /^FAIL himmel-batch\.slice never sampled/);
});

test('a_checkout_path_is_checked_only_for_a_template_that_puts_it_in_a_command', () => {
  const at = (stage) => cgroup.plan(stage, { profile: 'vm', uid: 1000, root: '/a b' });
  assert.doesNotThrow(() => at('1a-suite'));
  assert.throws(() => at('1a'), /cannot go into a command/);
});

test('a_rehearsal_precheck_reads_the_same_values_file_it_arms_from', () => {
  const p = cgroup.plan('1a', { profile: 'vm', uid: 1000 });
  const forward = p.steps.find((s) => s.op === 'OP-2e').forward[0];
  assert.match(forward, /HIMMEL_CGROUP_VALUES="\$HOME\/himmel_tmp\/units-vm\.json" node \S+ cgroup precheck/);
});

const NOW = Date.parse('2026-12-13T10:00:40Z');
function enforce(events) {
  const h = home();
  write(h.samples, samples(NOW, { capped: true }));
  write(h.events, events);
  return cgroup.gate('1a-enforce', { env: h.env, now: NOW });
}
const fixRows = (name) => fs.readFileSync(path.join(FIX, name), 'utf8').trim().split('\n').map((l) => JSON.parse(l));

test('gate_1a_enforce_passes_on_a_reviewed_kill_and_fails_on_an_unreviewed_one', () => {
  const ok = enforce(fixRows('oom-reviewed.jsonl'));
  assert.equal(ok.code, 0, ok.stdout);
  assert.match(ok.stdout, /^PASS .*oom_kills=1/);
  const bad = enforce(fixRows('oom-unreviewed.jsonl'));
  assert.equal(bad.code, 1);
  assert.match(bad.stdout, /^FAIL unreviewed cgroup-oom for himmel-batch-suite-1-1\.scope/);
  const chief = enforce([{ ts: '2026-12-13T10:00:00Z', unit: 't3code-claude-c1.scope', class: 'chief', cause: 'cgroup-oom', reviewed: 'runaway' }]);
  assert.equal(chief.code, 1);
});

test('gate_1a_enforce_a_reviewed_kill_before_the_first_sample_hides_no_later_kill', () => {
  const h = home();
  const rows = samples(NOW, { capped: true, hours: 47.9 });
  for (const r of rows.slice(-3)) r.groups['himmel-batch.slice'].oom_kill = 1;
  write(h.samples, rows);
  const early = { ts: iso(Date.parse(rows[0].ts) - 60000), unit: 'himmel-batch-suite-1-1.scope', class: 'suite', cause: 'cgroup-oom', reviewed: 'runaway' };
  write(h.events, [early]);
  const r = cgroup.gate('1a-enforce', { env: h.env, now: NOW });
  assert.equal(r.code, 1, r.stdout);
  assert.match(r.stdout, /^FAIL unrecorded=1\b/);
  write(h.events, [early, Object.assign({}, early, { ts: rows[rows.length - 3].ts })]);
  const ok = cgroup.gate('1a-enforce', { env: h.env, now: NOW });
  assert.equal(ok.code, 0, ok.stdout);
});

test('gate_1a_enforce_needs_enforce_rows', () => {
  const { h } = setup();
  const r = ctl(h, ['gate', '--stage', '1a-enforce']);
  assert.equal(r.code, 1);
  assert.match(r.out, /^FAIL himmel-batch\.slice had no cap/);
});

test('an_abort_row_gives_ABORT_exit_3_with_the_rollback_block_until_a_new_rehearsal', () => {
  const { h } = setup({ events: (n) => runs(n, 120).concat([{ ts: iso(n - HOUR), cause: 'abort', unit: 'himmel-ui.service', reason: 'oom_kill on himmel-ui.service' }]) });
  const r = ctl(h, ['gate', '--stage', '1a']);
  assert.equal(r.code, 3, r.all);
  assert.match(r.out.split('\n')[0], /^ABORT oom_kill on himmel-ui\.service/);
  assert.match(r.out, /^# rollback OP-2e$/m);
  assert.match(r.out, /check --stage 1a --step OP-1 --rollback$/m);
  record(h);
  assert.equal(ctl(h, ['gate', '--stage', '1a']).code, 0, 'a record rehearsed after the abort clears it');
});

test('a_gate_that_does_not_exist_yet_is_a_usage_error', () => {
  const h = home();
  assert.equal(ctl(h, ['gate', '--stage', '1c']).code, 2);
});

test('print_refuses_OP_2e_while_gate_1a_is_not_PASS_and_keeps_its_rollback', () => {
  const { h } = setup({ events: (n) => runs(n, 3) });
  record(h);
  const one = ctl(h, ['print', '--stage', '1a', '--step', 'OP-2e']);
  assert.equal(one.code, 1);
  assert.match(one.err, /^REFUSED: gate --stage 1a: FAIL 3 scoped runs/);
  const all = ctl(h, ['print', '--stage', '1a']);
  assert.equal(all.code, 0, all.all);
  assert.doesNotMatch(all.out, /arm --enforce/);
  assert.match(all.out, /^# OP-2e REFUSED: gate --stage 1a: FAIL 3 scoped runs/m);
  assert.match(all.out, /^# rollback OP-2e$/m);
});

test('print_recomputes_the_gate_and_brackets_every_step_with_capture_and_check', () => {
  const { h, now } = setup();
  record(h);
  const r = ctl(h, ['print', '--stage', '1a']);
  assert.equal(r.code, 0, r.all);
  const block = r.out.split(/^# OP-2e /m)[1].split(/^# rollback /m)[0].split('\n').slice(1).filter((l) => l && !l.startsWith('#'));
  assert.equal(block[0], 'himmelctl cgroup capture --stage 1a --step OP-2e');
  assert.match(block[1], /^test -e "\$HOME\/\.himmel\/state\/cgroup-run\.observe" && himmelctl cgroup gate --stage 1a && himmelctl cgroup precheck --stage 1a himmel-batch\.slice && bash \S+\/scripts\/station-ops\/cgroup-units\.sh arm --enforce$/);
  assert.equal(block[block.length - 1], 'himmelctl cgroup check --stage 1a --step OP-2e');
  assert.match(r.out, /cgroup-units\.sh arm && systemctl --user enable --now himmel-cgroup-sampler\.service/);
  assert.match(r.out, /^#\s+systemctl --user disable --now himmel-cgroup-sampler\.service$/m);
  write(h.samples, samples(now, { hours: 1 }));
  assert.equal(ctl(h, ['print', '--stage', '1a', '--step', 'OP-2e']).code, 1, 'no stored result');
});
