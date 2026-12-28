// a profile's context mode must reach the launchers; no launcher passes a size.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';
import * as PP from '../plugin-profiles.mjs';
import { BASH_BIN } from './lib/resolve-bash.mjs';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '../../..');
const registry = () => ({
  floor: ['qmd@himmel'], catalog: ['qmd@himmel'], profiles: {
    operator: null,
    'worker-impl': { enable: [], contextBudget: 35000, contextMode: 'standard' },
    chief: { enable: [], contextBudget: 50000, contextMode: 'standard' },
    design: { enable: [], contextBudget: 50000, contextMode: '1m' },
  },
});
const BRIEF_HEAD = '---\ndescription: hermetic fixture\n---\n> **Prior art:** none found (qmd -c jira-himmel "fixture")\n';
function fixture(t, reg = registry()) {
  const dir = mkdtempSync(join(tmpdir(), 'profile-ceiling-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  mkdirSync(join(dir, 'config'));
  mkdirSync(join(dir, 'handovers'));
  writeFileSync(join(dir, 'registry.json'), JSON.stringify(reg));
  writeFileSync(join(dir, 'brief.md'), BRIEF_HEAD + '# Hermetic fixture\n');
  return { dir, env: { PATH: process.env.PATH, HOME: dir, CLAUDE_CONFIG_DIR: join(dir, 'config'),
    PLUGIN_PROFILES_REGISTRY: join(dir, 'registry.json'), HANDOVER_DIR: join(dir, 'handovers'),
    WORKER_SESSION_REPO: dir, HEADED_ARM_REPO: dir, HIMMELCTL_CACHE_DIR: join(dir, 'cache'),
    HIMMEL_DENIAL_ACK_DIR: join(dir, 'acks'), XDG_RUNTIME_DIR: dir,
    UNGUARDED_LAUNCH_OK: '1', HEADED_ARM_CPUSLICE: 'off' } };
}
function launch(f, profile, extra = {}) {
  return spawnSync(BASH_BIN, [join(ROOT, 'scripts/handover/chief-kit/headed-arm-worker.sh'),
    '--dry-run', '--profile', profile, 'ACME-4021-fixture', join(f.dir, 'brief.md'),
    join(f.dir, 'signal'), '99999999999', join(f.dir, 'launch.log'), 'claude-sonnet-5-5'],
  { cwd: f.dir, env: { ...f.env, ...extra }, encoding: 'utf8', timeout: 20000 });
}
const SIZE = /--autocompact [0-9]|autocompact=[0-9]|AUTOCOMPACT=[0-9]/;

test('context resolver answers a mode and no size', () => {
  const r = registry();
  delete r.profiles['worker-impl'].contextMode;
  assert.deepEqual(PP.contextForProfile(r, 'worker-impl'), { contextMode: 'standard' });
  assert.deepEqual(PP.contextForProfile(r, 'operator'), { contextMode: 'standard' });
  assert.deepEqual(PP.resolveProfile(r, 'worker-impl'), { enabledPlugins: { 'qmd@himmel': true }, permissions: { deny: ['Artifact'] } });
});
test('a composed profile takes the 1m mode of any member', () => {
  assert.deepEqual(PP.contextForProfile(registry(), 'worker-impl,design'), { contextMode: '1m' });
  assert.throws(() => PP.contextForProfile(registry(), 'missing'));
  assert.throws(() => PP.contextForProfile(registry(), 'constructor'));
});
for (const value of ['auto', null]) {
  test(`validator refuses contextMode=${JSON.stringify(value)}`, () => {
    const r = registry(); r.profiles['worker-impl'].contextMode = value;
    assert.ok(PP.validateRegistry(r).some((e) => e.includes('contextMode')), 'invalid context field was accepted');
  });
}
test('a standard worker launch passes no size', (t) => {
  const result = launch(fixture(t), 'worker-impl');
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, /autocompact=auto/);
  assert.doesNotMatch(result.stdout, SIZE);
});
test('a 1m design launch passes no size', (t) => {
  const result = launch(fixture(t), 'design');
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, /autocompact=auto/);
  assert.match(result.stdout, /context=1m \(profile design contextMode 1m\)/);
  assert.doesNotMatch(result.stdout, SIZE);
  assert.doesNotMatch(result.stdout, /operator-ruling/);
});
test('brief explanation alone does not elevate a standard profile', (t) => {
  const f = fixture(t);
  writeFileSync(join(f.dir, 'brief.md'), BRIEF_HEAD + '> **Context:** 1m — operator-ruling: fixture authorization\n');
  const result = launch(f, 'worker-impl');
  assert.equal(result.status, 0, result.stderr);
  assert.doesNotMatch(result.stdout, /context=1m/);
});
test('WORKER_SESSION_CONTEXT plus a brief explanation permits the sanctioned override', (t) => {
  const f = fixture(t);
  writeFileSync(join(f.dir, 'brief.md'), BRIEF_HEAD + '> **Context:** 1m — operator-ruling: fixture authorization\n');
  const result = launch(f, 'worker-impl', { WORKER_SESSION_CONTEXT: '1m' });
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, /context=1m \(operator-ruling\)/);
  assert.match(result.stdout, /autocompact=auto/);
});
test('a design profile still refuses WORKER_SESSION_CONTEXT without a brief explanation', (t) => {
  const result = launch(fixture(t), 'design', { WORKER_SESSION_CONTEXT: '1m' });
  assert.equal(result.status, 2, result.stdout + result.stderr);
});
test('bare WORKER_SESSION_CONTEXT=1m on a standard profile remains refused', (t) => {
  const result = launch(fixture(t), 'worker-impl', { WORKER_SESSION_CONTEXT: '1m' });
  assert.equal(result.status, 2, result.stdout + result.stderr);
});
test('worker launcher refuses a malformed context mode even on dry-run', (t) => {
  const r = registry(); r.profiles.design.contextMode = 'auto';
  const result = launch(fixture(t, r), 'design');
  assert.equal(result.status, 2, result.stdout + result.stderr);
  assert.match(result.stderr, /contextMode/);
});
for (const extra of [
  { HEADED_ARM_CONTEXT_PROFILE: 'design' },
  { HEADED_ARM_CONTEXT_PROFILE: 'design', HEADED_ARM_WORKER_PROFILES: join(ROOT, 'scripts/lanes/plugin-profiles.mjs') },
]) {
  test(`direct chief ignores ambient profile inputs ${JSON.stringify(extra)}`, (t) => {
    const f = fixture(t);
    f.env.KONSOLE_CMD = BASH_BIN;
    f.env.PGREP_CMD = BASH_BIN;
    const launchConsole = (env) => spawnSync(BASH_BIN,
      [join(ROOT, 'scripts/handover/headed-arm.sh'), '--dry-run',
        'ACME-4094-chief-fixture', join(f.dir, 'brief.md'), join(f.dir, 'signal'),
        '99999999999', join(f.dir, 'launch.log'), 'claude-sonnet-5-5'],
      { cwd: f.dir, env, encoding: 'utf8', timeout: 20000 });
    const baseline = launchConsole(f.env);
    const result = launchConsole({ ...f.env, ...extra });
    assert.equal(baseline.status, 0, baseline.stdout + baseline.stderr);
    assert.match(baseline.stdout, /context=1m \(default\)/);
    assert.match(baseline.stdout, /--autocompact auto/);
    assert.equal(result.status, baseline.status, result.stdout + result.stderr);
    const sessionDir = /(TMPDIR=[^\s]*\/himmel_tmp\/(?:[^\s/]+\/)*)session\.[A-Za-z0-9]+(?=[\s'"]|$)/g;
    const norm = (s) => s.replace(sessionDir, '$1session.<id>');
    assert.match(norm(baseline.stdout), /TMPDIR=\S*\/himmel_tmp\/\S*session\.<id>/);
    const changed = baseline.stdout.replace('CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=1', 'CLAUDE_CODE_FORCE_SESSION_PERSISTENCE=0');
    assert.notEqual(changed, baseline.stdout);
    assert.notEqual(norm(changed), norm(baseline.stdout));
    assert.equal(norm(result.stdout), norm(baseline.stdout));
    assert.equal(norm(result.stderr), norm(baseline.stderr));
  });
}

test('headed chief launcher validates the profile before rendering argv', (t) => {
  const r = registry(); r.profiles.chief.contextMode = 'auto';
  const f = fixture(t, r);
  const result = spawnSync(BASH_BIN, [join(ROOT, 'scripts/handover/headed-arm.sh'), '--dry-run',
    'ACME-4021-chief-fixture', join(f.dir, 'brief.md'), join(f.dir, 'signal'),
    '99999999999', join(f.dir, 'launch.log')], { cwd: f.dir, env: f.env, encoding: 'utf8' });
  assert.equal(result.status, 2, result.stdout + result.stderr);
  assert.match(result.stderr, /contextMode/);
});
