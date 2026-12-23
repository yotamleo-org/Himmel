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
const OOMD_CMD = 'sudo systemctl enable --now systemd-oomd.service';

function box() {
  const dir = scratch('cgroup-host-');
  const env = Object.assign({}, process.env, {
    HOME: dir,
    HIMMEL_CGROUP_STATE_DIR: path.join(dir, 'state'),
    HIMMEL_CGROUP_ROOT: path.join(dir, 'cg'),
    HIMMEL_PROC_ROOT: path.join(dir, 'proc'),
  });
  delete env.HIMMEL_CGROUP_VALUES;
  return { dir, env };
}

const SLICES = ['himmel.slice', 'himmel-batch.slice', 'app.slice', '-.slice', 'user.slice'];

function showText({ kill, oomd }) {
  const blocks = SLICES.map((u) => `Id=${u}\nManagedOOMMemoryPressure=${kill && u === 'himmel-batch.slice' ? 'kill' : 'auto'}`);
  return `${blocks.concat(`Id=systemd-oomd.service\nActiveState=${oomd}`).join('\n\n')}\n`;
}

function showFile(b, o) {
  const f = path.join(b.dir, 'show.txt');
  fs.writeFileSync(f, showText(o));
  return f;
}

function stubSystemctl(b) {
  const bin = path.join(b.dir, 'bin');
  const calls = path.join(b.dir, 'calls.log');
  fs.mkdirSync(bin);
  fs.writeFileSync(path.join(b.dir, 'live.txt'), showText({ kill: false, oomd: 'active' }));
  fs.writeFileSync(path.join(bin, 'systemctl'), `#!/bin/sh\nprintf '%s\\n' "$*" >>'${calls}'\ncat '${path.join(b.dir, 'live.txt')}'\n`, { mode: 0o755 });
  b.env.PATH = `${bin}:${process.env.PATH}`;
  return () => (fs.existsSync(calls) ? fs.readFileSync(calls, 'utf8') : '');
}

const scopeDir = (b, unit) => path.join(b.dir, 'cg', 'app.slice', 'app-t3code.slice', 'app-t3code-agents.slice', 'app-t3code-agents-aa.slice', unit);

function worker(b, unit, nice) {
  const scope = scopeDir(b, unit);
  fs.mkdirSync(scope, { recursive: true });
  fs.writeFileSync(path.join(scope, 'cgroup.procs'), '4242\n');
  fs.writeFileSync(path.join(scope, 'memory.max'), '8589934592\n');
  const proc = path.join(b.dir, 'proc', '4242');
  fs.mkdirSync(proc, { recursive: true });
  fs.writeFileSync(path.join(proc, 'stat'), `4242 (bun run) S 1 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 ${nice} 1 0 1 1 1\n`);
  const state = path.join(b.dir, 'state', 'cgroup-warden');
  fs.mkdirSync(state, { recursive: true });
  fs.writeFileSync(path.join(state, 'classes.json'), JSON.stringify({ [unit]: 'worker' }));
}

function ctl(b, args) {
  const r = spawnSync(process.execPath, [BIN, 'cgroup'].concat(args), { env: b.env, encoding: 'utf8' });
  return { code: r.status, out: r.stdout, err: r.stderr, all: r.stdout + r.stderr };
}

test('host_precheck_refuses_kill_without_a_running_oomd_and_names_the_operator_command', () => {
  const b = box();
  const r = ctl(b, ['precheck', '--host', '--show-from', showFile(b, { kill: true, oomd: 'inactive' })]);
  assert.equal(r.code, 1, r.all);
  assert.match(r.err, /^REFUSED: ManagedOOMMemoryPressure=kill is set on himmel-batch\.slice but systemd-oomd\.service is inactive/);
  assert.ok(r.err.includes(OOMD_CMD), r.err);
});

test('host_precheck_passes_once_oomd_runs_or_nothing_asks_for_kill', () => {
  const b = box();
  assert.deepEqual(ctl(b, ['precheck', '--host', '--show-from', showFile(b, { kill: true, oomd: 'active' })]), { code: 0, out: 'PASS\n', err: '', all: 'PASS\n' });
  assert.equal(ctl(b, ['precheck', '--host', '--show-from', showFile(b, { kill: false, oomd: 'inactive' })]).code, 0);
});

test('host_precheck_flags_a_negative_nice_worker_and_passes_at_nice_10', () => {
  const b = box();
  const show = showFile(b, { kill: false, oomd: 'active' });
  for (const nice of [-4, -8]) {
    worker(b, 't3code-w.scope', nice);
    const r = ctl(b, ['precheck', '--host', '--show-from', show]);
    assert.equal(r.code, 1, r.all);
    assert.match(r.err, new RegExp(`^REFUSED: worker t3code-w\\.scope runs at nice ${nice}, which outranks the desktop`));
    assert.match(r.err, /cgroup-units\.sh nice-recipe/);
  }
  worker(b, 't3code-w.scope', 10);
  assert.equal(ctl(b, ['precheck', '--host', '--show-from', show]).code, 0);
});

test('host_precheck_never_flags_a_desktop_process_outside_the_worker_scopes', () => {
  const b = box();
  const show = showFile(b, { kill: false, oomd: 'active' });
  worker(b, 't3code-w.scope', 10);
  for (const [pid, comm] of [['77', 'kwin_wayland'], ['78', 'plasmashell']]) {
    const proc = path.join(b.dir, 'proc', pid);
    fs.mkdirSync(proc, { recursive: true });
    fs.writeFileSync(path.join(proc, 'stat'), `${pid} (${comm}) S 1 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 -4 1 0 1 1 1\n`);
  }
  const r = ctl(b, ['precheck', '--host', '--show-from', show]);
  assert.equal(r.code, 0, r.all);
  assert.doesNotMatch(r.all, /kwin_wayland|plasmashell/);
});

test('host_precheck_refuses_kill_when_the_capture_has_no_oomd_record_and_refuses_a_stage', () => {
  const b = box();
  const f = path.join(b.dir, 'partial.txt');
  fs.writeFileSync(f, 'Id=himmel-batch.slice\nManagedOOMMemoryPressure=kill\n');
  const r = ctl(b, ['precheck', '--host', '--show-from', f]);
  assert.equal(r.code, 1, r.all);
  assert.match(r.err, /systemd-oomd\.service is unreadable/);
  assert.equal(ctl(b, ['precheck', '--host', '--stage', '1a', 'himmel-batch.slice']).code, 2);
});

test('host_precheck_ends_systemctl_options_before_the_dash_slice', () => {
  const b = box();
  const calls = stubSystemctl(b);
  assert.equal(ctl(b, ['precheck', '--host']).code, 0);
  assert.match(calls(), /^show (-p \S+ )+-- -\.slice user\.slice systemd-oomd\.service$/m);
});

test('host_precheck_refuses_what_it_cannot_inspect_and_skips_a_vanished_process', () => {
  const broken = {
    procs: (b, scope) => { fs.rmSync(path.join(scope, 'cgroup.procs')); fs.mkdirSync(path.join(scope, 'cgroup.procs')); },
    stat_unreadable: (b) => { fs.rmSync(path.join(b.dir, 'proc', '4242', 'stat')); fs.mkdirSync(path.join(b.dir, 'proc', '4242', 'stat')); },
    stat_malformed: (b) => fs.writeFileSync(path.join(b.dir, 'proc', '4242', 'stat'), '4242 (bun) S\n'),
    classes: (b) => fs.writeFileSync(path.join(b.dir, 'state', 'cgroup-warden', 'classes.json'), '{'),
    directory: (b) => { const d = path.dirname(scopeDir(b, 'x')); fs.rmSync(d, { recursive: true }); fs.writeFileSync(d, ''); },
  };
  for (const [name, breakIt] of Object.entries(broken)) {
    const b = box();
    worker(b, 't3code-w.scope', 10);
    breakIt(b, scopeDir(b, 't3code-w.scope'));
    const r = ctl(b, ['precheck', '--host', '--show-from', showFile(b, { kill: false, oomd: 'active' })]);
    assert.equal(r.code, 1, `${name}: ${r.all}`);
    assert.match(r.err, /^REFUSED: cannot inspect /m, name);
  }
  const b = box();
  worker(b, 't3code-w.scope', 10);
  fs.rmSync(path.join(b.dir, 'proc', '4242'), { recursive: true });
  assert.equal(ctl(b, ['precheck', '--host', '--show-from', showFile(b, { kill: false, oomd: 'active' })]).code, 0);
});

test('host_precheck_refuses_an_empty_or_incomplete_capture', () => {
  const b = box();
  const f = path.join(b.dir, 'capture.txt');
  const complete = showText({ kill: false, oomd: 'active' });
  for (const [name, text] of Object.entries({
    empty: '',
    garbage: 'not a capture\n',
    oomd_only: 'Id=systemd-oomd.service\nActiveState=active\n',
    no_state: complete.replace('ActiveState=active', 'ActiveState='),
    one_slice_missing: complete.replace('Id=-.slice', 'Id=other.slice'),
  })) {
    fs.writeFileSync(f, text);
    const r = ctl(b, ['precheck', '--host', '--show-from', f]);
    assert.equal(r.code, 1, `${name}: ${r.all}`);
    assert.match(r.err, /^REFUSED: systemd state is incomplete/m, name);
  }
});

test('host_flag_is_refused_on_reset_before_anything_is_touched', () => {
  const b = box();
  const calls = stubSystemctl(b);
  const dir = scopeDir(b, 't3code-w.scope');
  fs.mkdirSync(dir, { recursive: true });
  const state = path.join(b.dir, 'state', 'cgroup-warden');
  fs.mkdirSync(state, { recursive: true });
  fs.writeFileSync(path.join(state, 'touched.jsonl'), `${JSON.stringify({ unit: 't3code-w.scope', dir, class: 'worker' })}\n`);
  for (const verb of ['reset', 'status']) assert.equal(ctl(b, [verb, '--host']).code, 2, verb);
  assert.equal(calls(), '');
});

test('host_precheck_refuses_scopes_it_cannot_classify_for_want_of_classes_json', () => {
  const b = box();
  worker(b, 't3code-w.scope', -8);
  fs.rmSync(path.join(b.dir, 'state', 'cgroup-warden', 'classes.json'));
  const r = ctl(b, ['precheck', '--host', '--show-from', showFile(b, { kill: false, oomd: 'active' })]);
  assert.equal(r.code, 1, r.all);
  assert.match(r.err, /^REFUSED: cannot inspect the worker classification/m);
});

test('host_precheck_refuses_a_stat_line_with_a_shifted_field', () => {
  const b = box();
  worker(b, 't3code-w.scope', -8);
  fs.writeFileSync(path.join(b.dir, 'proc', '4242', 'stat'), '4242 (bun run)  S 1 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 -8 1 0 1 1 1\n');
  const r = ctl(b, ['precheck', '--host', '--show-from', showFile(b, { kill: false, oomd: 'active' })]);
  assert.equal(r.code, 1, r.all);
  assert.match(r.err, /malformed stat line/);
});

test('host_precheck_refuses_a_pressure_policy_systemd_does_not_have', () => {
  const b = box();
  const f = path.join(b.dir, 'capture.txt');
  for (const bad of ['kil', ' kill ']) {
    fs.writeFileSync(f, showText({ kill: true, oomd: 'inactive' }).replace('ManagedOOMMemoryPressure=kill', `ManagedOOMMemoryPressure=${bad}`));
    const r = ctl(b, ['precheck', '--host', '--show-from', f]);
    assert.equal(r.code, 1, `${bad}: ${r.all}`);
    assert.match(r.err, /^REFUSED: systemd state is invalid: himmel-batch\.slice/m, bad);
  }
});

test('reset_refuses_a_value_flag_that_would_swallow_host', () => {
  const b = box();
  const calls = stubSystemctl(b);
  const dir = scopeDir(b, 't3code-w.scope');
  fs.mkdirSync(dir, { recursive: true });
  const state = path.join(b.dir, 'state', 'cgroup-warden');
  fs.mkdirSync(state, { recursive: true });
  fs.writeFileSync(path.join(state, 'touched.jsonl'), `${JSON.stringify({ unit: 't3code-w.scope', dir, class: 'worker' })}\n`);
  for (const args of [['reset', '--stage', '--host'], ['reset', '--class']]) assert.equal(ctl(b, args).code, 2, args.join(' '));
  assert.equal(calls(), '');
});

test('host_precheck_refuses_a_live_scope_without_a_class_the_warden_writes', () => {
  const b = box();
  worker(b, 't3code-w.scope', -8);
  const classes = path.join(b.dir, 'state', 'cgroup-warden', 'classes.json');
  const show = showFile(b, { kill: false, oomd: 'active' });
  for (const text of ['{}', '{"t3code-other.scope":"worker"}', '{"t3code-w.scope":"shared"}']) {
    fs.writeFileSync(classes, text);
    const r = ctl(b, ['precheck', '--host', '--show-from', show]);
    assert.equal(r.code, 1, `${text}: ${r.all}`);
    assert.match(r.err, /^REFUSED: cannot inspect the worker classification of t3code-w\.scope/m, text);
  }
  for (const cls of ['chief', 'unknown']) {
    fs.writeFileSync(classes, JSON.stringify({ 't3code-w.scope': cls }));
    assert.equal(ctl(b, ['precheck', '--host', '--show-from', show]).code, 0, cls);
  }
});

test('reset_refuses_an_empty_class_before_anything_is_touched', () => {
  const b = box();
  const calls = stubSystemctl(b);
  const dir = scopeDir(b, 't3code-w.scope');
  fs.mkdirSync(dir, { recursive: true });
  const state = path.join(b.dir, 'state', 'cgroup-warden');
  fs.mkdirSync(state, { recursive: true });
  fs.writeFileSync(path.join(state, 'touched.jsonl'), `${JSON.stringify({ unit: 't3code-w.scope', dir, class: 'worker' })}\n`);
  assert.equal(ctl(b, ['reset', '--class', '']).code, 2);
  assert.equal(calls(), '');
});

test('status_prints_a_warn_line_for_a_negative_nice_worker', () => {
  const b = box();
  worker(b, 't3code-w.scope', -8);
  const r = ctl(b, ['status']);
  assert.equal(r.code, 0, r.all);
  assert.match(r.out, /^WARN worker t3code-w\.scope runs at nice -8/m);
});
