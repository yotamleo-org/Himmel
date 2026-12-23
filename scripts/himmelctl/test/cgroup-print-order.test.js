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
const DROPIN = path.join(__dirname, '..', '..', 'station-ops', 'units', 'cronie.service.d', '50-himmel-oompolicy.conf');
const DAY = 86400000;
const M = 1024 ** 2;

function home() {
  const dir = scratch('cgroup-order-');
  const env = Object.assign({}, process.env, { HOME: dir, HIMMEL_CGROUP_STATE_DIR: path.join(dir, 'state') });
  for (const k of ['HIMMEL_CGROUP_VALUES', 'HIMMEL_CGROUP_SAMPLES', 'HIMMEL_CGROUP_EVENTS_LEDGER']) delete env[k];
  fs.mkdirSync(path.join(dir, '.himmel'), { recursive: true });
  return { dir, env, samples: path.join(dir, '.himmel', 'cgroup-samples.jsonl') };
}

function ctl(h, args) {
  const r = spawnSync(process.execPath, [BIN, 'cgroup'].concat(args), { env: h.env, encoding: 'utf8' });
  return { code: r.status, out: r.stdout, err: r.stderr, all: r.stdout + r.stderr };
}

function record(h, stage) {
  cgroup.writeRecord({ stage, shapeSha: cgroup.shapeSha(stage, cgroup.loadValues()), vm: 'himmel-ar-1', systemdVersion: '262', forwardOk: true, rollbackOk: true, leftoverFiles: [] }, { env: h.env });
}

function passingRows(h, now) {
  const rows = [];
  for (let t = now - 8 * DAY; t <= now; t += 10 * 60000) {
    rows.push({
      ts: new Date(t).toISOString(),
      boot_id: 'b',
      groups: {
        'himmel-ui.service': { cgroup_id: 1, current: 30 * M, peak: 40 * M },
        'cronie.service': { cgroup_id: 2, current: 5 * M, peak: 20 * M },
        'app-t3code.slice': { cgroup_id: 3, current: 10 * 1024 * M, swap: 100 * M },
        't3code-c.scope': { class: 'chief', cgroup_id: 4, current: 1024 * M, high: 0, max: 0 },
      },
    });
  }
  fs.writeFileSync(h.samples, `${rows.map((r) => JSON.stringify(r)).join('\n')}\n`);
}

const at = (out, re) => out.search(re);

test('the_printed_forward_block_puts_OP_10_before_OP_7_and_OP_7_asks_the_precheck_first', () => {
  const h = home();
  record(h, '2');
  passingRows(h, Date.now());
  const r = ctl(h, ['print', '--stage', '2']);
  assert.equal(r.code, 0, r.all);
  const ten = at(r.out, /^# OP-10 \(sudo\)$/m);
  const seven = at(r.out, /^# OP-7 \(sudo\)$/m);
  assert.ok(ten > 0 && seven > ten, `OP-10 at ${ten}, OP-7 at ${seven}`);
  const block = r.out.slice(seven, r.out.indexOf('\n\n', seven));
  const pre = block.indexOf('cgroup precheck --stage 2 cronie.service');
  const set = block.indexOf('sudo systemctl set-property cronie.service MemoryHigh=12G MemoryMax=16G MemorySwapMax=4G');
  assert.ok(pre > 0 && set > pre, block);
  assert.match(r.out.slice(ten, seven), /install -D -m 0644 \/dev\/stdin \/etc\/systemd\/system\/cronie\.service\.d\/50-himmel-oompolicy\.conf/);
});

test('the_printed_rollback_removes_the_fence_before_the_policy_and_each_block_ends_in_check_rollback', () => {
  const h = home();
  record(h, '2');
  passingRows(h, Date.now());
  const r = ctl(h, ['print', '--stage', '2']);
  const fence = at(r.out, /^# rollback OP-7$/m);
  const policy = at(r.out, /^# rollback OP-10$/m);
  assert.ok(fence > 0 && policy > fence, `fence at ${fence}, policy at ${policy}`);
  const blocks = r.out.split(/^# rollback /m).slice(1);
  assert.equal(blocks.length, 4);
  for (const b of blocks) assert.match(b.trimEnd().split('\n').pop(), /^himmelctl cgroup check --stage 2 --step OP-\d+ --rollback$/, b);
  const seven = blocks.find((b) => b.startsWith('OP-7\n'));
  assert.match(seven, /sudo rm -f \/etc\/systemd\/system\.control\/cronie\.service\.d\/50-MemoryHigh\.conf \/etc\/systemd\/system\.control\/cronie\.service\.d\/50-MemoryMax\.conf \/etc\/systemd\/system\.control\/cronie\.service\.d\/50-MemorySwapMax\.conf/);
  const ten = blocks.find((b) => b.startsWith('OP-10\n'));
  assert.match(ten, /sudo rm -f \/etc\/systemd\/system\/cronie\.service\.d\/50-himmel-oompolicy\.conf/);
});

test('the_policy_rollback_refuses_while_a_fence_file_stands_so_it_never_runs_alone_first', () => {
  const p = cgroup.plan('2', { profile: 'station' });
  const policy = p.steps.find((s) => s.op === 'OP-10').rollback[0];
  assert.equal(policy, "{ test ! -e /etc/systemd/system.control/cronie.service.d/50-MemoryHigh.conf && test ! -e /etc/systemd/system.control/cronie.service.d/50-MemoryMax.conf && test ! -e /etc/systemd/system.control/cronie.service.d/50-MemorySwapMax.conf || { echo 'REFUSED: the OP-7 fence files still stand, run the OP-7 rollback first and stop here' >&2; false; }; } && sudo rm -f /etc/systemd/system/cronie.service.d/50-himmel-oompolicy.conf");
  assert.doesNotMatch(p.steps.find((s) => s.op === 'OP-7').rollback[0], /test ! -e/);
  const dir = scratch('cgroup-guard-');
  try {
    fs.mkdirSync(path.join(dir, 'cronie.service.d'));
    fs.writeFileSync(path.join(dir, 'cronie.service.d', '50-MemoryHigh.conf'), '');
    const local = policy.replaceAll('/etc/systemd/system.control', '"$FENCE_DIR"').replace('sudo rm -f', 'echo removed');
    const run = () => spawnSync('sh', ['-c', local], { encoding: 'utf8', env: Object.assign({}, process.env, { FENCE_DIR: dir }) });
    const standing = run();
    assert.equal(standing.status, 1);
    assert.equal(standing.stdout, '');
    assert.match(standing.stderr, /^REFUSED: the OP-7 fence files still stand, run the OP-7 rollback first and stop here\n$/);
    fs.rmSync(path.join(dir, 'cronie.service.d', '50-MemoryHigh.conf'));
    const clear = run();
    assert.equal(clear.status, 0);
    assert.match(clear.stdout, /^removed /);
  } finally {
    fs.rmSync(dir, { recursive: true, force: true });
  }
  const h = home();
  record(h, '2');
  passingRows(h, Date.now());
  assert.match(ctl(h, ['print', '--stage', '2', '--step', 'OP-10']).out, /test ! -e \/etc\/systemd\/system\.control\/cronie\.service\.d\/50-MemoryHigh\.conf && .* && sudo rm -f \/etc\/systemd\/system\/cronie\.service\.d\/50-himmel-oompolicy\.conf/);
});

test('OP_7_printed_alone_still_asks_the_precheck_and_names_no_fence_without_it', () => {
  const h = home();
  record(h, '2');
  passingRows(h, Date.now());
  const r = ctl(h, ['print', '--stage', '2', '--step', 'OP-7']);
  assert.equal(r.code, 0, r.all);
  assert.match(r.out, /cgroup precheck --stage 2 cronie\.service/);
});

test('a_template_that_puts_the_fence_before_the_policy_does_not_plan', () => {
  const values = cgroup.loadValues();
  values.templates['2'].steps.sort((a, b) => (a.op === 'OP-7' ? -1 : b.op === 'OP-7' ? 1 : 0));
  assert.throws(() => cgroup.plan('2', { values }), /OP-7 .*OOMPolicy.*OP-10/);
  const gone = cgroup.loadValues();
  gone.templates['2'].steps = gone.templates['2'].steps.filter((s) => s.op !== 'OP-10');
  assert.throws(() => cgroup.plan('2', { values: gone }), /OP-7 .*OOMPolicy/);
});

test('the_shipped_drop_in_file_is_the_content_the_template_installs', () => {
  const step = cgroup.loadValues().templates['2'].steps.find((s) => s.op === 'OP-10');
  assert.equal(fs.readFileSync(DROPIN, 'utf8'), step.dropin.content);
  assert.equal(fs.readFileSync(DROPIN, 'utf8'), '[Service]\nOOMPolicy=continue\n');
  assert.equal(path.basename(step.dropin.path), path.basename(DROPIN));
});

test('stage_3_prints_OP_8_behind_its_precheck_and_its_rollback_ends_in_check_rollback', () => {
  const h = home();
  record(h, '3');
  passingRows(h, Date.now());
  const r = ctl(h, ['print', '--stage', '3']);
  assert.equal(r.code, 0, r.all);
  const fwd = r.out.slice(r.out.indexOf('# OP-8'), r.out.indexOf('# rollback OP-8'));
  assert.ok(fwd.indexOf('cgroup precheck --stage 3 app-t3code.slice') > 0, fwd);
  assert.match(fwd, /systemctl --user set-property app-t3code\.slice MemoryHigh=34G MemoryMax=36G MemorySwapMax=6G/);
  assert.match(r.out.trimEnd().split('\n').pop(), /^himmelctl cgroup check --stage 3 --step OP-8 --rollback$/);
});

const DROP = '/etc/systemd/system/cronie.service.d/50-himmel-oompolicy.conf';
const cron = (o) => `Id=cronie.service\nOOMPolicy=${o.policy}\nActiveState=${o.active || 'active'}\nDropInPaths=${o.drop || ''}\nMainPID=${o.pid || 100}\nNRestarts=${o.restarts || 0}\n`;

function opCheck(after, rollback) {
  const h = home();
  h.env.HIMMEL_CGROUP_CAPTURE_DIR = path.join(h.dir, 'captures');
  const run = (args, text) => {
    const f = path.join(h.dir, `show-${Math.random().toString(36).slice(2)}.txt`);
    fs.writeFileSync(f, text);
    return spawnSync(process.execPath, [BIN, 'cgroup', ...args, '--show-from', f], { env: h.env, encoding: 'utf8' });
  };
  assert.equal(run(['capture', '--stage', '2', '--step', 'OP-10'], cron({ policy: 'stop' })).status, 0);
  const r = run(['check', '--stage', '2', '--step', 'OP-10'].concat(rollback ? ['--rollback'] : []), after);
  return { code: r.status, out: r.stdout };
}

test('check_OP_10_passes_on_continue_active_the_drop_in_and_the_same_MainPID_and_NRestarts', () => {
  const r = opCheck(cron({ policy: 'continue', drop: DROP }));
  assert.equal(r.code, 0, r.out);
});

test('check_OP_10_fails_on_a_changed_MainPID_or_NRestarts_an_inactive_unit_or_a_missing_drop_in', () => {
  assert.match(opCheck(cron({ policy: 'continue', drop: DROP, pid: 200 })).out, /^FAIL cronie\.service MainPID 100 200$/m);
  assert.match(opCheck(cron({ policy: 'continue', drop: DROP, restarts: 1 })).out, /^FAIL cronie\.service NRestarts 0 1$/m);
  assert.match(opCheck(cron({ policy: 'continue', drop: DROP, active: 'failed' })).out, /^FAIL cronie\.service ActiveState active failed$/m);
  assert.match(opCheck(cron({ policy: 'stop' })).out, /^FAIL cronie\.service OOMPolicy continue stop$/m);
  assert.match(opCheck(cron({ policy: 'continue' })).out, /^FAIL cronie\.service DropInPaths \/etc\/systemd\/system\/cronie\.service\.d\/50-himmel-oompolicy\.conf ''$/m);
});

test('check_OP_10_rollback_wants_the_station_before_state_back', () => {
  assert.equal(opCheck(cron({ policy: 'stop' }), true).code, 0);
  assert.match(opCheck(cron({ policy: 'continue', drop: DROP }), true).out, /^FAIL cronie\.service OOMPolicy stop continue$/m);
});
