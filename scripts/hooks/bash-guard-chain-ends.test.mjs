// Promise: a guard that fails, hangs, drifts or ends oddly is answered in its chain as in an entry of its own, or more strictly
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { rmSync } from 'node:fs';
import { join } from 'node:path';
import { OPS, matches, PRE, loneCommand, run, freshDir, put, git, payloadOf, seen, jsonOf, shown, refused, words, stubTree, say, json, ctxOf, LEFT, refusal, windowed, silent, HELD, gone } from './bash-guard-chain-testlib.mjs';

const ENDINGS = [
  ['exit 0, silent', 'exit 0'],
  ['exit 0, text on stderr', 'echo aside >&2'],
  ['exit 0, text on stdout', 'echo aside'],
  ['exit 0, broken JSON', "echo '{\"a\":}'"],
  ['exit 0, a refusal as JSON', json(refusal({ permissionDecisionReason: 'json says no' }))],
  ['exit 0, a refusal as the older JSON', json({ decision: 'block', reason: 'json says no' })],
  ['exit 0, JSON cut off', "echo '{\"systemMessage\":\"x'"],
  ['exit 0, a context and a system message', json({ ...ctxOf('PreToolUse', 'x context'), systemMessage: 'x note' })],
  ['exit 1, text on stderr', 'echo broke >&2; exit 1'],
  ['exit 2, text on stderr', 'echo no >&2; exit 2'],
  ['exit 2, both streams', 'echo aside; echo no >&2; exit 2'],
  ['another exit code', 'echo odd >&2; exit 7'],
  ['killed by a signal', 'echo dying >&2; kill -9 $$'],
  ['no file', null],
  ['a child left behind, exit 2', `${LEFT} echo no >&2; exit 2`],
  ['a child left behind, exit 0', `${LEFT} exit 0`],
  ['too much output, exit 2', "echo no >&2; head -c 17000000 /dev/zero | tr '\\0' x >&2; exit 2", /^no\n[^]*it wrote more than/],
  ['too much output, exit 0', "head -c 17000000 /dev/zero | tr '\\0' x >&2", /it wrote more than/],
];
async function ending(name, body, members) {
  const dir = freshDir();
  const t = stubTree(dir, PRE, (m) => (m.name === name ? `cat >/dev/null; ${body ?? ''}` : silent()));
  if (body === null) for (const own of ['plugin/hooks', 'project/scripts/hooks']) rmSync(join(dir, own, `${name}.sh`), { force: true });
  const command = members ? PRE.command(members) : loneCommand(OPS, 'PreToolUse', PRE.members.find((m) => m.name === name));
  return seen(await run(command, { ...payloadOf('PreToolUse', dir, 'ls'), cwd: t.project }, { dir, ...t }), dir);
}
for (const [label, body, overflow] of ENDINGS) {
  test(`ending: ${label}`, async () => {
    await Promise.all(['block-docker-privesc', 'block-busy-loop'].map(async (name) => {
      const s = label.startsWith('a child') ? 2 : 60;
      const [chained, lone] = await Promise.all([ending(name, body, windowed(PRE.members, name, s)), overflow ? null : ending(name, body)]);
      if (overflow) assert.deepEqual([chained.status, chained.stdout, overflow.test(chained.stderr)], [2, '', true], JSON.stringify(chained).slice(0, 300));
      else if (refused(lone)) assert.deepEqual(chained, lone);
      else {
        if (chained.status === 0 && lone.status === 0 && !jsonOf(chained.stdout)?.systemMessage?.includes('failed')) assert.equal(chained.stderr, lone.stderr, 'the text beside a pass');
        assert.deepEqual({ ...shown(chained), user: shown(chained).user.replace(/^run-hook-with-bash: .* failed .*/, 'hook failed') }, shown(lone));
      }
    }));
  });
}

test('before: a guard that failed allows nothing, and what it asks still asks', async () => {
  for (const decision of ['allow', 'ask']) {
    const answer = { hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: decision, permissionDecisionReason: 'half done' } };
    const r = await ending('block-docker-privesc', `${json(answer)}; echo crashed >&2; exit 1`, PRE.members);
    assert.equal(r.status, 0, JSON.stringify(r));
    assert.equal(jsonOf(r.stdout)?.hookSpecificOutput?.permissionDecision, decision === 'ask' ? 'ask' : undefined, r.stdout);
    assert.match(shown(r).user, /crashed/);
  }
});
async function drifted(chain, event, name, body, commandOf) {
  const dir = freshDir();
  const t = stubTree(dir, chain, body);
  git(t.project, 'add', '-A');
  git(t.project, 'commit', '-q', '-m', 'init');
  const listed = spawnSync('git', ['-C', t.project, 'ls-tree', '-r', 'HEAD'], { encoding: 'utf8' }).stdout.trim().split('\n');
  const pins = Object.fromEntries(listed.map((l) => l.split(/\s+/)).map(([, , sha, rel]) => [rel, sha]));
  put(join(dir, 'integrity/chain-test.json'), JSON.stringify({ session_id: 'chain-test', pins }));
  put(join(t.project, `scripts/hooks/${name}.sh`), '#!/usr/bin/env bash\necho changed\n', 0o755);
  return seen(await run(commandOf(chain), { ...payloadOf(event, dir, 'ls'), cwd: t.project }, { dir, ...t }), dir);
}
test('before: a guard that differs from its pin refuses in the chain as in its own entry', async () => {
  const name = 'block-docker-privesc';
  const [lone, chained] = await Promise.all([() => loneCommand(OPS, 'PreToolUse', PRE.members.find((m) => m.name === name)), (c) => c.command()]
    .map((commandOf) => drifted(PRE, 'PreToolUse', name, silent, commandOf)));
  assert.match(lone.stderr, /DENY block-docker-privesc\.sh .* no longer matches/);
  assert.deepEqual(chained, lone);
});
test('before: a guard that must run gets no pass for an exit 0 after its time, and its refusal counts', async () => {
  await Promise.all([[`${LEFT} exit 0`, /DENY guard-readiness-tools/], ["trap 'exit 0' TERM; sleep 30 & wait", /DENY guard-readiness-tools/], [`${LEFT} kill -TERM $$`, /DENY guard-readiness-tools/], [`${LEFT} kill -9 $$`, /DENY guard-readiness-tools/], [`${LEFT} echo no >&2; exit 2`, /^no\n$/]].map(async ([body, says]) => {
    const dir = freshDir();
    const t = stubTree(dir, PRE, (m) => (m.name === 'guard-readiness-tools' ? `cat >/dev/null; ${body}` : silent()));
    const command = PRE.command(windowed(PRE.members, 'guard-readiness-tools', 2));
    const r = await run(command, { ...payloadOf('PreToolUse', dir, 'ls'), cwd: t.project }, { dir, ...t, env: { ...t.env, HIMMEL_READINESS: '1' } });
    assert.equal(r.status, 2, `${body}: ${JSON.stringify(r)}`);
    assert.match(r.stderr, says, body);
  }));
});
async function ended(kind, body, window) {
  const name = kind === 'must-run' ? 'guard-readiness-tools' : 'block-docker-privesc';
  const last = PRE.members.at(-1).name;
  const members = [name, last].map((n) => PRE.members.find((m) => m.name === n));
  const dir = freshDir();
  const t = stubTree(dir, PRE, (m) => (m.name === name ? `cat >/dev/null; ${body}` : say(m)));
  const from = Date.now();
  const r = await run(PRE.command(windowed(members, name, window)), { ...payloadOf('PreToolUse', dir, 'ls'), cwd: t.project }, { dir, ...t, env: { ...t.env, ...(kind === 'must-run' ? { HIMMEL_READINESS: '1' } : {}) } });
  return { dir, name, said: `stub ${last} speaks`, seconds: (Date.now() - from) / 1000, ...shown(r) };
}
for (const kind of ['ordinary', 'must-run']) {
  test(`rule: a guard that ends by a signal refuses at once, whatever holds its output: ${kind}`, async () => {
    const passed = await Promise.all(['KILL', 'TERM'].flatMap((signal) => [HELD, ''].map(async (held) => {
      const r = await ended(kind, `${held} head -c 150000 /dev/zero | tr '\\0' x >&2; echo last words >&2; kill -${signal} $$; sleep 100`, 30);
      const faults = [
        /x{150000}last words/.test(r.text) ? '' : 'its text is lost',
        r.text.includes(r.said) ? 'the next guard ran' : '',
        r.seconds < 30 ? '' : 'it waited for the limit',
        !held || await gone(r.dir) ? '' : 'its child is left',
      ].filter(Boolean);
      return faults.length ? `SIG${signal}, ${held ? 'child' : 'no child'}: ${faults.join(', ')}` : null;
    })));
    assert.deepEqual(passed.filter(Boolean), []);
  });
  test(`rule: a guard that hangs until its limit is ${kind === 'ordinary' ? 'skipped' : 'a refusal'}: ${kind}`, async () => {
    const r = await ended(kind, `${HELD} echo late >&2; wait`, 2);
    assert.equal(`${r.text}\n${r.user}`.includes(`DENY ${r.name}`), kind === 'must-run', JSON.stringify(r));
    assert.equal(r.text.includes(r.said), kind === 'ordinary');
    assert.ok(await gone(r.dir), 'the child is gone');
  });
}
test('before: a session without a verified record says so once, on both streams, as an entry of its own does', async () => {
  const member = PRE.members.find((m) => m.name === 'block-docker-privesc');
  const [lone, chained] = await Promise.all([loneCommand(OPS, 'PreToolUse', member), PRE.command([member])].map(async (command) => {
    const dir = freshDir();
    const t = stubTree(dir, PRE, silent);
    put(join(dir, 'integrity/chain-test.recorder'), 'failed');
    const call = async () => seen(await run(command, { ...payloadOf('PreToolUse', dir, 'ls'), cwd: t.project }, { dir, ...t }), dir);
    return [await call(), await call()];
  }));
  assert.match(lone[0].stderr, /ran UNVERIFIED/);
  assert.match(jsonOf(lone[0].stdout).systemMessage, /ran UNVERIFIED/);
  assert.deepEqual(lone[1], { status: 0, stdout: '', stderr: '' });
  assert.deepEqual(chained, lone);
});
