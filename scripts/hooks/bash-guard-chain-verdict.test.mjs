// Promise: a chain that cannot start, is stopped or is killed refuses the call and leaves no guard behind
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { cpSync, existsSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { ROOT, OLD_ROOT, PLUGIN, TMP, PRE, run, freshDir, put, payloadOf, jsonOf, words, stubTree, say, refusal, silent, RUNNER, TABLE_DIR, script, PASSES, REFUSES, quoted, direct, eachOf, HELD, gone } from './bash-guard-chain-testlib.mjs';

const NO_START = `const cp = require('node:child_process');
const real = cp.spawn;
cp.spawn = (bash, ...rest) => {
  if (process.env.NO_START === 'the runner crashes') setImmediate(() => { throw new Error('boom'); });
  if (process.env.NO_START === 'it breaks inside') return {};
  if (process.env.NO_START === 'nothing happens') return Object.assign(new (require('node:events'))(), { kill() {} });
  if (process.env.NO_START === 'nothing happens, and nothing to stop') return new (require('node:events'))();
  if (process.env.NO_START === 'it throws') throw Object.assign(new Error('spawn E2BIG'), { code: 'E2BIG' });
  if (process.env.NO_START === 'no such file') return real('/nonexistent/bash', ...rest);
  if (process.env.NO_START === 'the runner crashes') return real(bash, ...rest);
  const child = new (require('node:events'))();
  process.nextTick(() => child.emit('error', Object.assign(new Error('spawn EMFILE'), { code: 'EMFILE' })));
  return child;
};
`;
test('a guard that cannot be started refuses, and so does a runner that crashes, inside a member or outside', async () => {
  const passed = await Promise.all(['it throws', 'no such file', 'no streams', 'it breaks inside', 'nothing happens', 'nothing happens, and nothing to stop', 'the runner crashes'].flatMap((how) => ['block-docker-privesc', 'guard-readiness-tools'].map(async (name) => {
    const dir = freshDir();
    const t = stubTree(dir, PRE, silent);
    const env = { ...t.env, HIMMEL_READINESS: '1', NO_START: how, NODE_OPTIONS: `--require=${put(join(dir, 'no-start.cjs'), NO_START)}` };
    const r = await run(PRE.command(PRE.members.filter((m) => m.name === name)), { ...payloadOf('PreToolUse', dir, 'ls'), cwd: t.project }, { dir, ...t, env });
    const says = { 'it breaks inside': `DENY ${name}.sh (the runner failed: `, 'nothing happens': 'it ended without a verdict', 'nothing happens, and nothing to stop': 'it ended without a verdict', 'the runner crashes': 'the runner failed: boom' }[how] ?? `DENY ${name}.sh (failed to start `;
    return r.status === 2 && r.stdout === '' && r.stderr.includes(says) ? null : `${how}, ${name}: ${JSON.stringify(r)}`;
  })));
  assert.deepEqual(passed.filter(Boolean), []);
});
const FAULTS = `const { existsSync } = require('node:fs');
const cp = require('node:child_process');
const { Readable } = require('node:stream');
const { FAULT, MARK } = process.env;
const { spawn, spawnSync } = cp;
if (FAULT === 'stdin') Object.defineProperty(process, 'stdin', { value: new Readable({ read() { this.destroy(new Error('EIO')); } }) });
if (FAULT === 'stdout' || FAULT === 'stderr') cp.spawn = (...args) => {
  const child = spawn(...args);
  process.nextTick(() => child[FAULT].destroy(new Error('EIO')));
  return child;
};
if (FAULT === 'scope') cp.spawnSync = (file, args, ...rest) => (args.includes('scope') ? { error: new Error('ETIMEDOUT') } : spawnSync(file, args, ...rest));
if (FAULT === 'clock') {
  const now = performance.now.bind(performance);
  performance.now = () => now() + (existsSync(MARK) ? 40000 : 0);
}
`;
const REPORTS = "trap '' PIPE; cat >/dev/null; echo '{\"decision\":\"block\",\"reason\":\"no\"}' 2>/dev/null; echo no 2>/dev/null >&2; exit 0";
const faulty = (FAULT, words, more = {}) => direct(`--chain --entry-timeout-s=120 --each ${words}`, { env: { FAULT, NODE_OPTIONS: `--require=${put(join(TABLE_DIR, 'faults.cjs'), FAULTS)}`, ...more } });
for (const [fault, says] of [['stdin', /the runner failed: EIO/], ['stdout', /DENY reports\.sh \(its output could not be read: stdout: EIO\)/], ['stderr', /DENY reports\.sh \(its output could not be read: stderr: EIO\)/]]) {
  test(`fault: a read error on ${fault} refuses`, async () => {
    const r = await faulty(fault, quoted(script(TABLE_DIR, 'reports', REPORTS)));
    assert.deepEqual([r.status, r.stdout], [2, ''], JSON.stringify(r));
    assert.match(r.stderr, says);
  });
}
test('fault: a call that did not arrive, or only in part, refuses', async () => {
  for (const input of ['', '{"tool_name":"Bash","tool_input":{"comm', '[]']) {
    const r = await run(`node "${RUNNER}" --chain --entry-timeout-s=120 --each ${quoted(PASSES[0])}`, payloadOf('PreToolUse', TABLE_DIR, 'ls'), { dir: TABLE_DIR, input });
    assert.deepEqual([r.status, r.stderr], [2, 'run-hook-with-bash: no readable call on stdin; failing closed\n'], input);
  }
});
test('fault: the last ordinary guard refuses when its full window is no longer left, and runs when it is', async () => {
  for (const [windowS, refuses] of [[61, true], [30, false]]) {
    const MARK = join(freshDir(), 'late');
    const slow = script(TABLE_DIR, `slow-${windowS}`, `cat >/dev/null\n: > "$MARK"`);
    const r = await faulty('clock', `${quoted(PASSES[0], slow)} --window-s=${windowS} ${quoted(PASSES[1])}`, { MARK });
    assert.equal(r.status, refuses ? 2 : 0, JSON.stringify(r));
    if (refuses) assert.match(r.stderr, /DENY passes-2\.sh \(\d+ ms left in this entry, its window is 61000 ms\)/);
  }
});
test('fault: a guard is not skipped as foreign when that question failed', async () => {
  const guard = script(TABLE_DIR, 'reports', REPORTS);
  const r = await faulty('scope', `--himmel-scope --optional ${quoted(guard)}`);
  assert.equal(r.status, 2, JSON.stringify(r));
  assert.match(r.stderr, /DENY reports\.sh \(the question whether this is a himmel project failed\)/);
});
const NO_VERDICT = (code) => `run-node.sh: the guard chain ended without a verdict (exit ${code}); the call was not run. Try it once more, then tell the chief\n`;
const SHELLS = ['sh', 'dash', 'bash'].filter((sh) => spawnSync(sh, ['-c', 'exit 0']).status === 0);
const launched = (sh, plugin, words) => `${sh} "${plugin}/hooks/run-node.sh" "${plugin}/hooks/run-hook-with-bash.js" --chain --entry-timeout-s=120 --each ${words}`;
test('no verdict: a runner killed by SIGKILL refuses the call, through the real entry', async () => {
  const dir = freshDir();
  const t = stubTree(dir, PRE, (m) => (m.name === PRE.members[0].name ? 'cat >/dev/null; kill -9 $PPID' : silent()));
  const r = await run(PRE.command(), { ...payloadOf('PreToolUse', dir, 'ls'), cwd: t.project }, { dir, ...t });
  assert.deepEqual([r.status, r.stdout], [2, ''], JSON.stringify(r));
  assert.ok(r.stderr.endsWith(NO_VERDICT(137)), r.stderr);
});
test('no verdict: a node that dies at start refuses the call, whatever its end', async () => {
  const passed = await Promise.all([['exit 0', 0], ['exit 2', 2], ['exit 1', 1], ['exit 9', 9], ['exit 127', 127], ['exit 255', 255], ['kill -ABRT $$', 134], ['kill -SEGV $$', 139], ['kill -KILL $$', 137]].map(async ([body, code]) => {
    const dir = freshDir();
    const t = stubTree(dir, PRE, say);
    const node = put(join(dir, 'bin/node'), `#!/bin/sh\n${body}\n`, 0o755);
    put(join(t.plugin, 'hooks/resolve-node.sh'), `resolve_node() { printf '%s\\n' '${node}'; }\n`);
    const r = await run(PRE.command(), { ...payloadOf('PreToolUse', dir, 'ls'), cwd: t.project }, { dir, ...t });
    return r.status === 2 && r.stdout === '' && r.stderr.endsWith(NO_VERDICT(code)) ? null : `${body}: ${JSON.stringify(r)}`;
  }));
  assert.deepEqual(passed.filter(Boolean), []);
});
test('no verdict: the shell in front passes the call, the verdict and the text on unchanged', async () => {
  const guard = script(TABLE_DIR, 'reads', 'grep -q "say no" || exit 0\necho "it says no" >&2\nexit 2');
  for (const sh of SHELLS) {
    for (const [command, status, stderr] of [['say no', 2, 'it says no\n'], ['ls', 0, '']]) {
      const r = await run(launched(sh, join(ROOT, PLUGIN), quoted(guard)), payloadOf('PreToolUse', TABLE_DIR, command), { dir: TABLE_DIR });
      assert.deepEqual([r.status, r.stdout, r.stderr], [status, '', stderr], sh);
    }
  }
});
test('no verdict: the runner answers the shell in front with codes of its own, a direct start with 0 and 2, and no guard sees the difference', async () => {
  const sees = script(TABLE_DIR, 'sees', 'cat >/dev/null\necho "${RUN_NODE_VERDICT-unset}" >&2');
  const words = (guard) => `--chain --entry-timeout-s=120 --each ${quoted(guard)}`;
  const own = { RUN_NODE_VERDICT: '1' };
  const passed = await Promise.all([direct(words(sees), { env: own }), direct(words(sees)), direct(words(REFUSES), { env: own }), direct(words(REFUSES))]);
  assert.deepEqual(passed.map((r) => r.status), [90, 0, 92, 2]);
  assert.deepEqual(passed.slice(0, 2).map((r) => r.stderr), ['unset\n', 'unset\n']);
});
const STOPS = ['TERM', 'INT', 'HUP', 'QUIT', 'ABRT', 'ALRM', 'USR1', 'USR2', 'XCPU', 'VTALRM'];
test('no verdict: a stop of the shell in front refuses and leaves no child', async () => {
  await Promise.all(SHELLS.flatMap((sh) => STOPS.map(async (signal) => {
    const dir = freshDir();
    const guard = script(dir, 'hangs', `cat >/dev/null\n${HELD}\nkill -${signal} "$(cat "$TMPDIR/shell.pid")"\nwait`);
    const r = await run(`echo $$ > "$TMPDIR/shell.pid"; exec ${launched(sh, join(ROOT, PLUGIN), quoted(guard))}`, payloadOf('PreToolUse', dir, 'ls'), { dir });
    assert.deepEqual([r.status, r.stderr], [2, 'run-hook-with-bash: the runner failed: it got SIGTERM; failing closed\n'], `${sh} ${signal}`);
    assert.ok(await gone(dir), `${sh} ${signal}: its child is left`);
  })));
});
test('no verdict: a stop before the shell in front knows its runner refuses and leaves no guard', async () => {
  const line = '        _pid=$!\n';
  const launcher = readFileSync(join(ROOT, PLUGIN, 'hooks/run-node.sh'), 'utf8');
  assert.equal(launcher.split(line).length, 2);
  await Promise.all(SHELLS.map(async (sh) => {
    const dir = freshDir();
    const hooks = join(dir, 'plugin/hooks');
    cpSync(join(ROOT, PLUGIN, 'hooks'), hooks, { recursive: true });
    put(join(hooks, 'run-node.sh'), launcher.replace(line, () => `        until [ -e "$TMPDIR/left.pid" ]; do sleep 0.1; done; kill -TERM $$\n${line}`));
    const guard = script(dir, 'hangs', 'cat >/dev/null\nsleep 100 & echo $! > "$TMPDIR/new.pid"; mv "$TMPDIR/new.pid" "$TMPDIR/left.pid"\nwait');
    const r = await run(`exec ${launched(sh, join(dir, 'plugin'), quoted(guard))}`, payloadOf('PreToolUse', dir, 'ls'), { dir });
    assert.equal(r.status, 2, `${sh}: ${JSON.stringify(r)}`);
    assert.ok(await gone(dir), `${sh}: its child is left`);
  }));
});
const OUTPUT_ENDS = [['closed, no stop', true, null], ['closed, then TERM', true, 'SIGTERM'], ['closed, then INT', true, 'SIGINT'], ['closed, then HUP', true, 'SIGHUP'], ['closed, then QUIT', true, 'SIGQUIT'], ['open, then TERM', false, 'SIGTERM'], ['open, then QUIT', false, 'SIGQUIT'], ['open, then USR1', false, 'SIGUSR1'], ['open, then ALRM', false, 'SIGALRM'], ['open, no stop', false, null]];
const alive = (path) => {
  try { return process.kill(Number(readFileSync(path, 'utf8')), 0); } catch { return false; }
};
const soon = async (is) => {
  for (let i = 0; i < 200; i += 1) {
    if (is()) return true;
    await new Promise((r) => setTimeout(r, 50));
  }
  return is();
};
async function cutOff(command, payload, { dir, env, close, signal, ready, alone }) {
  const child = spawn('/bin/sh', ['-c', command], {
    cwd: payload.cwd, detached: true,
    env: { PATH: process.env.PATH, HOME: join(dir, 'home'), TMPDIR: join(dir, 'tmp'), LC_ALL: 'C', HIMMEL_REPO: ROOT, HIMMEL_HOOK_INTEGRITY_DIR: join(dir, 'integrity'), GIT_CONFIG_NOSYSTEM: '1', ...env },
  });
  const ended = new Promise((done) => child.on('exit', (status, by) => done(by ?? status)));
  for (const stream of [child.stdout, child.stderr]) stream.resume();
  child.stdin.on('error', () => {});
  child.stdin.end(JSON.stringify(payload));
  assert.ok(await soon(ready), 'the guard started');
  if (close) {
    await Promise.all([child.stdout, child.stderr].map((stream) => new Promise((done) => {
      stream.once('close', done);
      stream.destroy();
    })));
  }
  writeFileSync(join(dir, 'tmp/closed'), '');
  if (signal) process.kill(alone ? child.pid : -child.pid, signal);
  const end = await ended;
  if (alone) try { process.kill(-child.pid, 'SIGKILL'); } catch {}
  return end;
}
for (const place of ['running', 'waiting']) {
  test(`no verdict: a refusal still ends with 2 when nobody reads the output any more, and a stop leaves no guard: ${place}`, async () => {
    const passed = await Promise.all(SHELLS.flatMap((sh) => OUTPUT_ENDS.map(async ([how, close, signal]) => {
      const dir = freshDir();
      const pid = join(dir, 'tmp/guard.pid');
      const body = (end) => `cat >/dev/null\necho $$ > "$TMPDIR/new.pid"; mv "$TMPDIR/new.pid" "$TMPDIR/guard.pid"\n${signal ? 'sleep 60' : 'until [ -e "$TMPDIR/closed" ]; do sleep 0.1; done'}\n${end}`;
      const no = 'echo no >&2\nexit 2';
      const guards = place === 'running' ? [script(dir, 'refuses', body(no))] : [script(dir, 'passes', body('exit 0')), script(dir, 'refuses', `cat >/dev/null\n: > "$TMPDIR/second"\n${no}`)];
      const end = await cutOff(`exec ${launched(sh, join(ROOT, PLUGIN), quoted(...guards))}`, payloadOf('PreToolUse', dir, 'ls'), { dir, close, signal, ready: () => existsSync(pid) });
      const faults = [end === 2 ? '' : `it ended with ${end}`, signal && !await soon(() => !alive(pid)) ? 'its guard is left' : '', signal && existsSync(join(dir, 'tmp/second')) ? 'the next guard ran' : ''].filter(Boolean);
      return faults.length ? `${sh}, ${how}: ${faults.join(', ')}` : null;
    })));
    assert.deepEqual(passed.filter(Boolean), []);
  });
}
test('no verdict: a stop while node is still looked up ends with 2', async () => {
  const passed = await Promise.all(SHELLS.flatMap((sh) => OUTPUT_ENDS.filter(([, , signal]) => signal).map(async ([how, close, signal]) => {
    const dir = freshDir();
    const hooks = join(dir, 'plugin/hooks');
    put(join(hooks, 'run-node.sh'), readFileSync(join(ROOT, PLUGIN, 'hooks/run-node.sh'), 'utf8'));
    put(join(hooks, 'resolve-node.sh'), 'resolve_node() { : > "$TMPDIR/looking"; sleep 60; }\n');
    const end = await cutOff(`exec ${launched(sh, join(dir, 'plugin'), quoted(REFUSES))}`, payloadOf('PreToolUse', dir, 'ls'), { dir, close, signal, ready: () => existsSync(join(dir, 'tmp/looking')) });
    return end === 2 ? null : `${sh}, ${how}: it ended with ${end}`;
  })));
  assert.deepEqual(passed.filter(Boolean), []);
});
test('no verdict: a shell in front that is killed, crashes or is stopped at once never ends as a pass, and the entry has the harness refuse such an end', async () => {
  assert.equal(PRE.entry.onFailure, 'block');
  const cases = SHELLS.flatMap((sh) => ['SIGKILL', 'SIGSEGV', 'SIGTERM'].flatMap((signal) => ['at once', 'while a guard runs'].flatMap((when) => [false, true].map((alone) => [sh, signal, when, alone]))));
  const passed = await Promise.all(cases.map(async ([sh, signal, when, alone]) => {
    const dir = freshDir();
    const pid = join(dir, 'tmp/guard.pid');
    const guard = script(dir, 'slow', 'cat >/dev/null\necho $$ > "$TMPDIR/guard.pid"\nsleep 60');
    const end = await cutOff(`exec ${launched(sh, join(ROOT, PLUGIN), quoted(guard))}`, payloadOf('PreToolUse', dir, 'ls'), { dir, close: false, signal, alone, ready: () => when === 'at once' || existsSync(pid) });
    return end === 0 ? `${sh}, ${signal} ${when}, ${alone ? 'the shell alone' : 'the whole group'}: it ended with 0` : null;
  }));
  assert.deepEqual(passed.filter(Boolean), []);
});
test('no verdict: a missing launcher never ends as a pass', () => {
  for (const sh of SHELLS) assert.notEqual(spawnSync('/bin/sh', ['-c', `exec ${launched(sh, join(TMP, 'gone'), quoted(PASSES[0]))}`], { input: '{}' }).status, 0, sh);
});
test('no verdict: a pass ends with 0 and with no output or one valid object, so no harness takes it for a failure', async () => {
  const says = (name, body) => script(TABLE_DIR, `pass-${name}`, `cat >/dev/null\n${body}`);
  const notice = says('notice', `printf '%s\\n' '{"systemMessage":"a"}'`);
  const allow = says('allow', `printf '%s\\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","permissionDecisionReason":"a"}}'`);
  const fails = says('fails', 'echo broke >&2\nexit 7');
  const text = says('text', 'echo plain words');
  for (const guards of [[PASSES[0]], [notice], [allow], [fails], [text], [notice, notice], [fails, notice, allow, text, PASSES[0]]]) {
    const r = await eachOf(guards.map((g) => quoted(g)));
    assert.equal(r.status, 0, r.stderr);
    if (r.stdout.trim()) assert.equal(typeof JSON.parse(r.stdout), 'object');
  }
});
test('no verdict: a runner that is killed still ends with 2 when nobody reads the output any more', async () => {
  const ends = await Promise.all(SHELLS.map(async (sh) => {
    const dir = freshDir();
    const pid = join(dir, 'tmp/guard.pid');
    const kills = script(dir, 'kills', 'cat >/dev/null\necho $$ > "$TMPDIR/guard.pid"\nuntil [ -e "$TMPDIR/closed" ]; do sleep 0.1; done\nkill -9 $PPID');
    return cutOff(`exec ${launched(sh, join(ROOT, PLUGIN), quoted(kills))}`, payloadOf('PreToolUse', dir, 'ls'), { dir, close: true, signal: null, ready: () => existsSync(pid) });
  }));
  assert.deepEqual(ends, SHELLS.map(() => 2));
});
test('no verdict: a call that every guard passes in silence ends with 0 when nobody reads the output any more', async () => {
  const ends = await Promise.all(SHELLS.map(async (sh) => {
    const dir = freshDir();
    const pid = join(dir, 'tmp/guard.pid');
    const slow = script(dir, 'slow', 'cat >/dev/null\necho $$ > "$TMPDIR/guard.pid"\nuntil [ -e "$TMPDIR/closed" ]; do sleep 0.1; done');
    const command = `exec ${launched(sh, join(ROOT, PLUGIN), quoted(slow, PASSES[0]))}`;
    return cutOff(command, payloadOf('PreToolUse', dir, 'ls'), { dir, close: true, signal: null, ready: () => existsSync(pid) });
  }));
  assert.deepEqual(ends, SHELLS.map(() => 0));
});
test('no verdict: a stop ends the guard at once, and a guard that hangs unread still ends at its limit', async () => {
  const passed = await Promise.all([['TERM', 'SIGTERM'], ['limit', null]].map(async ([how, signal]) => {
    const dir = freshDir();
    const pid = join(dir, 'tmp/left.pid');
    const guard = script(dir, 'hangs', `cat >/dev/null\nsleep 100 & echo $! > "$TMPDIR/new.pid"; mv "$TMPDIR/new.pid" "$TMPDIR/left.pid"\nwait`);
    const command = `exec ${launched('sh', join(ROOT, PLUGIN), `--window-s=8 ${quoted(guard)}`)}`;
    const end = await cutOff(command, payloadOf('PreToolUse', dir, 'ls'), { dir, close: true, signal, ready: () => existsSync(pid) });
    const left = !await gone(dir);
    return !left && end === 2 ? null : `${how}: ended with ${end}${left ? ', its child is left' : ''}`;
  }));
  assert.deepEqual(passed.filter(Boolean), []);
});
test('no verdict: a refusal nobody reads ends with 2 in its chain as in its own entry on main', { skip: !OLD_ROOT }, async () => {
  const ends = await Promise.all([[OLD_ROOT, ''], [ROOT, '--chain --entry-timeout-s=120 --each ']].map(async ([root, words]) => {
    const dir = freshDir();
    const pid = join(dir, 'tmp/guard.pid');
    const guard = script(dir, 'refuses', 'cat >/dev/null\necho $$ > "$TMPDIR/guard.pid"\nuntil [ -e "$TMPDIR/closed" ]; do sleep 0.1; done\necho no >&2\nexit 2');
    const command = `exec sh "${root}/${PLUGIN}/hooks/run-node.sh" "${root}/${PLUGIN}/hooks/run-hook-with-bash.js" ${words}${quoted(guard)}`;
    return cutOff(command, payloadOf('PreToolUse', dir, 'ls'), { dir, close: true, signal: null, ready: () => existsSync(pid) });
  }));
  assert.deepEqual(ends, [2, 2]);
});
test('no verdict: a guard that fails without a refusal is a notice, and the runner still ends with 0', async () => {
  const r = await eachOf([quoted(script(TABLE_DIR, 'fails', 'cat >/dev/null\necho broke >&2\nexit 7')), quoted(PASSES[0])]);
  assert.deepEqual([r.status, jsonOf(r.stdout), r.stderr], [0, { systemMessage: 'broke' }, '']);
});
test('fault: a runner that is asked to end refuses', async () => {
  for (const signal of STOPS) {
    const r = await eachOf([quoted(script(TABLE_DIR, `ends-${signal}`, `cat >/dev/null\nkill -${signal} $PPID\nsleep 5`)), quoted(PASSES[0])]);
    assert.deepEqual([r.status, r.stderr], [2, `run-hook-with-bash: the runner failed: it got SIG${signal}; failing closed\n`]);
  }
});
