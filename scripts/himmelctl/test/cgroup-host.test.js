// Promise: the host precheck never passes a kill policy without a running systemd-oomd or a negative-nice worker, and never flags a desktop process.
'use strict';

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

const BIN = path.join(__dirname, '..', 'bin.js');
const OOMD_CMD = 'sudo systemctl enable --now systemd-oomd.service';

function box() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'cgroup-host-'));
  const env = Object.assign({}, process.env, {
    HOME: dir,
    HIMMEL_CGROUP_STATE_DIR: path.join(dir, 'state'),
    HIMMEL_CGROUP_ROOT: path.join(dir, 'cg'),
    HIMMEL_PROC_ROOT: path.join(dir, 'proc'),
  });
  delete env.HIMMEL_CGROUP_VALUES;
  return { dir, env };
}

function showFile(b, { kill, oomd }) {
  const f = path.join(b.dir, 'show.txt');
  const blocks = [`Id=himmel-batch.slice\nManagedOOMMemoryPressure=${kill ? 'kill' : 'auto'}`, `Id=systemd-oomd.service\nActiveState=${oomd}`];
  fs.writeFileSync(f, `${blocks.join('\n\n')}\n`);
  return f;
}

function worker(b, unit, nice) {
  const scope = path.join(b.dir, 'cg', 'app.slice', 'app-t3code.slice', 'app-t3code-agents.slice', 'app-t3code-agents-aa.slice', unit);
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

test('status_prints_a_warn_line_for_a_negative_nice_worker', () => {
  const b = box();
  worker(b, 't3code-w.scope', -8);
  const r = ctl(b, ['status']);
  assert.equal(r.code, 0, r.all);
  assert.match(r.out, /^WARN worker t3code-w\.scope runs at nice -8/m);
});
