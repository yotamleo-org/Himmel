// The Decision 2011 400K Claude autocompact ceiling reaches the T3 claudeAgent profiles.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';
import * as PP from '../plugin-profiles.mjs';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '../../..');
const MJS = join(ROOT, 'scripts/lanes/plugin-profiles.mjs');
const DOD = [
  'chief', 'worker-impl', 'worker-eval', 'worker-docs', 'worker-bus', 'worker-vm',
  'worker-e2e', 'console-judge', 'lane-impl', 'lane-review', 'maintainer-hooks',
];
const shipped = () => PP.loadRegistry();
const withBlock = (block) => ({ ...shipped(), t3ClaudeAutocompact: block });
const errorsFor = (block) => PP.validateRegistry(withBlock(block)).filter((e) => e.includes('t3ClaudeAutocompact'));

test('the shipped registry carries the 400K T3 Claude ceiling for exactly the Decision 2011 profiles', () => {
  const reg = shipped();
  assert.deepEqual(PP.validateRegistry(reg), []);
  assert.equal(reg.t3ClaudeAutocompact.window, 400000);
  assert.deepEqual([...reg.t3ClaudeAutocompact.profiles].sort(), [...DOD].sort());
});

test('the ceiling window matches the Decision 2011 Opus and Sonnet ceilings the profiles already carry', () => {
  const reg = shipped();
  for (const name of reg.t3ClaudeAutocompact.profiles) {
    const ctx = PP.contextForProfile(reg, name);
    for (const key of ['opusAutocompact', 'sonnetAutocompact']) {
      if (ctx[key] !== undefined) assert.equal(ctx[key], reg.t3ClaudeAutocompact.window, `${name} ${key}`);
    }
  }
});

test('design and every 1m profile stay out of the ceiling list', () => {
  const reg = shipped();
  for (const name of reg.t3ClaudeAutocompact.profiles) {
    assert.ok(!name.startsWith('design'), `${name} must not be capped`);
    assert.notEqual(reg.profiles[name]?.contextMode, '1m', `${name} is a 1m profile`);
  }
});

test('the registry check refuses a malformed ceiling block', () => {
  assert.deepEqual(errorsFor({ window: 400000, profiles: ['worker-impl'] }), []);
  assert.ok(errorsFor({ window: 100000, profiles: ['worker-impl'] }).length, 'window below 200000');
  assert.ok(errorsFor({ window: 900000, profiles: ['worker-impl'] }).length, 'window above 850000');
  assert.ok(errorsFor({ window: '400000', profiles: ['worker-impl'] }).length, 'window not a number');
  assert.ok(errorsFor({ window: 400000, profiles: [] }).length, 'empty list');
  assert.ok(errorsFor({ window: 400000, profiles: ['worker-impl', 'worker-impl'] }).length, 'duplicate');
  assert.ok(errorsFor({ window: 400000, profiles: ['no-such-profile'] }).length, 'unknown profile');
  assert.ok(errorsFor({ window: 400000, profiles: ['operator'] }).length, 'the null operator profile');
  assert.ok(errorsFor({ window: 400000, profiles: ['design'] }).length, 'design');
  assert.ok(errorsFor({ window: 400000, profiles: ['design-motion'] }).length, 'a design-* profile');
  assert.ok(errorsFor('400000').length, 'not an object');
});

test('plugin-profiles.mjs --t3-autocompact prints the block', () => {
  const r = spawnSync('node', [MJS, '--t3-autocompact'], { encoding: 'utf8', cwd: ROOT, env: { ...process.env, HOME: '/nonexistent-home-12591' } });
  assert.equal(r.status, 0, r.stderr);
  const out = JSON.parse(r.stdout);
  assert.equal(out.window, 400000);
  assert.deepEqual([...out.profiles].sort(), [...DOD].sort());
});

test('--t3-autocompact fails closed when the registry has no ceiling block', () => {
  const reg = shipped();
  delete reg.t3ClaudeAutocompact;
  const r = spawnSync('node', [MJS, '--t3-autocompact'], { encoding: 'utf8', cwd: ROOT, env: { ...process.env, PLUGIN_PROFILES_REGISTRY: '/dev/stdin' }, input: JSON.stringify(reg) });
  assert.notEqual(r.status, 0);
});
