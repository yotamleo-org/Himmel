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
const FIX = path.join(__dirname, '..', '..', 'config-ui', 'tests', 'fixtures', 'cgroup-samples');
const HOUR = 3600000;
const G = 1024 ** 3;

function home() {
  const dir = scratch('cgroup-gate-');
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
  assert.match(r.out, /^# rollback OP-2e/m);
  assert.match(r.out, /check --stage 1a --step OP-1 --rollback$/m);
  record(h);
  assert.equal(ctl(h, ['gate', '--stage', '1a']).code, 0, 'a record rehearsed after the abort clears it');
});

test('a_partial_rollout_ABORT_prints_rollback_commands_only_for_steps_that_were_captured', () => {
  const { h } = setup({ events: (n) => [{ ts: iso(n - HOUR), cause: 'abort', unit: 'station', reason: 'PSI memory full' }] });
  const dir = path.join(h.env.HIMMEL_CGROUP_STATE_DIR, 'cgroup-capture');
  fs.mkdirSync(dir, { recursive: true });
  for (const op of ['OP-1', 'OP-2']) fs.writeFileSync(path.join(dir, `stage-1a-${op}.json`), '{"units":{}}');
  const r = ctl(h, ['gate', '--stage', '1a']);
  assert.equal(r.code, 3, r.all);
  const live = r.out.split('\n').filter((l) => l && !l.startsWith('#'));
  assert.ok(live.some((l) => l.startsWith('sudo rm -f /etc/systemd/system.control/user.slice.d/50-MemoryLow.conf')), r.out);
  assert.ok(!live.some((l) => /cgroup-units\.sh arm$/.test(l) || / --step OP-2e /.test(l)), r.out);
  assert.match(r.out, /^# rollback OP-2e: SKIPPED, no capture/m);
  assert.match(r.out, /^#\s+bash \S+cgroup-units\.sh arm$/m);
});

const WARDEN = (n) => [{ cgroup_id: 2, class: 'worker', peak: n }, { cgroup_id: 3, class: 'chief', peak: G }];
function samples1c(now, o = {}) {
  return samples(now, o).map((r, i) => {
    const [w, c] = WARDEN(o.peak || 2 * G);
    r.groups['t3code-a.scope'] = w;
    r.groups['t3code-c.scope'] = c;
    r.counts = { batch_suite_units: 0, stopped_workers: 0 };
    if (o.edit) o.edit(r, i);
    return r;
  });
}
function observing(h, hours) {
  const flag = path.join(h.env.HIMMEL_CGROUP_STATE_DIR, 'cgroup-warden.observe');
  fs.mkdirSync(path.dirname(flag), { recursive: true });
  fs.writeFileSync(flag, '');
  const at = new Date(Date.now() - hours * HOUR);
  fs.utimesSync(flag, at, at);
}
function classifiedAgo(h, minutes) {
  const file = path.join(h.env.HIMMEL_CGROUP_STATE_DIR, 'cgroup-warden', 'classes.json');
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, '{}\n');
  const at = new Date(Date.now() - minutes * 60000);
  fs.utimesSync(file, at, at);
}
function gate1c(o = {}) {
  const h = home();
  const now = Date.now();
  if (o.observed !== null) observing(h, o.observed || 49);
  classifiedAgo(h, o.classifiedMin || 1);
  write(h.samples, samples1c(now, o));
  write(h.events, o.events ? o.events(now) : []);
  return ctl(h, ['gate', '--stage', '1c']);
}
test('gate_1c_passes_on_observe_rows_and_prints_the_worker_cap', () => {
  const r = gate1c({ peak: 4 * G });
  assert.equal(r.code, 0, r.all);
  assert.match(r.out, new RegExp(`^PASS rows=\\d+ worker_peak=${4 * G} worker_cap=${16 * G}`));
});

test('gate_1c_fails_until_the_values_file_holds_the_cap_the_observed_peak_needs', () => {
  const r = gate1c({ peak: 14 * G });
  assert.equal(r.code, 1, r.all);
  assert.match(r.out, new RegExp(`^FAIL worker peak ${14 * G} needs class_values\\.worker MemoryHigh=${13 * G} MemoryMax=${17 * G}`));
});

test('gate_1c_fails_until_observe_mode_has_lasted_the_whole_window', () => {
  assert.match(gate1c({ observed: null }).out, /^FAIL the warden is not observing/);
  const r = gate1c({ observed: 1 });
  assert.equal(r.code, 1, r.all);
  assert.match(r.out, /^FAIL observe mode began 1h ago, the gate needs 48h/);
});

test('gate_1c_fails_when_the_warden_has_stopped_classifying', () => {
  const r = gate1c({ classifiedMin: 20 });
  assert.equal(r.code, 1, r.all);
  assert.match(r.out, /^FAIL the warden last classified 20 min ago/);
});

test('gate_1c_allows_an_extra_suite_unit_for_each_stopped_worker_and_no_more', () => {
  const extra = (stopped) => ({ edit: (r, i) => { if (i === 100) r.counts = { batch_suite_units: 7, stopped_workers: stopped }; } });
  assert.equal(gate1c(extra(1)).code, 0);
  const r = gate1c(extra(0));
  assert.equal(r.code, 1, r.all);
  assert.match(r.out, /^FAIL 7 live batch suite units with 6 slots/);
});

const grow = (counter) => ({ edit: (r, i) => { if (i > 5) r.groups['himmel-batch.slice'] = Object.assign({ cgroup_id: 1, current: G, oom_kill: 0, oom_group_kill: 0, high: 0 }, { [counter]: 1 }); else r.groups['himmel-batch.slice'].high = 0; } });

test('gate_1c_fails_on_an_unreviewed_batch_high_delta_and_passes_once_reviewed', () => {
  const bad = gate1c(grow('high'));
  assert.equal(bad.code, 1, bad.all);
  assert.match(bad.out, /^FAIL himmel-batch\.slice high rose/);
  const ok = gate1c(Object.assign({ events: (n) => [{ ts: iso(n), cause: 'high-reviewed', unit: 'himmel-batch.slice', reviewed: 'a large suite run' }] }, grow('high')));
  assert.equal(ok.code, 0, ok.all);
});

test('gate_1c_fails_on_a_batch_kill_with_no_row_and_on_an_unreviewed_row', () => {
  assert.match(gate1c(grow('oom_kill')).out, /^FAIL unrecorded=1\b/);
  const r = gate1c({ events: (n) => [{ ts: iso(n - HOUR), cause: 'cgroup-oom', unit: 'himmel-batch-suite-1-1.scope', class: 'suite' }] });
  assert.match(r.out, /^FAIL unreviewed cgroup-oom/);
});

test('gate_1c_fails_when_the_warden_never_classified_a_scope', () => {
  const r = gate1c({ edit: (row) => { delete row.groups['t3code-a.scope']; delete row.groups['t3code-c.scope']; } });
  assert.match(r.out, /^FAIL no sample holds a warden-classified scope/);
});

test('gate_1c_fails_on_a_gap', () => {
  const r = gate1c({ hole: [Date.now() - 10 * HOUR, Date.now() - 10 * HOUR + 20 * 60000 + 1] });
  assert.match(r.out, /^FAIL gap of \d+ min/);
});

test('status_lists_capped_workers_and_protected_chiefs_and_prints_an_abort_with_its_rollback', () => {
  const h = home();
  const root = path.join(h.dir, 'cg');
  const slice = path.join(root, 'app.slice', 'app-t3code.slice', 'app-t3code-agents.slice', 'app-t3code-agents-aa.slice');
  const scope = (unit, max, low) => {
    const d = path.join(slice, unit);
    fs.mkdirSync(d, { recursive: true });
    fs.writeFileSync(path.join(d, 'memory.max'), `${max}\n`);
    fs.writeFileSync(path.join(d, 'memory.low'), `${low}\n`);
  };
  scope('t3code-w.scope', 8 * G, 0);
  scope('t3code-c.scope', 'max', 3 * G);
  scope('t3code-u.scope', 'max', 0);
  h.env.HIMMEL_CGROUP_ROOT = root;
  const state = path.join(h.env.HIMMEL_CGROUP_STATE_DIR, 'cgroup-warden');
  fs.mkdirSync(state, { recursive: true });
  fs.writeFileSync(path.join(state, 'classes.json'), JSON.stringify({ 't3code-w.scope': 'worker', 't3code-c.scope': 'chief' }, null, 2));
  const quiet = ctl(h, ['status']);
  assert.equal(quiet.code, 0, quiet.all);
  assert.match(quiet.out, /^capped workers: 1$/m);
  assert.match(quiet.out, /^ {2}t3code-w\.scope/m);
  assert.match(quiet.out, /^protected chiefs: 1$/m);
  assert.match(quiet.out, /^unclassified: 1$/m);
  write(h.events, [{ ts: iso(Date.now()), cause: 'abort', unit: 't3code-c.scope', reason: 'oom_kill on t3code-c.scope' }]);
  const r = ctl(h, ['status']);
  assert.equal(r.code, 3, r.all);
  assert.match(r.out, /^ABORT oom_kill on t3code-c\.scope/m);
  assert.match(r.out, /^# rollback OP-3/m);
});

test('a_gate_that_does_not_exist_is_a_usage_error', () => {
  const h = home();
  assert.equal(ctl(h, ['gate', '--stage', '2-nope']).code, 2);
});

const M = 1024 ** 2;
const DAY = 24 * HOUR;
function rows2(now, o = {}) {
  const rows = [];
  for (let t = now - (o.hours || 49) * HOUR, i = 0; t <= now; t += 10 * 60000, i++) {
    if (o.hole && t > o.hole[0] && t < o.hole[1]) continue;
    const r = { ts: iso(t), boot_id: o.boot ? o.boot(t) : 'b', psi: {}, groups: {} };
    r.groups['himmel-ui.service'] = { cgroup_id: 1, current: 30 * M, peak: 40 * M };
    r.groups['cronie.service'] = { cgroup_id: o.cron ? o.cron(t) : 10, current: 5 * M, peak: 20 * M };
    r.groups['app-t3code.slice'] = { cgroup_id: 3, current: 10 * G, swap: G };
    r.groups['t3code-c.scope'] = { class: 'chief', cgroup_id: 4, current: G, oom_kill: 0, high: 0, max: 0 };
    if (o.edit) o.edit(r, i, t);
    rows.push(r);
  }
  return rows;
}
function gate2(name, o = {}) {
  const h = home();
  const now = Date.now();
  write(h.samples, rows2(now, o));
  write(h.events, o.events ? o.events(now) : []);
  return Object.assign(ctl(h, ['gate', '--stage', name]), { h, now });
}

test('gate_2_ui_passes_on_24h_of_rows_under_900M_and_prints_the_peak_on_one_line', () => {
  const r = gate2('2-ui', { hours: 25 });
  assert.equal(r.code, 0, r.all);
  assert.equal(r.out.trim().split('\n').length, 1);
  assert.match(r.out, new RegExp(`^PASS rows=\\d+ ui_peak=${40 * M}\n$`));
});

test('gate_2_ui_fails_on_a_peak_over_900M_a_gap_and_missing_data', () => {
  const over = gate2('2-ui', { hours: 25, edit: (r, i) => { if (i === 50) r.groups['himmel-ui.service'].peak = 900 * M + 1; } });
  assert.equal(over.code, 1, over.all);
  assert.match(over.out, new RegExp(`^FAIL himmel-ui\\.service peak ${900 * M + 1} is above ${900 * M}`));
  const at900 = gate2('2-ui', { hours: 25, edit: (r, i) => { if (i === 50) r.groups['himmel-ui.service'].peak = 900 * M; } });
  assert.equal(at900.code, 0, at900.all);
  const gap = gate2('2-ui', { hours: 25, hole: [Date.now() - 5 * HOUR, Date.now() - 5 * HOUR + 20 * 60000 + 1] });
  assert.equal(gap.code, 1, gap.all);
  assert.match(gap.out, /^FAIL gap of \d+ min/);
  assert.match(gate2('2-ui', { hours: 12 }).out, /^FAIL gap of \d+ min/);
  assert.match(gate2('2-ui', { hours: 25, edit: (r) => { delete r.groups['himmel-ui.service']; } }).out, /^FAIL himmel-ui\.service never sampled/);
  assert.match(gate2('2-ui', { hours: 25, edit: (r) => { r.groups['himmel-ui.service'].peak = null; } }).out, /^FAIL himmel-ui\.service has no windowed peak/);
});

test('gate_2_ui_ignores_a_peak_from_before_its_24h_window', () => {
  const r = gate2('2-ui', { hours: 30, edit: (r2, i) => { if (i < 20) r2.groups['himmel-ui.service'].peak = 5 * G; } });
  assert.equal(r.code, 0, r.all);
});

test('gate_2_cron_passes_on_7_days_in_one_cgroup_id_under_3G_and_prints_id_and_peak', () => {
  const r = gate2('2-cron', { hours: 7 * 24 + 1 });
  assert.equal(r.code, 0, r.all);
  assert.match(r.out, new RegExp(`^PASS rows=\\d+ cronie_peak=${20 * M} cgroup_id=10\n$`));
});

test('gate_2_cron_restarts_its_7_days_on_a_changed_cgroup_id_or_boot', () => {
  const now = Date.now();
  const changed = gate2('2-cron', { hours: 7 * 24 + 1, cron: (t) => (t > now - 3 * DAY ? 11 : 10) });
  assert.equal(changed.code, 1, changed.all);
  assert.match(changed.out, /^FAIL cronie\.service cgroup id changed at \d{4}-\d\d-\d\dT[\d:.]+Z, the 7 days restart from it/);
  const rebooted = gate2('2-cron', { hours: 7 * 24 + 1, boot: (t) => (t > now - 3 * DAY ? 'b2' : 'b') });
  assert.equal(rebooted.code, 1, rebooted.all);
  assert.match(rebooted.out, /^FAIL cronie\.service cgroup id changed at/);
  const old = gate2('2-cron', { hours: 7 * 24 + 1, cron: (t) => (t > now - 7 * DAY - 30 * 60000 ? 10 : 9) });
  assert.equal(old.code, 0, old.all);
});

test('gate_2_cron_fails_on_a_peak_at_3G_and_names_the_measured_fence', () => {
  const r = gate2('2-cron', { hours: 7 * 24 + 1, edit: (row, i) => { if (i === 300) row.groups['cronie.service'].peak = 3 * G + 1; } });
  assert.equal(r.code, 1, r.all);
  assert.match(r.out, new RegExp(`^FAIL cronie\\.service peak ${3 * G + 1} is above ${3 * G}; the fence would be MemoryHigh=${5 * G + 1} MemoryMax=${7 * G + 1}`));
  assert.equal(gate2('2-cron', { hours: 7 * 24 + 1, edit: (row, i) => { if (i === 300) row.groups['cronie.service'].peak = 3 * G; } }).code, 0);
});

test('gate_2_cron_fails_on_a_gap_under_7_days_of_rows_and_missing_data', () => {
  assert.match(gate2('2-cron', { hours: 3 * 24 }).out, /^FAIL gap of \d+ min/);
  const gap = gate2('2-cron', { hours: 7 * 24 + 1, hole: [Date.now() - 2 * DAY, Date.now() - 2 * DAY + 20 * 60000 + 1] });
  assert.match(gap.out, /^FAIL gap of \d+ min/);
  assert.match(gate2('2-cron', { hours: 7 * 24 + 1, edit: (r) => { delete r.groups['cronie.service']; } }).out, /^FAIL cronie\.service never sampled/);
});

test('gate_3_passes_on_48h_of_rows_and_prints_the_p99s', () => {
  const r = gate2('3');
  assert.equal(r.code, 0, r.all);
  assert.match(r.out, new RegExp(`^PASS rows=\\d+ p99=${10 * G} swap_p99=${G}\n$`));
});

test('gate_3_fails_on_a_chief_high_or_max_delta_a_chief_kill_row_and_a_20_minute_gap', () => {
  const grew = (counter) => gate2('3', { edit: (r, i) => { if (i > 100) r.groups['t3code-c.scope'][counter] = 1; } });
  for (const c of ['high', 'max']) {
    const r = grew(c);
    assert.equal(r.code, 1, r.all);
    assert.match(r.out, new RegExp(`^FAIL t3code-c\\.scope ${c} rose at `));
  }
  const oom = gate2('3', { events: (n) => [{ ts: iso(n - HOUR), cause: 'cgroup-oom', unit: 't3code-c.scope', class: 'chief' }] });
  assert.equal(oom.code, 1, oom.all);
  assert.match(oom.out, /^FAIL cgroup-oom for chief t3code-c\.scope/);
  const worker = gate2('3', { events: (n) => [{ ts: iso(n - HOUR), cause: 'cgroup-oom', unit: 't3code-w.scope', class: 'worker' }] });
  assert.equal(worker.code, 0, 'a worker kill is not a chief kill');
  const gap = gate2('3', { hole: [Date.now() - 10 * HOUR, Date.now() - 10 * HOUR + 20 * 60000 + 1] });
  assert.equal(gap.code, 1, gap.all);
  assert.match(gap.out, /^FAIL gap of \d+ min/);
});

test('gate_3_fails_on_a_p99_of_28_GiB_and_ignores_a_single_spike', () => {
  const big = (n) => (r, i) => { if (i >= 100 && i < 100 + n) r.groups['app-t3code.slice'].current = 29 * G; };
  const bad = gate2('3', { edit: big(5) });
  assert.equal(bad.code, 1, bad.all);
  assert.match(bad.out, new RegExp(`^FAIL app-t3code\\.slice p99 memory\\.current ${29 * G} is not under ${28 * G}`));
  assert.equal(gate2('3', { edit: big(1) }).code, 0, 'one row is under the 99th percentile');
  const exact = gate2('3', { edit: (r) => { r.groups['app-t3code.slice'].current = 28 * G; } });
  assert.equal(exact.code, 1, 'a p99 at 28 GiB fails');
});

test('gate_3_fails_on_a_swap_p99_of_4_GiB_and_names_the_measured_swap_cap', () => {
  const r = gate2('3', { edit: (row) => { row.groups['app-t3code.slice'].swap = 5 * G; } });
  assert.equal(r.code, 1, r.all);
  assert.match(r.out, new RegExp(`^FAIL app-t3code\\.slice p99 swap ${5 * G} is not under ${4 * G}; MemorySwapMax would be ${7 * G}`));
});

test('gate_3_fails_when_no_row_holds_the_slice_or_a_chief', () => {
  assert.match(gate2('3', { edit: (r) => { delete r.groups['app-t3code.slice']; } }).out, /^FAIL app-t3code\.slice never sampled/);
  assert.match(gate2('3', { edit: (r) => { delete r.groups['t3code-c.scope']; } }).out, /^FAIL no sample holds a chief scope/);
});

test('the_gates_need_their_readings_in_95_percent_of_the_window_not_in_one_row', () => {
  const only = (unit, keep) => (r, i) => { if (i !== keep) delete r.groups[unit]; };
  const ui = gate2('2-ui', { hours: 25, edit: only('himmel-ui.service', 60) });
  assert.equal(ui.code, 1, ui.all);
  assert.match(ui.out, /^FAIL himmel-ui\.service has a windowed peak in only 1 of \d+ rows, need 95%/);
  const nulls = gate2('2-ui', { hours: 25, edit: (r, i) => { if (i % 4 === 0) r.groups['himmel-ui.service'].peak = null; } });
  assert.match(nulls.out, /^FAIL himmel-ui\.service has a windowed peak in only \d+ of \d+ rows/);
  assert.equal(gate2('2-ui', { hours: 25, edit: (r, i) => { if (i === 60) r.groups['himmel-ui.service'].peak = null; } }).code, 0, 'one missed reading is within 95%');
  const cron = gate2('2-cron', { hours: 7 * 24 + 1, edit: only('cronie.service', 700) });
  assert.equal(cron.code, 1, cron.all);
  assert.match(cron.out, /^FAIL cronie\.service sampled in only 1 of \d+ rows, need 95%/);
  const cronPeaks = gate2('2-cron', { hours: 7 * 24 + 1, edit: (r, i) => { if (i % 3 === 0) r.groups['cronie.service'].peak = null; } });
  assert.match(cronPeaks.out, /^FAIL cronie\.service has a memory\.peak reading in only \d+ of \d+ rows/);
  const t3 = gate2('3', { edit: only('app-t3code.slice', 100) });
  assert.equal(t3.code, 1, t3.all);
  assert.match(t3.out, /^FAIL app-t3code\.slice has a memory\.current reading in only 1 of \d+ rows/);
  const swap = gate2('3', { edit: (r, i) => { if (i % 3 === 0) r.groups['app-t3code.slice'].swap = null; } });
  assert.match(swap.out, /^FAIL app-t3code\.slice has a swap reading in only \d+ of \d+ rows/);
});

test('a_values_file_with_a_missing_or_invalid_min_coverage_fails_every_coverage_gate_closed', () => {
  const values = JSON.parse(fs.readFileSync(path.join(__dirname, '..', '..', 'station-ops', 'cgroup', 'values.json'), 'utf8'));
  for (const bad of [undefined, 'high', '0.01', null, 0, -0.95, 1.5]) {
    const v = JSON.parse(JSON.stringify(values));
    if (bad === undefined) delete v.class_values.gate.min_coverage; else v.class_values.gate.min_coverage = bad;
    for (const [name, o] of [['2-ui', { hours: 25 }], ['2-cron', { hours: 7 * 24 + 1 }], ['3', {}]]) {
      const h = home();
      const now = Date.now();
      const file = path.join(h.dir, 'values.json');
      fs.writeFileSync(file, JSON.stringify(v));
      h.env.HIMMEL_CGROUP_VALUES = file;
      write(h.samples, rows2(now, o));
      write(h.events, []);
      const r = ctl(h, ['gate', '--stage', name]);
      assert.equal(r.code, 1, `${name} ${bad}: ${r.all}`);
      assert.match(r.out, /^FAIL .* need min_coverage, a fraction above 0 and up to 1, which the values file lacks or holds otherwise/, `${name} ${bad}`);
    }
  }
});

test('an_abort_row_stops_gate_2_ui_and_gate_3_with_the_rollback_of_their_stage', () => {
  const ev = (n) => [{ ts: iso(n - HOUR), cause: 'abort', unit: 'cronie.service', reason: 'cronie.service is failed' }];
  const ui = gate2('2-ui', { hours: 25, events: ev });
  assert.equal(ui.code, 3, ui.all);
  assert.match(ui.out.split('\n')[0], /^ABORT cronie\.service is failed/);
  assert.match(ui.out, /^# rollback OP-7/m);
  const t3 = gate2('3', { events: ev });
  assert.equal(t3.code, 3, t3.all);
  assert.match(t3.out, /^# rollback OP-8/m);
});

test('print_refuses_OP_6_before_2_ui_OP_10_and_OP_7_before_2_cron_and_OP_8_before_gate_3', () => {
  const h = home();
  const now = Date.now();
  cgroup.writeRecord({ stage: '2', shapeSha: cgroup.shapeSha('2', cgroup.loadValues()), vm: 'himmel-ar-1', systemdVersion: '262', forwardOk: true, rollbackOk: true, leftoverFiles: [] }, { env: h.env });
  cgroup.writeRecord({ stage: '3', shapeSha: cgroup.shapeSha('3', cgroup.loadValues()), vm: 'himmel-ar-1', systemdVersion: '262', forwardOk: true, rollbackOk: true, leftoverFiles: [] }, { env: h.env });
  const none = ctl(h, ['print', '--stage', '2']);
  assert.equal(none.code, 0, none.all);
  assert.match(none.out, /^# OP-6 REFUSED: gate --stage 2-ui: FAIL no sample rows$/m);
  assert.match(none.out, /^# OP-10 REFUSED: gate --stage 2-cron: FAIL no sample rows$/m);
  assert.match(none.out, /^# OP-7 REFUSED: gate --stage 2-cron: FAIL no sample rows$/m);
  assert.match(none.out, /^# OP-5 \(no sudo\)$/m);
  assert.doesNotMatch(none.out, /set-property himmel-ui|OOMPolicy=continue\\n|set-property cronie/);
  assert.match(none.out, /^# rollback OP-7$/m);
  for (const [stage, step, why] of [['2', 'OP-6', '2-ui'], ['2', 'OP-10', '2-cron'], ['2', 'OP-7', '2-cron'], ['3', 'OP-8', '3']]) {
    const one = ctl(h, ['print', '--stage', stage, '--step', step]);
    assert.equal(one.code, 1, one.all);
    assert.match(one.err, new RegExp(`^REFUSED: gate --stage ${why}: FAIL`));
  }
  const t3 = ctl(h, ['print', '--stage', '3']);
  assert.match(t3.out, /^# OP-8 REFUSED: gate --stage 3: FAIL no sample rows$/m);
  write(h.samples, rows2(now, { hours: 7 * 24 + 1 }));
  assert.equal(ctl(h, ['print', '--stage', '2', '--step', 'OP-6']).code, 0);
  assert.equal(ctl(h, ['print', '--stage', '2', '--step', 'OP-7']).code, 0);
  assert.equal(ctl(h, ['print', '--stage', '3', '--step', 'OP-8']).code, 0);
});

test('the_printed_gated_steps_run_their_gate_first_on_the_station_and_not_in_a_rehearsal', () => {
  const station = cgroup.plan('2', { profile: 'station' });
  const fwd = (p, op) => p.steps.find((s) => s.op === op).forward.join(' && ');
  assert.match(fwd(station, 'OP-6'), /test ! -e \S+ && .*himmelctl cgroup gate --stage 2-ui && .*himmelctl cgroup precheck --stage 2 himmel-ui\.service && systemctl --user set-property himmel-ui\.service/);
  assert.match(fwd(station, 'OP-10'), /himmelctl cgroup gate --stage 2-cron && .*install -D/);
  assert.match(fwd(station, 'OP-7'), /himmelctl cgroup gate --stage 2-cron && .*cgroup precheck --stage 2 cronie\.service && sudo systemctl set-property cronie\.service/);
  const vm = cgroup.plan('2', { profile: 'vm', uid: 1000, root: '/r' });
  assert.doesNotMatch(fwd(vm, 'OP-7'), /cgroup gate/);
  assert.match(fwd(vm, 'OP-7'), /node \/r\/scripts\/himmelctl\/bin\.js cgroup precheck --stage 2 --profile vm cronie\.service && sudo systemctl set-property cronie\.service/);
  assert.equal(vm.needs_tree, true);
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
  assert.match(block[1], /^test -e "\$HOME\/\.himmel\/state\/cgroup-run\.observe" && himmelctl cgroup gate --stage 1a && himmelctl cgroup precheck --stage 1a himmel-batch\.slice && CGROUP_UNITS_VALUES= bash \S+\/scripts\/station-ops\/cgroup-units\.sh arm --enforce$/);
  assert.equal(block[block.length - 1], 'himmelctl cgroup check --stage 1a --step OP-2e');
  assert.match(r.out, /cgroup-units\.sh arm && systemctl --user enable --now himmel-cgroup-sampler\.service/);
  assert.match(r.out, /^#\s+systemctl --user disable --now himmel-cgroup-sampler\.service$/m);
  write(h.samples, samples(now, { hours: 1 }));
  assert.equal(ctl(h, ['print', '--stage', '1a', '--step', 'OP-2e']).code, 1, 'no stored result');
});
