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
const DEFAULTS = ['MemoryHigh=infinity', 'MemoryMax=infinity', 'MemorySwapMax=infinity', 'MemoryLow=0', 'CPUWeight=100'];

function box() {
  const dir = scratch('cgroup-reset-');
  const calls = path.join(dir, 'calls');
  const bin = path.join(dir, 'bin');
  fs.mkdirSync(bin);
  fs.writeFileSync(path.join(bin, 'systemctl'), `#!/bin/sh\nprintf '%s\\n' "$*" >>'${calls}'\ncase "$*" in *" show "*) printf 'Id=%s\\nMemoryLow=0\\n' "$3" ;; esac\n`, { mode: 0o755 });
  const state = path.join(dir, 'state');
  fs.mkdirSync(path.join(state, 'cgroup-warden'), { recursive: true });
  const scope = (unit, procs) => {
    const d = path.join(dir, 'cg', unit);
    fs.mkdirSync(d, { recursive: true });
    fs.writeFileSync(path.join(d, 'cgroup.procs'), procs.map((p) => `${p}\n`).join(''));
    return d;
  };
  const proc = (pid, unit) => {
    const d = path.join(dir, 'proc', String(pid));
    fs.mkdirSync(d, { recursive: true });
    fs.writeFileSync(path.join(d, 'cgroup'), `0::/user.slice/app.slice/${unit}\n`);
    fs.writeFileSync(path.join(d, 'oom_score_adj'), '700\n');
  };
  const adj = (pid) => fs.readFileSync(path.join(dir, 'proc', String(pid), 'oom_score_adj'), 'utf8').trim();
  const touched = (rows) => fs.writeFileSync(path.join(state, 'cgroup-warden', 'touched.jsonl'), rows.map((r) => `${JSON.stringify(r)}\n`).join(''));
  const env = Object.assign({}, process.env, { HOME: dir, HIMMEL_CGROUP_STATE_DIR: state, HIMMEL_CGROUP_PROC: path.join(dir, 'proc'), PATH: `${bin}:${process.env.PATH}` });
  const run = (args, extra) => {
    const r = spawnSync(process.execPath, [BIN, 'cgroup', 'reset'].concat(args || []), { env: Object.assign({}, env, extra || {}), encoding: 'utf8' });
    return { code: r.status, all: r.stdout + r.stderr };
  };
  const read = () => (fs.existsSync(calls) ? fs.readFileSync(calls, 'utf8').trim().split('\n') : []);
  return { dir, scope, proc, adj, touched, run, calls: read };
}

test('reset_writes_oom_score_adj_only_to_pids_still_in_the_scope', () => {
  const b = box();
  const d = b.scope('t3code-claude-b1.scope', [11, 12, 13]);
  b.proc(10, 't3code-claude-b1.scope');
  b.proc(11, 't3code-claude-b1.scope');
  b.proc(12, 't3code-claude-b1.scope');
  b.proc(13, 'other.scope');
  b.touched([{ unit: 't3code-claude-b1.scope', dir: d, class: 'worker', oom_adj: true, pids: [10, 11] }]);
  const r = b.run();
  assert.equal(r.code, 0, r.all);
  assert.equal(b.adj(11), '300');
  assert.equal(b.adj(12), '300');
  assert.equal(b.adj(10), '700', 'a touched pid that left the scope is not written');
  assert.equal(b.adj(13), '700', 'a reused pid now outside the scope is not written');
});

test('reset_reports_an_unwritable_score_and_still_resets_the_other_pids_and_units', { skip: process.getuid() === 0 && 'root ignores file modes' }, () => {
  const b = box();
  const first = b.scope('t3code-claude-b1.scope', [11, 12]);
  const second = b.scope('t3code-claude-b2.scope', [21]);
  b.proc(11, 't3code-claude-b1.scope');
  b.proc(12, 't3code-claude-b1.scope');
  b.proc(21, 't3code-claude-b2.scope');
  fs.chmodSync(path.join(b.dir, 'proc', '11', 'oom_score_adj'), 0o444);
  b.touched([
    { unit: 't3code-claude-b1.scope', dir: first, class: 'worker', oom_adj: true },
    { unit: 't3code-claude-b2.scope', dir: second, class: 'worker', oom_adj: true },
  ]);
  const r = b.run();
  assert.equal(r.code, 1, r.all);
  assert.match(r.all, /^FAIL t3code-claude-b1\.scope: EACCES.*\/11\/oom_score_adj/m);
  assert.equal(b.adj(11), '700');
  assert.equal(b.adj(12), '300', 'the next pid of the same unit is still reset');
  assert.equal(b.adj(21), '300', 'the next unit is still reset');
  assert.ok(b.calls().includes(`--user set-property --runtime t3code-claude-b2.scope ${DEFAULTS.join(' ')}`), b.calls().join('\n'));
});

test('reset_reports_an_unreadable_process_list_and_still_resets_the_next_unit', () => {
  const b = box();
  const first = path.join(b.dir, 'cg', 't3code-claude-b1.scope');
  fs.mkdirSync(path.join(first, 'cgroup.procs'), { recursive: true });
  const second = b.scope('t3code-claude-b2.scope', [21]);
  b.proc(21, 't3code-claude-b2.scope');
  b.touched([
    { unit: 't3code-claude-b1.scope', dir: first, class: 'worker', oom_adj: true },
    { unit: 't3code-claude-b2.scope', dir: second, class: 'worker', oom_adj: true },
  ]);
  const r = b.run();
  assert.equal(r.code, 1, r.all);
  assert.match(r.all, /^FAIL t3code-claude-b1\.scope: EISDIR/m);
  assert.equal(b.adj(21), '300');
});

test('reset_sets_every_live_touched_unit_to_the_defaults_and_shows_it', () => {
  const b = box();
  const chief = b.scope('t3code-claude-c1.scope', [21]);
  const home = b.scope('app-t3code-agents-aa.slice', []);
  b.proc(21, 't3code-claude-c1.scope');
  b.touched([
    { unit: 't3code-claude-c1.scope', dir: chief, class: 'chief', oom_adj: false },
    { unit: 'app-t3code-agents-aa.slice', dir: home, class: 'chief', oom_adj: false },
    { unit: 't3code-claude-gone.scope', dir: path.join(b.dir, 'cg', 'gone'), class: 'worker', oom_adj: true },
  ]);
  const r = b.run();
  assert.equal(r.code, 0, r.all);
  for (const unit of ['t3code-claude-c1.scope', 'app-t3code-agents-aa.slice']) {
    assert.ok(b.calls().includes(`--user set-property --runtime ${unit} ${DEFAULTS.join(' ')}`), `${unit}: ${b.calls().join('\n')}`);
    assert.ok(b.calls().some((c) => c.startsWith(`--user show ${unit}`)));
  }
  assert.ok(!b.calls().some((c) => c.includes('gone.scope')), 'a unit that no longer exists is left alone');
  assert.equal(b.adj(21), '700', 'a unit whose score was never raised keeps it');
});

test('reset_class_filters_the_touched_units', () => {
  const b = box();
  const d = b.scope('t3code-claude-b1.scope', []);
  b.touched([{ unit: 't3code-claude-b1.scope', dir: d, class: 'worker', oom_adj: false }]);
  assert.equal(b.run(['--class', 'desktop']).code, 0);
  assert.deepEqual(b.calls(), []);
});

test('reset_of_a_desktop_program_takes_back_its_memory_promise_and_nothing_else', () => {
  const b = box();
  const d = b.scope('app-com.example.Chat.scope', []);
  b.touched([{ unit: 'app-com.example.Chat.scope', dir: d, class: 'desktop', oom_adj: false }]);
  assert.equal(b.run(['--class', 'desktop']).code, 0);
  assert.deepEqual(b.calls().filter((c) => c.includes('set-property')), ['--user set-property --runtime app-com.example.Chat.scope MemoryLow=0']);
});

test('reset_of_a_closed_desktop_program_removes_its_memory_promise_so_it_does_not_come_back_with_it', () => {
  const b = box();
  const dropins = path.join(b.dir, 'run', 'systemd', 'user.control', 'app-chat.slice.d');
  fs.mkdirSync(dropins, { recursive: true });
  for (const prop of ['MemoryLow', 'CPUWeight']) fs.writeFileSync(path.join(dropins, `50-${prop}.conf`), 'x');
  const gone = (unit) => ({ unit, dir: path.join(b.dir, 'cg', unit), class: 'desktop', oom_adj: false });
  b.touched([gone('app-chat.slice'), gone('app-never-back.scope')]);
  const r = b.run(['--class', 'desktop'], { XDG_RUNTIME_DIR: path.join(b.dir, 'run') });
  assert.equal(r.code, 0, r.all);
  assert.deepEqual(fs.readdirSync(dropins), ['50-CPUWeight.conf']);
  assert.deepEqual(b.calls(), ['--user daemon-reload']);
});

test('reset_of_the_idle_class_takes_back_only_the_weight_the_warden_set', () => {
  const b = box();
  const d = b.scope('app-t3code.slice', []);
  const dropins = path.join(b.dir, 'run', 'systemd', 'user.control', 'app-t3code.slice.d');
  fs.mkdirSync(dropins, { recursive: true });
  for (const prop of ['MemoryLow', 'CPUWeight']) fs.writeFileSync(path.join(dropins, `50-${prop}.conf`), 'x');
  b.touched([{ unit: 'app-t3code.slice', dir: d, class: 'idle', props: ['CPUWeight=idle'], oom_adj: false }]);
  const r = b.run(['--class', 'idle'], { XDG_RUNTIME_DIR: path.join(b.dir, 'run') });
  assert.equal(r.code, 0, r.all);
  assert.deepEqual(fs.readdirSync(dropins), ['50-MemoryLow.conf']);
  assert.equal(b.calls()[0], '--user daemon-reload');
  assert.ok(!b.calls().some((c) => c.includes('set-property')), b.calls().join('\n'));
});

test('reset_of_the_idle_class_also_works_while_the_agents_are_closed', () => {
  const b = box();
  const dropins = path.join(b.dir, 'run', 'systemd', 'user.control', 'app-t3code.slice.d');
  fs.mkdirSync(dropins, { recursive: true });
  for (const prop of ['MemoryLow', 'CPUWeight']) fs.writeFileSync(path.join(dropins, `50-${prop}.conf`), 'x');
  b.touched([{ unit: 'app-t3code.slice', dir: path.join(b.dir, 'cg', 'app-t3code.slice'), class: 'idle', props: ['CPUWeight=idle'], oom_adj: false }]);
  const r = b.run(['--class', 'idle'], { XDG_RUNTIME_DIR: path.join(b.dir, 'run') });
  assert.equal(r.code, 0, r.all);
  assert.deepEqual(fs.readdirSync(dropins), ['50-MemoryLow.conf']);
  assert.deepEqual(b.calls(), ['--user daemon-reload']);
});

test('reset_class_takes_the_latest_class_of_a_unit', () => {
  const b = box();
  const d = b.scope('t3code-claude-b1.scope', []);
  b.touched([
    { unit: 't3code-claude-b1.scope', dir: d, class: 'worker', oom_adj: true },
    { unit: 't3code-claude-b1.scope', dir: d, class: 'chief', oom_adj: false },
  ]);
  assert.equal(b.run(['--class', 'worker']).code, 0);
  assert.deepEqual(b.calls(), [], 'a worker promoted to chief keeps its protection');
});

test('reset_with_no_touched_file_does_nothing', () => {
  const b = box();
  const r = b.run();
  assert.equal(r.code, 0, r.all);
  assert.deepEqual(b.calls(), []);
});

test('reset_clears_the_parent_caps_of_an_agent_slice_the_warden_capped', () => {
  const b = box();
  const d = b.scope('app-t3code-agents-aa.slice', []);
  b.touched([{ unit: 'app-t3code-agents-aa.slice', dir: d, class: 'slice', props: ['CPUQuota=2400%'], oom_adj: false }]);
  const r = b.run();
  assert.equal(r.code, 0, r.all);
  assert.ok(b.calls().includes(`--user set-property --runtime app-t3code-agents-aa.slice ${DEFAULTS.concat(['CPUQuota=', 'IOWeight=100']).join(' ')}`), b.calls().join('\n'));
});

test('reset_removes_only_the_warden_runtime_drop_ins_of_the_batch_slice_and_keeps_the_operator_drop_in', () => {
  const b = box();
  const d = b.scope('himmel-batch.slice', []);
  const runtime = path.join(b.dir, 'run');
  const control = path.join(runtime, 'systemd', 'user.control', 'himmel-batch.slice.d');
  const persistent = path.join(b.dir, '.config', 'systemd', 'user', 'himmel-batch.slice.d');
  fs.mkdirSync(control, { recursive: true });
  fs.mkdirSync(persistent, { recursive: true });
  for (const p of ['CPUWeight', 'CPUQuota', 'IOWeight', 'MemoryHigh', 'MemoryMax']) fs.writeFileSync(path.join(control, `50-${p}.conf`), '[Slice]\n');
  fs.writeFileSync(path.join(control, '50-MemorySwapMax.conf'), '[Slice]\n');
  fs.writeFileSync(path.join(persistent, '10-operator.conf'), '[Slice]\nMemoryHigh=1G\n');
  b.touched([{ unit: 'himmel-batch.slice', dir: d, class: 'slice', props: ['CPUQuota=1600%'], oom_adj: false }]);
  const r = b.run([], { XDG_RUNTIME_DIR: runtime });
  assert.equal(r.code, 0, r.all);
  assert.deepEqual(fs.readdirSync(control), ['50-MemorySwapMax.conf'], 'only the five warden drop-ins are removed');
  assert.equal(fs.readFileSync(path.join(persistent, '10-operator.conf'), 'utf8'), '[Slice]\nMemoryHigh=1G\n', 'the persistent operator drop-in is untouched');
  const calls = b.calls();
  assert.ok(calls.includes('--user daemon-reload'), calls.join('\n'));
  assert.ok(!calls.some((c) => c.includes('revert') || (c.includes('set-property') && c.includes('himmel-batch.slice'))), calls.join('\n'));
});
